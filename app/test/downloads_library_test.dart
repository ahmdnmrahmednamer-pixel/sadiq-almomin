import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/services/downloads_library.dart';
import '../lib/features/downloads/downloads_hub_screen.dart';

/// مصدر بيانات ثابت للاختبارات: لا يلمس أي خدمة على الجهاز.
class FakeDownloadsLibrary extends DownloadsLibrary {
  FakeDownloadsLibrary({this.files = 0, this.bytes = 0});

  final int files;
  final int bytes;
  final ChangeNotifier _notifier = ChangeNotifier();

  @override
  Listenable get source => _notifier;

  @override
  Future<void> init() async {}

  @override
  int get totalFiles => files;

  @override
  int get totalBytes => bytes;
}

void main() {
  test('the library derives the totals from its own lists', () {
    final library = FakeDownloadsLibrary();
    expect(library.totalFiles,
        library.quranSurahs.length + library.stories.length + library.tracks.length);
    expect(library.adhanTracks.length + library.adhkarTracks.length,
        library.tracks.length);
  });

  testWidgets('the downloads hub reads its numbers from the injected library',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final library = FakeDownloadsLibrary(files: 7, bytes: 2048);

    await tester.pumpWidget(MaterialApp(home: DownloadsHubScreen(library: library)));

    expect(find.text('التنزيلات'), findsOneWidget);
    expect(find.text('القرآن'), findsOneWidget);
    expect(find.text('الأذكار والأدعية'), findsOneWidget);
    expect(find.text('القصص'), findsOneWidget);
    expect(find.text('الأذان'), findsOneWidget);
    expect(find.textContaining('7'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
