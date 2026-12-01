// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator/services/detector.dart';
import 'package:game_translator/services/exporter.dart';
import 'package:game_translator/services/translator.dart';
import 'package:game_translator/services/zip_service.dart';
import 'package:xml/xml.dart';

// Fixture asli (bukan buatan) yang ikut di-commit di test_assets/,
// supaya tes jalan di mana saja termasuk runner GitHub Actions.
// Dulu path-nya absolut ke /home/hatch/workspace/... sehingga 5 tes
// gagal di runner karena file-nya tidak ada di sana.
const _spellsXml = 'test_assets/Spells.xml';
const _arkTxt = 'test_assets/level_st_17-01.txt';

void main() {
  test('Deteksi Spells.xml asli (One Step From Eden, EN)', () {
    final content = File(_spellsXml).readAsStringSync();
    final scanned = Detector.detect('Spells.xml', content)!;
    print('Spells.xml: ${scanned.items.length} string ketemu');
    for (final it in scanned.items.take(3)) {
      print('  - ${it.location} = "${it.originalText}"');
    }
    // 801 spell: Name + Meta yang tidak kosong (+ sedikit Description).
    expect(scanned.items.length, greaterThan(1000));
    expect(scanned.items.first.location,
        contains('Spell[id=CampaignGun] > Name'));
    expect(scanned.items.first.originalText, 'Field Bracer');
    final firstMeta = scanned.items
        .firstWhere((i) => i.location.endsWith('> Meta'));
    expect(firstMeta.originalText, 'Fires small shots');
    // Yang di-skip: angka, id internal, kode aksi.
    expect(
      scanned.items.any((i) => i.originalText == 'Multishot'),
      isFalse,
    );
    expect(scanned.items.any((i) => i.originalText == 'true'), isFalse);
  });

  test('Export Spells.xml: hanya teks terpilih yang berubah, XML valid', () {
    final content = File(_spellsXml).readAsStringSync();
    final scanned = Detector.detect('Spells.xml', content)!;
    // "Terjemahkan" 3 item pertama saja dengan teks palsu yang jelas.
    for (var i = 0; i < 3; i++) {
      scanned.items[i].translatedText = '[ID] ${scanned.items[i].originalText}';
    }
    final out = Exporter.exportTextFile(scanned, scanned.items);
    final doc = XmlDocument.parse(out); // harus bisa di-parse lagi
    final spells = doc.findAllElements('Spell');
    expect(spells.length, 801);
    final metas = doc.findAllElements('Meta').toList();
    expect(metas.length, 793);
    // Item pertama adalah Name CampaignGun -> berubah.
    expect(doc.findAllElements('Name').first.innerText,
        startsWith('[ID]'));
    // Meta yang tidak dipilih tetap asli.
    final untouched = metas.firstWhere(
      (m) => m.innerText == 'Slows time',
      orElse: () => throw 'Meta "Slows time" hilang!',
    );
    expect(untouched.innerText, 'Slows time');
    print('Export Spells.xml OK: 801 Spell, 793 Meta, XML valid lagi');
  });

  test('Deteksi story Arknights 17-1 (.txt)', () {
    final content = File(_arkTxt).readAsStringSync();
    final scanned = Detector.detect('level_st_17-01.txt', content)!;
    print('Arknights 17-1: ${scanned.items.length} string ketemu');
    for (final it in scanned.items.take(3)) {
      print('  - ${it.location} = "${it.originalText}"');
    }
    expect(scanned.items.length, greaterThan(200));
    // Baris perintah tanpa teks harus di-skip.
    expect(
      scanned.items.any((i) => i.originalText.contains('Background')),
      isFalse,
    );
    // Dialog [name="..."] ketemu dengan speaker-nya.
    final dialog = scanned.items.firstWhere(
      (i) => i.location.contains('(Suara Kesal)'),
    );
    expect(dialog.originalText, contains('Boris'));
    // Sticker / Subtitle ketemu.
    expect(scanned.items.any((i) => i.location.contains('Sticker')),
        isTrue);
    expect(scanned.items.any((i) => i.location.contains('Subtitle')),
        isTrue);
    // animtext <p=1>/<p=2> ketemu.
    expect(scanned.items.any((i) => i.location.contains('animtext')),
        isTrue);
  });

  test('Export story Arknights: struktur baris sama, hanya teks berubah', () {
    final content = File(_arkTxt).readAsStringSync();
    final scanned = Detector.detect('level_st_17-01.txt', content)!;
    final before = content.split('\n');
    // "Terjemahkan" 5 item pertama.
    for (var i = 0; i < 5; i++) {
      scanned.items[i].translatedText = '[ID] ${scanned.items[i].originalText}';
    }
    final out = Exporter.exportTextFile(scanned, scanned.items);
    final after = out.split('\n');
    expect(after.length, before.length); // jumlah baris sama persis
    var changed = 0;
    for (var i = 0; i < before.length; i++) {
      if (before[i] != after[i]) changed++;
    }
    expect(changed, 5);
    // Speaker di baris dialog tidak rusak.
    expect(after.join('\n'), contains('[name="Suara Kesal"]'));
    print('Export Arknights OK: ${after.length} baris, $changed baris berubah');
  });

  test('Deteksi + export JSON contoh', () {
    final content =
        File('test_assets/sample_dialog.json').readAsStringSync();
    final scanned = Detector.detect('sample_dialog.json', content)!;
    print('sample_dialog.json: ${scanned.items.length} string ketemu');
    for (final it in scanned.items) {
      print('  - ${it.location} = "${it.originalText}"');
    }
    expect(scanned.items.length, 6);
    expect(scanned.items.first.location,
        contains('stages[0].dialogue[0].text'));
    // assetPath (path file) & angka harus di-skip.
    expect(
      scanned.items.any((i) => i.originalText.contains('assets/')),
      isFalse,
    );
    for (final it in scanned.items) {
      it.translatedText = '[ID] ${it.originalText}';
    }
    final out = Exporter.exportTextFile(scanned, scanned.items);
    final decoded = jsonDecode(out) as Map<String, dynamic>;
    expect(
      (decoded['stages'] as List)[0]['dialogue'][0]['text'],
      startsWith('[ID]'),
    );
    // Struktur lain tidak berubah.
    expect(decoded['settings']['assetPath'], 'assets/images/hero.png');
    expect(decoded['settings']['volume'], 80);
    expect(decoded['version'], 1);
    print('Export JSON OK: bisa di-parse lagi, struktur utuh');
  });

  test('Deteksi + export CSV contoh', () {
    final content = File('test_assets/sample_dialog.csv').readAsStringSync();
    final scanned = Detector.detect('sample_dialog.csv', content)!;
    print('sample_dialog.csv: ${scanned.items.length} string ketemu');
    for (final it in scanned.items) {
      print('  - ${it.location} = "${it.originalText}"');
    }
    expect(scanned.items.length, 6);
    for (final it in scanned.items) {
      it.translatedText = '[ID] ${it.originalText}';
    }
    final out = Exporter.exportTextFile(scanned, scanned.items);
    expect(out, contains('[ID] Hello, traveler!'));
    expect(out, contains('[ID] Hero'));
    expect(out.split('\n').first, 'id,name,text,note'); // header utuh
    print('Export CSV OK: header utuh, isi berubah');
  });

  test('Deteksi RPG Maker CommonEvents.json: dialog ketemu, perintah di-skip', () {
    final content =
        File('test_assets/rpgmaker_common_events.json').readAsStringSync();
    final scanned = Detector.detect('CommonEvents.json', content)!;
    print('RPG Maker CommonEvents: ${scanned.items.length} string ketemu');
    for (final it in scanned.items) {
      print('  - ${it.location} = "${it.originalText}"');
    }
    // Dialog 401 (termasuk yang pendek "Stop") + pilihan 102 + teks
    // berjalan 405 = 6. Baris yang isinya cuma kode warna (\C[14]) di-skip.
    expect(scanned.items.length, 6);
    expect(scanned.items[0].originalText,
        'This event has not been released yet.');
    expect(scanned.items[0].location, contains('dialog'));
    expect(scanned.items[1].originalText,
        contains('Please indicate the desired location.'));
    expect(scanned.items[2].originalText, 'Stop');
    expect(scanned.items[3].originalText, 'Yes');
    expect(scanned.items[3].location, contains('pilihan'));
    expect(scanned.items[4].originalText, 'No, thanks');
    expect(scanned.items[5].originalText,
        'Long ago, in a far away land...');
    expect(scanned.items[5].location, contains('teks berjalan'));
    // Yang di-skip: perintah plugin, nama file suara, nama event,
    // script, rumus, komentar, dan cabang pilihan 402 (duplikat 102).
    for (final bad in [
      'Heal7',
      'setBalloonLoop',
      'イベント開始',
      'Fortune Teller',
      'can be',
      'developer comment',
      r'$gameVariables',
    ]) {
      expect(scanned.items.any((i) => i.originalText.contains(bad)), isFalse,
          reason: '"$bad" tidak boleh ke-detect');
    }
  });

  test('Export RPG Maker CommonEvents.json: hanya teks tampil yang berubah', () {
    final content =
        File('test_assets/rpgmaker_common_events.json').readAsStringSync();
    final scanned = Detector.detect('CommonEvents.json', content)!;
    for (final it in scanned.items) {
      it.translatedText = '[ID] ${it.originalText}';
    }
    final out = Exporter.exportTextFile(scanned, scanned.items);
    final decoded = jsonDecode(out) as List<dynamic>;
    final ev1 = decoded[1] as Map<String, dynamic>;
    final ev2 = decoded[2] as Map<String, dynamic>;
    // Dialog 401 berubah di tempat yang tepat.
    expect((ev1['list'] as List)[1]['parameters'][0],
        startsWith('[ID] This event'));
    expect((ev2['list'] as List)[1]['parameters'][0],
        contains('Please indicate'));
    expect((ev2['list'] as List)[2]['parameters'][0], '[ID] Stop');
    // Pilihan 102 berubah, cabang 402-nya tetap (teks yang sama,
    // tapi itu label cabang, bukan teks tampil).
    expect((ev2['list'] as List)[4]['parameters'][0][0], '[ID] Yes');
    expect((ev2['list'] as List)[4]['parameters'][0][1], '[ID] No, thanks');
    expect((ev2['list'] as List)[5]['parameters'][1], 'Yes');
    // Teks berjalan 405 berubah.
    expect((ev2['list'] as List)[9]['parameters'][0],
        startsWith('[ID] Long ago'));
    // Yang lain tidak berubah: perintah, nama suara, nama event, script,
    // rumus, komentar.
    expect((ev1['list'] as List)[2]['parameters'][0], 'setBalloonLoop 0 0');
    expect((ev1['list'] as List)[3]['parameters'][0]['name'], 'Heal7');
    expect(ev1['name'], 'イベント開始');
    expect(ev2['name'], 'Fortune Teller');
    expect((ev2['list'] as List)[6]['parameters'][0],
        r'$gameVariables.setValue(1, 5);');
    expect((ev2['list'] as List)[7]['parameters'][4], "'can be'");
    expect((ev2['list'] as List)[8]['parameters'][0],
        contains('developer comment'));
    print('Export RPG Maker OK: dialog/pilihan berubah, perintah utuh');
  });

  test('Translator: placeholder tidak ikut diterjemahkan', () {
    const text = 'Deal {0} damage to %s and gain <color>bonus</color> [note]';
    final (protected, placeholders) =
        Translator.protectPlaceholders(text);
    expect(placeholders, ['{0}', '%s', '<color>', '</color>', '[note]']);
    expect(protected, isNot(contains('{0}')));
    // Simulasi hasil translate: token dikembalikan utuh.
    final restored = Translator.restorePlaceholders(protected, placeholders);
    expect(restored, text);
    print('Placeholder OK: $placeholders');
  });

  test('Translator: kode escape RPG Maker dilindungi', () {
    // \C[14] (warna), \V[181] (variabel), \n (ganti baris) harus jadi
    // token sebelum dikirim, lalu kembali utuh — kalau tidak, hasil
    // translate bisa menghilangkan backslash atau merusak kodenya.
    const text = r"Keputusan Itsuki naik \C[14]1% \C! Nilai \V[181] berubah.";
    final (protected, placeholders) = Translator.protectPlaceholders(text);
    expect(placeholders, [r'\C[14]', r'\C', r'\V[181]']);
    expect(protected, isNot(contains(r'\C')));
    expect(protected, isNot(contains(r'\V')));
    expect(Translator.restorePlaceholders(protected, placeholders), text);

    const speaker = r'\n<Fortune teller> Please indicate the location.';
    final (protected2, placeholders2) = Translator.protectPlaceholders(speaker);
    expect(placeholders2, [r'\n', '<Fortune teller>']);
    expect(Translator.restorePlaceholders(protected2, placeholders2), speaker);
    print('Escape RPG Maker OK: $placeholders + $placeholders2');
  });

  test('ZIP: scan rekursif, binary di-skip, export struktur sama', () {
    // --- Bangun ZIP contoh: Spells.xml + story Arknights + JSON + PNG dummy.
    final spells = File(_spellsXml).readAsBytesSync();
    final ark = File(_arkTxt).readAsBytesSync();
    final jsonSample =
        File('test_assets/sample_dialog.json').readAsBytesSync();
    final pngDummy = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
      0xFF, 0xD8, 0x00, 0x11, 0x22, 0x80, 0xFE, 0x99,
    ];
    final archive = Archive()
      ..addFile(ArchiveFile('assets/Data/Spells.xml', spells.length, spells))
      ..addFile(ArchiveFile(
          'story/obt/main/level_st_17-01.txt', ark.length, ark))
      ..addFile(ArchiveFile(
          'data/sample_dialog.json', jsonSample.length, jsonSample))
      ..addFile(ArchiveFile(
          'assets/images/hero.png', pngDummy.length, pngDummy));
    final zipBytes = ZipEncoder().encode(archive);

    // --- Scan.
    final scan = ZipService.scanZip(zipBytes, zipName: 'game-assets.zip');
    print('ZIP scan: ${scan.files.length} file teks, '
        '${scan.skippedBinaries.length} di-skip');
    for (final f in scan.files) {
      print('  - ${f.filePath}: ${f.items.length} string');
      for (final it in f.items.take(2)) {
        print('      ${it.location} = "${it.originalText}"');
      }
    }
    expect(scan.files.length, 3);
    expect(scan.skippedBinaries.length, 1);
    expect(scan.skippedBinaries.first, contains('hero.png'));
    final byFile = {for (final f in scan.files) f.filePath: f};
    expect(byFile['assets/Data/Spells.xml']!.items.length, greaterThan(1000));
    expect(byFile['story/obt/main/level_st_17-01.txt']!.items.length,
        greaterThan(200));
    expect(byFile['data/sample_dialog.json']!.items.length, 6);
    // Lokasi lengkap: nama file di ZIP + lokasi di dalam file.
    expect(byFile['assets/Data/Spells.xml']!.items.first.location,
        contains('Spells.xml > Spells > Spell[id=CampaignGun]'));

    // --- Export: "terjemahkan" 2 item per file.
    final items = scan.allItems;
    final perFileCount = <String, int>{};
    for (final it in items) {
      final n = perFileCount[it.filePath] ?? 0;
      if (n < 2) {
        it.translatedText = '[ID] ${it.originalText}';
        perFileCount[it.filePath] = n + 1;
      }
    }
    final result = ZipService.exportZip(zipBytes, items);
    expect(result.replacedFiles.length, 3);

    // --- Verifikasi ZIP hasil: bisa dibuka, struktur sama, binary utuh.
    final outArchive = ZipDecoder().decodeBytes(result.bytes);
    final inNames = archive.files.map((f) => f.name).toList();
    final outNames = outArchive.files.map((f) => f.name).toList();
    expect(outNames, inNames); // urutan & struktur sama persis
    final outPng = outArchive.files
        .firstWhere((f) => f.name.endsWith('hero.png'));
    expect(outPng.content as List<int>, pngDummy); // binary byte-identik
    final outSpells = utf8.decode(outArchive.files
        .firstWhere((f) => f.name.endsWith('Spells.xml'))
        .content as List<int>);
    final doc = XmlDocument.parse(outSpells);
    expect(doc.findAllElements('Spell').length, 801);
    expect(doc.findAllElements('Name').first.innerText, startsWith('[ID]'));
    final outTxt = utf8.decode(outArchive.files
        .firstWhere((f) => f.name.endsWith('level_st_17-01.txt'))
        .content as List<int>);
    // 755 baris + newline di akhir file = 756 segmen hasil split.
    expect(outTxt.split('\n').length, 756);
    print('Export ZIP OK: struktur sama, PNG byte-identik, isi berubah');
  });
}
