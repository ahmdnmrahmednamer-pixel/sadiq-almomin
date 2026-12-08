import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// كاش دائم لنتيجة فحص توفر نسخة EPUB لكتب المكتبة الشاملة.
///
/// المدخلات لا تنتهي صلاحيتها: نتيجة الفحص تُحفظ مرة واحدة لكل كتاب وتبقى
/// بعد إغلاق التطبيق، حتى لا نكرر طلبات الفحص في كل بحث.
class BookAvailabilityCache {
  /// مفتاح التخزين في SharedPreferences (النسخة الأولى من الصيغة).
  static const String storageKey = 'shamela_book_availability_v1';

  final Map<int, bool> _entries = <int, bool>{};
  Future<void>? _loading;
  SharedPreferences? _prefs;

  /// عدد الكتب المخزّنة، للاختبارات والتشخيص.
  int get length => _entries.length;

  /// يحمّل المدخلات المحفوظة مرة واحدة فقط.
  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((key, value) {
        final id = int.tryParse(key.toString());
        if (id != null && value is bool) {
          _entries[id] = value;
        }
      });
    } catch (_) {
      // كاش تالف لا يمنع البحث: نبدأ من جديد.
    }
  }

  /// نتيجة الكتاب المخزّنة، أو null إذا لم يُفحص بعد.
  Future<bool?> read(int bookId) async {
    await ensureLoaded();
    return _entries[bookId];
  }

  /// يخزّن نتيجة الفحص للكتاب ويحفظها على القرص.
  Future<void> write(int bookId, bool available) =>
      writeAll(<int, bool>{bookId: available});

  /// يخزّن عدة نتائج دفعة واحدة بكتابة واحدة على القرص.
  Future<void> writeAll(Map<int, bool> values) async {
    if (values.isEmpty) return;
    await ensureLoaded();
    _entries.addAll(values);
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = _prefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      final payload = <String, bool>{
        for (final entry in _entries.entries) entry.key.toString(): entry.value,
      };
      await prefs.setString(storageKey, jsonEncode(payload));
    } catch (_) {
      // فشل الحفظ لا يفشل الفحص نفسه.
    }
  }
}
