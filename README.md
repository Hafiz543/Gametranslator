# Terjemah Game — GameTranslator

Aplikasi Android (Flutter) penerjemah bahasa game all-in-one, simpel:
**pilih file → deteksi otomatis letak dialog/teks → translate → export.**
Dibuat untuk Fiz (gamer PS4 HEN + Arknights).

Repo: `Hafiz543/Gametranslator` (publik, dibuat manual di web GitHub).

## Fitur MVP (v0.1.0)

1. **Pilih file dari HP** (Storage Access Framework): `.xml`, `.json`,
   `.txt`, `.csv` — atau satu file **`.zip`** berisi semua asset game.
2. **Deteksi otomatis** string yang bisa diterjemahkan, lengkap dengan
   lokasinya:
   - XML: `Spells.xml > Spell[id=Thunder] > Meta` (tag `Description`,
     `Meta`, `Text`, `Dialog`, `Name`, `Title`, `Subtitle`, `Flavor`,
     `Message`, dll + text node lain yang mirip kalimat).
   - JSON: JSON path rekursif, mis. `stages[0].dialogue[2].text`
     (key `text`, `dialog`, `description`, `name`, `title`, ...).
   - TXT (gaya story Arknights): nomor baris + speaker,
     mis. `baris 78 (Suara Kesal)`; deteksi `text="..."` di
     `[Sticker]`/`[Subtitle]`, `[name="..."]Dialog`, narasi polos,
     dan `<p=1>/<p=2>` di `[animtext]`. Baris perintah lain di-skip.
   - CSV: nama kolom + nomor baris.
   - Yang di-skip: angka murni, id/path file, URL, kode.
   - Daftar hasil: lokasi, teks asli, checkbox pilih/batal pilih,
     total ketemu. Ketuk ikon edit untuk terjemahan manual per baris.
3. **Translate EN → ID** lewat API gratis tanpa API key
   (Google Translate endpoint publik, fallback MyMemory). Kalau API
   gagal, baris tetap bisa diedit manual. Placeholder dilindungi:
   `{0}`, `%s`, `%d`, `<...>` dan `[...]` tidak ikut diterjemahkan.
4. **Export** dengan format & struktur yang sama persis seperti file
   asli — hanya teks yang dipilih yang berubah:
   - File tunggal → `<nama-asli>-ID.<ext>` (dialog simpan / share sheet).
   - ZIP → `<nama-asli>-ID.zip`: struktur folder di dalamnya sama
     persis, file binary (gambar, audio, dll) disalin byte-identik,
     hanya file teks yang diterjemahkan yang diganti isinya.

UI 3 langkah: **1 Pilih File → 2 Cek Hasil Deteksi → 3 Translate & Export.**

## Cara build (lokal)

Butuh Flutter stable (diuji dengan 3.47.9) + Android SDK.

```bash
flutter pub get
flutter analyze
flutter test          # tes deteksi + export (pakai file asli Eden & Arknights)
flutter build apk --debug
```

APK debug ada di `build/app/outputs/flutter-apk/app-debug.apk`.
Karena aplikasi ini tidak ditandatangani khusus, uninstall aplikasi
dengan nama paket yang sama dulu sebelum install kalau sebelumnya
pernah install dari sumber lain.

## Cara build (GitHub Actions — tanpa Android SDK lokal)

Push kode ke repo `Hafiz543/Gametranslator`, workflow
`.github/workflows/build-apk.yml` otomatis build debug APK tiap push
ke `main`. Ambil APK-nya di tab **Actions → hasil run → Artifacts**.

## Cara pakai

1. Buka aplikasi → **Pilih File / ZIP**.
   - File tunggal: `Spells.xml`, file story `.txt`, `.json`, `.csv`.
   - ZIP: mis. ZIP berisi `assets/Data/Spells.xml` +
     `story/obt/main/level_st_17-01.txt` + gambar. Aplikasi unzip
     sendiri, scan semua file teks, skip file binary.
2. Cek daftar deteksi, uncentang yang tidak mau diterjemahkan,
   edit manual kalau perlu.
3. **Terjemahkan Semua** (butuh internet, tanpa API key), lalu
   **Export**. File hasil disimpan dengan nama `-ID`.
4. Pasang hasil ke game sesuai gamenya (tiap game beda cara — mis.
   PS4 One Step From Eden pakai GoldHEN AFR, Arknights pakai fork
   ArkArchive). Aplikasi ini hanya menyiapkan file terjemahannya.

## Batasan yang jujur (MVP)

- Deteksi bekerja untuk format teks umum (XML/JSON/TXT/CSV). File
  teks dengan format lain (`.ini`, `.lua`, `.yaml`, ...) di-skip dulu.
- Export XML/JSON ditulis ulang oleh parser: tag, atribut, dan
  struktur dipertahankan, tapi indentasi/whitespace bisa sedikit
  berubah. TXT/CSV dipertahankan per baris.
- Translate gratis tanpa key bisa kena limit kalau sekaligus
  ribuan string — kalau ada yang gagal, ulangi atau edit manual.
- Aplikasi ini **tidak** memasang terjemahan ke game secara otomatis
  dan **tidak** membypass proteksi game. Untuk PS4 tetap butuh
  konsol HEN; untuk Android tetap butuh install ulang / patch sesuai
  game masing-masing.

## Struktur kode

```
lib/
  main.dart                  UI 3 langkah (pilih → cek → translate/export)
  models/detected_string.dart
  services/
    detector.dart            deteksi XML/JSON/TXT/CSV (+ skip angka/URL/kode)
    translator.dart          Google Translate (tanpa key) + fallback MyMemory
    exporter.dart            tulis ulang file, hanya teks terpilih berubah
    zip_service.dart         scan ZIP rekursif + export ZIP struktur sama
test/
  detector_test.dart         tes deteksi + export pakai file asli Eden &
                             Arknights 17-1 + ZIP contoh (PNG dummy)
test_assets/
  sample_dialog.json / .csv  contoh kecil untuk tes
```
