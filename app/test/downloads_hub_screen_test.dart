import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:almomin/core/services/islamic_audio_service.dart';
import 'package:almomin/core/services/settings_service.dart';
import 'package:almomin/features/downloads/downloads_hub_screen.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init();
    IslamicAudioService.instance.disableNativePlayerForTesting = true;
  });

  testWidgets('downloads tab lists the four sections with spoken labels',
      (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: DownloadsHubScreen()));
    await tester.pumpAndSettle();

    expect(find.text('التنزيلات'), findsOneWidget);
    expect(find.text('القرآن'), findsOneWidget);
    expect(find.text('الأذكار والأدعية'), findsOneWidget);
    expect(find.text('القصص'), findsOneWidget);
    expect(find.text('الأذان'), findsOneWidget);

    final labels = tester.semantics
        .simulatedAccessibilityTraversal()
        .map((n) => n.getSemanticsData().label)
        .where((l) => l.isNotEmpty)
        .toList();
    expect(
      labels.any((l) => l.contains('القرآن')),
      isTrue,
      reason: 'The Quran section must announce its label',
    );
    expect(
      labels.any((l) => l.contains('الأذان')),
      isTrue,
      reason: 'The adhan section must announce its label',
    );

    semantics.dispose();
  });
}
