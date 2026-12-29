import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest_all.dart' as tz_data;
import '../logging/app_logger.dart';
import 'islamic_audio_service.dart';
import 'prayer_service.dart';
import '../utils/serial_task_queue.dart';

/// Result of the requested OS mutations, not a guarantee of alarm delivery.
/// Applied can include cancellation of disabled or unavailable alarms.
enum AlarmScheduleOutcome { applied, superseded, failed }

/// نموذج نغمة التنبيه لمنبه الفجر وقيام الليل
class WakeUpAlarmTone {
  final String id;
  final String title;
  final String subtitle;
  final String trackId;
  final String rawSoundName;

  const WakeUpAlarmTone({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.trackId,
    required this.rawSoundName,
  });
}

/// خدمة «منبّه الاستعداد لصلاة الفجر ومنبّه قيام الليل الذكي»
class FajrQiyamAlarmService extends ChangeNotifier {
  static final FajrQiyamAlarmService instance =
      FajrQiyamAlarmService._internal();
  FajrQiyamAlarmService._internal();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  static const int preFajrAlarmNotificationId = 880;
  static const int qiyamAlarmNotificationId = 881;

  bool _initialized = false;
  int _alarmScheduleGeneration = 0;
  Future<void>? _activeAlarmOp;
  String? _schedulingError;
  String? get schedulingError => _schedulingError;

  Future<AlarmScheduleOutcome> retryScheduling() => scheduleAlarms();

  Future<AlarmScheduleOutcome> _publishScheduleResult(
    int generation, Future<AlarmScheduleOutcome> operation,
  ) async {
    final outcome = await operation;
    if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
    if (outcome != AlarmScheduleOutcome.superseded) {
      final error = outcome == AlarmScheduleOutcome.failed
          ? 'تعذر تحديث منبّه الفجر أو قيام الليل. قد تكون بعض التنبيهات أُلغيت أو لم تُجدول. راجع سماح المنبّهات والإشعارات في إعدادات الجهاز ثم أعد المحاولة.'
          : null;
      if (_schedulingError != error) {
        _schedulingError = error;
        notifyListeners();
      }
    }
    return outcome;
  }

  // 1. Pre-Fajr Wake-Up Alarm Settings
  bool _preFajrEnabled = true;
  int _preFajrMinutesBefore = 25; // Default: 25 mins before Fajr
  String _preFajrToneId = 'adhan_fajr';

  // 2. Qiyam Al-Layl Alarm Settings
  bool _qiyamEnabled = true;
  String _qiyamMode = 'last_third'; // 'last_third', 'before_fajr', 'fixed_time'
  int _qiyamMinutesBeforeFajr = 60;
  int _qiyamFixedHour = 3;
  int _qiyamFixedMinute = 15;
  String _qiyamToneId = 'duaa_sharawi_post_prayer';

  bool get preFajrEnabled => _preFajrEnabled;
  int get preFajrMinutesBefore => _preFajrMinutesBefore;
  String get preFajrToneId => _preFajrToneId;

  bool get qiyamEnabled => _qiyamEnabled;
  String get qiyamMode => _qiyamMode;
  int get qiyamMinutesBeforeFajr => _qiyamMinutesBeforeFajr;
  int get qiyamFixedHour => _qiyamFixedHour;
  int get qiyamFixedMinute => _qiyamFixedMinute;
  String get qiyamToneId => _qiyamToneId;

  static const List<WakeUpAlarmTone> availableTones = [
    WakeUpAlarmTone(
      id: 'adhan_fajr',
      title: 'أذان الفجر (الصلاة خير من النوم - مكة)',
      subtitle: 'نداء الفجر الخاشع من المسجد الحرام بمكة المكرمة',
      trackId: 'adhan_fajr',
      rawSoundName: 'adhan_fajr',
    ),
    WakeUpAlarmTone(
      id: 'adhan_cairo_refaat',
      title: 'أذان الفجر المصري — الشيخ محمد رفعت',
      subtitle: 'نداء الفجر الأصيل من تراث إذاعة القرآن الكريم بالقاهرة',
      trackId: 'adhan_cairo_refaat',
      rawSoundName: 'adhan_cairo',
    ),
    WakeUpAlarmTone(
      id: 'adhan_hussary',
      title: 'نداء الفجر — الشيخ محمود خليل الحصري',
      subtitle: 'أداء هادئ ومتقن بمقام البيات يوقظ القلب بسكينة',
      trackId: 'adhan_hussary',
      rawSoundName: 'adhan_hussary',
    ),
    WakeUpAlarmTone(
      id: 'adhan_madinah',
      title: 'أذان المسجد النبوي الشريف الهادئ',
      subtitle: 'روحانية المدينة المنورة للاستيقاظ الهادئ بدون فزع',
      trackId: 'adhan_madinah',
      rawSoundName: 'adhan_madinah',
    ),
    WakeUpAlarmTone(
      id: 'duaa_sharawi_post_prayer',
      title: 'مناجاة ودعاء الشيخ محمد متولي الشعراوي',
      subtitle: 'ابتهال ودعاء بصوت إمام الدعاة يبعث الهمة لقيام الليل والفجر',
      trackId: 'duaa_sharawi_post_prayer',
      rawSoundName: 'duaa_sharawi_post_prayer',
    ),
    WakeUpAlarmTone(
      id: 'approaching_fajr',
      title: 'التنبيه الصوتي: «اقتربت صلاة الفجر فاستعد»',
      subtitle: 'رسالة صوتية واضحة لتنبيهك باقتراب الفجر والوضوء',
      trackId: 'adhan_fajr',
      rawSoundName: 'approaching_fajr',
    ),
    WakeUpAlarmTone(
      id: 'takbeerat',
      title: 'نغمة تكبيرات الإحرام والفجر السريعة',
      subtitle: 'نغمة قصيرة ومبهجة للاستيقاظ السريع',
      trackId: 'takbeerat',
      rawSoundName: 'takbeerat',
    ),
  ];

  WakeUpAlarmTone getToneById(String id) {
    return availableTones.firstWhere(
      (t) => t.id == id,
      orElse: () => availableTones.first,
    );
  }

  Future<void> init({bool forceReload = false}) async {
    if (_initialized && !forceReload) return;
    if (forceReload) _initialized = false;
    await prepareForScheduling();
    await scheduleAlarms();
    notifyListeners();
  }

  /// Saved choices only, no plugin initialization or alarm mutation.
  Future<void> prepareForScheduling() async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    _preFajrEnabled = prefs.getBool('wake_pre_fajr_enabled') ?? true;
    _preFajrMinutesBefore = prefs.getInt('wake_pre_fajr_minutes') ?? 25;
    _preFajrToneId = prefs.getString('wake_pre_fajr_tone') ?? 'adhan_fajr';

    _qiyamEnabled = prefs.getBool('wake_qiyam_enabled') ?? true;
    _qiyamMode = prefs.getString('wake_qiyam_mode') ?? 'last_third';
    _qiyamMinutesBeforeFajr = prefs.getInt('wake_qiyam_minutes_before') ?? 60;
    _loadFixedTime(prefs);
    _qiyamToneId =
        prefs.getString('wake_qiyam_tone') ?? 'duaa_sharawi_post_prayer';

    _initialized = true;
  }

  bool get isQiyamFixedClock =>
      _qiyamMode != 'last_third' && _qiyamMode != 'before_fajr';

  /// An explicit multi-day horizon is authoritative. Never fabricate another
  /// calendar day after it is exhausted, or repeat today's clock time.
  DateTime? _nextHorizonFajrOffset(
    PrayerData data,
    DateTime now,
    int minutesBefore,
  ) {
    DateTime? next;
    for (final prayer in data.notificationPrayers!) {
      if (!prayer.name.contains('الفجر')) continue;
      final candidate = prayer.time.subtract(Duration(minutes: minutesBefore));
      if (candidate.isAfter(now) &&
          (next == null || candidate.isBefore(next))) {
        next = candidate;
      }
    }
    return next;
  }

  /// Calculates the next Fajr DateTime from verified GPS PrayerService data.
  /// Returns null when location is UNKNOWN instead of fabricating 04:45 AM.
  DateTime? getNextFajrTime([PrayerData? data]) {
    final now = DateTime.now();
    final prayerData = data ?? PrayerService.instance.currentData;
    if (prayerData == null || prayerData.prayers.isEmpty) {
      return null;
    }
    if (prayerData.notificationPrayers != null) {
      return _nextHorizonFajrOffset(prayerData, now, 0);
    }
    final fajr = prayerData.prayers.firstWhere(
      (p) => p.name.contains('الفجر'),
      orElse: () => prayerData.prayers.first,
    );
    if (fajr.time.isAfter(now)) {
      return fajr.time;
    }
    return fajr.time.add(const Duration(days: 1));
  }

  /// Calculates the exact Pre-Fajr Wake-Up Alarm DateTime (null if location UNKNOWN)
  DateTime? getNextPreFajrWakeTime([PrayerData? data]) {
    final now = DateTime.now();
    final prayerData = data ?? PrayerService.instance.currentData;
    if (prayerData?.notificationPrayers != null) {
      return _nextHorizonFajrOffset(prayerData!, now, _preFajrMinutesBefore);
    }
    final fajr = getNextFajrTime(data);
    if (fajr == null) return null;
    final candidate = fajr.subtract(Duration(minutes: _preFajrMinutesBefore));
    if (candidate.isAfter(now)) {
      return candidate;
    }
    return candidate.add(const Duration(days: 1));
  }

  /// Selects only nights with an actual sunset and a following Fajr less than
  /// 24 hours later. A passed last-third start does not invent tomorrow's time.
  static DateTime? nextLastThirdForHorizon(
    Iterable<PrayerInfo> prayers,
    DateTime now, {
    DateTime? previousMaghrib,
  }) {
    final sunsets = <DateTime>[
      if (previousMaghrib != null) previousMaghrib,
      ...prayers.where((p) => p.name.contains('المغرب')).map((p) => p.time),
    ];
    DateTime? next;
    for (final fajr in prayers.where((p) => p.name.contains('الفجر'))) {
      DateTime? sunset;
      for (final candidate in sunsets) {
        if (candidate.isBefore(fajr.time) &&
            (sunset == null || candidate.isAfter(sunset))) {
          sunset = candidate;
        }
      }
      if (sunset == null) continue;
      final night = fajr.time.difference(sunset);
      if (night >= const Duration(days: 1)) continue;
      final start = sunset.add(Duration(minutes: (night.inMinutes * 2 / 3).round()));
      if (start.isAfter(now) && (next == null || start.isBefore(next))) next = start;
    }
    return next;
  }

  /// Calculates the astronomical start of the Last Third of the Night (الثلث الأخير من الليل).
  /// Returns null when location is UNKNOWN instead of fabricating 18:00/04:45.
  DateTime? getLastThirdOfNightStart([PrayerData? data]) {
    final now = DateTime.now();
    final prayerData = data ?? PrayerService.instance.currentData;
    if (prayerData?.notificationPrayers != null) {
      return nextLastThirdForHorizon(
        prayerData!.notificationPrayers!, now,
        previousMaghrib: prayerData.previousMaghribTime,
      );
    }
    final fajrTime = getNextFajrTime(data);
    if (prayerData == null || prayerData.prayers.isEmpty || fajrTime == null) {
      return null;
    }

    final maghrib = prayerData.prayers.firstWhere(
      (p) => p.name.contains('المغرب'),
      orElse: () => prayerData.prayers.last,
    );
    final maghribTime = DateTime(
      fajrTime.year,
      fajrTime.month,
      fajrTime.day,
      maghrib.time.hour,
      maghrib.time.minute,
    ).subtract(const Duration(days: 1));

    final nightDurationMinutes = fajrTime.difference(maghribTime).inMinutes;
    final twoThirdsMinutes = (nightDurationMinutes * 2 / 3).round();
    final lastThirdStart = maghribTime.add(Duration(minutes: twoThirdsMinutes));
    if (lastThirdStart.isAfter(now)) {
      return lastThirdStart;
    }
    return lastThirdStart.add(const Duration(days: 1));
  }

  /// Calculates the next Qiyam Al-Layl Wake-Up Alarm DateTime based on selected mode.
  /// Fixed-clock mode works without GPS; astronomical modes return null when location is UNKNOWN.
  DateTime? getNextQiyamWakeTime([PrayerData? data]) {
    final now = DateTime.now();
    if (_qiyamMode == 'last_third') {
      return getLastThirdOfNightStart(data);
    } else if (_qiyamMode == 'before_fajr') {
      final prayerData = data ?? PrayerService.instance.currentData;
      if (prayerData?.notificationPrayers != null) {
        return _nextHorizonFajrOffset(
            prayerData!, now, _qiyamMinutesBeforeFajr);
      }
      final fajr = getNextFajrTime(data);
      if (fajr == null) return null;
      final candidate =
          fajr.subtract(Duration(minutes: _qiyamMinutesBeforeFajr));
      return candidate.isAfter(now)
          ? candidate
          : candidate.add(const Duration(days: 1));
    } else {
      final candidate = DateTime(
        now.year,
        now.month,
        now.day,
        _qiyamFixedHour,
        _qiyamFixedMinute,
      );
      return candidate.isAfter(now)
          ? candidate
          : candidate.add(const Duration(days: 1));
    }
  }

  String formatTimeAr(DateTime dt) {
    final hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final period = dt.hour < 12 ? 'صباحاً' : 'مساءً';
    final minStr = dt.minute.toString().padLeft(2, '0');
    return '${hour12.toString().padLeft(2, '0')}:$minStr $period';
  }

  final SerialTaskQueue _preferenceQueue = SerialTaskQueue();
  String? _preferenceError;
  String? get preferenceError => _preferenceError;

  Future<bool> _saveChoice(
    Future<bool> Function(SharedPreferences prefs) write,
    VoidCallback publish, {
    required String key,
    required Object expected,
    required void Function(SharedPreferences) recover,
  }) => _preferenceQueue.run(() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      if (!await write(prefs)) throw StateError('Alarm choice was not saved');
      await prefs.reload();
      if (prefs.get(key) != expected) throw StateError('Alarm choice readback changed');
    } catch (e, stack) {
      AppLogger.warn('FajrQiyamAlarmService._saveChoice', e, stack);
      // The plugin cache is optimistic even when the durable write fails.
      try {
        if (prefs != null) { await prefs.reload(); recover(prefs); }
      } catch (reloadErr, reloadStack) {
        AppLogger.warn('FajrQiyamAlarmService._saveChoice.reload', reloadErr, reloadStack);
        // Do not publish optimistic cache after a failed reload.
      }
      _preferenceError = 'تعذر تأكيد حفظ إعداد المنبّه. قد يكون الاختيار حُفظ دون تحديث التنبيهات. تحقق من الإعداد ثم أعد المحاولة.';
      notifyListeners();
      return false;
    }
    publish();
    _preferenceError = null;
    await scheduleAlarms();
    notifyListeners();
    return true;
  });

  Future<bool> setPreFajrEnabled(bool enabled) {
    final value = enabled;
    return _saveChoice((prefs) => prefs.setBool('wake_pre_fajr_enabled', value),
        () => _preFajrEnabled = value,
        key: 'wake_pre_fajr_enabled', expected: value,
        recover: (prefs) => _preFajrEnabled = prefs.getBool('wake_pre_fajr_enabled') ?? true);
  }

  Future<bool> setPreFajrMinutesBefore(int minutes) {
    final value = minutes.clamp(5, 120);
    return _saveChoice((prefs) => prefs.setInt('wake_pre_fajr_minutes', value),
        () => _preFajrMinutesBefore = value,
        key: 'wake_pre_fajr_minutes', expected: value,
        recover: (prefs) => _preFajrMinutesBefore = prefs.getInt('wake_pre_fajr_minutes') ?? 25);
  }

  Future<bool> setPreFajrTone(String toneId) {
    final value = toneId;
    return _saveChoice((prefs) => prefs.setString('wake_pre_fajr_tone', value),
        () => _preFajrToneId = value,
        key: 'wake_pre_fajr_tone', expected: value,
        recover: (prefs) => _preFajrToneId = prefs.getString('wake_pre_fajr_tone') ?? 'adhan_fajr');
  }

  Future<bool> setQiyamEnabled(bool enabled) {
    final value = enabled;
    return _saveChoice((prefs) => prefs.setBool('wake_qiyam_enabled', value),
        () => _qiyamEnabled = value,
        key: 'wake_qiyam_enabled', expected: value,
        recover: (prefs) => _qiyamEnabled = prefs.getBool('wake_qiyam_enabled') ?? true);
  }

  Future<bool> setQiyamMode(String mode) {
    final value = mode;
    return _saveChoice((prefs) => prefs.setString('wake_qiyam_mode', value),
        () => _qiyamMode = value,
        key: 'wake_qiyam_mode', expected: value,
        recover: (prefs) => _qiyamMode = prefs.getString('wake_qiyam_mode') ?? 'last_third');
  }

  Future<bool> setQiyamMinutesBeforeFajr(int minutes) {
    final value = minutes.clamp(20, 180);
    return _saveChoice((prefs) => prefs.setInt('wake_qiyam_minutes_before', value),
        () => _qiyamMinutesBeforeFajr = value,
        key: 'wake_qiyam_minutes_before', expected: value,
        recover: (prefs) => _qiyamMinutesBeforeFajr = prefs.getInt('wake_qiyam_minutes_before') ?? 60);
  }

  Future<bool> setQiyamTone(String toneId) {
    final value = toneId;
    return _saveChoice((prefs) => prefs.setString('wake_qiyam_tone', value),
        () => _qiyamToneId = value,
        key: 'wake_qiyam_tone', expected: value,
        recover: (prefs) => _qiyamToneId = prefs.getString('wake_qiyam_tone') ?? 'duaa_sharawi_post_prayer');
  }

  // One durable key prevents a new hour being paired with an old minute.
  // Legacy keys remain untouched and are read only until a new time is saved.
  void _loadFixedTime(SharedPreferences prefs) {
    final packed = prefs.get('wake_qiyam_fixed_minutes_v1');
    if (packed is int && packed >= 0 && packed < 24 * 60) {
      _qiyamFixedHour = packed ~/ 60;
      _qiyamFixedMinute = packed % 60;
    } else {
      _qiyamFixedHour = prefs.getInt('wake_qiyam_fixed_hour') ?? 3;
      _qiyamFixedMinute = prefs.getInt('wake_qiyam_fixed_minute') ?? 15;
    }
  }

  Future<bool> setQiyamFixedTime(int hour, int minute) {
    final normalizedHour = hour.clamp(0, 23);
    final normalizedMinute = minute.clamp(0, 59);
    return _saveChoice(
      (prefs) => prefs.setInt('wake_qiyam_fixed_minutes_v1',
          normalizedHour * 60 + normalizedMinute),
      () {
        _qiyamFixedHour = normalizedHour;
        _qiyamFixedMinute = normalizedMinute;
      },
      key: 'wake_qiyam_fixed_minutes_v1',
      expected: normalizedHour * 60 + normalizedMinute,
      recover: _loadFixedTime,
    );
  }

  /// Previews the selected wake-up tone immediately using IslamicAudioService
  Future<void> previewTone(String toneId) async {
    final tone = getToneById(toneId);
    if (toneId == 'approaching_fajr') {
      await IslamicAudioService.instance.stop();
      await IslamicAudioService.instance.playApproachingPrayerAudio('الفجر');
      return;
    }
    await IslamicAudioService.instance.playTrackById(tone.trackId);
  }

  /// Zone-safe serializer for alarm notification mutations so delayed
  /// `scheduleAlarms` calls cannot enqueue derived 880/881 alarms after an
  /// `UNKNOWN` cancellation while preserving fixed-clock Qiyam (881).
  Future<T> _serializeAlarmOp<T>(Future<T> Function() action) async {
    final previous = _activeAlarmOp;
    final currentGate = Completer<void>();
    _activeAlarmOp = currentGate.future;
    if (previous != null) {
      try {
        await previous;
      } catch (e, stack) {
        AppLogger.warn('FajrQiyamAlarmService._serializeAlarmOp', e, stack);
      }
    }
    try {
      return await action();
    } finally {
      if (identical(_activeAlarmOp, currentGate.future)) {
        _activeAlarmOp = null;
      }
      if (!currentGate.isCompleted) {
        currentGate.complete();
      }
    }
  }

  /// Synchronizes alarms when GPS location becomes UNKNOWN or verified:
  /// - When UNKNOWN: cancels derived 880 (Pre-Fajr) and cancels 881 ONLY if
  ///   Qiyam mode is location-derived ('last_third' / 'before_fajr'); preserves
  ///   and ensures fixed-clock Qiyam (881 when mode == 'fixed_time') remains
  ///   scheduled if enabled.
  /// - When verified GPS exists: schedules enabled alarms.
  Future<AlarmScheduleOutcome> syncWithLocationAvailability([PrayerData? data]) async {
    final int generation = ++_alarmScheduleGeneration;
    return _publishScheduleResult(generation, _serializeAlarmOp<AlarmScheduleOutcome>(() async {
      if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
      try {
        if (!_initialized) {
          final prefs = await SharedPreferences.getInstance();
          if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
          _preFajrEnabled = prefs.getBool('wake_pre_fajr_enabled') ?? true;
          _preFajrMinutesBefore = prefs.getInt('wake_pre_fajr_minutes') ?? 25;
          _preFajrToneId =
              prefs.getString('wake_pre_fajr_tone') ?? 'adhan_fajr';
          _qiyamEnabled = prefs.getBool('wake_qiyam_enabled') ?? true;
          _qiyamMode = prefs.getString('wake_qiyam_mode') ?? 'last_third';
          _qiyamMinutesBeforeFajr =
              prefs.getInt('wake_qiyam_minutes_before') ?? 60;
          _loadFixedTime(prefs);
          _qiyamToneId =
              prefs.getString('wake_qiyam_tone') ?? 'duaa_sharawi_post_prayer';
        }

        final effectiveData = data ?? PrayerService.instance.currentData;
        if (effectiveData == null || effectiveData.prayers.isEmpty) {
          if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
          await _notifications.cancel(preFajrAlarmNotificationId);
          if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
          if (!isQiyamFixedClock) {
            await _notifications.cancel(qiyamAlarmNotificationId);
          } else if (_qiyamEnabled) {
            return await _scheduleQiyamAlarmLocked(generation, null);
          } else {
            await _notifications.cancel(qiyamAlarmNotificationId);
          }
          return generation == _alarmScheduleGeneration
              ? AlarmScheduleOutcome.applied : AlarmScheduleOutcome.superseded;
        }

        return await _scheduleAlarmsLocked(generation, effectiveData);
      } catch (e) {
        debugPrint('FajrQiyamAlarmService sync error: $e');
        return AlarmScheduleOutcome.failed;
      }
    }));
  }

  /// Schedules the actual OS alarm notifications for Pre-Fajr (880) and Qiyam (881)
  Future<AlarmScheduleOutcome> scheduleAlarms([PrayerData? data]) async {
    final int generation = ++_alarmScheduleGeneration;
    return _publishScheduleResult(generation, _serializeAlarmOp<AlarmScheduleOutcome>(() async {
      return _scheduleAlarmsLocked(generation, data);
    }));
  }

  Future<AlarmScheduleOutcome> _scheduleQiyamAlarmLocked(
    int generation, [
    PrayerData? data,
  ]) async {
    if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
    try {
      tz_data.initializeTimeZones();
    } catch (e, stack) {
      AppLogger.warn('FajrQiyamAlarmService._scheduleQiyamAlarmLocked.initTimeZones', e, stack);
    }
    final qiyamTime = _qiyamEnabled ? getNextQiyamWakeTime(data) : null;
    if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
    if (qiyamTime == null) return AlarmScheduleOutcome.applied;

    final tzQiyam = tz.TZDateTime.from(qiyamTime, tz.local);
    final tone = getToneById(_qiyamToneId);

    final androidDetails = AndroidNotificationDetails(
      'qiyam_wakeup_alarm_${tone.rawSoundName}',
      'منبه قيام الليل والتهجد الذكي',
      channelDescription: 'منبه صوتي لإيقاظك لقيام الليل والثلث الأخير',
      importance: Importance.max,
      priority: Priority.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound(tone.rawSoundName),
      enableVibration: true,
      fullScreenIntent: true,
      category: AndroidNotificationCategory.alarm,
    );

    if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
    await _notifications.zonedSchedule(
      qiyamAlarmNotificationId,
      'منبّه قيام الليل والثلث الأخير 🌙',
      'حان وقت الخلوة بالله في الثلث الأخير من الليل — وقت النزول الإلهي واستجابة الدعاء',
      tzQiyam,
      NotificationDetails(android: androidDetails),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      payload: 'type=adhan&prayer=الفجر',
    );
    return generation == _alarmScheduleGeneration
        ? AlarmScheduleOutcome.applied : AlarmScheduleOutcome.superseded;
  }

  Future<AlarmScheduleOutcome> _scheduleAlarmsLocked(
    int generation, [
    PrayerData? data,
  ]) async {
    if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
    try {
      try {
        tz_data.initializeTimeZones();
      } catch (e, stack) {
        AppLogger.warn('FajrQiyamAlarmService._scheduleAlarmsLocked.initTimeZones', e, stack);
      }
      // Cancel previous ID 880 (Pre-Fajr) and ID 881 (Qiyam) before rescheduling
      await _notifications.cancel(preFajrAlarmNotificationId);
      if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
      await _notifications.cancel(qiyamAlarmNotificationId);
      if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;

      final preFajrWake = _preFajrEnabled ? getNextPreFajrWakeTime(data) : null;
      if (preFajrWake != null) {
        final tzWake = tz.TZDateTime.from(preFajrWake, tz.local);
        final tone = getToneById(_preFajrToneId);

        final androidDetails = AndroidNotificationDetails(
          'fajr_wakeup_alarm_${tone.rawSoundName}',
          'منبه الاستيقاظ والاستعداد لصلاة الفجر',
          channelDescription:
              'منبه صوتي لإيقاظك قبل أذان الفجر بالوقت والنغمة المحددين',
          importance: Importance.max,
          priority: Priority.max,
          playSound: true,
          sound: RawResourceAndroidNotificationSound(tone.rawSoundName),
          enableVibration: true,
          fullScreenIntent: true,
          category: AndroidNotificationCategory.alarm,
        );

        if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
        await _notifications.zonedSchedule(
          preFajrAlarmNotificationId,
          'منبّه الاستعداد لصلاة الفجر 🌅 (باقي $_preFajrMinutesBefore دقيقة)',
          'قم فتوضأ واستعد لصلاة الفجر — «ركعتا الفجر خير من الدنيا وما فيها» (${tone.title})',
          tzWake,
          NotificationDetails(android: androidDetails),
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          payload: 'type=adhan&prayer=الفجر',
        );
        if (generation != _alarmScheduleGeneration) return AlarmScheduleOutcome.superseded;
      }

      return await _scheduleQiyamAlarmLocked(generation, data);
    } catch (e) {
      debugPrint('FajrQiyamAlarmService schedule error: $e');
      return AlarmScheduleOutcome.failed;
    }
  }

  /// Fires an immediate test of the Pre-Fajr or Qiyam alarm with audio & notification
  Future<void> triggerImmediateTestAlarm({required bool isQiyam}) async {
    final toneId = isQiyam ? _qiyamToneId : _preFajrToneId;
    await previewTone(toneId);
    try {
      final tone = getToneById(toneId);
      final androidDetails = AndroidNotificationDetails(
        'test_wakeup_alarm_${tone.rawSoundName}',
        isQiyam ? 'تجربة منبه قيام الليل' : 'تجربة منبه الاستعداد للفجر',
        importance: Importance.max,
        priority: Priority.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound(tone.rawSoundName),
        enableVibration: true,
        fullScreenIntent: true,
        category: AndroidNotificationCategory.alarm,
      );
      await _notifications.show(
        isQiyam ? 883 : 882,
        isQiyam
            ? 'تجربة منبّه قيام الليل والثلث الأخير 🌙'
            : 'تجربة منبّه الاستعداد لصلاة الفجر 🌅 (قبل الفجر بـ $_preFajrMinutesBefore د)',
        'النغمة المختارة: ${tone.title}',
        NotificationDetails(android: androidDetails),
      );
    } catch (e, stack) {
      AppLogger.warn('FajrQiyamAlarmService.previewTone', e, stack);
    }
  }

  Map<String, dynamic> exportData() => {
        'pre_fajr_enabled': _preFajrEnabled,
        'pre_fajr_minutes': _preFajrMinutesBefore,
        'pre_fajr_tone': _preFajrToneId,
        'qiyam_enabled': _qiyamEnabled,
        'qiyam_mode': _qiyamMode,
        'qiyam_minutes_before': _qiyamMinutesBeforeFajr,
        'qiyam_fixed_hour': _qiyamFixedHour,
        'qiyam_fixed_minute': _qiyamFixedMinute,
        'qiyam_tone': _qiyamToneId,
      };

  Future<void> importData(Map<String, dynamic> data) async {
    if (data['pre_fajr_enabled'] is bool) {
      if (!await setPreFajrEnabled(data['pre_fajr_enabled'] as bool)) throw StateError('Alarm preference restore failed');
    }
    if (data['pre_fajr_minutes'] is int) {
      if (!await setPreFajrMinutesBefore(data['pre_fajr_minutes'] as int)) throw StateError('Alarm preference restore failed');
    }
    if (data['pre_fajr_tone'] is String) {
      if (!await setPreFajrTone(data['pre_fajr_tone'] as String)) throw StateError('Alarm preference restore failed');
    }
    if (data['qiyam_enabled'] is bool) {
      if (!await setQiyamEnabled(data['qiyam_enabled'] as bool)) throw StateError('Alarm preference restore failed');
    }
    if (data['qiyam_mode'] is String) {
      if (!await setQiyamMode(data['qiyam_mode'] as String)) throw StateError('Alarm preference restore failed');
    }
    if (data['qiyam_minutes_before'] is int) {
      if (!await setQiyamMinutesBeforeFajr(data['qiyam_minutes_before'] as int)) throw StateError('Alarm preference restore failed');
    }
    if (data['qiyam_fixed_hour'] is int && data['qiyam_fixed_minute'] is int) {
      if (!await setQiyamFixedTime(
        data['qiyam_fixed_hour'] as int,
        data['qiyam_fixed_minute'] as int,
      )) {
        throw StateError('Alarm fixed time restore failed');
      }
    }
    if (data['qiyam_tone'] is String) {
      if (!await setQiyamTone(data['qiyam_tone'] as String)) throw StateError('Alarm preference restore failed');
    }
  }
}
