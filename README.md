# صندوق الأدوات | Toolbox

552 offline tools for Android, built in batches. No ads, no tracking, no
analytics — everything runs on your device. Internet is used only to check
for updates.

## v1.0.0 — Batch 1 (25 tools)

Photo Editor · Screenshot Studio · Image Compressor · Image Converter ·
PDF Editor · PDF Studio · Merge PDF · Split PDF · Compress PDF ·
Unlock PDF · Password Generator · Invoice Generator · Receipt Generator ·
Social Image Maker · CSV Studio · JSON Formatter · Color Picker ·
QR Code Generator · File Inspector · Markdown Editor · Gradient Generator ·
Regex Tester · Unit Converter · ZIP Creator · Word Counter

Plus: Arabic/English UI with device-language auto-detect, search in both
languages, favourites, recents, open/share any file into matching tools,
iPhone-style glass UI with spring motion.

## Install

Download `Toolbox-v1.0.0.apk` from Releases (arm64-v8a). Updates are checked
in Settings → Updates; small delta patches start with the next release,
with full-APK fallback.

## Build

Flutter 3.50.1 / Dart 3.14.0. `flutter pub get && flutter test &&
flutter build apk --release` (direct APK is arm64-v8a only via Gradle
abiFilters + packaging excludes).
