# Vinote

Vinote adalah workspace catatan lokal yang dibuat dengan Zig. UI desktop
menggunakan SDL2, OpenGL, dan Dear ImGui melalui C API; konten disimpan dalam
satu database SQLite di komputer pengguna.
Font yang dibundel beserta lisensinya tersedia di `assets/fonts/`.

## Fitur

- Editor berbasis blok: paragraf, judul, daftar, to-do, kutipan, callout, dan kode.
- Pintasan Markdown dan menu sisipkan blok (`/`).
- Papan tugas dengan kolom To do, In progress, dan Done; kartu dapat dipindah.
- Halaman favorit, ikon dan sampul, sampah dengan pemulihan, serta ekspor Markdown.
- Palet perintah/pencarian, tema terang dan gelap, dan penyimpanan otomatis.
- Pemeriksaan dan staging pembaruan dari GitHub Releases tanpa menimpa executable
  yang sedang berjalan; pembaruan diterapkan saat Vinote dibuka kembali.
- GitHub Actions untuk tes dan build Linux, macOS, dan Windows pada arsitektur
  runner yang tersedia.

## Persyaratan

- Zig 0.17.1
- SDL2, OpenGL, SQLite3, dan toolchain C++17

Di Debian/Ubuntu, dependensi sistem dapat dipasang dengan:

```sh
sudo apt install libsdl2-dev libgl-dev libsqlite3-dev
```

Di macOS Intel, pasang SDL2 2.32.10 dari DMG resmi ke
`/Library/Frameworks/SDL2.framework`. Di Apple Silicon, gunakan Homebrew;
SQLite3 disediakan oleh SDK macOS:

```sh
brew install sdl2
```

Di Windows, instal SDL2 dan SQLite melalui vcpkg dengan triplet
`x64-windows-static`.

## Membangun dan menjalankan

```sh
zig build
zig build run
```

Untuk menyertakan versi rilis pada executable, gunakan
`zig build -Dversion=1.2.3`. Workflow CI dan release berada di
`.github/workflows/`. Push tag versi seperti `v1.2.3` untuk membuat GitHub
Release dengan checksum `SHA256SUMS`, paket macOS `.app` (termasuk SDL2),
arsip Linux/Windows, dan executable yang digunakan updater. Tidak ada aset
unduhan atau pembaruan otomatis sebelum tag pertama diterbitkan.

Pembaruan dapat diperiksa dengan `zig-out/bin/vinote --update` atau pintasan
`Ctrl+U`; versi yang diunduh dan diverifikasi dengan SHA-256 akan dijalankan
saat aplikasi dibuka kembali. Di macOS updater mengunduh paket `.app` lengkap
dan mengekstraknya di direktori data pengguna. SHA-256 memeriksa integritas
unduhan, tetapi manifest checksum tidak ditandatangani terpisah.

Database default berada di `~/.local/share/vinote/vinote.db` di Linux/macOS dan
`%LOCALAPPDATA%/Vinote/vinote.db` di Windows. Lokasinya dapat diubah dengan
`--db <path>`, variabel `VINOTE_DB`, atau `XDG_DATA_HOME`.
Jalankan `zig build test` untuk tes.

Opsi tambahan:

```sh
zig-out/bin/vinote --help
zig-out/bin/vinote --theme light --view board
zig-out/bin/vinote --screenshot /tmp/vinote.png --size 1440x900
```

Pintasan utama: `Ctrl+K` mencari/membuka palet, `Ctrl+N` membuat halaman,
`Ctrl+J` membuka jurnal hari ini, `Ctrl+B` menampilkan sidebar, `Ctrl+E`
mengekspor halaman, `Ctrl+S` menyimpan, dan `F1` menampilkan daftar pintasan.
