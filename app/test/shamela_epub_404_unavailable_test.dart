import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:almomin/core/services/shamela_epub_service.dart';
import 'package:almomin/core/services/shamela_library_service.dart';

const _book = ShamelaBook(id: 603, title: 'كتاب غير متاح', author: 'مؤلف');

/// Metadata page on the legacy host answers 404 (the book only exists in the
/// current site's catalogue), which is what the app sees for such books.
class _MetadataMissingAdapter implements HttpClientAdapter {
  int calls = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? stream,
      Future<dynamic>? future) async {
    calls++;
    return ResponseBody.fromString('<html><body>404</body></html>', 404,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=UTF-8']
        });
  }

  @override
  void close({bool force = false}) {}
}

/// Metadata page exists and advertises an EPUB, but the EPUB file itself is gone.
class _EpubMissingAdapter implements HttpClientAdapter {
  int calls = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? stream,
      Future<dynamic>? future) async {
    calls++;
    if (o.uri.path.contains('/index.php/book/')) {
      return ResponseBody.fromString(
          '<a href="https://old.shamela.ws/epubs/006/603.epub">EPUB</a>', 200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=UTF-8']
          });
    }
    return ResponseBody.fromString('missing', 404, headers: {
      Headers.contentTypeHeader: ['text/plain']
    });
  }

  @override
  void close({bool force = false}) {}
}

ShamelaEpubService _service(HttpClientAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  final dir = Directory.systemTemp.createTempSync('shamela-404-test-');
  return ShamelaEpubService(dio: dio, rootDir: dir);
}

void main() {
  test('a book whose legacy page answers 404 reads as unavailable, not a network fault',
      () async {
    final adapter = _MetadataMissingAdapter();
    final service = _service(adapter);

    await expectLater(
      service.downloadBook(_book),
      throwsA(isA<ShamelaEpubUnavailableException>()),
    );
    expect(adapter.calls, 1);
  });

  test('an EPUB file that answers 404 after a valid page also reads as unavailable',
      () async {
    final adapter = _EpubMissingAdapter();
    final service = _service(adapter);

    await expectLater(
      service.downloadBook(_book),
      throwsA(isA<ShamelaEpubUnavailableException>()),
    );
    expect(adapter.calls, 2);
  });
}
