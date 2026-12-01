import 'dart:convert';

import 'package:http/http.dart' as http;

/// Translate EN -> ID lewat API gratis tanpa API key.
///
/// Urutan: Google Translate (endpoint publik `translate.googleapis.com`,
/// tanpa key) dulu, kalau gagal fallback ke MyMemory. Kalau keduanya gagal,
/// lempar [TranslationException] — UI lalu membiarkan user edit manual
/// per baris, jadi tidak ada data yang hilang.
///
/// Placeholder dilindungi: `{0}`, `%s`, `%d`, `<tag>`, `[...]` diganti
/// token dulu sebelum dikirim, lalu dikembalikan setelah translate, supaya
/// tidak ikut diterjemahkan / dirusak. Kode escape RPG Maker juga
/// dilindungi: `\C[14]`, `\V[181]`, `\N[1]`, `\n`, `\G`, ... — kalau
/// tidak, Google bisa menghilangkan backslash-nya atau menerjemahkan
/// huruf di dalam kode (mis. `\C` jadi `\C` yang rusak).
class Translator {
  Translator({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static final _placeholderPattern = RegExp(
      r'\\[A-Za-z]+\[[^\]]*\]|\\[A-Za-z]|\{[^}]*\}|%[sd]|<[^>]+>|\[[^\]]*\]');

  /// Ganti placeholder dengan token __PH0__, __PH1__, ... .
  /// Mengembalikan (teksBertoken, daftarPlaceholderAsli).
  static (String, List<String>) protectPlaceholders(String text) {
    final placeholders = <String>[];
    final protected = text.replaceAllMapped(_placeholderPattern, (m) {
      placeholders.add(m.group(0)!);
      return '__PH${placeholders.length - 1}__';
    });
    return (protected, placeholders);
  }

  static String restorePlaceholders(
    String text,
    List<String> placeholders,
  ) {
    var out = text;
    for (var i = 0; i < placeholders.length; i++) {
      out = out.replaceAll('__PH${i}__', placeholders[i]);
      // Google kadang menambahkan spasi: "__ PH0 __" atau "__PH0__" beda case.
      out = out.replaceAll(
        RegExp('__\\s*PH$i\\s*__', caseSensitive: false),
        placeholders[i],
      );
    }
    return out;
  }

  Future<String> translate(
    String text, {
    String from = 'en',
    String to = 'id',
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return text;
    final (protected, placeholders) = protectPlaceholders(trimmed);
    String result;
    try {
      result = await _googleTranslate(protected, from: from, to: to);
    } catch (_) {
      result = await _myMemoryTranslate(protected, from: from, to: to);
    }
    return restorePlaceholders(result.trim(), placeholders);
  }

  Future<String> _googleTranslate(
    String text, {
    required String from,
    required String to,
  }) async {
    final uri = Uri.https('translate.googleapis.com', '/translate_a/single', {
      'client': 'gtx',
      'sl': from,
      'tl': to,
      'dt': 't',
      'q': text,
    });
    final res = await _client.get(uri).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw TranslationException('Google Translate: HTTP ${res.statusCode}');
    }
    final data = jsonDecode(res.body) as List;
    final sentences = data[0] as List;
    final out = sentences.map((s) => (s as List).first as String).join();
    if (out.trim().isEmpty) throw TranslationException('Hasil kosong');
    return out;
  }

  Future<String> _myMemoryTranslate(
    String text, {
    required String from,
    required String to,
  }) async {
    final uri = Uri.https('api.mymemory.translated.net', '/get', {
      'q': text,
      'langpair': '$from|$to',
    });
    final res = await _client.get(uri).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw TranslationException('MyMemory: HTTP ${res.statusCode}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final translated =
        (data['responseData'] as Map<String, dynamic>)['translatedText']
            as String?;
    if (translated == null || translated.trim().isEmpty) {
      throw TranslationException('MyMemory: hasil kosong');
    }
    return translated;
  }

  void close() => _client.close();
}

class TranslationException implements Exception {
  TranslationException(this.message);
  final String message;
  @override
  String toString() => 'TranslationException: $message';
}
