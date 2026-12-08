import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:almomin/core/services/settings_service.dart';
import 'package:almomin/core/services/prayer_service.dart';
import 'package:almomin/features/home/home_screen.dart';
import 'package:almomin/features/home/widgets/home_quick_sections_grid.dart';
import 'package:almomin/app/widgets/app_navigation_drawer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'has_completed_onboarding': true,
    });
    await SettingsService.instance.init();
  });

  tearDown(() {
    PrayerService.instance.stopLiveTicker();
  });

  group('Navigation Architecture & Organization Tests', () {
    testWidgets('HomeScreen renders cleaned HomeQuickSectionsGrid without directory clutter', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(PrayerService.instance.stopLiveTicker);

      await tester.pumpWidget(
        const MaterialApp(
          home: HomeScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();

      // Verify cleaned header and absence of directory clutter
      expect(find.text('الأقسام الرئيسية'), findsOneWidget);
      expect(find.byType(HomeQuickSectionsGrid), findsOneWidget);
      expect(find.text('دليل الشاشات الشامل'), findsNothing);
      expect(find.text('عرض الفهرس الكامل'), findsNothing);

      // Verify core feature access cards exist
      expect(find.text('المصحف الشريف'), findsOneWidget);
      expect(find.text('الصلاة والقبلة'), findsOneWidget);
      expect(find.text('الأذكار والسبحة'), findsOneWidget);
      expect(find.text('المكتبة والحديث'), findsOneWidget);
      expect(find.text('كبار العلماء'), findsNothing);
      expect(find.text('ختمة القرآن'), findsOneWidget);

      PrayerService.instance.stopLiveTicker();
    });

    testWidgets('AppNavigationDrawer keeps four entries and drops search and chips', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            drawer: AppNavigationDrawer(),
            body: Center(child: Text('الرئيسية')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();

      // The 26-entry catalogue lives in the tabs now, so the menu needs no
      // live search field and no category chips.
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('مزيد من الاختيارات'), findsOneWidget);
      for (final label in const [
        'الإعدادات',
        'عن التطبيق',
        'عن المطور',
        'تواصل مع المطور',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('المصحف الشريف وتلاوة الآيات'), findsNothing);
    });
  });
}
