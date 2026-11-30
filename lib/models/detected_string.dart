/// Satu string yang berhasil dideteksi sebagai teks yang bisa diterjemahkan.
///
/// [filePath] adalah nama file sumber — untuk file tunggal isinya nama file,
/// untuk ZIP isinya path file di dalam ZIP, mis. `assets/Data/Spells.xml`.
/// [location] adalah lokasi yang tampil ke user, mis.
/// `Spells.xml > Spell[id=Thunder] > Meta` atau `baris 78 (Suara Kesal)`.
/// [refIndex] adalah urutan deteksi di dalam file itu (0, 1, 2, ...).
/// Export memakai urutan yang sama saat deteksi ulang, jadi penggantian teks
/// selalu jatuh ke tempat yang tepat meski teksnya duplikat.
enum SourceKind { xml, json, txt, csv }

class DetectedString {
  DetectedString({
    required this.filePath,
    required this.location,
    required this.originalText,
    required this.kind,
    required this.refIndex,
    this.selected = true,
    this.translatedText,
  });

  final String filePath;
  final String location;
  final String originalText;
  final SourceKind kind;
  final int refIndex;

  /// Dicentang = ikut diterjemahkan & ikut di-export.
  bool selected;

  /// Hasil terjemahan (null = belum diterjemahkan / masih manual).
  String? translatedText;

  /// Teks yang dipakai saat export: terjemahan kalau ada, kalau tidak ya asli.
  String get exportText =>
      (translatedText != null && translatedText!.trim().isNotEmpty)
          ? translatedText!
          : originalText;

  bool get isTranslated =>
      translatedText != null && translatedText!.trim().isNotEmpty;

  DetectedString copy() => DetectedString(
        filePath: filePath,
        location: location,
        originalText: originalText,
        kind: kind,
        refIndex: refIndex,
        selected: selected,
        translatedText: translatedText,
      );
}

/// Hasil scan satu file (tunggal atau satu file di dalam ZIP).
class ScannedFile {
  ScannedFile({
    required this.filePath,
    required this.kind,
    required this.items,
    required this.originalContent,
  });

  final String filePath;
  final SourceKind kind;
  final List<DetectedString> items;

  /// Isi asli file (teks). Dipakai lagi saat export supaya struktur
  /// file dipertahankan.
  final String originalContent;
}

/// Hasil scan keseluruhan input (file tunggal atau ZIP).
class ScanResult {
  ScanResult({required this.files, required this.skippedBinaries});

  final List<ScannedFile> files;

  /// File di dalam ZIP yang di-skip karena binary (gambar, audio, ...).
  final List<String> skippedBinaries;

  List<DetectedString> get allItems =>
      files.expand((f) => f.items).toList();

  int get totalFound => allItems.length;

  int get totalSelected => allItems.where((i) => i.selected).length;

  int get totalTranslated => allItems.where((i) => i.isTranslated).length;
}
