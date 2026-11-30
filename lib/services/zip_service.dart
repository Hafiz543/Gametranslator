import 'dart:convert';

import 'package:archive/archive.dart';

import '../models/detected_string.dart';
import 'detector.dart';
import 'exporter.dart';

/// Scan & export file ZIP berisi asset game.
///
/// Alur: unzip (di memori, tanpa tulis ke storage) -> scan rekursif semua
/// file teks (XML/JSON/TXT/CSV) dengan [Detector] yang sama seperti file
/// tunggal -> tampilkan lokasi lengkap `nama.zip > path/di/zip > lokasi`.
/// File binary (gambar, audio, dll) di-skip: dikenali dari ekstensi dan
/// dari gagal decode UTF-8.
class ZipService {
  /// Ekstensi yang pasti binary — langsung skip tanpa coba decode.
  static const binaryExtensions = {
    'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'tga', 'dds',
    'mp3', 'ogg', 'wav', 'flac', 'm4a',
    'mp4', 'webm', 'mov',
    'ttf', 'otf', 'woff', 'woff2',
    'bin', 'dat', 'pak', 'pck', 'unity3d', 'bundle',
    'dll', 'so', 'exe', 'prx', 'elf', 'sprx',
    'zip', 'rar', '7z', 'gz',
  };

  static bool isBinaryName(String name) {
    final ext = name.split('.').last.toLowerCase();
    return binaryExtensions.contains(ext);
  }

  /// Coba decode bytes sebagai teks UTF-8. Gagal -> binary.
  static String? tryDecodeText(List<int> bytes) {
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return null;
    }
  }

  /// Scan isi ZIP. [zipBytes] = bytes file .zip asli.
  static ScanResult scanZip(List<int> zipBytes, {String zipName = 'zip'}) {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final files = <ScannedFile>[];
    final skipped = <String>[];
    for (final file in archive.files) {
      if (file.isFile == false) continue;
      final name = file.name;
      if (name.endsWith('/')) continue;
      if (isBinaryName(name)) {
        skipped.add(name);
        continue;
      }
      if (!Detector.isSupported(name)) {
        // File teks lain (.ini, .lua, .yaml, ...) belum didukung di MVP:
        // di-skip tapi dicatat sebagai binary-skip? Tidak — bedakan:
        // masukkan ke skipped supaya user tahu file itu tidak diproses.
        skipped.add('$name (format belum didukung)');
        continue;
      }
      final text = tryDecodeText(file.content as List<int>);
      if (text == null) {
        skipped.add('$name (binary / bukan UTF-8)');
        continue;
      }
      final scanned = Detector.detect(name, text);
      if (scanned == null) continue;
      // Lokasi tampil: prefix path di dalam ZIP sudah ada di location
      // (Detector memakai nama file); untuk ZIP, location sudah berisi
      // nama file lengkap karena filePath = path di dalam ZIP.
      files.add(ScannedFile(
        filePath: name,
        kind: scanned.kind,
        items: scanned.items
            .map((it) => DetectedString(
                  filePath: name,
                  location: it.location,
                  originalText: it.originalText,
                  kind: it.kind,
                  refIndex: it.refIndex,
                ))
            .toList(),
        originalContent: text,
      ));
    }
    return ScanResult(files: files, skippedBinaries: skipped);
  }

  /// Buat ZIP baru dengan struktur folder yang SAMA persis: semua entry
  /// disalin apa adanya, hanya file teks yang ada terjemahannya yang
  /// diganti isinya. [allItems] = semua DetectedString (sudah ada
  /// translatedText / selected).
  static ZipExportResult exportZip(
    List<int> originalZipBytes,
    List<DetectedString> allItems,
  ) {
    final archive = ZipDecoder().decodeBytes(originalZipBytes);
    final byFile = <String, List<DetectedString>>{};
    for (final it in allItems) {
      byFile.putIfAbsent(it.filePath, () => []).add(it);
    }
    final replaced = <String>[];
    final out = Archive();
    for (final file in archive.files) {
      if (file.isFile == false) {
        out.addFile(file);
        continue;
      }
      final items = byFile[file.name];
      if (items == null || items.every((i) => !i.selected)) {
        out.addFile(file);
        continue;
      }
      final text = tryDecodeText(file.content as List<int>);
      final scanned = text == null
          ? null
          : Detector.detect(file.name, text);
      if (scanned == null) {
        out.addFile(file);
        continue;
      }
      // Sinkronkan selected/translated dari item UI ke salinan scan.
      final synced = scanned.items.map((probe) {
        final match = items.firstWhere(
          (i) => i.refIndex == probe.refIndex,
          orElse: () => probe,
        );
        return DetectedString(
          filePath: probe.filePath,
          location: probe.location,
          originalText: probe.originalText,
          kind: probe.kind,
          refIndex: probe.refIndex,
          selected: match.selected,
          translatedText: match.translatedText,
        );
      }).toList();
      final newContent = Exporter.exportTextFile(
        ScannedFile(
          filePath: file.name,
          kind: scanned.kind,
          items: synced,
          originalContent: text!,
        ),
        synced,
      );
      final newBytes = utf8.encode(newContent);
      out.addFile(ArchiveFile(
        file.name,
        newBytes.length,
        newBytes,
      ));
      replaced.add(file.name);
    }
    final bytes = ZipEncoder().encode(out);
    return ZipExportResult(bytes: bytes, replacedFiles: replaced);
  }

  /// Nama file export: `<nama-asli>-ID.zip`
  static String exportName(String originalName) {
    final base = originalName.split('/').last;
    if (base.toLowerCase().endsWith('.zip')) {
      return '${base.substring(0, base.length - 4)}-ID.zip';
    }
    return '$base-ID.zip';
  }
}
