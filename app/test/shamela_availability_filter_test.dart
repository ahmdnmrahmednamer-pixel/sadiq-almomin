import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:almomin/core/services/book_availability_service.dart';
import 'package:almomin/core/services/shamela_epub_service.dart';
import 'package:almomin/core/services/shamela_library_service.dart';
import 'package:almomin/features/library/shamela_library_screen.dart';
import 'shamela_library_service_test.dart' show FixtureAdapter;

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 30));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)));
  }
  await tester.pump(const Duration(seconds: 1));
}

class NoSavedBooks extends ShamelaEpubService {
  @override
  Future<List<OfflineShamelaBook>> listSavedBooks() async => const [];
}

/// خدمة توفر ثابتة: كل كتاب متاح أو كل كتاب غير متاح.
class FixedAvailability extends BookAvailabilityService {
  FixedAvailability(this.answer)
      : super(prober: (id) async => EpubAvailability.available);

  final bool answer;

  @override
  Future<Map<int, bool>> availabilityOf(
    List<int> bookIds, {
    int maxConcurrency = BookAvailabilityService.defaultConcurrency,
  }) async =>
      {for (final id in bookIds) id: answer};
}

Future<void> searchFor(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField).first, query);
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await settle(tester);
}

void main() {
  testWidgets('a book without a downloadable EPUB is hidden from the results',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final library =
        ShamelaLibraryService(dio: Dio()..httpClientAdapter = FixtureAdapter());

    await tester.pumpWidget(MaterialApp(
      home: ShamelaLibraryScreen(
        libraryService: library,
        epubService: NoSavedBooks(),
        availabilityService: FixedAvailability(false),
      ),
    ));
    await settle(tester);
    await searchFor(tester, 'صحيح');

    expect(find.text('صحيح ابن خزيمة'), findsNothing);
    expect(find.textContaining('بدون نسخة EPUB'), findsWidgets);
  });

  testWidgets('a downloadable book still appears in the results',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final library =
        ShamelaLibraryService(dio: Dio()..httpClientAdapter = FixtureAdapter());

    await tester.pumpWidget(MaterialApp(
      home: ShamelaLibraryScreen(
        libraryService: library,
        epubService: NoSavedBooks(),
        availabilityService: FixedAvailability(true),
      ),
    ));
    await settle(tester);
    await searchFor(tester, 'صحيح');

    expect(find.text('صحيح ابن خزيمة'), findsOneWidget);
    expect(find.textContaining('نتيجة بحث'), findsWidgets);
  });
}
