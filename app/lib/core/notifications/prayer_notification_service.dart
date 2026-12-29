import 'dart:async';
import 'notification_destination.dart';
import '../logging/app_logger.dart';
import '../utils/serial_task_queue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest_all.dart' as tz;
import '../../app/router.dart';
import '../services/islamic_audio_service.dart';
import '../services/downloaded_adhan_sound_store.dart';
import '../services/downloaded_adhan_assignments.dart';
import '../services/prayer_service.dart';
import '../services/adhan_sensor_gesture_service.dart';

@pragma('vm:entry-point')
Future<void> notificationTapBackground(NotificationResponse notificationResponse) async {
  if (notificationResponse.actionId == 'stop_adhan') {
    PrayerNotificationService.instance.stopAdhanAudio();
  } else if (notificationResponse.actionId == 'snooze_5') {
    PrayerNotificationService.instance.stopAdhanAudio();
    String prayer = 'الصلاة';
    final payload = notificationResponse.payload;
    if (payload != null && payload.isNotEmpty) {
      try {
        final uri = Uri.parse('app://adhan?$payload');
        prayer = uri.queryParameters['prayer'] ?? 'الصلاة';
      } catch (e, stack) {
        AppLogger.warn('notificationTapBackground.parsePayload', e, stack);
      }
    }
    try {
      // The action callback runs in its own engine. Never use its default
      // fullAdhan field in place of the user's durable quiet-mode choice.
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final saved = prefs.getString('notif_sound_mode') ?? 'fullAdhan';
      final mode = AdhanSoundMode.values.firstWhere((m) => m.name == saved,
          orElse: () => AdhanSoundMode.fullAdhan);
      PrayerNotificationService._ensureTimeZonesInitialized();
      final name = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(name));
      await PrayerNotificationService.instance._snoozeAdhan(5, prayer, mode);
    } catch (e) {
      debugPrint('Background snooze could not be prepared: $e');
    }
  }
}

enum PrayerScheduleOutcome { applied, skipped, superseded, failed }

enum ShortReminderFrequency { off, halfHourly, hourly, twoHourly, daily, custom }
typedef ShortReminderInterval = ({bool enabled, int minutes});

enum AdhanSoundMode {
  fullAdhan,
  takbeerat,
  softBeep,
  vibrateOnly,
  silent,
}

class PrayerNotificationService extends ChangeNotifier {
  static final PrayerNotificationService instance = PrayerNotificationService._internal();
  PrayerNotificationService._internal();

  final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();
  bool _isInitialized = false;
  bool _foregroundInitialized = false;
  final SerialTaskQueue _initializationQueue = SerialTaskQueue();
  int _derivedScheduleGeneration = 0;
  Future<void>? _activeDerivedOp;

  String? _prayerSchedulingError;
  String? get prayerSchedulingError => _prayerSchedulingError;

  /// Retries existing saved choices only. Does not request or grant permission.
  Future<void> retryPrayerScheduling() async {
    final data = PrayerService.instance.currentData;
    if (!_masterEnabled) {
      _prayerSchedulingError = 'تنبيهات الصلاة معطلة في إعدادات التطبيق.';
      notifyListeners();
    } else if (data == null) {
      _prayerSchedulingError = 'لم تُجدول تنبيهات الصلاة: حدّث موقع الصلاة أولاً ثم أعد المحاولة.';
      notifyListeners();
    } else {
      await schedulePrayerNotifications(data);
    }
  }

  static final StreamController<String> _adhanEventStream = StreamController<String>.broadcast();
  static Stream<String> get adhanEventStream => _adhanEventStream.stream;

  final Map<String, ShortReminderFrequency> _shortFrequencies = {
    'salawat': ShortReminderFrequency.off,
    'istighfar': ShortReminderFrequency.off,
  };
  final Map<String, ShortReminderInterval> _shortIntervals = {};
  ShortReminderInterval shortInterval(String key) =>
      _shortIntervals[key] ?? (enabled: false, minutes: 30);

  static ShortReminderInterval decodeShortReminderInterval(String? stored) {
    const presets = {'halfHourly': 30, 'hourly': 60, 'twoHourly': 120, 'daily': 1440};
    if (presets.containsKey(stored)) return (enabled: true, minutes: presets[stored]!);
    final match = RegExp(r'^(minutes|off):([0-9]+)$').firstMatch(stored ?? '');
    final minutes = match == null ? null : int.tryParse(match[2]!);
    if (minutes != null && minutes >= 1 && minutes <= 1440) {
      return (enabled: match![1] == 'minutes', minutes: minutes);
    }
    return (enabled: false, minutes: 30);
  }

  static String encodeShortReminderInterval(ShortReminderInterval value) {
    if (value.minutes < 1 || value.minutes > 1440) {
      throw RangeError.range(value.minutes, 1, 1440, 'minutes');
    }
    if (!value.enabled) return value.minutes == 30 ? 'off' : 'off:${value.minutes}';
    return switch (value.minutes) {
      30 => 'halfHourly', 60 => 'hourly', 120 => 'twoHourly', 1440 => 'daily',
      _ => 'minutes:${value.minutes}',
    };
  }

  static ShortReminderFrequency _shortFrequencyFor(ShortReminderInterval value) =>
      !value.enabled ? ShortReminderFrequency.off : switch (value.minutes) {
        30 => ShortReminderFrequency.halfHourly, 60 => ShortReminderFrequency.hourly,
        120 => ShortReminderFrequency.twoHourly, 1440 => ShortReminderFrequency.daily,
        _ => ShortReminderFrequency.custom,
      };

  final Map<String, String?> _shortErrors = {};
  final Map<String, ({bool master, ShortReminderInterval interval})>
      _shortRegistrations = {};

  int _shortConfirmationEpoch = 0;
  void _invalidateShortConfirmations() {
    ++_shortConfirmationEpoch;
    _shortRegistrations.clear();
  }

  /// Confirms the last completed native effect for current settings, not audio.
  bool shortReminderScheduleConfirmed(String key) =>
      !_shortBusy &&
      _shortRegistrations[key] ==
          (master: _masterEnabled, interval: shortInterval(key));

  bool _shortBusy = false;
  Future<void>? _shortOperation;
  int _shortGeneration = 0;
  bool get shortReminderBusy => _shortBusy;
  ShortReminderFrequency shortFrequency(String key) =>
      _shortFrequencies[key] ?? ShortReminderFrequency.off;
  String? shortReminderError(String key) => _shortErrors[key];
  static const shortReminderIds = {'salawat': 805, 'istighfar': 806};

  Future<void>? _shortPreferenceOperation;
  Future<void> setShortReminderFrequency(String key, ShortReminderFrequency value) =>
      setShortReminderInterval(key, switch (value) {
        ShortReminderFrequency.off => (enabled: false, minutes: 30),
        ShortReminderFrequency.halfHourly => (enabled: true, minutes: 30),
        ShortReminderFrequency.hourly => (enabled: true, minutes: 60),
        ShortReminderFrequency.twoHourly => (enabled: true, minutes: 120),
        ShortReminderFrequency.daily => (enabled: true, minutes: 1440),
        ShortReminderFrequency.custom => (enabled: true, minutes: shortInterval(key).minutes),
      });

  Future<void> setShortReminderInterval(String key, ShortReminderInterval value) async {
    final stored = encodeShortReminderInterval(value);
    if (!shortReminderIds.containsKey(key)) throw ArgumentError.value(key);
    final prior = _shortPreferenceOperation;
    final gate = Completer<void>();
    _shortPreferenceOperation = gate.future;
    try {
      if (prior != null) await prior;
      final prefs = await SharedPreferences.getInstance();
      try {
        final saved = await prefs.setString('notif_short_${key}_frequency', stored);
        if (!saved) throw StateError('Reminder preference was not saved');
      } catch (_) {
        await prefs.reload();
        rethrow;
      }
      _shortIntervals[key] = value;
      _shortFrequencies[key] = _shortFrequencyFor(value);
      await scheduleShortReminders();
    } finally {
      if (!gate.isCompleted) gate.complete();
      if (identical(_shortPreferenceOperation, gate.future)) _shortPreferenceOperation = null;
    }
  }

  Future<void> scheduleShortReminders() async {
    final generation = ++_shortGeneration;
    final prior = _shortOperation;
    final gate = Completer<void>();
    _shortOperation = gate.future;
    _shortRegistrations.clear();
    _shortBusy = true;
    notifyListeners();
    try {
      if (prior != null) await prior;
      if (generation != _shortGeneration) return;
      for (final entry in shortReminderIds.entries) {
        final key = entry.key;
        try {
          _shortErrors[key] = null;
          final captured = (master: _masterEnabled, interval: shortInterval(key));
          final epoch = _shortConfirmationEpoch;
          void confirm() {
            if (generation == _shortGeneration && epoch == _shortConfirmationEpoch &&
                captured == (master: _masterEnabled, interval: shortInterval(key))) {
              _shortRegistrations[key] = captured;
            }
          }
          final frequency = shortFrequency(key);
          if (!captured.master ||
              !_isInitialized ||
              frequency == ShortReminderFrequency.off) {
            await _localNotifications.cancel(entry.value);
            if (generation != _shortGeneration) return;
            if (!captured.master || !captured.interval.enabled) confirm();
            continue;
          }
          final android =
              _localNotifications.resolvePlatformSpecificImplementation<
                  AndroidFlutterLocalNotificationsPlugin>();
          final allowed = await android?.areNotificationsEnabled();
          if (generation != _shortGeneration) return;
          if (allowed != true) {
            _shortErrors[key] =
                'لم يتم تفعيل التذكير. اسمح بإشعارات التطبيق من إعدادات الجهاز ثم أعد المحاولة.';
            continue;
          }
          await _localNotifications.periodicallyShowWithDuration(
            entry.value,
            key == 'salawat' ? 'الصلاة على النبي' : 'الاستغفار والحوقلة',
            key == 'salawat'
                ? 'اللهم صل وسلم على نبينا محمد'
                : 'أستغفر الله وأتوب إليه. لا حول ولا قوة إلا بالله',
            Duration(minutes: captured.interval.minutes),
            NotificationDetails(
                android: AndroidNotificationDetails(
              'short_${key}_reminder_v1',
              key == 'salawat'
                  ? 'تذكير الصلاة على النبي'
                  : 'تذكير الاستغفار والحوقلة',
              importance: Importance.high,
              priority: Priority.high,
              sound: RawResourceAndroidNotificationSound('reminder_$key'),
              playSound: true,
            )),
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: 'type=short_reminder&kind=$key',
          );
          if (generation != _shortGeneration) return;
          confirm();
        } catch (e, stack) {
          AppLogger.warn('PrayerNotificationService.scheduleShortReminders', e, stack);
          _shortErrors[key] =
              'تعذر تحديث التذكير. قد يبقى الإعداد السابق فعالاً. أعد المحاولة.';
        }
      }
    } finally {
      if (!gate.isCompleted) gate.complete();
      if (identical(_shortOperation, gate.future)) {
        _shortOperation = null;
        _shortBusy = false;
      }
      notifyListeners();
    }
  }

  bool _masterEnabled = true;
  AdhanSoundMode _soundMode = AdhanSoundMode.fullAdhan;
  bool _vibrateOnStop = true;
  DateTime? _muteUntil;
  String _selectedAdhanVoice = 'adhan_makkah';
  String _selectedFajrVoice = 'adhan_fajr';
  final Map<String, String> _prayerAdhanVoices = {
    'الفجر': 'adhan_fajr',
    'الظهر': 'adhan_makkah',
    'العصر': 'adhan_madinah',
    'المغرب': 'adhan_cairo',
    'العشاء': 'adhan_aqsa',
  };
  String _selectedIqamahVoice = 'iqamah_full';
  bool _iqamahReminderEnabled = true;
  int _iqamahOffsetMinutes = 15;
  bool _preReminderEnabled = true;
  int _preReminderMinutes = 10;
  bool _preReminderVoiceEnabled = true;
  final Map<String, bool> _preReminderPrayerToggles = {
    'الفجر': true,
    'الظهر': true,
    'العصر': true,
    'المغرب': true,
    'العشاء': true,
  };
  bool _qiyamReminderEnabled = true;
  int _qiyamOffsetMinutes = 60;
  bool _fridayReminderEnabled = true;
  int _fridayReminderHour = 9;
  bool _duhaReminderEnabled = true;
  int _duhaReminderMinutesAfterSunrise = 25;
  bool _fajrDistinctVoiceEnabled = true;
  bool _postPrayerAdhkarReminderEnabled = true;
  int _postPrayerAdhkarMinutes = 5;

  // Adhkar Reminders Timing & States
  bool _morningAdhkarEnabled = true;
  int _morningAdhkarHour = 7;
  int _morningAdhkarMinute = 0;

  bool _eveningAdhkarEnabled = true;
  int _eveningAdhkarHour = 17;
  int _eveningAdhkarMinute = 0;

  bool _sleepAdhkarEnabled = true;
  int _sleepAdhkarHour = 22;
  int _sleepAdhkarMinute = 30;

  /// Dedicated notification ID ranges with strict ownership:
  /// - 100..399: Location-derived prayer notifications ONLY (adhan, pre-reminder,
  ///   iqamah, post-prayer adhkar, sunrise, duha, fajr-derived qiyam).
  /// - 801..803: Fixed-clock daily Adhkar reminders.
  /// - 804: Fixed-clock Friday Sunnahs & Al-Kahf reminder (split out of legacy 100..139).
  /// - 880..881: FajrQiyamAlarmService (880 derived Pre-Fajr, 881 Qiyam).
  /// - 990: KhatmaService fixed-clock reminder.
  /// - 995: Adhan snooze notification (cancelled by policy when location -> UNKNOWN).
  static const int prayerDerivedNotificationIdStart = 100;
  static const int prayerDerivedNotificationIdEnd = 399;
  static const int morningAdhkarNotificationId = 801;
  static const int eveningAdhkarNotificationId = 802;
  static const int sleepAdhkarNotificationId = 803;
  static const int fridayReminderNotificationId = 804;
  static const int adhanSnoozeNotificationId = 995;

  final Map<String, bool> _prayerToggles = {
    'الفجر': true,
    'الشروق': false,
    'الظهر': true,
    'العصر': true,
    'المغرب': true,
    'العشاء': true,
  };

  bool get masterEnabled => _masterEnabled;
  AdhanSoundMode get soundMode => _soundMode;
  bool get vibrateOnStop => _vibrateOnStop;
  DateTime? get muteUntil => _muteUntil;
  bool get isTemporarilyMuted => _muteUntil != null && _muteUntil!.isAfter(DateTime.now());
  String get selectedAdhanVoice => _selectedAdhanVoice;
  String get selectedFajrVoice => _selectedFajrVoice;
  Map<String, String> get prayerAdhanVoices => Map.unmodifiable(_prayerAdhanVoices);

  String getPrayerVoice(String prayerName) {
    if (prayerName.contains('فجر') || prayerName.contains('الفجر')) {
      return _prayerAdhanVoices['الفجر'] ?? _selectedFajrVoice;
    }
    return _prayerAdhanVoices[prayerName] ?? _selectedAdhanVoice;
  }
  String get selectedIqamahVoice => _selectedIqamahVoice;
  bool get iqamahReminderEnabled => _iqamahReminderEnabled;
  int get iqamahOffsetMinutes => _iqamahOffsetMinutes;
  bool get preReminderEnabled => _preReminderEnabled;
  int get preReminderMinutes => _preReminderMinutes;
  bool get preReminderVoiceEnabled => _preReminderVoiceEnabled;
  Map<String, bool> get preReminderPrayerToggles => _preReminderPrayerToggles;
  bool isPreReminderPrayerEnabled(String prayerName) => _preReminderPrayerToggles[prayerName] ?? true;
  bool get qiyamReminderEnabled => _qiyamReminderEnabled;
  int get qiyamOffsetMinutes => _qiyamOffsetMinutes;
  bool get fridayReminderEnabled => _fridayReminderEnabled;
  int get fridayReminderHour => _fridayReminderHour;
  bool get duhaReminderEnabled => _duhaReminderEnabled;
  int get duhaReminderMinutesAfterSunrise => _duhaReminderMinutesAfterSunrise;
  bool get fajrDistinctVoiceEnabled => _fajrDistinctVoiceEnabled;
  bool get postPrayerAdhkarReminderEnabled => _postPrayerAdhkarReminderEnabled;
  int get postPrayerAdhkarMinutes => _postPrayerAdhkarMinutes;

  // Morning, Evening, and Sleep Adhkar Getters
  bool get morningAdhkarEnabled => _morningAdhkarEnabled;
  int get morningAdhkarHour => _morningAdhkarHour;
  int get morningAdhkarMinute => _morningAdhkarMinute;
  TimeOfDay get morningAdhkarTime => TimeOfDay(hour: _morningAdhkarHour, minute: _morningAdhkarMinute);

  bool get eveningAdhkarEnabled => _eveningAdhkarEnabled;
  int get eveningAdhkarHour => _eveningAdhkarHour;
  int get eveningAdhkarMinute => _eveningAdhkarMinute;
  TimeOfDay get eveningAdhkarTime => TimeOfDay(hour: _eveningAdhkarHour, minute: _eveningAdhkarMinute);

  bool get sleepAdhkarEnabled => _sleepAdhkarEnabled;
  int get sleepAdhkarHour => _sleepAdhkarHour;
  int get sleepAdhkarMinute => _sleepAdhkarMinute;
  TimeOfDay get sleepAdhkarTime => TimeOfDay(hour: _sleepAdhkarHour, minute: _sleepAdhkarMinute);
  Map<String, bool> get prayerToggles => _prayerToggles;

  bool isPrayerEnabled(String prayerName) => _prayerToggles[prayerName] ?? true;

  static bool _tzInitialized = false;

  static void _ensureTimeZonesInitialized() {
    if (!_tzInitialized) {
      tz.initializeTimeZones();
      _tzInitialized = true;
    }
  }

  Future<void> init({bool forceReload = false}) => _initializationQueue.run(
        () => _initializeForeground(forceReload: forceReload),
      );

  Future<void> _initializeForeground({required bool forceReload}) async {
    if (_foregroundInitialized && !forceReload) return;

    _ensureTimeZonesInitialized();
    try {
      final String timeZoneName = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timeZoneName));
    } catch (e) {
      debugPrint('Local timezone detection fallback: $e');
    }

    const androidSettings = AndroidInitializationSettings('@drawable/ic_launcher');
    const initSettings = InitializationSettings(android: androidSettings);

    try {
      await _localNotifications.initialize(
        initSettings,
        onDidReceiveNotificationResponse: (NotificationResponse response) {
          _handleNotificationResponse(response);
        },
        onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
      );

      final launchDetails = await _localNotifications.getNotificationAppLaunchDetails();
      if (launchDetails?.didNotificationLaunchApp == true &&
          launchDetails?.notificationResponse != null) {
        final payload = launchDetails!.notificationResponse!.payload;
        if (payload != null && payload.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _handlePayloadNavigation(payload, notificationId: launchDetails.notificationResponse!.id);
          });
        }
      }
    } catch (e) {
      debugPrint('Notification init exception: $e');
    }

    final androidPlugin = _localNotifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

    if (androidPlugin != null) {
      try {
        await androidPlugin.requestNotificationsPermission();
      } catch (e) {
        debugPrint('requestNotificationsPermission error: $e');
      }
      try {
        await androidPlugin.requestExactAlarmsPermission();
      } catch (e) {
        debugPrint('requestExactAlarmsPermission error: $e');
      }

      await _createNotificationChannels(androidPlugin);
    }

    await _loadSavedSchedulingPreferences();

    try {
      await AdhanSensorGestureService.instance.init();
    } catch (e, stack) {
      AppLogger.warn('PrayerNotificationService.init.sensorInit', e, stack);
    }

    _isInitialized = true;
    _foregroundInitialized = true;
    await scheduleShortReminders();
    try {
      await scheduleAdhkarReminders();
    } catch (e, stack) {
      AppLogger.warn('PrayerNotificationService.init.scheduleAdhkarReminders', e, stack);
    }
    notifyListeners();
  }

  /// Prepares scheduling in a separate noninteractive engine. This does not
  /// request permissions, navigate, initialize sensors, or mutate alarms.
  /// Callers must own scheduling admission and inspect each scheduling result.
  /// Foreground [init] still runs its full flow after this method.
  Future<void> initializeForScheduling() =>
      _initializationQueue.run(_initializeForScheduling);

  Future<void> _initializeForScheduling() async {
    if (_foregroundInitialized) {
      throw StateError('Use the existing foreground scheduler in this engine');
    }
    _ensureTimeZonesInitialized();
    final timeZoneName = await FlutterTimezone.getLocalTimezone();
    tz.setLocalLocation(tz.getLocation(timeZoneName));
    final initialized = await _localNotifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_launcher'),
      ),
    );
    if (initialized != true) {
      throw StateError('Notification scheduling initialization failed');
    }
    await _loadSavedSchedulingPreferences(reload: true);
    _isInitialized = true;
  }

  Future<void> _loadSavedSchedulingPreferences({bool reload = false}) async {
    // A load is not evidence that an OFF transition completed. Unchanged
    // draft entries are not dirty, so this does not itself trigger cancellation.
    ++_masterTransitionEpoch;
    _completedOffTransitionEpoch = null;
    _completedOnTransitionEpoch = null;
    _invalidateShortConfirmations();
    _invalidateAdhkarConfirmations();
    _confirmedPrayerVoices.clear();
    final prefs = await SharedPreferences.getInstance();
    if (reload) await prefs.reload();
    for (final key in shortReminderIds.keys) {
      final stored = prefs.getString('notif_short_${key}_frequency');
      final interval = decodeShortReminderInterval(stored);
      _shortIntervals[key] = interval;
      _shortFrequencies[key] = _shortFrequencyFor(interval);
    }
    _masterEnabled = prefs.getBool('notif_master_enabled') ?? true;
    _preReminderEnabled = prefs.getBool('notif_pre_reminder_enabled') ?? true;
    _preReminderMinutes = prefs.getInt('notif_pre_reminder') ?? 10;
    _preReminderVoiceEnabled = prefs.getBool('notif_pre_reminder_voice_enabled') ?? true;
    for (final p in _preReminderPrayerToggles.keys) {
      _preReminderPrayerToggles[p] = prefs.getBool('notif_pre_reminder_prayer_$p') ?? true;
    }
    _readAdhanVoiceChoices(prefs);
    _selectedIqamahVoice = prefs.getString('notif_selected_iqamah') ?? 'iqamah_full';
    _iqamahReminderEnabled = prefs.getBool('notif_iqamah_enabled') ?? true;
    _iqamahOffsetMinutes = prefs.getInt('notif_iqamah_offset') ?? 15;
    _qiyamReminderEnabled = prefs.getBool('notif_qiyam_enabled') ?? true;
    _qiyamOffsetMinutes = prefs.getInt('notif_qiyam_offset') ?? 60;
    _fridayReminderEnabled = prefs.getBool('notif_friday_enabled') ?? true;
    _fridayReminderHour = prefs.getInt('notif_friday_hour') ?? 9;
    _duhaReminderEnabled = prefs.getBool('notif_duha_enabled') ?? true;
    _duhaReminderMinutesAfterSunrise = prefs.getInt('notif_duha_offset') ?? 25;
    _fajrDistinctVoiceEnabled = prefs.getBool('notif_fajr_distinct') ?? true;
    _postPrayerAdhkarReminderEnabled = prefs.getBool('notif_post_adhkar_enabled') ?? true;
    _postPrayerAdhkarMinutes = prefs.getInt('notif_post_adhkar_offset') ?? 5;

    _morningAdhkarEnabled = prefs.getBool('notif_morning_adhkar_enabled') ?? true;
    _morningAdhkarHour = prefs.getInt('notif_morning_adhkar_hour') ?? 7;
    _morningAdhkarMinute = prefs.getInt('notif_morning_adhkar_minute') ?? 0;

    _eveningAdhkarEnabled = prefs.getBool('notif_evening_adhkar_enabled') ?? true;
    _eveningAdhkarHour = prefs.getInt('notif_evening_adhkar_hour') ?? 17;
    _eveningAdhkarMinute = prefs.getInt('notif_evening_adhkar_minute') ?? 0;

    _sleepAdhkarEnabled = prefs.getBool('notif_sleep_adhkar_enabled') ?? true;
    _sleepAdhkarHour = prefs.getInt('notif_sleep_adhkar_hour') ?? 22;
    _sleepAdhkarMinute = prefs.getInt('notif_sleep_adhkar_minute') ?? 30;

    _vibrateOnStop = prefs.getBool('notif_vibrate_on_stop') ?? true;
    _preferenceError = null;
    _muteUntil = null;
    final muteStr = prefs.getString('notif_mute_until');
    if (muteStr != null) {
      final parsed = DateTime.tryParse(muteStr);
      if (parsed != null && parsed.isAfter(DateTime.now())) {
        _muteUntil = parsed;
      }
    }

    final soundStr = prefs.getString('notif_sound_mode') ?? 'fullAdhan';
    _soundMode = AdhanSoundMode.values.firstWhere(
      (m) => m.name == soundStr,
      orElse: () => AdhanSoundMode.fullAdhan,
    );

    for (final p in _prayerToggles.keys) {
      _prayerToggles[p] = prefs.getBool('notif_prayer_$p') ?? (p != 'الشروق');
    }
  }

  /// Stops current playing Adhan audio through the audio service
  void stopAdhanAudio() {
    try {
      IslamicAudioService.instance.stop();
    } catch (e, stack) {
      AppLogger.warn('PrayerNotificationService.stopAdhanAudio', e, stack);
    }
  }

  /// Snoozes Adhan alert for specified minutes and schedules follow-up reminder
  Future<void> snoozeAdhan(int minutes, [String? prayerName]) async {
    await _snoozeAdhan(minutes, prayerName, _soundMode);
  }

  Future<void> _snoozeAdhan(int minutes, String? prayerName, AdhanSoundMode mode) async {
    _ensureTimeZonesInitialized();
    stopAdhanAudio();
    final now = DateTime.now();
    final snoozeTime = now.add(Duration(minutes: minutes));
    final scheduledTz = tz.TZDateTime.from(snoozeTime, tz.local);
    final prayer = prayerName ?? 'الصلاة';

    final androidDetails = AndroidNotificationDetails(
      switch (mode) {
        AdhanSoundMode.silent => 'prayer_silent_channel',
        AdhanSoundMode.vibrateOnly => 'prayer_vibrate_channel',
        _ => 'prayer_reminder_channel',
      },
      'تذكير ما بعد الغفوة',
      channelDescription: 'تنبيه الأذان بعد انتهاء فترة الغفوة',
      importance: Importance.max,
      priority: Priority.high,
      playSound: mode != AdhanSoundMode.silent && mode != AdhanSoundMode.vibrateOnly,
      enableVibration: mode != AdhanSoundMode.silent,
      fullScreenIntent: true,
      category: AndroidNotificationCategory.alarm,
      actions: [
        const AndroidNotificationAction(
          'open_interactive',
          'فتح الشاشة التفاعلية 🕌',
          showsUserInterface: true,
        ),
      ],
    );

    try {
      await _localNotifications.zonedSchedule(
        adhanSnoozeNotificationId,
        'تذكير أذان $prayer (غفوة $minutes دقائق) ⏰',
        'انتهت فترة الغفوة — حان وقت أداء الصلاة والتطهر والوقوف بين يدي الله',
        scheduledTz,
        NotificationDetails(android: androidDetails),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: 'type=adhan&prayer=$prayer',
      );
    } catch (e) {
      debugPrint('Snooze schedule error: $e');
    }
  }

  void _handleNotificationResponse(NotificationResponse response) {
    if (response.actionId == 'stop_adhan') {
      stopAdhanAudio();
      return;
    }
    if (response.actionId == 'snooze_5') {
      stopAdhanAudio();
      String prayer = 'الصلاة';
      final payload = response.payload;
      if (payload != null && payload.isNotEmpty) {
        try {
          final uri = Uri.parse('app://adhan?$payload');
          prayer = uri.queryParameters['prayer'] ?? 'الصلاة';
        } catch (e, stack) {
          AppLogger.warn('PrayerNotificationService.onDidReceiveNotificationResponse.parsePayload', e, stack);
        }
      }
      snoozeAdhan(5, prayer);
      return;
    }

    final payload = response.payload;
    if (payload != null && payload.isNotEmpty) {
      _adhanEventStream.add(payload);
      _handlePayloadNavigation(payload, notificationId: response.id);
    }
  }

  void _handlePayloadNavigation(String payload, {int? notificationId}) {
    try {
      appRouter.push(notificationDestination(payload, notificationId: notificationId));
    } catch (e) {
      debugPrint('Payload navigation error: $e');
    }
  }

  /// Checks whether battery optimization exemption has been granted
  Future<bool> isBatteryOptimizationIgnored() async {
    try {
      final status = await Permission.ignoreBatteryOptimizations.status;
      return status.isGranted;
    } catch (e, stack) {
      AppLogger.warn('PrayerNotificationService.isBatteryOptimizationIgnored', e, stack);
      return false;
    }
  }

  /// Requests battery optimization exemption for uninterrupted background alarms
  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      final status = await Permission.ignoreBatteryOptimizations.request();
      return status.isGranted;
    } catch (e, stack) {
      AppLogger.warn('PrayerNotificationService.requestIgnoreBatteryOptimizations', e, stack);
      return false;
    }
  }

  Future<void> _createNotificationChannels(AndroidFlutterLocalNotificationsPlugin androidPlugin) async {
    final List<AndroidNotificationChannel> channels = [
      const AndroidNotificationChannel(
        'prayer_adhan_makkah_channel',
        'أذان المسجد الحرام (مكة المكرمة)',
        description: 'تنبيه نداء الحق بصوت الشيخ علي ملا',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('adhan_makkah'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_adhan_madinah_channel',
        'أذان المسجد النبوي (المدينة المنورة)',
        description: 'تنبيه نداء الحق من رحاب المسجد النبوي الشريف',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('adhan_madinah'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_adhan_cairo_channel',
        'أذان القاهرة ومصر (الشيخ محمد رفعت)',
        description: 'نداء الحق التاريخي لجامع الأزهر الشريف',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('adhan_cairo'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_adhan_aqsa_channel',
        'أذان المسجد الأقصى المبارك',
        description: 'نداء الحق الخالد من مسرى رسول الله ﷺ',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('adhan_aqsa'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_adhan_hussary_channel',
        'أذان الشيخ محمود خليل الحصري',
        description: 'أذان خاشع بمقام البيات المتزن',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('adhan_hussary'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_adhan_fajr_channel',
        'أذان الفجر المبارك (الصلاة خير من النوم)',
        description: 'نداء الفجر الخاص بدخول وقت الفجر',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('adhan_fajr'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_takbeerat_channel',
        'تكبيرات الأذان والعيدين',
        description: 'تكبيرات سريعة وخفيفة للتنبيه',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('takbeerat'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_softbeep_channel',
        'نغمة إشعار هادئة للتنبيه',
        description: 'إشعار النظام القياسي عند دخول الوقت',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_silent_channel',
        'تنبيه صامت (بدون صوت)',
        description: 'إشعار بصري فقط على شاشة القفل دون رنين',
        importance: Importance.high,
        playSound: false,
        enableVibration: false,
      ),
      const AndroidNotificationChannel(
        'prayer_vibrate_channel',
        'تنبيه اهتزاز فقط (بدون رنين)',
        description: 'اهتزاز قوي عند دخول وقت الصلاة دون تشغيل صوت الأذان',
        importance: Importance.max,
        playSound: false,
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_iqamah_channel',
        'تنبيه إقامة الصلاة',
        description: 'تنبيه بحلول وقت إقامة الصلاة بصوت الإقامة',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('iqamah'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_reminder_channel',
        'تذكير ما قبل الصلاة (افتراضي)',
        description: 'تذكير مسبق قبل حلول الأذان للاستعداد والتطهر',
        importance: Importance.high,
      ),
      const AndroidNotificationChannel(
        'prayer_approaching_fajr_channel',
        'تنبيه اقتراب صلاة الفجر (صوتي)',
        description: 'تنبيه صوتي مسبق: اقتربت صلاة الفجر يرجى الاستعداد والتطهر',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('approaching_fajr'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_approaching_dhuhr_channel',
        'تنبيه اقتراب صلاة الظهر (صوتي)',
        description: 'تنبيه صوتي مسبق: اقتربت صلاة الظهر يرجى الاستعداد والتطهر',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('approaching_dhuhr'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_approaching_asr_channel',
        'تنبيه اقتراب صلاة العصر (صوتي)',
        description: 'تنبيه صوتي مسبق: اقتربت صلاة العصر يرجى الاستعداد والتطهر',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('approaching_asr'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_approaching_maghrib_channel',
        'تنبيه اقتراب صلاة المغرب (صوتي)',
        description: 'تنبيه صوتي مسبق: اقتربت صلاة المغرب يرجى الاستعداد والتطهر',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('approaching_maghrib'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_approaching_isha_channel',
        'تنبيه اقتراب صلاة العشاء (صوتي)',
        description: 'تنبيه صوتي مسبق: اقتربت صلاة العشاء يرجى الاستعداد والتطهر',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('approaching_isha'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_qiyam_channel',
        'تنبيه قيام الليل والتهجد',
        description: 'تذكير بالثلث الأخير من الليل لقيام الليل والدعاء',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_qiyam'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_friday_channel',
        'تذكير سنن يوم الجمعة',
        description: 'تذكير بقراءة سورة الكهف والصلاة على النبي ﷺ',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_salawat'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_duha_channel',
        'تذكير صلاة الضحى',
        description: 'صلاة الأوابين بعد شروق الشمس بـ ٢٠-٣٠ دقيقة',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_duha'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_sunrise_channel',
        'تنبيه شروق الشمس',
        description: 'تنبيه بحلول وقت شروق الشمس وانتهاء وقت الفجر',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_sunrise'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'prayer_post_adhkar_channel',
        'أذكار ما بعد الصلاة المكتوبة',
        description: 'تذكير بالاستغفار والتسبيح وقراءة آية الكرسي دبر كل صلاة',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'adhkar_morning_channel',
        'أذكار الصباح المباركة',
        description: 'تنبيه يومي لموعد أذكار الصباح وحصن المسلم',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'adhkar_evening_channel',
        'أذكار المساء المباركة',
        description: 'تنبيه يومي لموعد أذكار المساء وحفظ النفس',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
        enableVibration: true,
      ),
      const AndroidNotificationChannel(
        'adhkar_sleep_channel',
        'أذكار النوم والسنن النبوية',
        description: 'تنبيه يومي لموعد أذكار النوم وسنن الاضطجاع',
        importance: Importance.high,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
        enableVibration: true,
      ),
    ];

    for (final ch in channels) {
      try {
        await androidPlugin.createNotificationChannel(ch);
      } catch (e) {
        debugPrint('Channel create error for ${ch.id}: $e');
      }
    }
  }

  int _masterTransitionEpoch = 0;
  int? _completedOffTransitionEpoch;
  int? _completedOnTransitionEpoch;

  /// This OFF transition's global plugin cancellation completed.
  /// Not continuing alarm absence, Android durability, or other services' state.
  bool get masterOffTransitionCompleted =>
      !_masterEnabled &&
      _completedOffTransitionEpoch == _masterTransitionEpoch;

  /// Historical completion of this ON transition's requested scheduler work.
  /// A no-location transition confirms owned cleanup/fixed reminders only.
  /// Not current alarm absence, Android durability, or future location work.
  bool get masterOnTransitionCompleted =>
      _masterEnabled && _completedOnTransitionEpoch == _masterTransitionEpoch;

  Future<void>? _masterOperation;
  Future<void> toggleMaster(bool enabled) async {
    final transition = ++_masterTransitionEpoch;
    _completedOffTransitionEpoch = null;
    _completedOnTransitionEpoch = null;
    final prior = _masterOperation;
    final gate = Completer<void>();
    _masterOperation = gate.future;
    try {
      if (prior != null) await prior;
      final prefs = await SharedPreferences.getInstance();
      try {
        final saved = await prefs.setBool('notif_master_enabled', enabled);
        if (!saved) throw StateError('Master preference was not saved');
      } catch (_) {
        await prefs.reload();
        rethrow;
      }
      _masterEnabled = enabled;
      var onBranchCompleted = false;
      if (!enabled) {
        final completed = await cancelAll();
        if (completed && transition == _masterTransitionEpoch && !_masterEnabled) {
          _completedOffTransitionEpoch = transition;
        }
      } else {
        final current = PrayerService.instance.currentData;
        if (current != null) {
          onBranchCompleted = await schedulePrayerNotifications(current) ==
              PrayerScheduleOutcome.applied;
        } else {
          // No location is a valid deferred state, not prayer registration.
          final cleanup = await cancelLocationDerivedNotifications(
              cancelStaleAdhanSnooze: false);
          final daily = await scheduleAdhkarReminders();
          onBranchCompleted = cleanup && daily;
        }
      }
      // Keep independent short work even when another branch was unconfirmed.
      await scheduleShortReminders();
      if (enabled && onBranchCompleted &&
          shortReminderIds.keys.every(shortReminderScheduleConfirmed) &&
          transition == _masterTransitionEpoch && _masterEnabled) {
        _completedOnTransitionEpoch = transition;
      }
      notifyListeners();
    } finally {
      if (!gate.isCompleted) gate.complete();
      if (identical(_masterOperation, gate.future)) _masterOperation = null;
    }
  }

  String? _preferenceError;
  String? get preferenceError => _preferenceError;
  int _preferenceRevision = 0;
  int get preferenceRevision => _preferenceRevision;
  final List<Future<void> Function()> _preferenceQueue = [];
  bool _preferenceBusy = false;

  Future<bool> _saveNotificationPreference(
    Future<bool> Function(SharedPreferences) write,
    void Function() publish,
  ) {
    final result = Completer<bool>();
    _preferenceQueue.add(() async {
      var saved = false;
      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
        if (!await write(prefs)) throw StateError('Preference write rejected');
        publish();
        _preferenceError = null;
        saved = true;
        rescheduleCurrentPrayers();
      } catch (e, stack) {
        AppLogger.warn('PrayerNotificationService._queuePreferenceWrite', e, stack);
        try {
          await prefs?.reload();
        } catch (reloadErr, reloadStack) {
          AppLogger.warn('PrayerNotificationService._queuePreferenceWrite.reload', reloadErr, reloadStack);
        }
        _preferenceError = 'لم يُحفظ تعديل التنبيه. بقي الإعداد السابق كما كان. حاول مرة أخرى.';
      }
      _preferenceRevision++;
      notifyListeners();
      _preferenceBusy = false;
      _runNextPreference();
      result.complete(saved);
    });
    _runNextPreference();
    return result.future;
  }

  void _runNextPreference() {
    if (_preferenceBusy || _preferenceQueue.isEmpty) return;
    _preferenceBusy = true;
    unawaited(_preferenceQueue.removeAt(0)());
  }

  Future<bool> togglePrayer(String prayerName, bool enabled) =>
      _saveNotificationPreference(
        (prefs) => prefs.setBool('notif_prayer_$prayerName', enabled),
        () => _prayerToggles[prayerName] = enabled,
      );

  Future<bool> setSoundMode(AdhanSoundMode mode) =>
      _saveNotificationPreference(
        (prefs) => prefs.setString('notif_sound_mode', mode.name),
        () => _soundMode = mode,
      );

  Future<void> toggleVibrateOnStop(bool enabled) async {
    _vibrateOnStop = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_vibrate_on_stop', enabled);
    notifyListeners();
  }

  Future<bool> muteForDuration(Duration duration) {
    final until = DateTime.now().add(duration);
    return _saveNotificationPreference(
      (prefs) => prefs.setString('notif_mute_until', until.toIso8601String()),
      () => _muteUntil = until,
    );
  }

  Future<bool> cancelTemporaryMute() => _saveNotificationPreference(
    (prefs) => prefs.remove('notif_mute_until'),
    () => _muteUntil = null,
  );

  /// Only keys with an explicit Android sound mapping can be newly assigned.
  /// Loading old preferences does not call this guard or change stored choices.
  static String? adhanAssignmentUnavailableReason(String voiceKey) {
    final unavailable = IslamicAudioService.unavailableRecordingReason(voiceKey);
    if (unavailable != null) return unavailable;
    if (DownloadedAdhanSoundStore.isPinnedAdhanId(voiceKey)) {
      if (!DownloadedAdhanSoundStore.platformSupported) return 'تعيين التسجيل المحمّل لأذان التنبيه متاح على أندرويد فقط.';
      return IslamicAudioService.instance.isDownloaded(voiceKey) ? null :
          'حمّل التسجيل داخل التطبيق أولاً قبل تعيينه لأذان التنبيه.';
    }
    const supported = {
      'adhan_makkah', 'adhan_madinah', 'adhan_fajr_madinah',
      'adhan_cairo', 'adhan_cairo_refaat', 'adhan_aqsa',
      'adhan_fajr_aqsa', 'adhan_hussary', 'adhan_fajr', 'takbeerat',
    };
    return supported.contains(voiceKey) ? null :
        'متاح للاستماع والتحميل فقط حاليا. تعيين هذا الصوت لأذان التنبيه غير مدعوم بعد. مواعيدك واختياراتك المحفوظة لم تتغير.';
  }

  void _requireAssignableAdhanRecording(String voiceKey) {
    if (DownloadedAdhanSoundStore.isPinnedAdhanId(voiceKey)) return;
    final reason = adhanAssignmentUnavailableReason(voiceKey);
    if (reason != null) throw StateError(reason);
  }

  void _requireAvailableRecording(String voiceKey) {
    final reason = IslamicAudioService.unavailableRecordingReason(voiceKey);
    if (reason != null) throw StateError(reason);
  }

  final Map<String, PreparedDownloadedAdhan> _preparedDownloadedSounds = {};
  @visibleForTesting
  Future<PreparedDownloadedAdhan> Function(String)?
  downloadedAdhanPreparerForTesting;

  Future<void> _prepareDownloadedAdhan(String id) async {
    if (!DownloadedAdhanSoundStore.isPinnedAdhanId(id)) return;
    final sound =
        await (downloadedAdhanPreparerForTesting ??
            DownloadedAdhanSoundStore.instance.prepare)(id);
    final track = IslamicAudioService.allTracks.singleWhere(
      (track) => track.id == id,
    );
    final expected = Uri(
      scheme: 'content',
      host: DownloadedAdhanSoundStore.authority,
      pathSegments: [
        'v1',
        track.remoteGitBlobSha1!,
        track.fileSizeBytes.toString(),
      ],
    );
    if (sound.blobSha1 != track.remoteGitBlobSha1 ||
        sound.sizeBytes != track.fileSizeBytes ||
        sound.uri != expected.toString()) {
      throw StateError(
        'Native sound identity did not match canonical metadata',
      );
    }
    _preparedDownloadedSounds[id] = sound;
  }

  PreparedDownloadedAdhan _downloadedSound(String id) =>
      _preparedDownloadedSounds[id] ??
      (throw StateError(
        'Downloaded adhan was not prepared for native scheduling',
      ));

  final SerialTaskQueue _adhanVoiceQueue = SerialTaskQueue();
  final Map<String, String> _confirmedPrayerVoices = {};

  /// A saved choice can be deferred while notifications are off or no location
  /// is known. With an active plan, require successful native registration too.
  bool prayerVoiceConfirmed(String prayer, String voice) =>
      getPrayerVoice(prayer) == voice &&
      (!_masterEnabled || !isPrayerEnabled(prayer) ||
       PrayerService.instance.currentData == null ||
       _confirmedPrayerVoices[prayer] == voice);

  Future<void> _saveAdhanVoiceChoices(
    Map<String, String> values,
    void Function() publish,
  ) => DownloadedAdhanAssignments.protect(
    values.values,
    () => _adhanVoiceQueue.run(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final before = {for (final key in values.keys) key: prefs.getString(key)};
      return DownloadedAdhanAssignments.protect(
        before.values.whereType<String>(),
        () async {
          for (final voice in values.values.toSet()) {
            await _prepareDownloadedAdhan(voice);
          }
          await DownloadedAdhanAssignments.retain([
            ...values.values,
            ...before.values.whereType<String>(),
          ]);
          final changed = <String>[];
          try {
            for (final entry in values.entries) {
              // Include a possibly failing write in rollback: a provider can
              // write successfully before throwing or returning false.
              changed.add(entry.key);
              if (!await prefs.setString(entry.key, entry.value)) {
                throw StateError('Adhan voice preference was not saved');
              }
            }
            await prefs.reload();
            if (values.entries.any(
              (entry) => prefs.getString(entry.key) != entry.value,
            )) {
              throw StateError('Adhan voice preference readback did not match');
            }
          } catch (e, stack) {
            AppLogger.warn('PrayerNotificationService.setAdhanAudioChoice', e, stack);
            var restored = true;
            for (final key in changed.reversed) {
              try {
                final old = before[key];
                final ok = old == null
                    ? await prefs.remove(key)
                    : await prefs.setString(key, old);
                if (!ok) restored = false;
              } catch (restoreErr, restoreStack) {
                AppLogger.warn('PrayerNotificationService.setAdhanAudioChoice.restoreKey', restoreErr, restoreStack);
                restored = false;
              }
            }
            await prefs.reload();
            if (!restored) {
              // A failed rollback must not leave a fabricated in-memory choice.
              _readAdhanVoiceChoices(prefs);
              _confirmedPrayerVoices.clear();
              notifyListeners();
            }
            rethrow;
          }
          publish();
          notifyListeners();
          final data = PrayerService.instance.currentData;
          if (_masterEnabled && data != null) {
            final result = await schedulePrayerNotifications(data);
            if (result != PrayerScheduleOutcome.applied) {
              throw StateError(
                'Adhan voice was saved but native scheduling was not confirmed',
              );
            }
          }
        },
      );
    }),
  );

  void _readAdhanVoiceChoices(SharedPreferences prefs) {
    _selectedAdhanVoice = prefs.getString('notif_selected_adhan') ?? 'adhan_makkah';
    _selectedFajrVoice = prefs.getString('notif_selected_fajr_adhan') ?? 'adhan_fajr';
    for (final prayer in _prayerAdhanVoices.keys) {
      _prayerAdhanVoices[prayer] = prefs.getString('notif_prayer_voice_$prayer') ??
          (prayer == 'الفجر' ? _selectedFajrVoice : _selectedAdhanVoice);
    }
  }

  Future<void> setSelectedAdhanVoice(String voiceKey) async {
    _requireAssignableAdhanRecording(voiceKey);
    await _saveAdhanVoiceChoices({'notif_selected_adhan': voiceKey},
        () => _selectedAdhanVoice = voiceKey);
  }

  Future<void> setPrayerVoice(String prayerName, String voiceKey) async {
    if (!_prayerAdhanVoices.containsKey(prayerName)) throw ArgumentError.value(prayerName);
    _requireAssignableAdhanRecording(voiceKey);
    final isFajr = prayerName == 'الفجر';
    await _saveAdhanVoiceChoices({
      'notif_prayer_voice_$prayerName': voiceKey,
      isFajr ? 'notif_selected_fajr_adhan' : 'notif_selected_adhan': voiceKey,
    }, () {
      _prayerAdhanVoices[prayerName] = voiceKey;
      if (isFajr) { _selectedFajrVoice = voiceKey; }
      else { _selectedAdhanVoice = voiceKey; }
    });
  }

  Future<void> setAllPrayersVoice(String voiceKey) async {
    _requireAssignableAdhanRecording(voiceKey);
    await _saveAdhanVoiceChoices({
      for (final prayer in _prayerAdhanVoices.keys) 'notif_prayer_voice_$prayer': voiceKey,
      'notif_selected_adhan': voiceKey,
    }, () {
      for (final prayer in _prayerAdhanVoices.keys) { _prayerAdhanVoices[prayer] = voiceKey; }
      _selectedAdhanVoice = voiceKey;
    });
  }

  Future<void> setSelectedFajrVoice(String voiceKey) async {
    _requireAssignableAdhanRecording(voiceKey);
    await _saveAdhanVoiceChoices({'notif_selected_fajr_adhan': voiceKey},
        () => _selectedFajrVoice = voiceKey);
  }

  Future<void> setSelectedIqamahVoice(String voiceKey) async {
    _requireAvailableRecording(voiceKey);
    _selectedIqamahVoice = voiceKey;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('notif_selected_iqamah', voiceKey);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> toggleIqamahReminder(bool enabled) async {
    _iqamahReminderEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_iqamah_enabled', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> setPrayerCustomVoice(String prayerName, String voiceKey) => setPrayerVoice(prayerName, voiceKey);
  Future<void> setIqamahVoice(String voiceKey) => setSelectedIqamahVoice(voiceKey);
  Future<void> setPreReminderMinutes(int minutes) => setPreReminder(minutes);
  Future<void> setIqamahOffsetMinutes(int minutes) => setIqamahOffset(minutes);

  Future<void> setIqamahOffset(int minutes) async {
    _iqamahOffsetMinutes = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_iqamah_offset', minutes);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> togglePreReminder(bool enabled) async {
    _preReminderEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_pre_reminder_enabled', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> setPreReminder(int minutes) async {
    _preReminderMinutes = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_pre_reminder', minutes);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> togglePreReminderVoice(bool enabled) async {
    _preReminderVoiceEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_pre_reminder_voice_enabled', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> togglePreReminderPrayer(String prayerName, bool enabled) async {
    _preReminderPrayerToggles[prayerName] = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_pre_reminder_prayer_$prayerName', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> toggleQiyamReminder(bool enabled) async {
    _qiyamReminderEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_qiyam_enabled', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> setQiyamOffset(int minutes) async {
    _qiyamOffsetMinutes = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_qiyam_offset', minutes);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> toggleFridayReminder(bool enabled) async {
    _fridayReminderEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_friday_enabled', enabled);
    await scheduleFridayReminder();
    notifyListeners();
  }

  Future<void> setFridayReminderHour(int hour) async {
    _fridayReminderHour = hour;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_friday_hour', hour);
    await scheduleFridayReminder();
    notifyListeners();
  }

  Future<void> toggleDuhaReminder(bool enabled) async {
    _duhaReminderEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_duha_enabled', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> setDuhaOffset(int minutes) async {
    _duhaReminderMinutesAfterSunrise = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_duha_offset', minutes);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> toggleFajrDistinctVoice(bool enabled) async {
    _fajrDistinctVoiceEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_fajr_distinct', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> togglePostPrayerAdhkar(bool enabled) async {
    _postPrayerAdhkarReminderEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_post_adhkar_enabled', enabled);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  Future<void> setPostPrayerAdhkarOffset(int minutes) async {
    _postPrayerAdhkarMinutes = minutes;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_post_adhkar_offset', minutes);
    rescheduleCurrentPrayers();
    notifyListeners();
  }

  // Morning, Evening, and Sleep Adhkar Management
  Future<void> toggleMorningAdhkar(bool enabled) async {
    _morningAdhkarEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_morning_adhkar_enabled', enabled);
    await scheduleAdhkarReminders();
    notifyListeners();
  }

  Future<void> setMorningAdhkarTime(int hour, int minute) async {
    _morningAdhkarHour = hour;
    _morningAdhkarMinute = minute;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_morning_adhkar_hour', hour);
    await prefs.setInt('notif_morning_adhkar_minute', minute);
    await scheduleAdhkarReminders();
    notifyListeners();
  }

  Future<void> toggleEveningAdhkar(bool enabled) async {
    _eveningAdhkarEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_evening_adhkar_enabled', enabled);
    await scheduleAdhkarReminders();
    notifyListeners();
  }

  Future<void> setEveningAdhkarTime(int hour, int minute) async {
    _eveningAdhkarHour = hour;
    _eveningAdhkarMinute = minute;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_evening_adhkar_hour', hour);
    await prefs.setInt('notif_evening_adhkar_minute', minute);
    await scheduleAdhkarReminders();
    notifyListeners();
  }

  Future<void> toggleSleepAdhkar(bool enabled) async {
    _sleepAdhkarEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('notif_sleep_adhkar_enabled', enabled);
    await scheduleAdhkarReminders();
    notifyListeners();
  }

  Future<void> setSleepAdhkarTime(int hour, int minute) async {
    _sleepAdhkarHour = hour;
    _sleepAdhkarMinute = minute;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('notif_sleep_adhkar_hour', hour);
    await prefs.setInt('notif_sleep_adhkar_minute', minute);
    await scheduleAdhkarReminders();
    notifyListeners();
  }

  static String formatTimeArabic(int hour, int minute) {
    final period = hour >= 12 ? 'م' : 'ص';
    final h12 = hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour);
    final hStr = h12.toString().padLeft(2, '0');
    final mStr = minute.toString().padLeft(2, '0');
    return '$hStr:$mStr $period';
  }

  void rescheduleCurrentPrayers() {
    final cur = PrayerService.instance.currentData;
    if (cur != null) {
      schedulePrayerNotifications(cur);
    } else {
      cancelLocationDerivedNotifications(cancelStaleAdhanSnooze: false);
      scheduleAdhkarReminders();
    }
  }

  /// Zone-safe serializer for location-derived notification mutations so
  /// delayed `schedulePrayerNotifications` calls cannot interleave with or
  /// enqueue derived 100..399 notifications after an `UNKNOWN` cancellation.
  Future<T> _serializeDerivedOp<T>(Future<T> Function() action) async {
    final previous = _activeDerivedOp;
    final currentGate = Completer<void>();
    _activeDerivedOp = currentGate.future;
    if (previous != null) {
      try {
        await previous;
      } catch (e, stack) {
        AppLogger.warn('PrayerNotificationService._serializeDerivedOp', e, stack);
      }
    }
    try {
      return await action();
    } finally {
      if (identical(_activeDerivedOp, currentGate.future)) {
        _activeDerivedOp = null;
      }
      if (!currentGate.isCompleted) {
        currentGate.complete();
      }
    }
  }

  Future<bool> _cancelLocationDerivedRange(int generation) async {
    var applied = true;
    for (int id = prayerDerivedNotificationIdStart;
        id <= prayerDerivedNotificationIdEnd;
        id++) {
      if (generation != _derivedScheduleGeneration) return false;
      try {
        await _localNotifications.cancel(id);
      } catch (e, stack) {
        AppLogger.warn('PrayerNotificationService._cancelLocationDerivedRange', e, stack);
        applied = false;
      }
    }
    return applied;
  }

  /// Cancels ONLY location-derived prayer notifications (100..399, plus legacy
  /// pre-migration Friday slot if any), optionally cancels stale Adhan snooze
  /// (995) by policy, and migrates/rebuilds the fixed-clock Friday reminder on
  /// its dedicated ID (804). Never cancels Adhkar (801..803), Khatma (990), or
  /// fixed-clock Qiyam (881). Returns current plugin-call completion only.
  Future<bool> cancelLocationDerivedNotifications({
    bool cancelStaleAdhanSnooze = false,
  }) async {
    final int generation = ++_derivedScheduleGeneration;
    _confirmedPrayerVoices.clear();
    if (!_isInitialized) return false;
    return _serializeDerivedOp<bool>(() async {
      if (generation != _derivedScheduleGeneration || !_isInitialized) return false;
      var applied = await _cancelLocationDerivedRange(generation);
      if (generation != _derivedScheduleGeneration) return false;
      if (cancelStaleAdhanSnooze) {
        try {
          await _localNotifications.cancel(adhanSnoozeNotificationId);
        } catch (e, stack) {
          AppLogger.warn('PrayerNotificationService.cancelLocationDerivedNotifications.snooze', e, stack);
          applied = false;
        }
      }
      if (generation != _derivedScheduleGeneration) return false;
      final friday = await scheduleFridayReminder();
      return applied && friday && generation == _derivedScheduleGeneration;
    });
  }

  /// Schedules or cancels the fixed-clock Friday Sunnahs & Al-Kahf reminder on
  /// its dedicated ID (804), independent of GPS location availability.
  Future<bool> scheduleFridayReminder() async {
    if (!_isInitialized) return false;
    if (!_masterEnabled || !_fridayReminderEnabled) {
      try {
        await _localNotifications.cancel(fridayReminderNotificationId);
        return true;
      } catch (e, stack) {
        AppLogger.warn('PrayerNotificationService.scheduleFridayReminder.cancel', e, stack);
        return false;
      }
    }
    _ensureTimeZonesInitialized();
    try {
      final now = DateTime.now();
      int daysUntilFriday = (DateTime.friday - now.weekday) % 7;
      var targetDate = now.add(Duration(days: daysUntilFriday));
      var fridayTime = DateTime(
        targetDate.year,
        targetDate.month,
        targetDate.day,
        _fridayReminderHour,
        0,
      );
      if (!fridayTime.isAfter(now)) {
        fridayTime = fridayTime.add(const Duration(days: 7));
      }

      final fridayTz = tz.TZDateTime.from(fridayTime, tz.local);
      final fridayDetails = AndroidNotificationDetails(
        _quietModeChannel('prayer_friday_channel'),
        'تذكير سنن يوم الجمعة',
        channelDescription:
            'تذكير بقراءة سورة الكهف، الصلاة على النبي ﷺ، وساعة الاستجابة',
        importance: Importance.high,
        priority: Priority.high,
        playSound: _soundMode != AdhanSoundMode.silent &&
            _soundMode != AdhanSoundMode.vibrateOnly,
        sound: const RawResourceAndroidNotificationSound('reminder_salawat'),
        enableVibration: _soundMode != AdhanSoundMode.silent,
      );

      await _localNotifications.zonedSchedule(
        fridayReminderNotificationId,
        'سنن يوم الجمعة المباركة 🕌',
        'نور ما بين الجمعتين: قراءة سورة الكهف، الإكثار من الصلاة على النبي ﷺ، والدعاء في ساعة الاستجابة',
        fridayTz,
        NotificationDetails(android: fridayDetails),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
      return true;
    } catch (e) {
      debugPrint('Error scheduling Friday reminder: $e');
      return false;
    }
  }

  /// Sends an immediate test notification to verify audio & notification display
  Future<void> sendTestNotification({String? customVoice}) async {
    final voice = customVoice ?? _selectedAdhanVoice;
    final mode = _soundMode;
    return DownloadedAdhanAssignments.protect([voice], () async {
      if (mode == AdhanSoundMode.fullAdhan) {
        await _prepareDownloadedAdhan(voice);
      }
      if (mode != _soundMode) {
        throw StateError('Sound mode changed during preparation');
      }
      final channelId = _resolveChannelIdForVoice(voice, isFajr: false);

      final androidDetails = AndroidNotificationDetails(
        channelId,
        'تجربة تنبيه الأذان',
        channelDescription: 'فحص فوري لصوت التنبيه وقناة الأذان',
        importance: Importance.max,
        priority: Priority.high,
        playSound:
            _soundMode != AdhanSoundMode.silent &&
            _soundMode != AdhanSoundMode.vibrateOnly,
        sound: _resolveSoundForVoice(voice, isFajr: false),
        enableVibration: _soundMode != AdhanSoundMode.silent,
        fullScreenIntent: true,
        category: AndroidNotificationCategory.alarm,
        actions: const [
          AndroidNotificationAction(
            'stop_adhan',
            'إيقاف الأذان ⏹️',
            showsUserInterface: false,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            'snooze_5',
            'غفوة ٥ دقائق ⏰',
            showsUserInterface: false,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            'open_interactive',
            'فتح الشاشة التفاعلية 🕌',
            showsUserInterface: true,
          ),
        ],
      );

      await _localNotifications.show(
        999,
        'تجربة نداء الأذان 🕌 — تطبيق صديق المؤمن',
        'هذا طلب تجربة فوري. تحقق من الصوت على جهازك؛ لا يؤكد نجاح التنبيهات المجدولة أو عملها بعد إعادة التشغيل.',
        NotificationDetails(android: androidDetails),
        payload: 'type=adhan&prayer=الظهر',
      );
    });
  }

  /// Sends an immediate test Iqamah notification to verify alert sound
  Future<void> sendTestIqamahNotification({String? customVoice}) async {
    final voiceKey = customVoice ?? _selectedIqamahVoice;
    final rawSoundName = IslamicAudioService.allTracks
            .where((t) => t.id == voiceKey)
            .map((t) => t.rawNotificationSound)
            .firstOrNull ??
        'iqamah';
    final androidDetails = AndroidNotificationDetails(
      _quietModeChannel('prayer_iqamah_channel'),
      'تنبيه إقامة الصلاة',
      channelDescription: 'تنبيه بحلول وقت إقامة الصلاة المكتوبة',
      importance: Importance.max,
      priority: Priority.high,
      playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
      sound: RawResourceAndroidNotificationSound(rawSoundName),
      enableVibration: _soundMode != AdhanSoundMode.silent,
      fullScreenIntent: true,
      category: AndroidNotificationCategory.alarm,
      actions: const [
        AndroidNotificationAction(
          'stop_adhan',
          'إيقاف ⏹️',
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          'open_interactive',
          'فتح الشاشة 🕌',
          showsUserInterface: true,
        ),
      ],
    );

    await _localNotifications.show(
      998,
      'تجربة إقامة الصلاة 🕌 — تطبيق صديق المؤمن',
      'قد قامت الصلاة، قد قامت الصلاة.. استعد للوقوف بين يدي الله بسكينة وخشوع',
      NotificationDetails(android: androidDetails),
      payload: 'type=iqamah&prayer=الظهر',
    );
  }

  // Android channel settings can determine sound/vibration independently of
  // per-notification flags. Use the existing quiet channels for quiet modes.
  String _quietModeChannel(String audibleChannel) => switch (_soundMode) {
    AdhanSoundMode.silent => 'prayer_silent_channel',
    AdhanSoundMode.vibrateOnly => 'prayer_vibrate_channel',
    _ => audibleChannel,
  };

  String _resolveChannelIdForVoice(String voiceKey, {required bool isFajr}) {
    if (_soundMode == AdhanSoundMode.silent) {
      return 'prayer_silent_channel';
    }
    if (_soundMode == AdhanSoundMode.vibrateOnly) {
      return 'prayer_vibrate_channel';
    }
    if (_soundMode == AdhanSoundMode.softBeep) {
      return 'prayer_softbeep_channel';
    }
    if (_soundMode == AdhanSoundMode.takbeerat) {
      return 'prayer_takbeerat_channel';
    }

    if (DownloadedAdhanSoundStore.isPinnedAdhanId(voiceKey)) {
      return _downloadedSound(voiceKey).channelId;
    }

    switch (voiceKey) {
      case 'adhan_madinah':
      case 'adhan_fajr_madinah':
        return 'prayer_adhan_madinah_channel';
      case 'adhan_cairo':
      case 'adhan_cairo_refaat':
        return 'prayer_adhan_cairo_channel';
      case 'adhan_aqsa':
      case 'adhan_fajr_aqsa':
        return 'prayer_adhan_aqsa_channel';
      case 'adhan_hussary':
        return 'prayer_adhan_hussary_channel';
      case 'adhan_fajr':
        return 'prayer_adhan_fajr_channel';
      case 'takbeerat':
        return 'prayer_takbeerat_channel';
      case 'adhan_makkah':
      default:
        return 'prayer_adhan_makkah_channel';
    }
  }

  AndroidNotificationSound? _resolveSoundForVoice(String voiceKey, {required bool isFajr}) {
    if (_soundMode == AdhanSoundMode.silent || _soundMode == AdhanSoundMode.vibrateOnly) {
      return null;
    }
    if (_soundMode == AdhanSoundMode.softBeep) {
      return null; // Uses device default notification sound
    }
    if (_soundMode == AdhanSoundMode.takbeerat) {
      return const RawResourceAndroidNotificationSound('takbeerat');
    }

    if (DownloadedAdhanSoundStore.isPinnedAdhanId(voiceKey)) {
      return UriAndroidNotificationSound(_downloadedSound(voiceKey).uri);
    }

    switch (voiceKey) {
      case 'adhan_madinah':
      case 'adhan_fajr_madinah':
        return const RawResourceAndroidNotificationSound('adhan_madinah');
      case 'adhan_cairo':
      case 'adhan_cairo_refaat':
        return const RawResourceAndroidNotificationSound('adhan_cairo');
      case 'adhan_aqsa':
      case 'adhan_fajr_aqsa':
        return const RawResourceAndroidNotificationSound('adhan_aqsa');
      case 'adhan_hussary':
        return const RawResourceAndroidNotificationSound('adhan_hussary');
      case 'adhan_fajr':
        return const RawResourceAndroidNotificationSound('adhan_fajr');
      case 'takbeerat':
        return const RawResourceAndroidNotificationSound('takbeerat');
      case 'adhan_makkah':
      default:
        return const RawResourceAndroidNotificationSound('adhan_makkah');
    }
  }

  String _resolveApproachingChannelId(String prayerName) {
    if (_soundMode == AdhanSoundMode.silent || _soundMode == AdhanSoundMode.vibrateOnly) {
      return _quietModeChannel('prayer_reminder_channel');
    }
    if (!_preReminderVoiceEnabled || _soundMode == AdhanSoundMode.silent) {
      return 'prayer_reminder_channel';
    }
    if (prayerName.contains('فجر') || prayerName.contains('الفجر')) {
      return 'prayer_approaching_fajr_channel';
    } else if (prayerName.contains('ظهر') || prayerName.contains('الظهر')) {
      return 'prayer_approaching_dhuhr_channel';
    } else if (prayerName.contains('عصر') || prayerName.contains('العصر')) {
      return 'prayer_approaching_asr_channel';
    } else if (prayerName.contains('مغرب') || prayerName.contains('المغرب')) {
      return 'prayer_approaching_maghrib_channel';
    } else if (prayerName.contains('عشاء') || prayerName.contains('العشاء')) {
      return 'prayer_approaching_isha_channel';
    }
    return 'prayer_reminder_channel';
  }

  AndroidNotificationSound? _resolveApproachingSound(String prayerName) {
    if (!_preReminderVoiceEnabled ||
        _soundMode == AdhanSoundMode.silent ||
        _soundMode == AdhanSoundMode.vibrateOnly) {
      return null;
    }
    if (prayerName.contains('فجر') || prayerName.contains('الفجر')) {
      return const RawResourceAndroidNotificationSound('approaching_fajr');
    } else if (prayerName.contains('ظهر') || prayerName.contains('الظهر')) {
      return const RawResourceAndroidNotificationSound('approaching_dhuhr');
    } else if (prayerName.contains('عصر') || prayerName.contains('العصر')) {
      return const RawResourceAndroidNotificationSound('approaching_asr');
    } else if (prayerName.contains('مغرب') || prayerName.contains('المغرب')) {
      return const RawResourceAndroidNotificationSound('approaching_maghrib');
    } else if (prayerName.contains('عشاء') || prayerName.contains('العشاء')) {
      return const RawResourceAndroidNotificationSound('approaching_isha');
    }
    return null;
  }

  Future<void> sendTestPreReminderNotification(String prayerName) async {
    final approChannelId = _resolveApproachingChannelId(prayerName);
    final approSound = _resolveApproachingSound(prayerName);

    final androidDetails = AndroidNotificationDetails(
      approChannelId,
      'تنبيه اقتراب الصلاة',
      channelDescription: 'تنبيه صوتي مسبق للاستعداد والتطهر للصلاة',
      importance: Importance.max,
      priority: Priority.high,
      playSound: approSound != null,
      sound: approSound,
      enableVibration: _soundMode != AdhanSoundMode.silent,
      category: AndroidNotificationCategory.reminder,
      actions: const [
        AndroidNotificationAction(
          'open_interactive',
          'فتح التطبيق 🕌',
          showsUserInterface: true,
        ),
      ],
    );

    await _localNotifications.show(
      996,
      'اقتربت صلاة $prayerName ⏳ (باقي $_preReminderMinutes دقائق)',
      'اقتربت صلاة $prayerName، يرجى الاستعداد والتطهر والتهيؤ للوقوف بين يدي الله',
      NotificationDetails(android: androidDetails),
      payload: 'type=prereminder&prayer=$prayerName',
    );
  }

  Future<PrayerScheduleOutcome> schedulePrayerNotifications(PrayerData data) async {
    final int generation = ++_derivedScheduleGeneration;
    final soundModeSnapshot = _soundMode;
    _confirmedPrayerVoices.clear();
    final voiceSnapshot = Map<String, String>.of(_prayerAdhanVoices);
    if (!_masterEnabled || !_isInitialized) return PrayerScheduleOutcome.skipped;

    return _serializeDerivedOp<PrayerScheduleOutcome>(() async {
      bool isStale() =>
          generation != _derivedScheduleGeneration ||
          soundModeSnapshot != _soundMode ||
          !_masterEnabled ||
          !_isInitialized;

      if (isStale()) return PrayerScheduleOutcome.superseded;

      try {
        final android = _localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
        if (android != null) {
          final notificationsAllowed = await android.areNotificationsEnabled();
          if (isStale()) return PrayerScheduleOutcome.superseded;
          final exactAllowed = await android.canScheduleExactNotifications();
          if (isStale()) return PrayerScheduleOutcome.superseded;
          if (notificationsAllowed == false || exactAllowed == false) {
            _prayerSchedulingError = notificationsAllowed == false
                ? 'لم تُجدول تنبيهات الصلاة: إشعارات التطبيق غير مسموحة. اسمح بها من إعدادات الجهاز ثم أعد المحاولة. لم نحذف الجدولة السابقة، لكن لا نعتمد عليها مع الإذن المغلق.'
                : 'لم تُجدول تنبيهات الصلاة: إذن المنبهات الدقيقة غير مسموح. اسمح به من إعدادات الجهاز ثم أعد المحاولة. لم نحذف الجدولة السابقة، لكن النظام قد يكون ألغاها عند سحب الإذن.';
            notifyListeners();
            return PrayerScheduleOutcome.failed;
          }
        }
        final nativeVoices = <String>{};
        if (_soundMode == AdhanSoundMode.fullAdhan) {
          final checkTime = DateTime.now();
          for (final prayer in data.notificationPrayers ?? data.prayers) {
            if (!prayer.name.contains('الشروق') &&
                isPrayerEnabled(prayer.name) &&
                prayer.time.isAfter(checkTime) &&
                !(isTemporarilyMuted && prayer.time.isBefore(_muteUntil!))) {
              final voice =
                  voiceSnapshot[prayer.name] ?? getPrayerVoice(prayer.name);
              if (DownloadedAdhanSoundStore.isPinnedAdhanId(voice)) {
                nativeVoices.add(voice);
              }
            }
          }
        }
        try {
          for (final voice in nativeVoices) {
            await _prepareDownloadedAdhan(voice);
            if (isStale()) return PrayerScheduleOutcome.superseded;
          }
          await DownloadedAdhanAssignments.retain(nativeVoices);
          if (isStale()) return PrayerScheduleOutcome.superseded;
        } catch (e, stack) {
          AppLogger.warn('PrayerNotificationService.scheduleNextPrayers.prepareAdhan', e, stack);
          if (isStale()) return PrayerScheduleOutcome.superseded;
          _prayerSchedulingError = 'تعذر تجهيز تسجيل الأذان المحمّل. لم نحذف الجدولة السابقة ولم نستبدله بصوت آخر. أعد تحميل التسجيل أو اختر صوتاً مرفقاً ثم أعد المحاولة.';
          notifyListeners();
          return PrayerScheduleOutcome.failed;
        }
        final cleared = await _cancelLocationDerivedRange(generation);
        if (isStale()) return PrayerScheduleOutcome.superseded;
        final now = DateTime.now();

        final prayers = data.notificationPrayers ?? data.prayers;
        int notificationId = prayerDerivedNotificationIdStart;
        for (final prayer in prayers) {
          if (isStale()) return PrayerScheduleOutcome.superseded;
          if (!isPrayerEnabled(prayer.name)) continue;
          if (isTemporarilyMuted && prayer.time.isBefore(_muteUntil!)) continue;

          if (prayer.name.contains('الشروق')) {
            if (prayer.time.isAfter(now)) {
              if (isStale()) return PrayerScheduleOutcome.superseded;
              final scheduledTz = tz.TZDateTime.from(prayer.time, tz.local);
              final sunriseDetails = AndroidNotificationDetails(
                _quietModeChannel('prayer_sunrise_channel'),
                'تنبيه شروق الشمس',
                channelDescription: 'تنبيه بحلول وقت شروق الشمس وانتهاء وقت الفجر',
                importance: Importance.high,
                priority: Priority.high,
                playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
                sound: const RawResourceAndroidNotificationSound('reminder_sunrise'),
                enableVibration: _soundMode != AdhanSoundMode.silent,
              );
              await _localNotifications.zonedSchedule(
                notificationId++,
                'شروق الشمس 🌅',
                'أشرقت الشمس.. تقبل الله طاعاتكم وصالح أعمالكم',
                scheduledTz,
                NotificationDetails(android: sunriseDetails),
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                uiLocalNotificationDateInterpretation:
                    UILocalNotificationDateInterpretation.absoluteTime,
              );
              if (isStale()) return PrayerScheduleOutcome.superseded;
            }
            continue;
          }

          // Schedule Main Adhan / Prayer Time Notification only if prayer time is in the future
          if (prayer.time.isAfter(now)) {
            if (isStale()) return PrayerScheduleOutcome.superseded;
            final scheduledTz = tz.TZDateTime.from(prayer.time, tz.local);
            final isFajr = prayer.name.contains('الفجر');
            final prayerVoice = voiceSnapshot[prayer.name] ?? getPrayerVoice(prayer.name);
            final channelId = _resolveChannelIdForVoice(prayerVoice, isFajr: isFajr);
            final sound = _resolveSoundForVoice(prayerVoice, isFajr: isFajr);

            final androidDetails = AndroidNotificationDetails(
              channelId,
              isFajr ? 'أذان الفجر المبارك' : 'مواقيت الصلاة والأذان',
              channelDescription: 'تنبيهات دخول أوقات الصلوات المفروضة ونداء الحق',
              importance: Importance.max,
              priority: Priority.high,
              playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
              sound: sound,
              enableVibration: _soundMode != AdhanSoundMode.silent,
              fullScreenIntent: true,
              category: AndroidNotificationCategory.alarm,
              actions: const [
                AndroidNotificationAction(
                  'stop_adhan',
                  'إيقاف الأذان ⏹️',
                  showsUserInterface: false,
                  cancelNotification: true,
                ),
                AndroidNotificationAction(
                  'snooze_5',
                  'غفوة ٥ دقائق ⏰',
                  showsUserInterface: false,
                  cancelNotification: true,
                ),
                AndroidNotificationAction(
                  'open_interactive',
                  'فتح الشاشة التفاعلية 🕌',
                  showsUserInterface: true,
                ),
              ],
            );

            await _localNotifications.zonedSchedule(
              notificationId++,
              'حان الآن موعد صلاة ${prayer.name} 🕌',
              'الله أكبر الله أكبر — حي على الصلاة، حي على الفلاح (${data.locationName})',
              scheduledTz,
              NotificationDetails(android: androidDetails),
              androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
              uiLocalNotificationDateInterpretation:
                  UILocalNotificationDateInterpretation.absoluteTime,
              payload: 'type=adhan&prayer=${prayer.name}',
            );
            if (isStale()) return PrayerScheduleOutcome.superseded;
          }

          // Schedule Pre-reminder if enabled
          if (_preReminderEnabled && _preReminderMinutes > 0 && isPreReminderPrayerEnabled(prayer.name) && prayer.name != 'الشروق') {
            final preTime = prayer.time.subtract(Duration(minutes: _preReminderMinutes));
            if (preTime.isAfter(now)) {
              if (isStale()) return PrayerScheduleOutcome.superseded;
              final preTz = tz.TZDateTime.from(preTime, tz.local);
              final approChannelId = _resolveApproachingChannelId(prayer.name);
              final approSound = _resolveApproachingSound(prayer.name);

              await _localNotifications.zonedSchedule(
                notificationId++,
                'اقتربت صلاة ${prayer.name} ⏳ (متبقي $_preReminderMinutes دقيقة)',
                'اقتربت صلاة ${prayer.name}، يرجى الاستعداد والتطهر والتهيؤ للوقوف بين يدي الله',
                preTz,
                NotificationDetails(
                  android: AndroidNotificationDetails(
                    approChannelId,
                    'تذكير اقتراب الصلاة',
                    channelDescription: 'تنبيه مسبق قبل حلول الأذان للاستعداد والتطهر',
                    importance: Importance.max,
                    priority: Priority.high,
                    playSound: approSound != null,
                    sound: approSound,
                    enableVibration: _soundMode != AdhanSoundMode.silent,
                    category: AndroidNotificationCategory.reminder,
                  ),
                ),
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                uiLocalNotificationDateInterpretation:
                    UILocalNotificationDateInterpretation.absoluteTime,
                payload: 'type=prereminder&prayer=${prayer.name}',
              );
              if (isStale()) return PrayerScheduleOutcome.superseded;
            }
          }

          // Schedule Iqamah Alert if enabled (and not Shurouq)
          if (_iqamahReminderEnabled && prayer.name != 'الشروق') {
            final iqamahTime = prayer.time.add(Duration(minutes: _iqamahOffsetMinutes));
            if (iqamahTime.isAfter(now)) {
              if (isStale()) return PrayerScheduleOutcome.superseded;
              final iqamahTz = tz.TZDateTime.from(iqamahTime, tz.local);
              final iqamahRawSound = IslamicAudioService.allTracks
                      .where((t) => t.id == _selectedIqamahVoice)
                      .map((t) => t.rawNotificationSound)
                      .firstOrNull ??
                  'iqamah';
              final iqamahDetails = AndroidNotificationDetails(
                _quietModeChannel('prayer_iqamah_channel'),
                'تنبيه إقامة الصلاة',
                channelDescription: 'تنبيه بحلول وقت إقامة الصلاة المكتوبة',
                importance: Importance.max,
                priority: Priority.high,
                playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
                sound: RawResourceAndroidNotificationSound(iqamahRawSound),
                enableVibration: _soundMode != AdhanSoundMode.silent,
                fullScreenIntent: true,
                category: AndroidNotificationCategory.alarm,
                actions: [
                  const AndroidNotificationAction(
                    'stop_adhan',
                    'إيقاف ⏹️',
                    showsUserInterface: false,
                    cancelNotification: true,
                  ),
                  const AndroidNotificationAction(
                    'open_interactive',
                    'فتح الشاشة 🕌',
                    showsUserInterface: true,
                  ),
                ],
              );

              await _localNotifications.zonedSchedule(
                notificationId++,
                'حان الآن موعد إقامة صلاة ${prayer.name} 🕌',
                'قد قامت الصلاة، أقبل على ربك بسكينة وخشوع (${data.locationName})',
                iqamahTz,
                NotificationDetails(android: iqamahDetails),
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                uiLocalNotificationDateInterpretation:
                    UILocalNotificationDateInterpretation.absoluteTime,
                payload: 'type=iqamah&prayer=${prayer.name}',
              );
              if (isStale()) return PrayerScheduleOutcome.superseded;
            }
          }

          // Schedule Post-Prayer Adhkar Reminder (سنن وأذكار ما بعد الصلاة)
          if (_postPrayerAdhkarReminderEnabled && prayer.name != 'الشروق') {
            final adhkarTime = prayer.time.add(Duration(minutes: _iqamahOffsetMinutes + _postPrayerAdhkarMinutes));
            if (adhkarTime.isAfter(now)) {
              if (isStale()) return PrayerScheduleOutcome.superseded;
              final adhkarTz = tz.TZDateTime.from(adhkarTime, tz.local);
              final adhkarDetails = AndroidNotificationDetails(
                _quietModeChannel('prayer_post_adhkar_channel'),
                'أذكار ما بعد الصلاة المكتوبة',
                channelDescription: 'تذكير بالاستغفار والتسبيح وقراءة آية الكرسي دبر كل صلاة',
                importance: Importance.high,
                priority: Priority.high,
                playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
                sound: const RawResourceAndroidNotificationSound('reminder_istighfar'),
                enableVibration: _soundMode != AdhanSoundMode.silent,
              );

              await _localNotifications.zonedSchedule(
                notificationId++,
                'أذكار ما بعد صلاة ${prayer.name} 📿',
                'أستغفر الله، أستغفر الله، أستغفر الله.. اللهم أنت السلام ومنك السلام تباركت يا ذا الجلال والإكرام',
                adhkarTz,
                NotificationDetails(android: adhkarDetails),
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                uiLocalNotificationDateInterpretation:
                    UILocalNotificationDateInterpretation.absoluteTime,
              );
              if (isStale()) return PrayerScheduleOutcome.superseded;
            }
          }
        }

        // Schedule Duha Prayer Reminder (صلاة الضحى والأوابين بعد الشروق)
        if (_duhaReminderEnabled && !isStale()) {
          for (final shurouqPrayer in prayers.where((p) => p.name.contains('الشروق'))) {
            final duhaTime = shurouqPrayer.time.add(Duration(minutes: _duhaReminderMinutesAfterSunrise));
            if (duhaTime.isAfter(now)) {
              if (isStale()) return PrayerScheduleOutcome.superseded;
              final duhaTz = tz.TZDateTime.from(duhaTime, tz.local);
              final duhaDetails = AndroidNotificationDetails(
                _quietModeChannel('prayer_duha_channel'),
                'تذكير صلاة الضحى',
                channelDescription: 'صلاة الأوابين بعد شروق الشمس بـ ٢٥ دقيقة',
                importance: Importance.high,
                priority: Priority.high,
                playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
                sound: const RawResourceAndroidNotificationSound('reminder_duha'),
                enableVibration: _soundMode != AdhanSoundMode.silent,
              );

              await _localNotifications.zonedSchedule(
                notificationId++,
                'صلاة الضحى (صلاة الأوابين) ☀️',
                'يصبح على كل سلامى من أحدكم صدقة.. وتجزئ من ذلك ركعتان يركعهما من الضحى',
                duhaTz,
                NotificationDetails(android: duhaDetails),
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                uiLocalNotificationDateInterpretation:
                    UILocalNotificationDateInterpretation.absoluteTime,
              );
              if (isStale()) return PrayerScheduleOutcome.superseded;
            }
          }

        }
        // Schedule Qiyam Al-Layl & Tahajjud Reminder (قبل الفجر)
        if (_qiyamReminderEnabled && !isStale()) {
          for (final fajrPrayer in prayers.where((p) => p.name.contains('الفجر'))) {
            final qiyamTime = fajrPrayer.time.subtract(Duration(minutes: _qiyamOffsetMinutes));
            if (qiyamTime.isAfter(now)) {
              if (isStale()) return PrayerScheduleOutcome.superseded;
              final qiyamTz = tz.TZDateTime.from(qiyamTime, tz.local);
              final qiyamDetails = AndroidNotificationDetails(
                _quietModeChannel('prayer_qiyam_channel'),
                'تنبيه قيام الليل والتهجد',
                channelDescription: 'تذكير إيماني بالثلث الأخير من الليل لقيام الليل والوتر والدعاء',
                importance: Importance.max,
                priority: Priority.high,
                playSound: _soundMode != AdhanSoundMode.silent && _soundMode != AdhanSoundMode.vibrateOnly,
                sound: const RawResourceAndroidNotificationSound('reminder_qiyam'),
                enableVibration: _soundMode != AdhanSoundMode.silent,
              );

              await _localNotifications.zonedSchedule(
                notificationId++,
                'قيام الليل والتهجد 🌙',
                'ركعتان في جوف الليل خير من الدنيا وما فيها — ثلث الليل الآخر وقت النزول الإلهي واستجابة الدعاء',
                qiyamTz,
                NotificationDetails(android: qiyamDetails),
                androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
                uiLocalNotificationDateInterpretation:
                    UILocalNotificationDateInterpretation.absoluteTime,
              );
              if (isStale()) return PrayerScheduleOutcome.superseded;
            }
          }

        }
        if (isStale()) return PrayerScheduleOutcome.superseded;
        // Schedule fixed-clock Friday Sunnahs & Kahf Reminder on dedicated ID (804)
        final fridayApplied = await scheduleFridayReminder();

        if (isStale()) return PrayerScheduleOutcome.superseded;
        // Schedule Morning, Evening, and Sleep Adhkar Reminders on dedicated IDs (801..803)
        final adhkarApplied = await scheduleAdhkarReminders();
        if (!cleared || !fridayApplied || !adhkarApplied) throw StateError('Fixed reminder schedule failed');
        await DownloadedAdhanAssignments.confirmedPlan(nativeVoices);
        if (!isStale()) {
          _confirmedPrayerVoices.addAll(voiceSnapshot);
          _prayerSchedulingError = null;
          notifyListeners();
        }
        return isStale() ? PrayerScheduleOutcome.superseded : PrayerScheduleOutcome.applied;
      } catch (e) {
        if (!isStale()) {
          _prayerSchedulingError = 'تعذر إكمال جدولة تنبيهات الصلاة. بعض التنبيهات قد لا تعمل. راجع إذن الإشعارات والمنبهات الدقيقة ثم أعد المحاولة. نجاح فتح شاشة الأذان لا يثبت عمل التنبيه.';
          notifyListeners();
        }
        debugPrint('Error scheduling prayer notifications: $e');
        return isStale() ? PrayerScheduleOutcome.superseded : PrayerScheduleOutcome.failed;
      }
    });
  }

  final Map<String,
          ({bool master, ({bool enabled, int hour, int minute}) state})>
      _adhkarRegistrations = {};
  Future<void>? _adhkarOperation;
  int _adhkarGeneration = 0;
  int _adhkarConfirmationEpoch = 0;
  int _globalCancellationsInFlight = 0;

  void _invalidateAdhkarConfirmations() {
    ++_adhkarConfirmationEpoch;
    _adhkarRegistrations.clear();
  }

  ({bool enabled, int hour, int minute}) _adhkarState(String key) =>
      switch (key) {
        'morning' => (
            enabled: _morningAdhkarEnabled,
            hour: _morningAdhkarHour,
            minute: _morningAdhkarMinute
          ),
        'evening' => (
            enabled: _eveningAdhkarEnabled,
            hour: _eveningAdhkarHour,
            minute: _eveningAdhkarMinute
          ),
        'sleep' => (
            enabled: _sleepAdhkarEnabled,
            hour: _sleepAdhkarHour,
            minute: _sleepAdhkarMinute
          ),
        _ => throw ArgumentError.value(key, 'key'),
      };

  /// Confirms native registration/cancellation for these settings, not playback.
  bool adhkarScheduleConfirmed(String key) =>
      _globalCancellationsInFlight == 0 && _adhkarOperation == null &&
      _adhkarRegistrations[key] ==
      (master: _masterEnabled, state: _adhkarState(key));

  Future<bool> scheduleAdhkarReminders() async {
    final generation = ++_adhkarGeneration;
    final epoch = _adhkarConfirmationEpoch;
    _adhkarRegistrations.clear();
    final prior = _adhkarOperation;
    final gate = Completer<void>();
    _adhkarOperation = gate.future;
    try {
      if (prior != null) await prior;
      return await _scheduleAdhkarReminders(generation, epoch);
    } finally {
      gate.complete();
      if (identical(_adhkarOperation, gate.future)) _adhkarOperation = null;
    }
  }

  /// Schedules recurring daily notifications for Morning, Evening, and Sleep Adhkar
  Future<bool> _scheduleAdhkarReminders(int generation, int epoch) async {
    _adhkarRegistrations.clear();
    if (!_isInitialized) return false;
    final states = {
      for (final key in ['morning', 'evening', 'sleep']) key: _adhkarState(key)
    };
    final master = _masterEnabled;
    final morning = states['morning']!;
    final evening = states['evening']!;
    final sleep = states['sleep']!;
    var permissionsAllowed = true;
    try {
      final android = _localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (master && states.values.any((state) => state.enabled) && android != null) {
        permissionsAllowed = await android.areNotificationsEnabled() != false &&
            await android.canScheduleExactNotifications() != false;
      }
    } catch (e) {
      permissionsAllowed = false;
      debugPrint('Unable to check adhkar scheduling permission: $e');
    }
    bool canConfirm() => generation == _adhkarGeneration &&
        epoch == _adhkarConfirmationEpoch && _globalCancellationsInFlight == 0;
    var applied = true;
    _ensureTimeZonesInitialized();
    final now = DateTime.now();

    // 1. Morning Adhkar
    try {
      if (master && morning.enabled) {
        if (!permissionsAllowed) throw StateError('Adhkar scheduling permission denied');
        var morningTarget = DateTime(
            now.year, now.month, now.day, morning.hour, morning.minute);
        if (morningTarget.isBefore(now)) {
          morningTarget = morningTarget.add(const Duration(days: 1));
        }
        final morningTz = tz.TZDateTime.from(morningTarget, tz.local);
        const morningDetails = AndroidNotificationDetails(
          'adhkar_morning_channel',
          'أذكار الصباح المباركة',
          channelDescription: 'تنبيه يومي لموعد أذكار الصباح وحصن المسلم',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
          sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
          enableVibration: true,
        );

        await _localNotifications.zonedSchedule(
          morningAdhkarNotificationId,
          'حان وقت أذكار الصباح ☀️',
          'أصبحنا وأصبح الملك لله والحمد لله.. حصّن يومك بذكر الله وانشراح الصدر',
          morningTz,
          const NotificationDetails(android: morningDetails),
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'type=adhkar&category=morning',
        );
      } else {
        await _localNotifications.cancel(morningAdhkarNotificationId);
      }
      if (canConfirm() && master == _masterEnabled &&
          states['morning'] == _adhkarState('morning')) {
        _adhkarRegistrations['morning'] =
            (master: master, state: states['morning']!);
      } else {
        applied = false;
      }
    } catch (e) {
      applied = false;
      debugPrint('Error scheduling morning adhkar: $e');
    }

    // 2. Evening Adhkar
    try {
      if (master && evening.enabled) {
        if (!permissionsAllowed) throw StateError('Adhkar scheduling permission denied');
        var eveningTarget = DateTime(
            now.year, now.month, now.day, evening.hour, evening.minute);
        if (eveningTarget.isBefore(now)) {
          eveningTarget = eveningTarget.add(const Duration(days: 1));
        }
        final eveningTz = tz.TZDateTime.from(eveningTarget, tz.local);
        const eveningDetails = AndroidNotificationDetails(
          'adhkar_evening_channel',
          'أذكار المساء المباركة',
          channelDescription: 'تنبيه يومي لموعد أذكار المساء وحفظ النفس',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
          sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
          enableVibration: true,
        );

        await _localNotifications.zonedSchedule(
          eveningAdhkarNotificationId,
          'حان وقت أذكار المساء 🌙',
          'أمسينا وأمسى الملك لله والحمد لله.. حفظ ووقاية وبركة لليلتك',
          eveningTz,
          const NotificationDetails(android: eveningDetails),
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'type=adhkar&category=evening',
        );
      } else {
        await _localNotifications.cancel(eveningAdhkarNotificationId);
      }
      if (canConfirm() && master == _masterEnabled &&
          states['evening'] == _adhkarState('evening')) {
        _adhkarRegistrations['evening'] =
            (master: master, state: states['evening']!);
      } else {
        applied = false;
      }
    } catch (e) {
      applied = false;
      debugPrint('Error scheduling evening adhkar: $e');
    }

    // 3. Sleep Adhkar
    try {
      if (master && sleep.enabled) {
        if (!permissionsAllowed) throw StateError('Adhkar scheduling permission denied');
        var sleepTarget =
            DateTime(now.year, now.month, now.day, sleep.hour, sleep.minute);
        if (sleepTarget.isBefore(now)) {
          sleepTarget = sleepTarget.add(const Duration(days: 1));
        }
        final sleepTz = tz.TZDateTime.from(sleepTarget, tz.local);
        const sleepDetails = AndroidNotificationDetails(
          'adhkar_sleep_channel',
          'أذكار النوم والسنن النبوية',
          channelDescription: 'تنبيه يومي لموعد أذكار النوم وسنن الاضطجاع',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
          sound: RawResourceAndroidNotificationSound('reminder_istighfar'),
          enableVibration: true,
        );

        await _localNotifications.zonedSchedule(
          sleepAdhkarNotificationId,
          'حان وقت أذكار النوم 🛏️',
          'باسمك ربي وضعت جنبي وبك أرفعه.. سنة النبي ﷺ وقراءة المعوذات وآية الكرسي قبل النوم',
          sleepTz,
          const NotificationDetails(android: sleepDetails),
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          matchDateTimeComponents: DateTimeComponents.time,
          payload: 'type=adhkar&category=sleep',
        );
      } else {
        await _localNotifications.cancel(sleepAdhkarNotificationId);
      }
      if (canConfirm() && master == _masterEnabled &&
          states['sleep'] == _adhkarState('sleep')) {
        _adhkarRegistrations['sleep'] =
            (master: master, state: states['sleep']!);
      } else {
        applied = false;
      }
    } catch (e) {
      applied = false;
      debugPrint('Error scheduling sleep adhkar: $e');
    }
    return applied;
  }

  /// Reports this plugin call's completion, not durable absence of alarms.
  Future<bool> cancelAll() async {
    ++_globalCancellationsInFlight;
    _invalidateAdhkarConfirmations();
    try {
      _invalidateShortConfirmations();
      _confirmedPrayerVoices.clear();
      _adhkarRegistrations.clear();
      final adhkarPending = _adhkarOperation;
      if (adhkarPending != null) await adhkarPending;
      _adhkarRegistrations.clear();
      ++_shortGeneration;
      final shortPending = _shortOperation;
      if (shortPending != null) await shortPending;
      _invalidateShortConfirmations();
      final int generation = ++_derivedScheduleGeneration;
      return await _serializeDerivedOp<bool>(() async {
        _confirmedPrayerVoices.clear();
        if (generation != _derivedScheduleGeneration) return false;
        try {
          _invalidateShortConfirmations();
          await _localNotifications.cancelAll();
          return generation == _derivedScheduleGeneration;
        } catch (e, stack) {
          AppLogger.warn('PrayerNotificationService.cancelAll', e, stack);
          return false;
        } finally {
          _invalidateShortConfirmations();
        }
      });
    } finally {
      --_globalCancellationsInFlight;
      // Work admitted before or during the drain cannot publish after it.
      _invalidateAdhkarConfirmations();
    }
  }
}
