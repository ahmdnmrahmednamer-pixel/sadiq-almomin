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
