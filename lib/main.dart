import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use -- Flutter 3.50 mendepresiasi material.dart (pengganti: package:material_ui), tapi API-nya masih jalan; ignore ini supaya `flutter analyze` lolos di Actions (runner pakai Flutter 3.50.1).
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'models/detected_string.dart';
import 'services/ai_exchange.dart';
import 'services/detector.dart';
import 'services/exporter.dart';
import 'services/translator.dart';
import 'services/zip_service.dart';

/// MIME type buat dialog simpan file_picker v13 (mimeType wajib diisi).
String _mimeTypeFor(String fileName) {
  switch (fileName.toLowerCase().split('.').last) {
    case 'xml':
      return 'text/xml';
    case 'json':
      return 'application/json';
    case 'txt':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'zip':
      return 'application/zip';
    default:
      return 'application/octet-stream';
  }
}

void main() {
  runApp(const GameTranslatorApp());
}

class GameTranslatorApp extends StatelessWidget {
  const GameTranslatorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Terjemah Game',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _step = 0;

  // Input
  String? _inputName;
  bool _isZip = false;
  List<int>? _zipBytes;
  ScannedFile? _singleFile;

  // Hasil scan
  ScanResult? _scan;
  String? _error;

  // Translate
  bool _translating = false;
  double _translateProgress = 0;
  String _status = '';

  List<DetectedString> get _items => _scan?.allItems ?? [];

  // ---------------------------------------------------------- Langkah 1 --
  Future<void> _pickFile() async {
    setState(() {
      _error = null;
      _status = '';
    });
    // file_picker v13: FilePicker.platform dihapus; pakai
    // FilePickerPlatform.instance. pickFiles langsung mengembalikan
    // List<PlatformFile> (kosong kalau user batal), tanpa withData —
    // isinya dibaca lewat readAsBytes() (jalan juga buat content:// di Android).
    final files = await FilePickerPlatform.instance.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xml', 'json', 'txt', 'csv', 'zip'],
    );
    if (files.isEmpty) return;
    final picked = files.single;
    final name = picked.name;
    late final Uint8List bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (_) {
      setState(() => _error = 'Tidak bisa membaca file $name.');
      return;
    }
    setState(() => _status = 'Memindai $name ...');
    try {
      if (name.toLowerCase().endsWith('.zip')) {
        final scan = ZipService.scanZip(bytes, zipName: name);
        setState(() {
          _inputName = name;
          _isZip = true;
          _zipBytes = bytes;
          _singleFile = null;
          _scan = scan;
          _step = 1;
          _status = '';
        });
      } else if (Detector.isSupported(name)) {
        final text = utf8.decode(bytes);
        final scanned = Detector.detect(name, text);
        if (scanned == null) {
          setState(() => _error = 'Format $name belum didukung.');
          return;
        }
        final scan = ScanResult(files: [scanned], skippedBinaries: []);
        setState(() {
          _inputName = name;
          _isZip = false;
          _zipBytes = null;
          _singleFile = scanned;
          _scan = scan;
          _step = 1;
          _status = '';
        });
      } else {
        setState(() => _error =
            'Format file tidak didukung. Pilih .xml, .json, .txt, .csv, atau .zip.');
      }
    } catch (e) {
      setState(() {
        _error = 'Gagal memindai file: $e';
        _status = '';
      });
    }
  }

  // ---------------------------------------------------------- Langkah 3 --
  Future<void> _translateAll() async {
    final items = _items.where((i) => i.selected).toList();
    if (items.isEmpty) {
      setState(() => _error = 'Tidak ada teks yang dipilih.');
      return;
    }
    final translator = Translator();
    setState(() {
      _translating = true;
      _translateProgress = 0;
      _error = null;
    });
    var failed = 0;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      try {
        item.translatedText = await translator.translate(item.originalText);
      } catch (_) {
        failed++;
        // Biarkan kosong: user tetap bisa edit manual per baris.
      }
      if (!mounted) return;
      setState(() => _translateProgress = (i + 1) / items.length);
    }
    translator.close();
    setState(() {
      _translating = false;
      _status = failed == 0
          ? 'Selesai: ${items.length} teks diterjemahkan.'
          : 'Selesai dengan $failed gagal (cek manual / coba lagi). '
              'Baris yang gagal tetap bisa diedit manual.';
    });
  }

  Future<void> _export() async {
    if (_scan == null || _inputName == null) return;
    setState(() {
      _error = null;
      _status = 'Menyiapkan file export ...';
    });
    try {
      late List<int> outBytes;
      late String outName;
      if (_isZip && _zipBytes != null) {
        final res = ZipService.exportZip(_zipBytes!, _items);
        outBytes = res.bytes;
        outName = ZipService.exportName(_inputName!);
        setState(() => _status =
            'ZIP dibuat: ${res.replacedFiles.length} file diganti, '
            'struktur folder sama seperti aslinya.');
      } else if (_singleFile != null) {
        final text = Exporter.exportTextFile(_singleFile!, _items);
        outBytes = utf8.encode(text);
        final base = _inputName!.split('.');
        final ext = base.length > 1 ? base.last : 'txt';
        final stem = base.sublist(0, base.length - 1).join('.');
        outName = '$stem-ID.$ext';
      } else {
        return;
      }
      // Simpan lewat dialog simpan; kalau user batal, tawarkan share sheet.
      // file_picker v13: saveFile mengembalikan Uri? (bukan String?) dan
      // mimeType wajib diisi.
      final uri = await FilePickerPlatform.instance.saveFile(
        dialogTitle: 'Simpan hasil terjemahan',
        fileName: outName,
        bytes: Uint8List.fromList(outBytes),
        mimeType: _mimeTypeFor(outName),
      );
      if (uri != null) {
        setState(() => _status = 'Tersimpan: ${uri.path}');
      } else {
        final dir = await getTemporaryDirectory();
        final tmp = File('${dir.path}/$outName');
        await tmp.writeAsBytes(outBytes);
        // share_plus v13: Share.shareXFiles deprecated; pakai SharePlus.
        await SharePlus.instance.share(
          ShareParams(files: [XFile(tmp.path)], text: 'Hasil $outName'),
        );
        setState(() => _status = 'Dibagikan lewat share sheet.');
      }
    } catch (e) {
      setState(() {
        _error = 'Gagal export: $e';
        _status = '';
      });
    }
  }

  // ------------------------------------------- Export / Import AI ------
  /// Nama dasar file export buat AI: stem file input + "-untuk-AI",
  /// atau "game" kalau inputnya ZIP.
  String _aiStem() {
    if (_isZip || _inputName == null) return 'game';
    final parts = _inputName!.split('.');
    return parts.length > 1
        ? parts.sublist(0, parts.length - 1).join('.')
        : _inputName!;
  }

  /// Export dialog yang dipilih ke satu file buat diterjemahkan AI
  /// (JSON atau TXT). Isi file: id + teks asli, terjemahan kosong.
  Future<void> _exportForAi({required bool json}) async {
    if (_scan == null) return;
    final selected = _items.where((i) => i.selected).toList();
    if (selected.isEmpty) {
      setState(() => _error = 'Tidak ada teks yang dipilih.');
      return;
    }
    final sourceName = _inputName ?? 'game';
    final ext = json ? 'json' : 'txt';
    final content = json
        ? AiExchange.exportJson(selected, sourceName: sourceName)
        : AiExchange.exportTxt(selected, sourceName: sourceName);
    final outName = '${_aiStem()}-untuk-AI.$ext';
    setState(() {
      _error = null;
      _status = 'Menyiapkan file untuk AI ...';
    });
    try {
      final uri = await FilePickerPlatform.instance.saveFile(
        dialogTitle:
            json ? 'Simpan file JSON buat AI' : 'Simpan file TXT buat AI',
        fileName: outName,
        bytes: Uint8List.fromList(utf8.encode(content)),
        mimeType: _mimeTypeFor(outName),
      );
      if (uri != null) {
        setState(() => _status =
            '${selected.length} teks diexport ke $outName. Kirim file ini '
            'ke AI, minta AI mengisi "translation" (JSON) / membalas '
            'format [001] yang sama (TXT). Jangan ubah nomor dan kode '
            'seperti \\C[14].');
      } else {
        final dir = await getTemporaryDirectory();
        final tmp = File('${dir.path}/$outName');
        await tmp.writeAsBytes(utf8.encode(content));
        await SharePlus.instance.share(
          ShareParams(files: [XFile(tmp.path)], text: 'File $outName'),
        );
        setState(() => _status = 'Dibagikan lewat share sheet.');
      }
    } catch (e) {
      setState(() {
        _error = 'Gagal export buat AI: $e';
        _status = '';
      });
    }
  }

  /// Import file hasil AI (JSON atau TXT) dan terapkan terjemahannya.
  /// Parse dulu sampai bersih: kalau ada error fatal (JSON rusak,
  /// id duplikat, baris tidak dikenali), TIDAK ada terjemahan yang
  /// diubah. Setelah import berhasil, Export Hasil biasa tetap bisa
  /// dipakai (Exporter memakai translatedText yang baru diisi).
  Future<void> _importAi() async {
    if (_scan == null) return;
    final files = await FilePickerPlatform.instance.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json', 'txt'],
    );
    if (files.isEmpty) return;
    final picked = files.single;
    late final String text;
    try {
      text = utf8.decode(await picked.readAsBytes());
    } catch (_) {
      setState(() => _error = 'Tidak bisa membaca file ${picked.name}.');
      return;
    }
    final ext = picked.name.toLowerCase().split('.').last;
    final result = ext == 'json'
        ? AiExchange.parseJson(text)
        : AiExchange.parseTxt(text);
    if (!result.isValid) {
      setState(() {
        _error = 'Import gagal: ${result.errors.join('; ')}';
        _status = '';
      });
      return;
    }
    final applied = AiExchange.applyTranslations(_items, result);
    final parts = <String>[
      '${applied.applied} diterapkan',
      '${applied.skippedEmpty.length} kosong di-skip',
      '${applied.missingIds.length} id hilang',
      '${applied.unknownIds.length} id tidak dikenal',
    ];
    if (applied.codeWarnings.isNotEmpty) {
      final shown = applied.codeWarnings.take(5).join(', ');
      final rest = applied.codeWarnings.length - 5;
      parts.add(
        'Perhatian, kode hilang di id: $shown'
        '${rest > 0 ? ' dan $rest lagi' : ''} — cek manual.',
      );
    }
    setState(() {
      _error = null;
      _status = 'Import AI selesai: ${parts.join(', ')}.';
    });
  }

  void _reset() {
    setState(() {
      _step = 0;
      _inputName = null;
      _isZip = false;
      _zipBytes = null;
      _singleFile = null;
      _scan = null;
      _error = null;
      _status = '';
      _translateProgress = 0;
    });
  }

  void _toggleAll(bool? value) {
    setState(() {
      for (final it in _items) {
        it.selected = value ?? true;
      }
    });
  }

  Future<void> _editTranslation(DetectedString item) async {
    final ctrl = TextEditingController(text: item.translatedText ?? '');
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit terjemahan'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.location,
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            Text(item.originalText),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Terjemahan (Indonesia)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
    if (saved != null) {
      setState(() => item.translatedText = saved);
    }
  }

  // --------------------------------------------------------------- UI ----
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Terjemah Game'),
        actions: [
          if (_scan != null)
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Mulai dari awal',
              onPressed: _reset,
            ),
        ],
      ),
      body: _step == 0
          ? _buildStepPick()
          : _step == 1
              ? _buildStepReview()
              : _buildStepExport(),
      bottomNavigationBar: _scan == null
          ? null
          : Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  if (_step > 0)
                    OutlinedButton(
                      onPressed: () => setState(() => _step--),
                      child: const Text('Kembali'),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton(
                      onPressed: _step == 1
                          ? () => setState(() => _step = 2)
                          : _step == 2
                              ? _export
                              : null,
                      child: Text(
                        _step == 1 ? 'Lanjut: Translate' : 'Export Hasil',
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildStepPick() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Langkah 1 — Pilih file game',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          const Text(
            'Pilih satu file teks (.xml, .json, .txt, .csv) atau satu file '
            '.zip berisi semua asset game. Kalau ZIP, aplikasi otomatis '
            'unzip dan memindai semua file teks di dalamnya.',
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _pickFile,
            icon: const Icon(Icons.folder_open),
            label: const Text('Pilih File / ZIP'),
          ),
          const SizedBox(height: 16),
          if (_status.isNotEmpty) Text(_status),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          const Spacer(),
          const Text(
            'Contoh: Spells.xml (One Step From Eden), file story Arknights '
            '.txt, atau ZIP berisi keduanya.',
            style: TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _buildStepReview() {
    final scan = _scan!;
    final total = scan.totalFound;
    final selected = scan.totalSelected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Langkah 2 — Cek hasil deteksi',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                '$_inputName — $total teks ketemu, $selected dipilih.'
                '${_isZip ? ' (${scan.files.length} file teks di-scan'
                    '${scan.skippedBinaries.isNotEmpty ? ', ${scan.skippedBinaries.length} file di-skip (binary / belum didukung)' : ''})' : ''}',
              ),
              Row(
                children: [
                  TextButton(
                    onPressed: () => _toggleAll(true),
                    child: const Text('Pilih semua'),
                  ),
                  TextButton(
                    onPressed: () => _toggleAll(false),
                    child: const Text('Batalkan semua'),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: total == 0
              ? const Center(
                  child: Text(
                    'Tidak ada teks yang terdeteksi di file ini.\n'
                    'Coba file lain, atau cek apakah file ini memang berisi dialog.',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.builder(
                  itemCount: _items.length,
                  itemBuilder: (ctx, i) {
                    final item = _items[i];
                    return Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: CheckboxListTile(
                        value: item.selected,
                        onChanged: (v) =>
                            setState(() => item.selected = v ?? true),
                        title: Text(
                          item.location,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.originalText),
                            if (item.isTranslated)
                              Text(
                                '→ ${item.translatedText}',
                                style: const TextStyle(
                                  color: Colors.teal,
                                ),
                              ),
                          ],
                        ),
                        secondary: IconButton(
                          icon: const Icon(Icons.edit),
                          tooltip: 'Edit terjemahan manual',
                          onPressed: () => _editTranslation(item),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildStepExport() {
    final scan = _scan!;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Langkah 3 — Translate & Export',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            '${scan.totalSelected} teks dipilih dari ${scan.totalFound} yang ketemu. '
            '${scan.totalTranslated} sudah diterjemahkan.',
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _translating ? null : _translateAll,
            icon: const Icon(Icons.translate),
            label: const Text('Terjemahkan Semua (EN → ID)'),
          ),
          if (_translating) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: _translateProgress),
            const SizedBox(height: 4),
            Text(
              'Menerjemahkan... ${(_translateProgress * 100).round()}%',
            ),
          ],
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _export,
            icon: const Icon(Icons.download),
            label: Text(
              _isZip ? 'Export ZIP (-ID.zip)' : 'Export File (-ID)',
            ),
          ),
          const SizedBox(height: 24),
          const Divider(),
          const Text(
            'Terjemah lewat AI (opsional)',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          const Text(
            'Export dialog jadi satu file, kirim ke AI (mis. Muse) untuk '
            'diterjemahkan, lalu import hasilnya balik. Nomor ID dan kode '
            'seperti \\C[14] jangan diubah AI.',
            style: TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => _exportForAi(json: true),
            icon: const Icon(Icons.code),
            label: const Text('Export buat AI (JSON)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => _exportForAi(json: false),
            icon: const Icon(Icons.text_snippet),
            label: const Text('Export buat AI (TXT)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _importAi,
            icon: const Icon(Icons.upload_file),
            label: const Text('Import hasil AI'),
          ),
          const SizedBox(height: 16),
          if (_status.isNotEmpty) Text(_status),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          const Spacer(),
          const Text(
            'Hasil export formatnya sama persis seperti aslinya, hanya teks '
            'yang dipilih yang berubah. Kalau ZIP, struktur folder di '
            'dalamnya juga sama persis.',
            style: TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }
}
