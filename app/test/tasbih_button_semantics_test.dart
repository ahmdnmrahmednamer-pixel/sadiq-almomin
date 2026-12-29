import 'package:almomin/features/adhkar/widgets/tasbih_main_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the tasbih button is announced once as a button with count, cycle and progress',
      (t) async {
    final handle = t.ensureSemantics();
    var taps = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: TasbihMainButton(
            onTap: () => taps++,
            scaleAnimation: const AlwaysStoppedAnimation<double>(1),
            count: 12,
            target: 33,
            currentInCycle: 12,
            progress: 0.36,
            isDark: false,
            buttonSize: 220,
            ringSize: 240,
          ),
        ),
      ),
    ));

    final node = t.getSemantics(find.byKey(const Key('tasbih_main_button')));
    expect(node.hasFlag(SemanticsFlag.isButton), isTrue,
        reason: 'a screen reader has to be told this is a button');
    expect(node.label, contains('التسبيح'));
    expect(node.label, contains('12'), reason: 'current count is spoken');
    expect(node.label, contains('33'), reason: 'target is spoken');
    expect(node.label, contains('36'), reason: 'progress is spoken as a percent');

    // The inner texts are excluded, so the control is one node, not four.
    expect(find.bySemanticsLabel(RegExp(r'^زر التسبيح')), findsOneWidget);

    await t.tap(find.byKey(const Key('tasbih_main_button')));
    expect(taps, 1, reason: 'wrapping the button in Semantics must not eat taps');
    handle.dispose();
  });

  testWidgets('an open tasbih says the count without a target', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: TasbihMainButton(
            onTap: () {},
            scaleAnimation: const AlwaysStoppedAnimation<double>(1),
            count: 7,
            target: 0,
            currentInCycle: 7,
            progress: 0,
            isDark: true,
            buttonSize: 220,
            ringSize: 240,
          ),
        ),
      ),
    ));
    final node = t.getSemantics(find.byKey(const Key('tasbih_main_button')));
    expect(node.label, contains('7'));
    expect(node.label, isNot(contains('بالمئة')));
    handle.dispose();
  });
}
