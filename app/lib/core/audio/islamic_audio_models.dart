/// Pure immutable audio types, shared without initializing playback services.
enum IslamicAudioType {
  adhan,
  iqamah,
  adhkar,
  tasbih,
  quran,
  story,
  lesson,
}

enum PlaybackLoopMode {
  off,
  all,
  single,
}

enum AudioClarityPreset {
  studioHd('studio_hd', 'استوديو فائق النقاء (HD Master)', 1.0),
  mosqueEcho('mosque_echo', 'رحاب الحرم والمسجد (خاشع)', 1.0),
  warmVoice('warm_voice', 'صوت دافئ رخيم (للقراء والابتهالات)', 1.0),
  clearSpeech('clear_speech', 'تعزيز وضوح الصوت (للدروس والأدعية)', 1.0);

  final String id;
  final String labelAr;
  final double volumeGain;
  const AudioClarityPreset(this.id, this.labelAr, this.volumeGain);

  static AudioClarityPreset fromId(String id) {
    return AudioClarityPreset.values.firstWhere(
      (e) => e.id == id,
      orElse: () => AudioClarityPreset.studioHd,
    );
  }
}

/// Asset paths kept in the catalog for metadata but deliberately not shipped
/// inside the APK. These recordings are downloaded on demand and cached on
/// the device, so they still play offline once downloaded.
const Set<String> downloadOnlyAudioAssets = <String>{
  'assets/audio/adhan_makkah.mp3',
  'assets/audio/adhan_madinah.mp3',
  'assets/audio/adhan_aqsa.mp3',
  'assets/audio/adhan_cairo_refaat.mp3',
  'assets/audio/adhan_hussary.mp3',
  'assets/audio/adhan_fajr.mp3',
  'assets/audio/adhkar_evening_full.mp3',
  'assets/audio/adhkar_morning_full.mp3',
  'assets/audio/adhkar_sleep_full.mp3',
};

class IslamicAudioTrack {
  final String id;
  final String title;
  final String subtitle;
  final IslamicAudioType type;
  final String? assetPath;
  final String? remoteUrl;
  final List<String> fallbackUrls;
  final String durationFormatted;
  final String? rawNotificationSound;
  final String quality;
  final int? fileSizeBytes;
  final String? categoryAr;
  final String? muezzinName;
  final String? imageUrl;
  final int? surahNumber;
  final String? reciterId;
  /// Source metadata, not certification of recording identity or reuse rights.
  final String? sourceUrl;
  final String? sourceRevision;
  final List<String> sourceFileNames;
  /// Git blob digest of the pinned remote bytes, when supplied by the source.
  final String? remoteGitBlobSha1;

  const IslamicAudioTrack({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.type,
    this.assetPath,
    this.remoteUrl,
    this.fallbackUrls = const [],
    required this.durationFormatted,
    this.rawNotificationSound,
    this.quality = 'عالي النقاء HD',
    this.fileSizeBytes,
    this.categoryAr,
    this.muezzinName,
    this.imageUrl,
    this.surahNumber,
    this.reciterId,
    this.sourceUrl,
    this.sourceRevision,
    this.sourceFileNames = const [],
    this.remoteGitBlobSha1,
  });

  bool get isBundled => assetPath != null;

  /// True only when the recording is actually packaged inside the APK.
  bool get isShippedInApk =>
      assetPath != null && !downloadOnlyAudioAssets.contains(assetPath);
}
