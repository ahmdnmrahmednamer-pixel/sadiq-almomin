import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:almomin/core/services/book_availability_cache.dart';
import 'package:almomin/core/services/book_availability_service.dart';

/// محوّل HTTP ثابت: يرد على كل مسار بحالة محددة مسبقاً.
class StatusFixture implements HttpClientAdapter {
  StatusFixture({this.statuses = const {}, this.pages = const {}, this.offline = false});

  final Map<String, int> statuses;
  final Map<String, String> pages;
  final bool offline;
  final List<String> requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<dynamic>? cancelFuture) async {
    requested.add('${options.method} ${options.uri.path}');
    if (offline) {
      throw DioException.connectionError(
          requestOptions: options, reason: 'offline fixture');
    }
    final path = options.uri.path;
    if (pages.containsKey(path)) {
      return ResponseBody.fromString(pages[path]!, 200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8']
          });
    }
    final status = statuses[path] ?? 404;
    return ResponseBody.fromString('', status,
        headers: {
          Headers.contentTypeHeader: ['application/octet-stream']
        });
  }

  @override
  void close({bool force = false}) {}
}

BookAvailabilityService serviceWith(StatusFixture fixture) => BookAvailabilityService(
      dio: Dio()..httpClientAdapter = fixture,
      cache: BookAvailabilityCache(),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('expected EPUB path follows the id~/100 folder pattern', () {
    expect(BookAvailabilityService.guessedEpubUri(1446).toString(),
        'https://old.shamela.ws/epubs/014/1446.epub');
    expect(BookAvailabilityService.guessedEpubUri(7).toString(),
        'https://old.shamela.ws/epubs/000/7.epub');
  });

  test('an available book is probed once and then served from the cache',
      () async {
    var calls = 0;
    final service = BookAvailabilityService(
      prober: (id) async {
        calls++;
        return EpubAvailability.available;
      },
    );

    expect(await service.isAvailable(42), isTrue);
    expect(await service.isAvailable(42), isTrue);
    expect(calls, 1);
  });

  test('a missing book is hidden and cached as missing', () async {
    var calls = 0;
    final service = BookAvailabilityService(
      prober: (id) async {
        calls++;
        return EpubAvailability.missing;
      },
    );

    expect(await service.isAvailable(42), isFalse);
    expect(await service.isAvailable(42), isFalse);
    expect(calls, 1);
    expect(await service.cache.read(42), isFalse);
  });

  test('an unresolved probe keeps the book and is not cached', () async {
    var calls = 0;
    final service = BookAvailabilityService(
      prober: (id) async {
        calls++;
        return EpubAvailability.unknown;
      },
    );

    expect(await service.isAvailable(9), isTrue);
    expect(await service.isAvailable(9), isTrue);
    expect(calls, 2);
    expect(await service.cache.read(9), isNull);
  });

  test('the cached verdict survives an app restart', () async {
    final first = BookAvailabilityService(
        prober: (id) async => EpubAvailability.missing);
    await first.check(77);

    final reloaded = BookAvailabilityCache();
    expect(await reloaded.read(77), isFalse);

    var probed = false;
    final second = BookAvailabilityService(
      cache: reloaded,
      prober: (id) async {
        probed = true;
        return EpubAvailability.available;
      },
    );
    expect(await second.isAvailable(77), isFalse);
    expect(probed, isFalse);
  });

  test('availabilityOf deduplicates ids and maps each book to its verdict',
      () async {
    final service = BookAvailabilityService(
      prober: (id) async =>
          id.isEven ? EpubAvailability.available : EpubAvailability.missing,
    );

    final map = await service.availabilityOf([2, 3, 2, 4]);
    expect(map, {2: true, 3: false, 4: true});
  });

  test('HTTP 200 on the file link counts as available', () async {
    final fixture = StatusFixture(statuses: {'/epubs/014/1446.epub': 200});
    expect(await serviceWith(fixture).check(1446), EpubAvailability.available);
  });

  test('404 on the file link plus a page without an EPUB anchor counts as missing',
      () async {
    final fixture = StatusFixture(
      statuses: {'/epubs/001/100.epub': 404},
      pages: {
        '/index.php/book/100':
            '<html><body><a href="https://shamela.ws/book/100">الكتاب</a></body></html>'
      },
    );
    expect(await serviceWith(fixture).check(100), EpubAvailability.missing);
  });

  test('a different folder discovered from the book page is still detected',
      () async {
    final fixture = StatusFixture(
      statuses: {
        '/epubs/001/100.epub': 404,
        '/epubs/002/100.epub': 200,
      },
      pages: {
        '/index.php/book/100':
            '<html><body><a href="https://old.shamela.ws/epubs/002/100.epub">تنزيل</a></body></html>'
      },
    );
    expect(await serviceWith(fixture).check(100), EpubAvailability.available);
  });

  test('a network failure is reported as unknown, not as missing', () async {
    final fixture = StatusFixture(offline: true);
    expect(await serviceWith(fixture).check(5), EpubAvailability.unknown);
  });
}
