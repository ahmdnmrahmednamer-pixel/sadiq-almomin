import 'package:flutter/foundation.dart';

import '../audio/islamic_audio_models.dart';
import '../models/prophet_story.dart';
import 'audio_download_service.dart';
import 'islamic_audio_service.dart';
import 'stories_service.dart';

/// مصدر بيانات واحد لكل ما هو محمّل على الجهاز.
///
/// سبب وجوده: صفحة التنزيلات وشاشة إدارة التنزيلات كانت كل واحدة بتحسب
/// الأعداد والمساحة بنفسها من ثلاث خدمات، فكان ممكن يختلف الرقم بينهم.
/// دلوقتي الاتنين بيقروا من هنا، فأي رقم في الصفحتين مصدره واحد.
class DownloadsLibrary extends ChangeNotifier {
  DownloadsLibrary();

  static final DownloadsLibrary instance = DownloadsLibrary();

  /// الخدمات الثلاث التي تُغذّي المصدر الواحد.
  Listenable get source => Listenable.merge([
        AudioDownloadService.instance,
        StoriesService.instance,
        IslamicAudioService.instance,
      ]);

  /// يهيّئ الخدمات الثلاث مرة واحدة قبل القراءة.
  Future<void> init() async {
    await AudioDownloadService.instance.init();
    await StoriesService.instance.init();
    await IslamicAudioService.instance.init();
  }

  List<DownloadedSurahInfo> get quranSurahs =>
      AudioDownloadService.instance.getDownloadedSurahsList();

  List<ProphetAudioStory> get stories =>
      StoriesService.instance.getDownloadedStories();

  List<IslamicAudioTrack> get tracks =>
      IslamicAudioService.instance.getDownloadedTracks();

  List<IslamicAudioTrack> get adhanTracks =>
      tracks.where((track) => track.type == IslamicAudioType.adhan).toList();

  List<IslamicAudioTrack> get adhkarTracks =>
      tracks.where((track) => track.type != IslamicAudioType.adhan).toList();

  int get totalFiles => quranSurahs.length + stories.length + tracks.length;

  int get totalBytes =>
      AudioDownloadService.instance.totalStorageUsedBytes +
      StoriesService.instance.totalDownloadedStoriesBytes +
      IslamicAudioService.instance.totalDownloadedBytes;
}
