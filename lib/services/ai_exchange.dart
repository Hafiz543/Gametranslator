import 'dart:convert';

import '../models/detected_string.dart';
import 'translator.dart';

/// Pertukaran terjemahan dengan AI eksternal (mis. Muse / ChatGPT):
/// export semua dialog yang terdeteksi ke satu file (JSON atau TXT),
/// user minta AI mengisi terjemahannya, lalu import hasilnya balik —
/// [AiExchange.applyTranslations] hanya mengisi `translatedText`,
/// export hasil ke file game tetap lewat [Exporter] seperti biasa.
///
/// Aturan yang dijaga:
/// - ID 1-based global, urutan deteksi, hanya item yang `selected`.
/// - Nomor ID dan kode escape / placeholder tidak boleh diubah AI.
/// - Parse dulu sampai bersih; kalau ada error fatal (JSON rusak,
///   ID duplikat), TIDAK ada `translatedText` yang diubah.
class AiExchange {
  // ---------------------------------------------------------- Export -----
  /// Export JSON buat AI.
  ///
  /// Format:
  /// ```json
  /// {
  ///   "app": "GameTranslator",
  ///   "version": 1,
  ///   "source": "CommonEvents.json",
  ///   "count": 3,
  ///   "items": [
  ///     {"id": 1, "file": "...", "location": "...",
  ///      "source": "teks asli", "translation": ""}
  ///   ]
  /// }
  /// ```
  /// AI mengisi field `translation` (alias `translated` juga diterima).
  static String exportJson(
    List<DetectedString> selectedItems, {
    required String sourceName,
  }) {
    final items = <Map<String, dynamic>>[];
    for (var i = 0; i < selectedItems.length; i++) {
      final it = selectedItems[i];
      items.add({
        'id': i + 1,
        // Detektor file tunggal tidak mengisi filePath (lokasi sudah
        // membawa nama file); pakai nama sumber supaya tidak kosong.
        'file': it.filePath.isEmpty ? sourceName : it.filePath,
        'location': it.location,
        'source': it.originalText,
        'translation': '',
      });
    }
    final doc = <String, dynamic>{
      'app': 'GameTranslator',
      'version': 1,
      'source': sourceName,
      'count': items.length,
      'items': items,
    };
    return const JsonEncoder.withIndent('  ').convert(doc);
  }

  /// Export TXT buat AI: satu baris per item, `[001] teks asli`.
  ///
  /// Teks asli yang mengandung newline asli di-escape jadi literal `\n`,
  /// dan `\` jadi `\\`, supaya satu baris tetap satu item. Nomor
  /// 3 digit, zero-padded (di atas 999 jadi 4 digit, tetap terbaca).
  static String exportTxt(
    List<DetectedString> selectedItems, {
    required String sourceName,
  }) {
    final buf = StringBuffer();
    buf.writeln('# GameTranslator — Terjemahan dengan AI');
    buf.writeln('# Sumber: $sourceName');
    buf.writeln('# Instruksi (baca dulu sebelum menerjemahkan):');
    buf.writeln(
        '# 1. JANGAN ubah nomor di depan, mis. [001] tetap [001].');
    buf.writeln(
        '# 2. JANGAN terjemahkan atau ubah kode seperti \\C[14], \\V[181], '
        '\\N[1], \\n, {0}, %s, <tag>, [..] — biarkan persis seperti aslinya.');
    buf.writeln(
        '# 3. Balas dengan format yang sama: satu baris per item, '
        '"[001] terjemahan".');
    buf.writeln(
        '# 4. Baris yang diawali # adalah komentar, abaikan saja.');
    buf.writeln('# ---');
    buf.writeln('# Instructions (EN):');
    buf.writeln(
        '# 1. Do NOT change the number, e.g. [001] stays [001].');
    buf.writeln(
        '# 2. Do NOT translate or change codes like \\C[14], \\V[181], '
        '\\N[1], \\n, {0}, %s, <tag>, [..] — keep them exactly as-is.');
    buf.writeln(
        '# 3. Reply in the same format: one line per item, '
        '"[001] translation".');
    for (var i = 0; i < selectedItems.length; i++) {
      final id = (i + 1).toString().padLeft(3, '0');
      buf.writeln('[$id] ${_escapeTxt(selectedItems[i].originalText)}');
    }
    return buf.toString();
  }

  /// Escape satu arah untuk export TXT: `\` -> `\\`, newline -> `\n`,
  /// carriage return -> `\r`. Urutan penting: backslash dulu.
  static String _escapeTxt(String text) {
    final buf = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (ch == r'\') {
        buf.write(r'\\');
      } else if (ch == '\n') {
        buf.write(r'\n');
      } else if (ch == '\r') {
        buf.write(r'\r');
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  /// Unescape hasil import TXT, satu kali jalan (single-pass) supaya
  /// `\\n` (kode RPG Maker, backslash + n) tidak tertukar dengan
  /// `\n` (newline asli). Escape yang tidak dikenal dibiarkan apa adanya
  /// (mis. `\C` yang dikembalikan AI tanpa escape ganda tetap `\C`).
  static String _unescapeTxt(String text) {
    final buf = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final ch = text[i];
      if (ch == r'\' && i + 1 < text.length) {
        final next = text[i + 1];
        if (next == 'n') {
          buf.write('\n');
          i += 2;
          continue;
        }
        if (next == 'r') {
          buf.write('\r');
          i += 2;
          continue;
        }
        if (next == r'\') {
          buf.write(r'\');
          i += 2;
          continue;
        }
        // Escape tidak dikenal: biarkan backslash + hurufnya utuh.
        buf.write(ch);
        i++;
        continue;
      }
      buf.write(ch);
      i++;
    }
    return buf.toString();
  }

  // ---------------------------------------------------------- Import -----
  /// Parse hasil AI format JSON (lihat [exportJson]).
  /// Menerima field `translation`, alias `translated` juga diterima.
  /// Error fatal (JSON rusak, items bukan list, entri bukan map,
  /// id hilang/bukan angka, id duplikat) masuk [AiImportResult.errors]
  /// dan TIDAK ada terjemahan yang dikembalikan untuk dipakai.
  static AiImportResult parseJson(String content) {
    final errors = <String>[];
    final translations = <int, String>{};
    final skippedEmpty = <int>[];
    final unknownIds = <int>[];

    dynamic decoded;
    try {
      decoded = jsonDecode(content);
    } catch (e) {
      return AiImportResult(
        translations: const {},
        skippedEmpty: const [],
        unknownIds: const [],
        errors: ['JSON tidak valid: $e'],
      );
    }
    if (decoded is! Map<String, dynamic>) {
      return AiImportResult(
        translations: const {},
        skippedEmpty: const [],
        unknownIds: const [],
        errors: ['JSON harus berupa object dengan field "items".'],
      );
    }
    final rawItems = decoded['items'];
    if (rawItems is! List) {
      return AiImportResult(
        translations: const {},
        skippedEmpty: const [],
        unknownIds: const [],
        errors: ['Field "items" tidak ada atau bukan list.'],
      );
    }
    // Batas id yang dikenal: field "count" kalau ada, kalau tidak
    // jumlah item di file ini. Id di luar 1..batas = tidak dikenal.
    final countField = decoded['count'];
    final maxKnown =
        countField is int && countField > 0 ? countField : rawItems.length;

    final seen = <int>{};
    for (var i = 0; i < rawItems.length; i++) {
      final entry = rawItems[i];
      if (entry is! Map<String, dynamic>) {
        errors.add('Item ke-${i + 1} bukan object.');
        continue;
      }
      final rawId = entry['id'];
      if (rawId is! int) {
        errors.add('Item ke-${i + 1} tidak punya id angka.');
        continue;
      }
      final id = rawId;
      if (!seen.add(id)) {
        errors.add('Id $id duplikat.');
        continue;
      }
      if (id < 1 || id > maxKnown) {
        unknownIds.add(id);
        continue;
      }
      final rawTr = entry['translation'] ?? entry['translated'];
      final tr = rawTr is String ? rawTr : null;
      if (tr == null || tr.trim().isEmpty) {
        skippedEmpty.add(id);
        continue;
      }
      translations[id] = tr;
    }

    if (errors.isNotEmpty) {
      return AiImportResult(
        translations: const {},
        skippedEmpty: const [],
        unknownIds: const [],
        errors: errors,
      );
    }
    return AiImportResult(
      translations: translations,
      skippedEmpty: skippedEmpty,
      unknownIds: unknownIds,
      errors: const [],
    );
  }

  /// Parse hasil AI format TXT (lihat [exportTxt]).
  /// Baris kosong dan baris komentar (`#...`) diabaikan. Baris lain
  /// yang tidak cocok pola `^\[(\d+)\]\s?(.*)$` masuk
  /// [AiImportResult.errors] sebagai error fatal.
  static AiImportResult parseTxt(String content) {
    final errors = <String>[];
    final translations = <int, String>{};
    final skippedEmpty = <int>[];
    final unknownIds = <int>[];
    final seen = <int>{};
    final lineRe = RegExp(r'^\[(\d+)\]\s?(.*)$');

    final lines = content.split('\n');
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('#')) continue;
      final m = lineRe.firstMatch(line);
      if (m == null) {
        final shown =
            trimmed.length > 60 ? '${trimmed.substring(0, 60)}...' : trimmed;
        errors.add('Baris ${i + 1} tidak dikenali: "$shown"');
        continue;
      }
      final id = int.parse(m.group(1)!);
      if (!seen.add(id)) {
        errors.add('Id $id duplikat (baris ${i + 1}).');
        continue;
      }
      if (id < 1) {
        unknownIds.add(id);
        continue;
      }
      final tr = _unescapeTxt(m.group(2) ?? '');
      if (tr.trim().isEmpty) {
        skippedEmpty.add(id);
        continue;
      }
      translations[id] = tr;
    }

    if (errors.isNotEmpty) {
      return AiImportResult(
        translations: const {},
        skippedEmpty: const [],
        unknownIds: const [],
        errors: errors,
      );
    }
    return AiImportResult(
      translations: translations,
      skippedEmpty: skippedEmpty,
      unknownIds: unknownIds,
      errors: const [],
    );
  }

  // ----------------------------------------------------------- Apply -----
  /// Terapkan hasil import ke item yang terdeteksi.
  ///
  /// Id 1-based dipetakan ke item `selected` ke-n, urutan yang sama
  /// seperti saat export. Hanya terjemahan non-kosong yang mengisi
  /// `translatedText`. Kalau [result] mengandung error fatal, TIDAK
  /// ada yang diterapkan (kembalikan errors, applied = 0).
  static AiApplyResult applyTranslations(
    List<DetectedString> allItems,
    AiImportResult result,
  ) {
    if (result.errors.isNotEmpty) {
      return AiApplyResult(
        applied: 0,
        skippedEmpty: const [],
        missingIds: const [],
        unknownIds: const [],
        errors: result.errors,
        codeWarnings: const [],
      );
    }

    final selected =
        allItems.where((i) => i.selected).toList(growable: false);
    final unknownIds = <int>[...result.unknownIds];
    final codeWarnings = <int>[];
    var applied = 0;

    for (final entry in result.translations.entries) {
      final id = entry.key;
      if (id < 1 || id > selected.length) {
        if (!unknownIds.contains(id)) unknownIds.add(id);
        continue;
      }
      final item = selected[id - 1];
      final tr = entry.value;
      item.translatedText = tr;
      applied++;
      if (_missingPlaceholders(item.originalText, tr).isNotEmpty) {
        codeWarnings.add(id);
      }
    }
    unknownIds.sort();
    codeWarnings.sort();

    final seenIds = <int>{
      ...result.translations.keys,
      ...result.skippedEmpty,
      ...unknownIds,
    };
    final missingIds = <int>[
      for (var id = 1; id <= selected.length; id++)
        if (!seenIds.contains(id)) id,
    ];

    return AiApplyResult(
      applied: applied,
      skippedEmpty: result.skippedEmpty,
      missingIds: missingIds,
      unknownIds: unknownIds,
      errors: const [],
      codeWarnings: codeWarnings,
    );
  }

  /// Placeholder/kode di teks asli yang hilang di terjemahan
  /// (dihitung sebagai multiset, jadi `\C[14]` dua kali harus ada
  /// dua kali di terjemahan). Memakai pola yang sama dengan
  /// [Translator.protectPlaceholders].
  static List<String> _missingPlaceholders(
    String original,
    String translation,
  ) {
    final (_, originalPh) = Translator.protectPlaceholders(original);
    final (_, translatedPh) = Translator.protectPlaceholders(translation);
    final origCount = <String, int>{};
    for (final p in originalPh) {
      origCount[p] = (origCount[p] ?? 0) + 1;
    }
    final trCount = <String, int>{};
    for (final p in translatedPh) {
      trCount[p] = (trCount[p] ?? 0) + 1;
    }
    final missing = <String>[];
    for (final entry in origCount.entries) {
      final have = trCount[entry.key] ?? 0;
      if (have < entry.value) missing.add(entry.key);
    }
    return missing;
  }
}

/// Hasil parse file terjemahan AI (JSON atau TXT).
class AiImportResult {
  const AiImportResult({
    required this.translations,
    required this.skippedEmpty,
    required this.unknownIds,
    required this.errors,
  });

  /// id -> terjemahan non-kosong yang valid. Kosong kalau ada error fatal.
  final Map<int, String> translations;

  /// Id yang terjemahannya kosong (tidak ditimpa).
  final List<int> skippedEmpty;

  /// Id di luar rentang yang dikenal.
  final List<int> unknownIds;

  /// Error fatal (JSON rusak, baris TXT tidak dikenali, id duplikat,
  /// ...). Kalau tidak kosong, hasil ini TIDAK boleh di-apply.
  final List<String> errors;

  bool get isValid => errors.isEmpty;
}

/// Hasil penerapan terjemahan hasil AI ke item yang terdeteksi.
class AiApplyResult {
  const AiApplyResult({
    required this.applied,
    required this.skippedEmpty,
    required this.missingIds,
    required this.unknownIds,
    required this.errors,
    required this.codeWarnings,
  });

  /// Jumlah terjemahan yang berhasil diterapkan.
  final int applied;

  /// Id yang terjemahannya kosong (di-skip, tidak ditimpa).
  final List<int> skippedEmpty;

  /// Id yang diexport tapi tidak ada di file import.
  final List<int> missingIds;

  /// Id di file import yang tidak dikenal (di luar jumlah item).
  final List<int> unknownIds;

  /// Error fatal dari parse (kalau ada, applied = 0).
  final List<String> errors;

  /// Id yang terjemahannya kehilangan minimal satu placeholder/kode
  /// escape yang ada di teks asli. Terjemahan tetap dipakai, tapi
  /// user perlu mengeceknya.
  final List<int> codeWarnings;
}
