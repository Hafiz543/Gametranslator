import 'dart:convert';

import 'package:xml/xml.dart';

import '../models/detected_string.dart';
import 'detector.dart';

/// Export: tulis ulang file dengan format & struktur yang sama persis,
/// hanya teks yang dipilih (dan sudah ada terjemahannya) yang diganti.
///
/// Prinsip: deteksi ulang file asli dengan [Detector] (urutannya
/// deterministik), lalu ganti item ke-[refIndex] dengan [DetectedString.exportText].
/// Jadi duplikat teks tidak pernah salah sasaran.
class Exporter {
  /// Export satu file teks. Mengembalikan isi file baru (String).
  static String exportTextFile(ScannedFile file, List<DetectedString> items) {
    final selected = {
      for (final it in items.where((i) => i.selected)) it.refIndex: it,
    };
    switch (file.kind) {
      case SourceKind.xml:
        return _exportXml(file.originalContent, selected);
      case SourceKind.json:
        return _exportJson(file.originalContent, selected);
      case SourceKind.txt:
        return _exportTxt(file, selected);
      case SourceKind.csv:
        return _exportCsv(file.originalContent, selected);
    }
  }

  // ------------------------------------------------------------ XML ------
  static String _exportXml(
    String content,
    Map<int, DetectedString> selected,
  ) {
    final doc = XmlDocument.parse(content);
    final nodes = <XmlElement>[];
    _collectXmlTextNodes(doc.rootElement, nodes);
    for (final entry in selected.entries) {
      if (entry.key < nodes.length) {
        nodes[entry.key].innerText = entry.value.exportText;
      }
    }
    // pretty: false supaya indentasi / baris asli sebisa mungkin bertahan.
    // Deklarasi <?xml ...?> dan BOM dipertahankan manual di bawah.
    var out = doc.toXmlString(pretty: false);
    if (content.startsWith('﻿') && !out.startsWith('﻿')) {
      out = '﻿$out';
    }
    return out;
  }

  /// Kumpulkan node teks dalam urutan yang SAMA dengan Detector._walkXml.
  static void _collectXmlTextNodes(XmlElement el, List<XmlElement> out) {
    final directText = el.children
        .whereType<XmlText>()
        .map((n) => n.value)
        .join('')
        .trim();
    if (directText.isNotEmpty) {
      final lower = el.localName.toLowerCase();
      final take = Detector.xmlTextTags.contains(lower)
          ? Detector.isTranslatable(directText)
          : _looksLikeSentence(directText);
      if (take) out.add(el);
    }
    for (final child in el.children.whereType<XmlElement>()) {
      _collectXmlTextNodes(child, out);
    }
  }

  static bool _looksLikeSentence(String text) {
    final t = text.trim();
    if (t.length < 20 || !t.contains(' ') || !Detector.isTranslatable(t)) {
      return false;
    }
    // Daftar identifier dipisah koma bukan kalimat (lihat Detector).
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

  // ------------------------------------------------------------ JSON -----
  static String _exportJson(
    String content,
    Map<int, DetectedString> selected,
  ) {
    final decoded = jsonDecode(content);
    // Petakan refIndex -> JSON path dengan deteksi ulang.
    final probe = Detector.detect('probe.json', content)!;
    final paths = <int, List<dynamic>>{};
    _collectJsonPaths(decoded, [], probe, paths);
    final copy = jsonDecode(content);
    for (final entry in selected.entries) {
      final path = paths[entry.key];
      if (path == null) continue;
      _setJsonPath(copy, path, entry.value.exportText);
    }
    return const JsonEncoder.withIndent('  ').convert(copy);
  }

  static void _collectJsonPaths(
    dynamic node,
    List<dynamic> path,
    ScannedFile probe,
    Map<int, List<dynamic>> out,
  ) {
    // Urutan traversal sama dengan Detector._walkJson; cocokkan berdasarkan
    // urutan kemunculan string yang terdeteksi.
    if (node is Map) {
      node.forEach((key, value) {
        final childPath = [...path, key.toString()];
        if (value is String) {
          final lower = key.toString().toLowerCase();
          final take = Detector.jsonTextKeys.contains(lower)
              ? Detector.isTranslatable(value)
              : (value.trim().length >= 20 &&
                  value.contains(' ') &&
                  Detector.isTranslatable(value));
          if (take) out[out.length] = childPath;
        } else {
          _collectJsonPaths(value, childPath, probe, out);
        }
      });
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        _collectJsonPaths(node[i], [...path, i], probe, out);
      }
    }
  }

  static void _setJsonPath(dynamic node, List<dynamic> path, String value) {
    dynamic cur = node;
    for (var i = 0; i < path.length - 1; i++) {
      cur = cur[path[i]];
    }
    cur[path.last] = value;
  }

  // ------------------------------------------------------------ TXT ------
  static String _exportTxt(
    ScannedFile file,
    Map<int, DetectedString> selected,
  ) {
    if (selected.isEmpty) return file.originalContent;
    final lines = file.originalContent.split('\n');
    final textAttr = RegExp(r'text\s*=\s*"((?:[^"\\]|\\.)*)"');
    final nameLine = RegExp(r'^(\[name\s*=\s*"[^"]*"\])(.*)$');
    final animPart = RegExp(r'(<p=\d+>)(.*?)(</>)');

    // Kelompokkan item per nomor baris (diambil dari location "baris N").
    final byLine = <int, List<DetectedString>>{};
    for (final it in selected.values) {
      final m = RegExp(r'baris (\d+)').firstMatch(it.location);
      if (m != null) {
        byLine.putIfAbsent(int.parse(m.group(1)!), () => []).add(it);
      }
    }

    for (final entry in byLine.entries) {
      final idx = entry.key - 1;
      if (idx < 0 || idx >= lines.length) continue;
      var line = lines[idx];
      final hasCr = line.endsWith('\r');
      if (hasCr) line = line.substring(0, line.length - 1);
      var newLine = line;

      for (final it in entry.value) {
        if (it.location.contains('animtext')) {
          // Ganti isi <p=N>...</> ke-p yang sesuai urutan item animtext.
          var count = 0;
          final pNo = int.tryParse(
                RegExp(r'animtext p(\d+)').firstMatch(it.location)?.group(1) ??
                    '1',
              ) ??
              1;
          newLine = newLine.replaceAllMapped(animPart, (m) {
            count++;
            if (count == pNo) {
              return '${m.group(1)}${it.exportText}${m.group(3)}';
            }
            return m.group(0)!;
          });
        } else if (textAttr.hasMatch(newLine) &&
            newLine.trim().startsWith('[')) {
          // Ganti isi text="..." (escape balik ke format asli: \n literal).
          final escaped = it.exportText
              .replaceAll(r'\', r'\\')
              .replaceAll('"', r'\"')
              .replaceAll('\n', r'\n');
          newLine = newLine.replaceFirstMapped(textAttr, (m) {
            final whole = m.group(0)!;
            return whole.replaceFirst(m.group(1)!, escaped);
          });
        } else if (nameLine.hasMatch(newLine.trim())) {
          final m = nameLine.firstMatch(newLine)!;
          newLine = '${m.group(1)}${it.exportText}';
        } else if (!newLine.trim().startsWith('[')) {
          // Narasi polos: ganti seluruh baris.
          newLine = it.exportText;
        }
      }
      lines[idx] = hasCr ? '$newLine\r' : newLine;
    }
    return lines.join('\n');
  }

  // ------------------------------------------------------------ CSV ------
  static String _exportCsv(
    String content,
    Map<int, DetectedString> selected,
  ) {
    if (selected.isEmpty) return content;
    final probe = Detector.detect('probe.csv', content)!;
    // Petakan refIndex -> (baris, kolom) lewat deteksi ulang.
    final rows = _parseCsvRows(content);
    if (rows.isEmpty) return content;
    final header = rows.first;
    final positions = <int, (int, int)>{};
    var ref = 0;
    for (var r = 1; r < rows.length; r++) {
      for (var c = 0; c < rows[r].length; c++) {
        final cell = rows[r][c].trim();
        if (!Detector.isTranslatable(cell)) continue;
        final colName =
            c < header.length ? header[c].trim().toLowerCase() : '';
        final isTextCol = Detector.jsonTextKeys.contains(colName) ||
            colName.contains('text') ||
            colName.contains('dialog') ||
            colName.contains('desc') ||
            colName.contains('name') ||
            colName.contains('title') ||
            colName.contains('message');
        final take = isTextCol ||
            (cell.length >= 20 &&
                cell.contains(' ') &&
                Detector.isTranslatable(cell));
        if (take) positions[ref++] = (r, c);
      }
    }
    // positions harus sama urutannya dengan probe.items; pakai probe saja.
    assert(positions.length == probe.items.length);
    for (final entry in selected.entries) {
      final pos = positions[entry.key];
      if (pos != null) rows[pos.$1][pos.$2] = entry.value.exportText;
    }
    return rows.map(_encodeCsvRow).join('\n');
  }

  static List<List<String>> _parseCsvRows(String content) {
    // Reuse parser Detector lewat detect? Parser-nya private, jadi duplikasi
    // kecil di sini (sengaja: Exporter tidak bergantung ke private Detector).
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
    return rows;
  }

  static String _encodeCsvRow(List<String> row) => row.map((cell) {
        if (cell.contains(',') ||
            cell.contains('"') ||
            cell.contains('\n')) {
          return '"${cell.replaceAll('"', '""')}"';
        }
        return cell;
      }).join(',');
}

/// Hasil export ZIP: bytes ZIP baru + ringkasan file yang diganti.
class ZipExportResult {
  ZipExportResult({required this.bytes, required this.replacedFiles});
  final List<int> bytes;
  final List<String> replacedFiles;
}
