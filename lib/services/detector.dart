import 'dart:convert';

import 'package:xml/xml.dart';

import '../models/detected_string.dart';

/// Satu string yang terdeteksi di JSON: path-nya (key String / index
/// int) + teksnya + label arti (khusus RPG Maker, mis. 'dialog').
typedef _JsonHit = ({List<dynamic> path, String text, String? tag});

/// Deteksi otomatis string yang bisa diterjemahkan di file game.
///
/// Didukung: XML, JSON, TXT (gaya story Arknights), CSV.
/// Aturan umum [isTranslatable]: skip angka murni, URL, path file, kode,
/// dan teks tanpa huruf. Tag/key yang dikenal sebagai teks selalu diambil,
/// tag/key lain hanya diambil kalau isinya mirip kalimat (panjang + spasi).
class Detector {
  // ---------------------------------------------------------------- XML ---
  /// Tag XML yang isinya hampir pasti teks untuk diterjemahkan.
  static const xmlTextTags = {
    'description',
    'desc',
    'meta',
    'text',
    'dialog',
    'dialogue',
    'name',
    'title',
    'subtitle',
    'flavor',
    'flavour',
    'message',
    'content',
    'line',
    'label',
    'hint',
    'button',
    'caption',
    'summary',
    'note',
    'info',
    'prompt',
    'option',
  };

  /// Key JSON yang valuenya hampir pasti teks untuk diterjemahkan.
  static const jsonTextKeys = {
    'text',
    'dialog',
    'dialogue',
    'description',
    'desc',
    'name',
    'displayname',
    'title',
    'subtitle',
    'message',
    'content',
    'line',
    'label',
    'caption',
    'summary',
    'value',
  };

  /// Apakah [text] layak diterjemahkan?
  /// Skip: kosong, angka murni, tanpa huruf, URL, path/nama file, kode.
  static bool isTranslatable(String text) {
    final t = text.trim();
    if (t.isEmpty || t.length < 2) return false;
    // Harus ada minimal satu huruf (latin / CJK / aksara lain).
    if (!RegExp(r'\p{L}', unicode: true).hasMatch(t)) return false;
    final lower = t.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return false;
    }
    // Satu token tanpa spasi yang mirip path / nama file / id internal.
    // Contoh: bg_black, 73_i01_1, assets/bg.png, com.game.id
    // Tapi JANGAN buang dialog satu kata yang diakhiri titik ("Ilia.",
    // "Diam.", "Ya.") — itu dialog asli, bukan path.
    if (!t.contains(' ') &&
        RegExp(r'^[A-Za-z0-9_./\\\-]+$').hasMatch(t) &&
        (t.contains('/') ||
            t.contains(r'\') ||
            t.contains('_') ||
            RegExp(r'\.[A-Za-z0-9]{2,4}$').hasMatch(t))) {
      return false;
    }
    // Baris yang isinya cuma placeholder / tanda baca.
    if (RegExp(r'^[\s\p{P}]+$', unicode: true).hasMatch(t)) return false;
    return true;
  }

  /// Tag non-daftar-putih tetap diambil kalau isinya mirip kalimat.
  static bool _looksLikeSentence(String text) {
    final t = text.trim();
    if (t.length < 20 || !t.contains(' ') || !isTranslatable(t)) {
      return false;
    }
    // Daftar identifier dipisah koma bukan kalimat,
    // mis. <Tags>Player, BonusNG, SkipTest, PvP</Tags>.
    if (t.contains(',')) {
      final segments = t.split(',');
      if (segments.length >= 2 &&
          segments.every(
            (s) => s.trim().isNotEmpty && !s.trim().contains(' '),
          )) {
        return false;
      }
    }
    return true;
  }

  /// Deteksi dari isi file berdasarkan ekstensi nama file.
  /// Mengembalikan null kalau ekstensi tidak didukung.
  static ScannedFile? detect(String filePath, String content) {
    final ext = filePath.split('.').last.toLowerCase();
    switch (ext) {
      case 'xml':
        return _detectXml(filePath, content);
      case 'json':
        return _detectJson(filePath, content);
      case 'txt':
        return _detectTxt(filePath, content);
      case 'csv':
        return _detectCsv(filePath, content);
      default:
        return null;
    }
  }

  static bool isSupported(String filePath) {
    final ext = filePath.split('.').last.toLowerCase();
    return {'xml', 'json', 'txt', 'csv'}.contains(ext);
  }

  // ------------------------------------------------------------ XML ------
  static ScannedFile _detectXml(String filePath, String content) {
    final items = <DetectedString>[];
    final base = filePath.split('/').last;
    try {
      final doc = XmlDocument.parse(content);
      _walkXml(doc.rootElement, base, items);
    } on XmlParserException {
      // File XML rusak: fallback ke scan berbasis regex per baris supaya
      // user tetap dapat daftar, bukan error kosong.
      _detectXmlFallback(base, content, items);
    }
    return ScannedFile(
      filePath: filePath,
      kind: SourceKind.xml,
      items: items,
      originalContent: content,
    );
  }

  static void _walkXml(
    XmlElement el,
    String base,
    List<DetectedString> items, [
    String parentPath = '',
  ]) {
    final tag = el.localName;
    final idAttr = el.getAttribute('itemID') ??
        el.getAttribute('id') ??
        el.getAttribute('name');
    final label = idAttr != null ? '$tag[id=$idAttr]' : tag;
    final path = parentPath.isEmpty ? label : '$parentPath > $label';

    // Teks langsung di dalam tag ini (bukan dari anak).
    final directText = el.children
        .whereType<XmlText>()
        .map((n) => n.value)
        .join('')
        .trim();
    if (directText.isNotEmpty) {
      final lower = tag.toLowerCase();
      final take = xmlTextTags.contains(lower)
          ? isTranslatable(directText)
          : _looksLikeSentence(directText);
      if (take) {
        items.add(DetectedString(
          filePath: '',
          location: '$base > $path',
          originalText: directText,
          kind: SourceKind.xml,
          refIndex: items.length,
        ));
      }
    }
    for (final child in el.children.whereType<XmlElement>()) {
      _walkXml(child, base, items, path);
    }
  }

  static void _detectXmlFallback(
    String base,
    String content,
    List<DetectedString> items,
  ) {
    final re = RegExp(r'<(\w+)(?:\s+[^>]*)?>([^<]{2,})</\1>');
    for (final m in re.allMatches(content)) {
      final tag = m.group(1)!;
      final text = m.group(2)!.trim();
      final lower = tag.toLowerCase();
      final take = xmlTextTags.contains(lower)
          ? isTranslatable(text)
          : _looksLikeSentence(text);
      if (take) {
        items.add(DetectedString(
          filePath: '',
          location: '$base > $tag',
          originalText: text,
          kind: SourceKind.xml,
          refIndex: items.length,
        ));
      }
    }
  }

  // ------------------------------------------------------------ JSON -----
  static ScannedFile _detectJson(String filePath, String content) {
    final items = <DetectedString>[];
    final base = filePath.split('/').last;
    try {
      final decoded = jsonDecode(content);
      for (final hit in _scanJson(decoded)) {
        final label = _jsonPathLabel(hit.path);
        final suffix = hit.tag != null ? ' · ${hit.tag}' : '';
        items.add(DetectedString(
          filePath: '',
          location: '$base > $label$suffix',
          originalText: hit.text,
          kind: SourceKind.json,
          refIndex: items.length,
        ));
      }
    } catch (_) {
      // JSON rusak: tidak ada yang bisa dideteksi dengan aman.
    }
    return ScannedFile(
      filePath: filePath,
      kind: SourceKind.json,
      items: items,
      originalContent: content,
    );
  }

  /// Kumpulkan semua string terdeteksi di JSON, dalam urutan traversal.
  static List<_JsonHit> _scanJson(dynamic node) {
    final hits = <_JsonHit>[];
    _collectJson(node, [], hits);
    return hits;
  }

  /// Kumpulkan path JSON semua string terdeteksi, urut sama dengan deteksi.
  /// Dipakai Exporter supaya refIndex -> path selalu cocok dengan deteksi
  /// (aturan deteksi tidak boleh diduplikasi di dua tempat).
  static List<List<dynamic>> collectJsonPaths(dynamic decoded) {
    return _scanJson(decoded).map((h) => h.path).toList();
  }

  /// Path JSON -> label lokasi, mis. ['stages', 0, 'dialogue', 0, 'text']
  /// jadi 'stages[0].dialogue[0].text'.
  static String _jsonPathLabel(List<dynamic> path) {
    final buf = StringBuffer();
    for (var i = 0; i < path.length; i++) {
      final p = path[i];
      if (p is int) {
        buf.write('[$p]');
      } else {
        if (i > 0) buf.write('.');
        buf.write(p);
      }
    }
    return buf.toString();
  }

  static void _collectJson(
    dynamic node,
    List<dynamic> path,
    List<_JsonHit> hits,
  ) {
    if (node is Map) {
      // --- RPG Maker: event dengan daftar perintah (CommonEvents.json,
      // Map*.json, Troops.json). Hanya teks tampil yang diambil; perintah
      // (356), script (355/655), nama file suara, nama event, dan rumus
      // (122) di-skip. Map yang punya "list" tidak punya "pages".
      final list = node['list'];
      if (_isRpgMakerCommandList(list)) {
        _collectRpgMakerCommands(list as List, [...path, 'list'], hits);
        return;
      }
      final pages = node['pages'];
      if (pages is List) {
        var handled = false;
        for (var i = 0; i < pages.length; i++) {
          final page = pages[i];
          if (page is Map) {
            final pageList = page['list'];
            if (_isRpgMakerCommandList(pageList)) {
              _collectRpgMakerCommands(
                  pageList as List, [...path, 'pages', i, 'list'], hits);
              handled = true;
            }
          }
        }
        if (handled) return; // sisa key event (image, dsb.) bukan teks.
      }
      // --- JSON biasa.
      node.forEach((key, value) {
        final childPath = [...path, key.toString()];
        if (value is String) {
          final lower = key.toString().toLowerCase();
          final take = jsonTextKeys.contains(lower)
              ? isTranslatable(value)
              : _looksLikeSentence(value);
          if (take) hits.add((path: childPath, text: value, tag: null));
        } else {
          _collectJson(value, childPath, hits);
        }
      });
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        final el = node[i];
        final childPath = [...path, i];
        if (el is String) {
          // String polos di dalam list (mis. array dialog): hanya kalau
          // mirip kalimat — id / kode pendek tetap di-skip.
          if (_looksLikeSentence(el)) {
            hits.add((path: childPath, text: el, tag: null));
          }
        } else {
          _collectJson(el, childPath, hits);
        }
      }
    }
    // Angka / bool / null di-skip.
  }

  /// Daftar perintah RPG Maker: list yang semua elemennya Map dan
  /// minimal satu punya `code` (int) + `parameters` (List).
  static bool _isRpgMakerCommandList(dynamic value) {
    if (value is! List || value.isEmpty) return false;
    var commands = 0;
    for (final el in value) {
      if (el is! Map) return false;
      if (el['code'] is int && el['parameters'] is List) commands++;
    }
    return commands > 0;
  }

  /// Perintah RPG Maker yang teksnya tampil di game:
  /// 401 = baris dialog, 405 = teks berjalan, 102 = pilihan.
  /// Perintah lain (356 plugin command, 355/655 script, 250 suara,
  /// 122 rumus, 108/408 komentar, 402 cabang pilihan, ...) di-skip.
  static void _collectRpgMakerCommands(
    List commands,
    List<dynamic> path,
    List<_JsonHit> hits,
  ) {
    for (var i = 0; i < commands.length; i++) {
      final cmd = commands[i] as Map;
      final code = cmd['code'] as int;
      final params = cmd['parameters'] as List;
      if (code == 401 || code == 405) {
        if (params.isNotEmpty && params[0] is String) {
          final text = params[0] as String;
          if (_isRpgMakerText(text)) {
            hits.add((
              path: [...path, i, 'parameters', 0],
              text: text,
              tag: code == 401 ? 'dialog' : 'teks berjalan',
            ));
          }
        }
      } else if (code == 102) {
        if (params.isNotEmpty && params[0] is List) {
          final choices = params[0] as List;
          for (var j = 0; j < choices.length; j++) {
            final choice = choices[j];
            if (choice is String && _isRpgMakerText(choice)) {
              hits.add((
                path: [...path, i, 'parameters', 0, j],
                text: choice,
                tag: 'pilihan',
              ));
            }
          }
        }
      }
    }
  }

  /// Teks RPG Maker layak diterjemahkan kalau setelah kode escape
  /// (\C[14], \V[181], \n, ...) dihapus masih ada hurufnya.
  /// Mencegah baris yang isinya cuma kode warna ikut ke-detect.
  static bool _isRpgMakerText(String text) {
    final stripped = text
        .replaceAll(RegExp(r'\\[A-Za-z]+\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'\\[A-Za-z]'), '');
    return isTranslatable(stripped);
  }

  // ------------------------------------------------------------ TXT ------
  /// Format story Arknights (torappu/ArkArchive):
  /// - `[Sticker(..., text="...")]` / `[Subtitle(text="...", ...)]`
  /// - `[name="Speaker"]Dialog...`
  /// - baris narasi polos (tidak diawali `[`)
  /// - `[animtext(...)]<p=1>...</> <p=2>...</>`
  /// Baris perintah lain (`[Background]`, `[Character]`, ...) di-skip.
  static ScannedFile _detectTxt(String filePath, String content) {
    final items = <DetectedString>[];
    final base = filePath.split('/').last;
    final lines = content.split('\n');
    final textAttr = RegExp(r'text\s*=\s*"((?:[^"\\]|\\.)*)"');
    final nameLine = RegExp(r'^\[name\s*=\s*"([^"]*)"\](.*)$');
    final animPart = RegExp(r'<p=\d+>(.*?)</>');

    for (var i = 0; i < lines.length; i++) {
      final lineNo = i + 1;
      var line = lines[i];
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;

      // 1) Atribut text="..." di baris perintah (Sticker / Subtitle / dll).
      final textMatch = textAttr.firstMatch(line);
      if (textMatch != null && trimmed.startsWith('[')) {
        final raw = _unescape(textMatch.group(1)!);
        if (isTranslatable(raw)) {
          final cmd = RegExp(r'^\[(\w+)').firstMatch(trimmed)?.group(1) ?? '?';
          final idMatch =
              RegExp(r'id\s*=\s*"([^"]*)"').firstMatch(line)?.group(1);
          final where = idMatch != null ? '$cmd[id=$idMatch]' : cmd;
          items.add(DetectedString(
            filePath: '',
            location: '$base > baris $lineNo · $where',
            originalText: raw,
            kind: SourceKind.txt,
            refIndex: items.length,
          ));
        }
        continue;
      }

      // 2) [name="Speaker"]Dialog
      final nameMatch = nameLine.firstMatch(trimmed);
      if (nameMatch != null) {
        final speaker = nameMatch.group(1)!;
        final dialog = nameMatch.group(2)!.trim();
        if (isTranslatable(dialog)) {
          items.add(DetectedString(
            filePath: '',
            location: '$base > baris $lineNo ($speaker)',
            originalText: dialog,
            kind: SourceKind.txt,
            refIndex: items.length,
          ));
        }
        continue;
      }

      // 3) [animtext...]<p=1>...</> <p=2>...</>
      if (trimmed.startsWith('[animtext')) {
        var p = 1;
        for (final m in animPart.allMatches(line)) {
          final text = m.group(1)!.trim();
          if (isTranslatable(text)) {
            items.add(DetectedString(
              filePath: '',
              location: '$base > baris $lineNo · animtext p$p',
              originalText: text,
              kind: SourceKind.txt,
              refIndex: items.length,
            ));
          }
          p++;
        }
        continue;
      }

      // 4) Baris narasi polos (bukan perintah [...]) .
      if (!trimmed.startsWith('[')) {
        if (isTranslatable(trimmed)) {
          items.add(DetectedString(
            filePath: '',
            location: '$base > baris $lineNo · narasi',
            originalText: trimmed,
            kind: SourceKind.txt,
            refIndex: items.length,
          ));
        }
        continue;
      }

      // 5) Baris perintah lain: di-skip.
    }
    return ScannedFile(
      filePath: filePath,
      kind: SourceKind.txt,
      items: items,
      originalContent: content,
    );
  }

  static String _unescape(String s) =>
      s.replaceAll(r'\n', '\n').replaceAll(r'\"', '"').replaceAll(r'\\', r'\');

  // ------------------------------------------------------------ CSV ------
  static ScannedFile _detectCsv(String filePath, String content) {
    final items = <DetectedString>[];
    final base = filePath.split('/').last;
    final rows = _parseCsv(content);
    if (rows.isEmpty) {
      return ScannedFile(
        filePath: filePath,
        kind: SourceKind.csv,
        items: items,
        originalContent: content,
      );
    }
    final header = rows.first;
    for (var r = 1; r < rows.length; r++) {
      final row = rows[r];
      for (var c = 0; c < row.length; c++) {
        final cell = row[c].trim();
        if (!isTranslatable(cell)) continue;
        final colName = c < header.length && header[c].trim().isNotEmpty
            ? header[c].trim()
            : 'kolom ${c + 1}';
        final lower = colName.toLowerCase();
        // Kolom id / angka / kode di-skip kecuali isinya mirip kalimat.
        final isTextCol = jsonTextKeys.contains(lower) ||
            lower.contains('text') ||
            lower.contains('dialog') ||
            lower.contains('desc') ||
            lower.contains('name') ||
            lower.contains('title') ||
            lower.contains('message');
        if (!isTextCol && !_looksLikeSentence(cell)) continue;
        items.add(DetectedString(
          filePath: '',
          location: '$base > $colName · baris ${r + 1}',
          originalText: cell,
          kind: SourceKind.csv,
          refIndex: items.length,
        ));
      }
    }
    return ScannedFile(
      filePath: filePath,
      kind: SourceKind.csv,
      items: items,
      originalContent: content,
    );
  }

  /// Parser CSV sederhana (mendukung petik ganda & koma di dalam petik).
  static List<List<String>> _parseCsv(String content) {
    final rows = <List<String>>[];
    var row = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < content.length; i++) {
      final ch = content[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < content.length && content[i + 1] == '"') {
            buf.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          buf.write(ch);
        }
      } else if (ch == '"') {
        inQuotes = true;
      } else if (ch == ',') {
        row.add(buf.toString());
        buf.clear();
      } else if (ch == '\n' || ch == '\r') {
        if (ch == '\r' && i + 1 < content.length && content[i + 1] == '\n') {
          i++;
        }
        row.add(buf.toString());
        buf.clear();
        rows.add(row);
        row = <String>[];
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty || row.isNotEmpty) {
      row.add(buf.toString());
      rows.add(row);
    }
    return rows.where((r) => r.any((c) => c.trim().isNotEmpty)).toList();
  }
}
