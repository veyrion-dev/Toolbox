# Toolbox

**552 offline tools for Android.** No ads, no tracking, no analytics —
everything runs on your device. Internet is used only to check for updates
and when you explicitly send a request in the HTTP Client tool.

## What's inside

- **Images (101)** — editor, converters, batch processing, filters and
  effects, watermark, background removal, mockups, GIF tools, metadata
- **PDF (61)** — merge/split/organize, editor and studio, stamps, sign,
  redact, protect/unlock, convert to and from text/images/Office/HTML
- **Developer (109)** — encoders, formatters/minifiers, JWT, hashes, keys,
  TOTP, regex suite, cron, network calculators, references, HTTP Client
- **Utilities (81)** — calculators, unit converters, date/time, QR and
  barcode suite with scanner, random generators, timers
- **Text (50)** — counters, analyzers, line tools, extractors, case and
  fancy text, Markdown suite, diff, encryption
- **Data (38)** — CSV studio, charts, JSON studio and utilities, YAML,
  statistics, mock data
- **Media (35)** — audio trim/fade/normalize/tempo/pitch, waveform and
  spectrogram, video trim/compress/crop/convert, GIF maker, recorders
- **Design (21)** — palettes, gradients, CSS generators, SVG suite
- **Business (20)** — invoices, quotes, receipts and other documents,
  business calculators
- **Social (16)** — social image maker and templates, captions, hashtags,
  thread tools
- **Files (12)** — ZIP creator/extractor/browser, batch rename, duplicate
  finder, hex viewer, file encryption
- **Security (8)** — password/passphrase/PIN/key generators, EXIF tools

Plus: English/Arabic UI with device-language auto-detect and instant
switching in Settings, search in both languages, favourites, recents,
open/share any file into matching tools, iPhone-style glass UI with spring
motion.

## Install

Download `Toolbox-v2.0.0.apk` from Releases (arm64-v8a). Updates are checked
in Settings → Updates and delivered as small delta patches with a full-APK
fallback.

## Build

Flutter 3.50.1 / Dart 3.14.0. `flutter pub get && flutter test &&
flutter build apk --release` (direct APK is arm64-v8a only via Gradle
abiFilters + packaging excludes).
