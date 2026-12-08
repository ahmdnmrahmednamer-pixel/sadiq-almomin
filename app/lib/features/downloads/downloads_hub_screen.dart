import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/services/audio_download_service.dart';
import '../../core/services/islamic_audio_service.dart';
import '../../core/services/settings_service.dart';
import '../../core/services/stories_service.dart';
import '../../core/theme/app_theme.dart';

/// Downloads tab: a single spoken summary followed by four destinations,
/// one per media kind (Quran recitations, adhkar with duas, prophet stories,
/// adhan recordings).
///
/// Every destination is a plain button with an explicit label and count so a
/// screen reader announces what the page holds before the user opens it.
class DownloadsHubScreen extends StatelessWidget {
  const DownloadsHubScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Directionality(
      textDirection: SettingsService.instance.textDirection,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(20) * 2 + 24,
          title: const Text(
            'التنزيلات',
            softWrap: true,
            maxLines: 2,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
          ),
          centerTitle: true,
        ),
        body: AnimatedBuilder(
          animation: Listenable.merge([
            AudioDownloadService.instance,
            StoriesService.instance,
            IslamicAudioService.instance,
          ]),
          builder: (context, _) {
            final quranDownloads =
                AudioDownloadService.instance.getDownloadedSurahsList();
            final storyDownloads = StoriesService.instance.getDownloadedStories();
            final tracks = IslamicAudioService.instance.getDownloadedTracks();
            final adhanCount =
                tracks.where((t) => t.type == IslamicAudioType.adhan).length;
            final adhkarCount =
                tracks.where((t) => t.type != IslamicAudioType.adhan).length;
            final totalBytes = AudioDownloadService.instance
                    .totalStorageUsedBytes +
                StoriesService.instance.totalDownloadedStoriesBytes +
                IslamicAudioService.instance.totalDownloadedBytes;

            return ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              children: [
                _SummaryCard(
                  totalBytes: totalBytes,
                  totalFiles: quranDownloads.length +
                      storyDownloads.length +
                      tracks.length,
                  isDark: isDark,
                ),
                const SizedBox(height: 18),
                _SectionButton(
                  title: 'القرآن',
                  subtitle: 'تلاوات السور المحملة للاستماع دون إنترنت',
                  count: quranDownloads.length,
                  unit: 'سورة',
                  icon: Icons.menu_book_rounded,
                  route: '/downloads-quran',
                ),
                const SizedBox(height: 12),
                _SectionButton(
                  title: 'الأذكار والأدعية',
                  subtitle: 'الأذكار والأدعية المحملة، صفحة واحدة',
                  count: adhkarCount,
                  unit: 'ذكر',
                  icon: Icons.fingerprint_rounded,
                  route: '/downloads-adhkar',
                ),
                const SizedBox(height: 12),
                _SectionButton(
                  title: 'القصص',
                  subtitle: 'قصص الأنبياء الصوتية المحملة',
                  count: storyDownloads.length,
                  unit: 'قصة',
                  icon: Icons.auto_stories_rounded,
                  route: '/downloads-stories',
                ),
                const SizedBox(height: 12),
                _SectionButton(
                  title: 'الأذان',
                  subtitle: 'تسجيلات الأذان المحملة على الجهاز',
                  count: adhanCount,
                  unit: 'تسجيل',
                  icon: Icons.campaign_rounded,
                  route: '/downloads-adhan',
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.totalBytes,
    required this.totalFiles,
    required this.isDark,
  });

  final int totalBytes;
  final int totalFiles;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final spoken = totalFiles == 0
        ? 'لا يوجد أي ملف محمّل على الجهاز.'
        : 'على الجهاز $totalFiles ملف، بحجم ${formatDownloadSize(totalBytes)}.';
    return Semantics(
      container: true,
      label: 'ملخص التنزيلات. $spoken',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isDark
              ? Colors.white.withValues(alpha: 0.04)
              : AppColors.primaryGreen.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: AppColors.primaryGreen.withValues(alpha: 0.25),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'ملخص التنزيلات',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 8),
            Text(
              spoken,
              style: const TextStyle(fontSize: 15, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionButton extends StatelessWidget {
  const _SectionButton({
    required this.title,
    required this.subtitle,
    required this.count,
    required this.unit,
    required this.icon,
    required this.route,
  });

  final String title;
  final String subtitle;
  final int count;
  final String unit;
  final IconData icon;
  final String route;

  @override
  Widget build(BuildContext context) {
    final countText = count == 0 ? 'لا يوجد محمّل' : '$count $unit';
    return Semantics(
      button: true,
      label: '$title. $subtitle. $countText.',
      excludeSemantics: true,
      child: Material(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => context.push(route),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 26, color: AppColors.primaryGreen),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: const TextStyle(fontSize: 13, height: 1.4),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        countText,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_left_rounded, size: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Formats a byte count the way the downloads screens speak it.
String formatDownloadSize(int bytes) {
  if (bytes <= 0) return 'صفر';
  const units = ['بايت', 'كيلوبايت', 'ميجابايت', 'جيجابايت'];
  double value = bytes.toDouble();
  int unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final rounded = value >= 100 ? value.round().toString() : value.toStringAsFixed(1);
  return '$rounded ${units[unit]}';
}
