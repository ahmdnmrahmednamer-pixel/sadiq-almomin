import 'dart:async';

import 'package:dio/dio.dart';

import 'book_availability_cache.dart';
import 'shamela_epub_service.dart';

/// نتيجة فحص توفر ملف EPUB لكتاب في المكتبة الشاملة.
enum EpubAvailability {
  /// الملف موجود على السيرفر ويمكن تنزيله.
  available,

  /// السيرفر أكد عدم وجود الملف: لا رابط EPUB في صفحة الكتاب أو رد 404/410.
  missing,

  /// تعذر الحسم (شبكة، مهلة، أو رد غير متوقع): لا نخفي الكتاب ولا نخزّن النتيجة.
  unknown,
}

/// دالة الفحص الفعلية، قابلة للاستبدال في الاختبارات.
typedef EpubAvailabilityProber = Future<EpubAvailability> Function(int bookId);

/// يفحص «هل هذا الكتاب قابل للتحميل فعلاً؟» ويحفظ النتيجة في كاش دائم.
///
/// سبب وجود الخدمة: الشاملة تعرض كتباً كثيرة في نتائج البحث بدون نسخة EPUB
/// قابلة للتنزيل، فيظهر زر التنزيل ثم يفشل. الفحص هنا يستبعدها قبل العرض.
class BookAvailabilityService {
  static const String oldSiteBase = 'https://old.shamela.ws';
  static const Duration defaultTimeout = Duration(seconds: 12);
  static const int defaultConcurrency = 4;
  static const Map<String, String> defaultHeaders = <String, String>{
    'User-Agent': 'Mozilla/5.0 (compatible; AlmominApp/1.0)',
    'Accept': '*/*',
  };

  BookAvailabilityService({
    Dio? dio,
    BookAvailabilityCache? cache,
    EpubAvailabilityProber? prober,
    Duration timeout = defaultTimeout,
  })  : _dio = dio ?? _createDio(timeout),
        cache = cache ?? BookAvailabilityCache(),
        _timeout = timeout {
    _probe = prober ?? _probeOverNetwork;
  }

  final Dio _dio;
  final Duration _timeout;
  final BookAvailabilityCache cache;
  late final EpubAvailabilityProber _probe;

  static Dio _createDio(Duration timeout) => Dio(
        BaseOptions(
          connectTimeout: timeout,
          receiveTimeout: timeout,
          sendTimeout: timeout,
        ),
      );

  /// مسار الملف المتوقع من نمط المجلدات في موقع الشاملة القديم (id ~/ 100).
  static Uri guessedEpubUri(int bookId) {
    final folder = (bookId ~/ 100).toString().padLeft(3, '0');
    return Uri.parse('$oldSiteBase/epubs/$folder/$bookId.epub');
  }

  /// صفحة الكتاب القديمة التي تحمل رابط EPUB الموثق.
  static Uri metadataUri(int bookId) =>
      Uri.parse('$oldSiteBase/index.php/book/$bookId');

  /// يفحص كتاباً واحداً مع الاستفادة من الكاش الدائم.
  Future<EpubAvailability> check(int bookId) async {
    if (bookId <= 0) return EpubAvailability.missing;
    final cached = await cache.read(bookId);
    if (cached != null) {
      return cached ? EpubAvailability.available : EpubAvailability.missing;
    }
    final result = await _probe(bookId);
    if (result != EpubAvailability.unknown) {
      await cache.write(bookId, result == EpubAvailability.available);
    }
    return result;
  }

  /// نسخة مريحة: غير المحسوم يُعامل كمتاح حتى لا يختفي كتاب بسبب الشبكة.
  Future<bool> isAvailable(int bookId) async =>
      await check(bookId) != EpubAvailability.missing;

  /// يفحص قائمة كتب بحد أقصى للتوازي ويعيد خريطة معرّف الكتاب إلى توفره.
  Future<Map<int, bool>> availabilityOf(
    List<int> bookIds, {
    int maxConcurrency = defaultConcurrency,
  }) async {
    final unique = <int>[];
    final seen = <int>{};
    for (final id in bookIds) {
      if (id > 0 && seen.add(id)) unique.add(id);
    }
    final result = <int, bool>{};
    if (unique.isEmpty) return result;

    int next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= unique.length) return;
        final id = unique[index];
        result[id] = await isAvailable(id);
      }
    }

    final workerCount =
        unique.length < maxConcurrency ? unique.length : maxConcurrency;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return result;
  }

  Future<EpubAvailability> _probeOverNetwork(int bookId) async {
    final guessedVerdict = _verdict(await _statusOf(guessedEpubUri(bookId)));
    if (guessedVerdict != EpubAvailability.missing) return guessedVerdict;

    // قد يكون المجلد مختلفاً عن النمط: نقرأ صفحة الكتاب لنكتشف الرابط الحقيقي.
    final String html;
    try {
      final response = await _dio.get<String>(
        metadataUri(bookId).toString(),
        options: Options(
          headers: defaultHeaders,
          responseType: ResponseType.plain,
          followRedirects: true,
          validateStatus: (status) => status != null && status < 400,
          receiveTimeout: _timeout,
          sendTimeout: _timeout,
        ),
      );
      html = response.data ?? '';
    } on DioException catch (error) {
      return _verdict(error.response?.statusCode) == EpubAvailability.missing
          ? EpubAvailability.missing
          : EpubAvailability.unknown;
    } catch (_) {
      return EpubAvailability.unknown;
    }

    final String discovered;
    try {
      discovered = ShamelaEpubService.discoverEpubUrl(html, bookId);
    } on ShamelaEpubUnavailableException {
      return EpubAvailability.missing;
    } catch (_) {
      return EpubAvailability.unknown;
    }

    return _verdict(await _statusOf(Uri.parse(discovered)));
  }

  static EpubAvailability _verdict(int? status) {
    if (status == 200 || status == 206) return EpubAvailability.available;
    if (status == 404 || status == 410) return EpubAvailability.missing;
    return EpubAvailability.unknown;
  }

  Future<int?> _statusOf(Uri uri) async {
    try {
      final head = await _dio.head<dynamic>(
        uri.toString(),
        options: Options(
          headers: defaultHeaders,
          followRedirects: true,
          validateStatus: (_) => true,
          receiveTimeout: _timeout,
          sendTimeout: _timeout,
        ),
      );
      final code = head.statusCode;
      if (code != null && code != 403 && code != 405 && code != 501) {
        return code;
      }
      // بعض السيرفرات ترفض HEAD: نطلب أول بايت فقط.
      final ranged = await _dio.get<ResponseBody>(
        uri.toString(),
        options: Options(
          headers: <String, String>{...defaultHeaders, 'Range': 'bytes=0-0'},
          responseType: ResponseType.stream,
          followRedirects: true,
          validateStatus: (_) => true,
          receiveTimeout: _timeout,
          sendTimeout: _timeout,
        ),
      );
      await ranged.data?.stream.drain<void>();
      return ranged.statusCode;
    } on DioException catch (error) {
      return error.response?.statusCode;
    } catch (_) {
      return null;
    }
  }
}
