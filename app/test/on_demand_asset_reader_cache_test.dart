import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:almomin/core/services/on_demand_asset_reader.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.payload);

  final List<int> payload;
  int calls = 0;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    return ResponseBody.fromBytes(payload, 200);
  }
}

const _b64Asset = 'assets/data/tafsir_saadi_sections_1.b64';
const _b64CachedName = 'assets__data__tafsir_saadi_sections_1.b64';
const _b64Body = 'eyJwYWdlIjoxLCJyb290cyI6W119';
const _jsonAsset = 'assets/data/on_demand_manifest.json';
const _jsonCachedName = 'assets__data__on_demand_manifest.json';
const _jsonBody = '{"page":1,"roots":[]}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory cache;

  setUp(() {
    root = Directory.systemTemp.createTempSync('on_demand_reader_test');
    cache = Directory('${root.path}/on_demand_assets')..createSync(recursive: true);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  OnDemandAssetReader readerWith(_StubAdapter adapter) => OnDemandAssetReader(
        dio: Dio()..httpClientAdapter = adapter,
        cacheDirectory: () async => cache,
      );

  test('a half written cache entry is fetched again instead of being served',
      () async {
    // The entry was published by an interrupted write: fewer bytes on disk
    // than the download recorded.
    File('${cache.path}/$_b64CachedName').writeAsStringSync('eyJwYWdl');
    File('${cache.path}/$_b64CachedName.length')
        .writeAsStringSync('${_b64Body.length}');

    final adapter = _StubAdapter(_b64Body.codeUnits);
    final text = await readerWith(adapter).readString(_b64Asset);

    expect(adapter.calls, 1,
        reason: 'a short cache entry must not count as complete');
    expect(text, _b64Body);
    expect(File('${cache.path}/$_b64CachedName').readAsStringSync(), _b64Body);
    expect(
        File('${cache.path}/$_b64CachedName.length').readAsStringSync().trim(),
        '${_b64Body.length}');
  });

  test('a complete cache entry is served without another request', () async {
    File('${cache.path}/$_b64CachedName').writeAsStringSync(_b64Body);
    File('${cache.path}/$_b64CachedName.length')
        .writeAsStringSync('${_b64Body.length}');

    final adapter = _StubAdapter(_b64Body.codeUnits);
    expect(await readerWith(adapter).readString(_b64Asset), _b64Body);
    expect(adapter.calls, 0);
  });

  test('a corrupt entry without a recorded length is fetched again', () async {
    File('${cache.path}/$_jsonCachedName').writeAsStringSync('{"page":1,"roo');

    final adapter = _StubAdapter(_jsonBody.codeUnits);
    expect(await readerWith(adapter).readString(_jsonAsset), _jsonBody);
    expect(adapter.calls, 1);
  });

  test('a stale part file does not shadow a complete entry', () async {
    File('${cache.path}/$_b64CachedName').writeAsStringSync(_b64Body);
    File('${cache.path}/$_b64CachedName.length')
        .writeAsStringSync('${_b64Body.length}');
    File('${cache.path}/$_b64CachedName.part').writeAsStringSync('partial');

    final adapter = _StubAdapter(_b64Body.codeUnits);
    expect(await readerWith(adapter).readString(_b64Asset), _b64Body);
    expect(adapter.calls, 0);
  });
}
