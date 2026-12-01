// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator/models/detected_string.dart';
import 'package:game_translator/services/ai_exchange.dart';
import 'package:game_translator/services/detector.dart';
import 'package:game_translator/services/exporter.dart';
import 'package:xml/xml.dart';

const _spellsXml = 'test_assets/Spells.xml';

DetectedString _item(String text, {String file = 'test.json'}) =>
    DetectedString(
      filePath: file,
      location: 'test > $text',
      originalText: text,
      kind: SourceKind.json,
      refIndex: 0,
    );

void main() {
  test('Export JSON: format, id 1-based, hanya selected', () {
    final items = [
      _item('Hello, traveler!'),
      _item('We must protect the village.'),
      _item('Skip me', file: 'test.json')..selected = false,
    ];
    final out = AiExchange.exportJson(items.where((i) => i.selected).toList(),
        sourceName: 'sample_dialog.json');
    final doc = jsonDecode(out) as Map<String, dynamic>;
    expect(doc['app'], 'GameTranslator');
    expect(doc['version'], 1);
    expect(doc['source'], 'sample_dialog.json');
    expect(doc['count'], 2);
    final list = doc['items'] as List;
    expect(list.length, 2);
    expect(list[0]['id'], 1);
    expect(list[0]['source'], 'Hello, traveler!');
    expect(list[0]['translation'], '');
    expect(list[0]['file'], 'test.json');
    expect(list[1]['id'], 2);
    // Pretty: indent 2.
    expect(out, contains('\n  "items": ['));
    print('Export JSON OK: ${list.length} item, id 1-based');
  });

  test('Round-trip JSON Spells.xml: export -> isi -> import -> export file',
      () {
    final content = File(_spellsXml).readAsStringSync();
    final scanned = Detector.detect('Spells.xml', content)!;
    final first3 = scanned.items.take(3).toList();
    final exported =
        AiExchange.exportJson(first3, sourceName: 'Spells.xml');
    final doc = jsonDecode(exported) as Map<String, dynamic>;
    final items = doc['items'] as List;
    for (var i = 0; i < items.length; i++) {
      (items[i] as Map<String, dynamic>)['translation'] =
          '[ID-JSON] ${items[i]['source']}';
    }
    final result = AiExchange.parseJson(jsonEncode(doc));
    expect(result.isValid, isTrue);
    expect(result.errors, isEmpty);
    final applied = AiExchange.applyTranslations(scanned.items, result);
    expect(applied.applied, 3);
    expect(applied.codeWarnings, isEmpty);

    final out = Exporter.exportTextFile(scanned, scanned.items);
    final outDoc = XmlDocument.parse(out);
    expect(outDoc.findAllElements('Spell').length, 801);
    expect(outDoc.findAllElements('Name').first.innerText,
        startsWith('[ID-JSON]'));
    // Item ke-4 tidak disentuh.
    expect(scanned.items[3].translatedText, isNull);
    print('Round-trip JSON Spells OK: 3 diterapkan, XML tetap valid');
  });

  test('Round-trip JSON sample_dialog.json: teks jatuh di tempat benar', () {
    final content = File('test_assets/sample_dialog.json').readAsStringSync();
    final scanned = Detector.detect('sample_dialog.json', content)!;
    expect(scanned.items.length, 6);
    final exported = AiExchange.exportJson(scanned.items,
        sourceName: 'sample_dialog.json');
    final doc = jsonDecode(exported) as Map<String, dynamic>;
    for (final it in doc['items'] as List) {
      (it as Map<String, dynamic>)['translation'] =
          '[ID] ${it['source']}';
    }
    final result = AiExchange.parseJson(jsonEncode(doc));
    final applied = AiExchange.applyTranslations(scanned.items, result);
    expect(applied.applied, 6);
    expect(applied.missingIds, isEmpty);

    final out = Exporter.exportTextFile(scanned, scanned.items);
    final decoded = jsonDecode(out) as Map<String, dynamic>;
    expect((decoded['stages'] as List)[0]['dialogue'][0]['text'],
        startsWith('[ID] We must protect'));
    expect(decoded['settings']['assetPath'], 'assets/images/hero.png');
    expect(decoded['version'], 1);
    print('Round-trip JSON contoh OK: 6/6, struktur utuh');
  });

  test('Import JSON: alias "translated" diterima, kosong di-skip', () {
    const content = '''
{
  "app": "GameTranslator", "version": 1, "source": "x.json", "count": 3,
  "items": [
    {"id": 1, "source": "Hello", "translated": "Halo"},
    {"id": 2, "source": "World", "translation": ""},
    {"id": 3, "source": "Bye", "translation": "  "}
  ]
}
''';
    final result = AiExchange.parseJson(content);
    expect(result.isValid, isTrue);
    expect(result.translations, {1: 'Halo'});
    expect(result.skippedEmpty, [2, 3]);
    final items = [_item('Hello'), _item('World'), _item('Bye')];
    final applied = AiExchange.applyTranslations(items, result);
    expect(applied.applied, 1);
    expect(applied.skippedEmpty, [2, 3]);
    expect(items[0].translatedText, 'Halo');
    expect(items[1].translatedText, isNull);
    print('Alias translated + kosong di-skip OK');
  });

  test('Import JSON rusak -> error, tidak ada yang diterapkan', () {
    final items = [_item('Hello'), _item('World')];
    final result = AiExchange.parseJson('{ ini bukan json');
    expect(result.isValid, isFalse);
    expect(result.errors, isNotEmpty);
    expect(result.translations, isEmpty);
    final applied = AiExchange.applyTranslations(items, result);
    expect(applied.applied, 0);
    expect(applied.errors, isNotEmpty);
    expect(items[0].translatedText, isNull);
    expect(items[1].translatedText, isNull);

    // items bukan list juga fatal.
    final result2 = AiExchange.parseJson('{"items": "bukan list"}');
    expect(result2.isValid, isFalse);
    print('JSON rusak OK: ${result.errors.first}');
  });

  test('Import JSON: id duplikat fatal, id tidak dikenal di-unknown', () {
    const dup = '''
{"count": 2, "items": [
  {"id": 1, "translation": "Halo"},
  {"id": 1, "translation": "Halo lagi"}
]}
''';
    final dupResult = AiExchange.parseJson(dup);
    expect(dupResult.isValid, isFalse);
    expect(dupResult.errors.any((e) => e.contains('duplikat')), isTrue);
    expect(dupResult.translations, isEmpty);

    const unknown = '''
{"count": 2, "items": [
  {"id": 1, "translation": "Halo"},
  {"id": 99, "translation": "Tidak dikenal"}
]}
''';
    final unk = AiExchange.parseJson(unknown);
    expect(unk.isValid, isTrue);
    expect(unk.unknownIds, [99]);
    expect(unk.translations, {1: 'Halo'});
    print('JSON duplikat + unknown OK');
  });

  test('Round-trip TXT: newline asli + kode RPG Maker tetap utuh', () {
    final items = [
      _item('Baris satu\nBaris dua'),
      _item(r'Keputusan naik \C[14]1% dan \V[181] berubah.'),
      _item('Hello world, this is a test.'),
    ];
    final exported =
        AiExchange.exportTxt(items, sourceName: 'CommonEvents.json');
    // Header komentar + 3 baris item, tidak ada baris tambahan dari
    // newline asli (sudah di-escape jadi literal \n).
    expect(exported, startsWith('# GameTranslator'));
    expect(exported, contains('JANGAN ubah nomor'));
    expect(exported, contains(r'\C[14]'));
    final itemLines =
        exported.split('\n').where((l) => l.startsWith('[')).toList();
    expect(itemLines.length, 3);
    expect(itemLines[0], r'[001] Baris satu\nBaris dua');
    expect(itemLines[1], r'[002] Keputusan naik \\C[14]1% dan \\V[181] berubah.');

    // Balasan AI (format sama; kode boleh ditulis tanpa escape ganda).
    const reply = r'''[001] Baris satu ID\nBaris dua ID
[002] Keputusan naik \C[14]1% dan \V[181] berubah.
[003] Halo dunia, ini tes.''';
    final result = AiExchange.parseTxt(reply);
    expect(result.isValid, isTrue);
    final applied = AiExchange.applyTranslations(items, result);
    expect(applied.applied, 3);
    expect(applied.codeWarnings, isEmpty);
    expect(items[0].translatedText, 'Baris satu ID\nBaris dua ID');
    expect(items[1].translatedText,
        r'Keputusan naik \C[14]1% dan \V[181] berubah.');
    expect(items[2].translatedText, 'Halo dunia, ini tes.');
    print('Round-trip TXT OK: newline + kode utuh');
  });

  test('Import TXT: baris rusak fatal, duplikat fatal, kosong di-skip', () {
    final items = [_item('Hello'), _item('World')];

    // Baris rusak.
    final bad = AiExchange.parseTxt('[001] Halo\nini baris rusak\n[002] Dunia');
    expect(bad.isValid, isFalse);
    expect(bad.errors.any((e) => e.contains('Baris 2')), isTrue);
    expect(AiExchange.applyTranslations(items, bad).applied, 0);
    expect(items[0].translatedText, isNull);

    // Duplikat.
    final dup = AiExchange.parseTxt('[001] Halo\n[001] Halo lagi');
    expect(dup.isValid, isFalse);
    expect(dup.errors.any((e) => e.contains('duplikat')), isTrue);

    // Kosong di-skip, komentar + baris kosong diabaikan.
    final ok = AiExchange.parseTxt(
        '# komentar\n\n[001] Halo\n[002]   \n');
    expect(ok.isValid, isTrue);
    expect(ok.translations, {1: 'Halo'});
    expect(ok.skippedEmpty, [2]);
    final applied = AiExchange.applyTranslations(items, ok);
    expect(applied.applied, 1);
    expect(applied.skippedEmpty, [2]);
    expect(items[0].translatedText, 'Halo');
    expect(items[1].translatedText, isNull);
    print('TXT rusak/duplikat/kosong OK');
  });

  test('Import TXT: id tidak dikenal ketahuan saat apply', () {
    final items = [_item('Hello'), _item('World')];
    final result = AiExchange.parseTxt('[001] Halo\n[099] Tidak dikenal');
    expect(result.isValid, isTrue);
    final applied = AiExchange.applyTranslations(items, result);
    expect(applied.applied, 1);
    expect(applied.unknownIds, [99]);
    expect(applied.missingIds, [2]);
    expect(items[0].translatedText, 'Halo');
    print('TXT unknown id OK: unknown=[99], missing=[2]');
  });

  test('Code warning: kode hilang masuk warning tapi tetap diterapkan', () {
    final items = [_item(r'Naik \C[14]1% dan \V[181] berubah.')];
    final result = AiExchange.parseTxt('[001] Naik 1% dan berubah.');
    expect(result.isValid, isTrue);
    final applied = AiExchange.applyTranslations(items, result);
    expect(applied.applied, 1);
    expect(applied.codeWarnings, [1]);
    // Tetap dipakai — user yang mengecek warningnya.
    expect(items[0].translatedText, 'Naik 1% dan berubah.');

    // Kode lengkap -> tidak ada warning.
    final items2 = [_item(r'Naik \C[14]1% dan \V[181] berubah.')];
    final result2 =
        AiExchange.parseTxt(r'[001] Naik \C[14]1% dan \V[181] berubah.');
    final applied2 = AiExchange.applyTranslations(items2, result2);
    expect(applied2.codeWarnings, isEmpty);
    print('Code warning OK: hilang -> [1], lengkap -> []');
  });

  test('RPG Maker: export 3 item, import, export — perintah tidak berubah',
      () {
    final content =
        File('test_assets/rpgmaker_common_events.json').readAsStringSync();
    final scanned = Detector.detect('CommonEvents.json', content)!;
    expect(scanned.items.length, 6);
    // Export hanya 3 item pertama (dialog 401 x2 + "Stop").
    final first3 = scanned.items.take(3).toList();
    final exported = AiExchange.exportJson(first3,
        sourceName: 'CommonEvents.json');
    final doc = jsonDecode(exported) as Map<String, dynamic>;
    for (final it in doc['items'] as List) {
      (it as Map<String, dynamic>)['translation'] =
          '[ID] ${it['source']}';
    }
    final result = AiExchange.parseJson(jsonEncode(doc));
    final applied = AiExchange.applyTranslations(scanned.items, result);
    expect(applied.applied, 3);
    expect(applied.missingIds, [4, 5, 6]);

    final out = Exporter.exportTextFile(scanned, scanned.items);
    final decoded = jsonDecode(out) as List<dynamic>;
    final ev1 = decoded[1] as Map<String, dynamic>;
    final ev2 = decoded[2] as Map<String, dynamic>;
    expect((ev1['list'] as List)[1]['parameters'][0],
        startsWith('[ID] This event'));
    expect((ev2['list'] as List)[1]['parameters'][0],
        contains('Please indicate'));
    expect((ev2['list'] as List)[2]['parameters'][0], '[ID] Stop');
    // Pilihan 102 (tidak diexport) tetap asli, perintah tetap utuh.
    expect((ev2['list'] as List)[4]['parameters'][0][0], 'Yes');
    expect((ev1['list'] as List)[2]['parameters'][0], 'setBalloonLoop 0 0');
    expect((ev1['list'] as List)[3]['parameters'][0]['name'], 'Heal7');
    expect(ev1['name'], 'イベント開始');
    print('RPG Maker round-trip OK: 3 diterapkan, perintah utuh');
  });
}
