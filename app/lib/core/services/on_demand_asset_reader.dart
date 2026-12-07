import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Reads a bundled asset, and for assets that are deliberately kept out of the
/// APK it downloads them once from a pinned source revision and stores them on
/// the device, so later reads work without a network connection.
class OnDemandAssetReader {
  OnDemandAssetReader({Dio? dio, Future<Directory> Function()? cacheDirectory})
      : _dio = dio ?? Dio(),
        _cacheDirectory = cacheDirectory ?? _defaultCacheDirectory;

  /// The revision the downloadable assets are read from. Pinned so the bytes
  /// cannot change under a released build.
  static const String sourceRevision =
      '20b8690d4a591bdcbdda33462713971f680994ac';
  static const String repository = 'ahmdnmrahmednamer-pixel/sadiq-almomin';

  static final OnDemandAssetReader instance = OnDemandAssetReader();

  final Dio _dio;
  final Future<Directory> Function() _cacheDirectory;
  final Map<String, Future<String>> _inFlight = <String, Future<String>>{};

  static Future<Directory> _defaultCacheDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}/on_demand_assets');
  }

  Future<String> readString(String assetPath) async {
    try {
      return await rootBundle.loadString(assetPath);
    } on FlutterError {
      return _inFlight.putIfAbsent(
        assetPath,
        () => _downloadAndRead(assetPath).whenComplete(() {
          _inFlight.remove(assetPath);
        }),
      );
    }
  }

  Future<String> _downloadAndRead(String assetPath) async {
    final directory = await _cacheDirectory();
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    final file = File('${directory.path}/${assetPath.replaceAll('/', '__')}');
    final cached = await _readVerified(file);
    if (cached != null) return cached;
    return _fetchAndStore(assetPath, file);
  }

  /// A cache entry counts as complete only while it still holds the byte count
  /// recorded when it was written. An entry left half written by an interrupted
  /// download is discarded and fetched again, never served as the whole asset.
  Future<String?> _readVerified(File file) async {
    if (!file.existsSync()) return null;
    final marker = File('${file.path}.length');
    final recorded = marker.existsSync()
        ? int.tryParse((await marker.readAsString()).trim())
        : null;
    final size = file.lengthSync();
    if (size == 0 || (recorded != null && recorded != size)) {
      return _discard(file, marker);
    }
    try {
      final text = await file.readAsString();
      if (recorded == null && file.path.endsWith('.json')) jsonDecode(text);
      return text;
    } on Object {
      return _discard(file, marker);
    }
  }

  Future<String?> _discard(File file, File marker) async {
    for (final stale in [file, marker, File('${file.path}.part')]) {
      try {
        if (stale.existsSync()) stale.deleteSync();
      } on FileSystemException {
        // The next write replaces it anyway.
      }
    }
    return null;
  }

  Future<String> _fetchAndStore(String assetPath, File file) async {
    final url = 'https://raw.githubusercontent.com/$repository/'
        '$sourceRevision/app/$assetPath';
    final response = await _dio.get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = response.data;
    if (bytes == null || bytes.isEmpty) {
      throw StateError('Empty download for $assetPath');
    }
    final temporary = File('${file.path}.part');
    if (temporary.existsSync()) temporary.deleteSync();
    await temporary.writeAsBytes(bytes, flush: true);
    // The rename is atomic, so the published name never points at a partial
    // write; the length marker records what a complete entry must measure.
    temporary.renameSync(file.path);
    await File('${file.path}.length')
        .writeAsString('${bytes.length}', flush: true);
    return file.readAsString();
  }
}
  Future<String> _downloadAndRead(String assetPath) async {
    final directory = await _cacheDirectory();
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    final file = File('${directory.path}/${assetPath.replaceAll('/', '__')}');
    if (!file.existsSync() || file.lengthSync() == 0) {
      final url = 'https://raw.githubusercontent.com/$repository/'
          '$sourceRevision/app/$assetPath';
      final response = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Empty download for $assetPath');
      }
      await file.writeAsBytes(bytes, flush: true);
    }
    return file.readAsString();
  }
}
