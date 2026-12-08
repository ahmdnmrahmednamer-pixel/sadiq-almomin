import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/services/settings_service.dart';
import '../../core/theme/app_theme.dart';
import '../../features/settings/widgets/settings_about_modal.dart';

class _DrawerItemData {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final String categoryKey;
  final String semanticLabel;
  final VoidCallback onTap;
  final List<String> keywords;

  const _DrawerItemData({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.categoryKey,
    required this.semanticLabel,
    required this.onTap,
    this.keywords = const [],
  });
}

/// القائمة الجانبية الإيمانية الشاملة والذكية (Navigation Menu)
/// تدعم البحث اللحظي، والتنقل المنظم بين الأقسام، والفهرسة الكاملة
class AppNavigationDrawer extends StatefulWidget {
  const AppNavigationDrawer({super.key});

  @override
  State<AppNavigationDrawer> createState() => _AppNavigationDrawerState();
}

class _AppNavigationDrawerState extends State<AppNavigationDrawer> {
  List<_DrawerItemData> _buildAllItems(BuildContext context) {
    return [
      _DrawerItemData(
        title: 'الإعدادات',
        subtitle: 'تهيئة الخشوع وإعدادات التطبيق، المظهر، وأوقات الأذكار',
        semanticLabel: 'الإعدادات',
        icon: Icons.settings_suggest_rounded,
        color: const Color(0xFFB8893A),
        categoryKey: 'settings',
        keywords: ['إعدادات', 'مظهر', 'ثيم', 'خط', 'تخصيص'],
        onTap: () {
          Navigator.pop(context);
          context.push('/settings');
        },
      ),
      _DrawerItemData(
        title: 'عن التطبيق',
        subtitle: 'رؤية مشروع صديق المؤمن، الوقفية، ورسالة التطبيق',
        semanticLabel: 'عن التطبيق',
        icon: Icons.info_outline_rounded,
        color: AppColors.primaryGreen,
        categoryKey: 'settings',
        keywords: ['عن التطبيق', 'معلومات', 'إصدار', 'وقف'],
        onTap: () {
          Navigator.pop(context);
          showSettingsAboutModal(context);
        },
      ),
      _DrawerItemData(
        title: 'عن المطور',
        subtitle: 'أحمد إبراهيم، كود المشروع المفتوح، ورابط GitHub',
        semanticLabel: 'عن المطور',
        icon: Icons.person_rounded,
        color: const Color(0xFF1B6B4E),
        categoryKey: 'settings',
        keywords: ['عن المطور', 'مطور', 'أحمد إبراهيم', 'github'],
        onTap: () {
          Navigator.pop(context);
          context.push('/about-developer');
        },
      ),
      _DrawerItemData(
        title: 'تواصل مع المطور',
        subtitle: 'إرسال اقتراح، ملاحظة، والتواصل والمقترحات بريدياً',
        semanticLabel: 'تواصل مع المطور',
        icon: Icons.mail_outline_rounded,
        color: const Color(0xFF25739B),
        categoryKey: 'settings',
        keywords: ['تواصل مع المطور', 'تواصل', 'مقترحات', 'دعم'],
        onTap: () {
          Navigator.pop(context);
          context.push('/support');
        },
      ),
    ];
  }


  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return AnimatedBuilder(
      animation: SettingsService.instance,
      builder: (context, _) {
        final s = SettingsService.instance;
        final allItems = _buildAllItems(context);

        final filteredItems = allItems;
        }).toList();

        return Semantics(
          label: 'open navigation menu',
          container: true,
          child: Drawer(
            child: Directionality(
              textDirection: s.textDirection,
              child: Material(
                color: theme.colorScheme.surface,
                child: SafeArea(
                  bottom: true,
                  top: false,
                  child: Column(
                    children: [
                      // 1. Serene Header with Tribute Banner
                      Semantics(
                        label: 'open navigation menu header',
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(18, 44, 18, 14),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: isDark
                                  ? [AppColors.emerald900, AppColors.night900]
                                  : [
                                      AppColors.emerald700,
                                      AppColors.emerald900
                                    ],
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: AppColors.accentGold
                                          .withValues(alpha: 0.18),
                                      border: Border.all(
                                          color: AppColors.accentGold,
                                          width: 2),
                                    ),
                                    child: const Icon(
                                      Icons.mosque_rounded,
                                      color: AppColors.accentGold,
                                      size: 26,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          context.tr('app_name'),
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 22,
                                            fontWeight: FontWeight.w900,
                                            fontFamily: 'Amiri',
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          context.tr('app_subtitle'),
                                          style: const TextStyle(
                                            color: AppColors.softGold,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              // Memorial Tribute Banner
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 7),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.25),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: AppColors.accentGold
                                          .withValues(alpha: 0.35)),
                                ),
                                child: const Row(
                                  children: [
                                    Icon(Icons.volunteer_activism_rounded,
                                        color: AppColors.accentGold, size: 15),
                                    SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'الدعاء للمرحوم مؤمن إبراهيم رحمه الله — صدقة جارية',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      const Divider(height: 12),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 6, 18, 2),
                        child: Semantics(
                          header: true,
                          child: Text(
                            'مزيد من الاختيارات',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                              color: isDark
                                  ? Colors.white
                                  : AppColors.emerald900,
                            ),
                          ),
                        ),
                      ),

                      // 4. Navigation Items List
                      Expanded(
                        child: filteredItems.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24.0),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.search_off_rounded,
                                          size: 40, color: Colors.grey),
                                      const SizedBox(height: 10),
                                      const Text(
                                        'لم نعثر على قسم مطابق لكلمات البحث',
                                        style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13),
                                      ),
                                      const SizedBox(height: 6),
                                      TextButton.icon(
                                        icon: const Icon(
                                            Icons.grid_view_rounded,
                                            size: 16),
                                        label: const Text(
                                            'فتح الدليل الشامل (٥٨ شاشة)'),
                                        onPressed: () {
                                          Navigator.pop(context);
                                          context.push('/app-screen-directory');
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : ListView.builder(
                                physics: const BouncingScrollPhysics(),
                                padding: const EdgeInsets.symmetric(
                                    vertical: 4, horizontal: 10),
                                itemCount: filteredItems.length,
                                itemBuilder: (context, index) {
                                  final item = filteredItems[index];
                                  return _buildDrawerTile(
                                    context: context,
                                    icon: item.icon,
                                    title: item.title,
                                    subtitle: item.subtitle,
                                    semanticLabel: item.semanticLabel,
                                    color: item.color,
                                    onTap: item.onTap,
                                  );
                                },
                              ),
                      ),

                      // 5. Clean Footer
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          border: Border(
                              top: BorderSide(
                                  color: theme.colorScheme.outlineVariant)),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Flexible(
                              child: Text(
                                'إصدار رسمي v1.3.0',
                                style:
                                    TextStyle(color: Colors.grey, fontSize: 11),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.favorite,
                                    color: AppColors.accentGold, size: 14),
                                const SizedBox(width: 4),
                                Text(
                                  'لوجه الله تعالى',
                                  style: TextStyle(
                                    color: isDark
                                        ? AppColors.accentGold
                                        : AppColors.primaryGreen,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }


  Widget _buildDrawerTile({
    required BuildContext context,
    required IconData icon,
    required String title,
    required String subtitle,
    required String semanticLabel,
    required Color color,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Semantics(
      label: semanticLabel,
      button: true,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: isDark
              ? theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.35)
              : theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.4),
          border: Border.all(
            color: color.withValues(alpha: 0.2),
            width: 1.2,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: ListTile(
            dense: false,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: color.withValues(alpha: 0.35)),
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            title: Text(
              title,
              style:
                  const TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5),
            ),
            trailing: const Icon(Icons.arrow_forward_ios_rounded,
                size: 14, color: Colors.grey),
            onTap: onTap,
          ),
        ),
      ),
    );
  }
}
