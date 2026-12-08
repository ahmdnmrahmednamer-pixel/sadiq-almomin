import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:almomin/app/widgets/app_navigation_drawer.dart';
import 'package:almomin/core/services/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init();
  });

  group('AppNavigationDrawer after the menu reduction', () {
    testWidgets('keeps only the four "مزيد من الاختيارات" entries',
        (tester) async {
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

      final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
      scaffoldState.openDrawer();
      await tester.pumpAndSettle();

      // The memorial tribute stays at the top of the menu.
      expect(find.textContaining('الدعاء للمرحوم مؤمن'), findsOneWidget);
      expect(find.text('مزيد من الاختيارات'), findsOneWidget);

      for (final label in const [
        'الإعدادات',
        'عن التطبيق',
        'عن المطور',
        'تواصل مع المطور',
      ]) {
        expect(find.text(label), findsOneWidget, reason: '$label must stay');
      }

      for (final removed in const [
        'المصحف الشريف وتلاوة الآيات',
        'أصوات الأذان والمؤذنون الـ 7',
        'أذكار المسلم وحصن المسلم',
        'السبحة الإلكترونية',
        'برامج المطور على المتجر',
        'حساب المطور على الفيس بوك',
        'دليل وفهرس شاشات التطبيق الشامل',
      ]) {
        expect(
          find.text(removed),
          findsNothing,
          reason: '$removed moved to its own tab and must leave the menu',
        );
      }

      // The live search field and the category chips served the 26 entries.
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
    });

    testWidgets('the four entries announce themselves as buttons',
        (tester) async {
      final semantics = tester.ensureSemantics();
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

      final labels = tester.semantics
          .simulatedAccessibilityTraversal()
          .map((n) => n.getSemanticsData().label)
          .where((l) => l.isNotEmpty)
          .toList();
      for (final label in const [
        'الإعدادات',
        'عن التطبيق',
        'عن المطور',
        'تواصل مع المطور',
      ]) {
        expect(labels.contains(label), isTrue, reason: '$label must be spoken');
      }

      semantics.dispose();
    });
  });
}
