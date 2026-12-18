import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:toolbox/cat_image2.dart';
import 'package:toolbox/core.dart';
import 'package:toolbox/tools_image2.dart';

img.Image sample({int w = 64, int h = 48}) {
  final image = img.Image(width: w, height: h, numChannels: 4);
  for (final p in image) {
    p.r = (p.x * 255 ~/ w);
    p.g = (p.y * 255 ~/ h);
    p.b = 128;
    p.a = 255;
  }
  return image;
}

Uint8List pngBytes() => img.encodePng(sample());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('catalogue', () {
    test('exactly 69 tools, unique ids, bilingual', () {
      expect(catImage2.length, 69);
      expect(catImage2.map((t) => t.id).toSet().length, 69);
      for (final t in catImage2) {
        expect(t.nameAr, isNotEmpty, reason: t.id);
        expect(t.nameEn, isNotEmpty, reason: t.id);
        expect(t.descAr, isNotEmpty, reason: t.id);
        expect(t.descEn, isNotEmpty, reason: t.id);
        expect(t.keywords, contains('صورة'), reason: t.id);
        expect(t.category, 'images', reason: t.id);
      }
      expect(catImage2.first.id, 'add-border-and-frame');
      expect(catImage2.last.id, 'windows-window-frame');
    });
  });

  group('engine', () {
    test('encode/decode round trip all formats', () {
      for (final fmt in ['jpg', 'png', 'webp', 'bmp', 'gif']) {
        final bytes = Img2.encode(sample(), fmt);
        final back = Img2.decode(bytes);
        expect(back, isNotNull, reason: fmt);
        expect(back!.width, 64, reason: fmt);
      }
    });

    test('cropRatio, circle, rounded, border dimensions/alpha', () {
      expect(Img2.cropRatio(sample(), 1).width, 48);
      final circle = Img2.circleCrop(sample());
      expect(circle.width, circle.height);
      expect(circle.getPixel(0, 0).a, 0);
      final rounded = Img2.rounded(sample(), 20);
      expect(rounded.getPixel(0, 0).a, 0);
      expect(rounded.getPixel(32, 24).a, 255);
      final framed = Img2.borderFrame(sample(), padding: 10, color: 0xFFFFFFFF);
      expect(framed.width, 84);
      expect(framed.height, 68);
      final shadowed = Img2.borderFrame(
        sample(),
        padding: 10,
        color: 0xFFFFFFFF,
        shadow: true,
      );
      expect(shadowed.width, greaterThan(framed.width));
    });

    test('all 21 effects and 10 filters produce images', () {
      expect(Img2.effectNames.length, 21);
      for (final e in Img2.effectNames) {
        final out = Img2.effect(
          sample(),
          e.$1,
          amount: 0.8,
          value: 12,
          color: 0xFF0A84FF,
          color2: 0xFFFF9F0A,
        );
        expect(out.width, 64, reason: e.$1);
        expect(Img2.encode(out, 'png'), isNotEmpty, reason: e.$1);
      }
      expect(Img2.filterNames.length, 10);
      for (final f in Img2.filterNames) {
        expect(Img2.filter(sample(), f.$1).width, 64, reason: f.$1);
      }
      // Invert actually inverts.
      final inv = Img2.effect(sample(), 'invert');
      expect(inv.getPixel(0, 0).r, 255);
      // Grayscale channels equal.
      final gray = Img2.effect(sample(), 'grayscale');
      final p = gray.getPixel(10, 10);
      expect(p.r, p.g);
      expect(p.g, p.b);
    });

    test('CVD simulation changes red for protanopia, achroma is gray', () {
      final red = img.Image(width: 4, height: 4, numChannels: 4)
        ..clear(img.ColorRgba8(255, 0, 0, 255));
      final sim = Img2.cvd(red, 'protanopia').getPixel(0, 0);
      expect(sim.r, lessThan(200));
      final ach = Img2.cvd(sample(), 'achromatopsia').getPixel(10, 10);
      expect(ach.r, ach.g);
      expect(ach.g, ach.b);
    });

    test('dominant colors + palette strip + hex', () {
      final two = img.Image(width: 40, height: 20, numChannels: 4);
      img.fillRect(
        two,
        x1: 0,
        y1: 0,
        x2: 29,
        y2: 19,
        color: img.ColorRgba8(255, 0, 0, 255),
      );
      img.fillRect(
        two,
        x1: 30,
        y1: 0,
        x2: 39,
        y2: 19,
        color: img.ColorRgba8(0, 0, 255, 255),
      );
      final colors = Img2.dominantColors(two, 4);
      expect(colors.length, greaterThanOrEqualTo(2));
      expect(hexOf(colors.first), '#FF0000');
      expect(Img2.paletteStrip(colors).width, 960);
    });

    test('ascii art shape and html', () {
      final art = Img2.asciiArt(sample(), width: 40);
      final lines = art.split('\n');
      expect(lines.first.length, 40);
      expect(lines.length, 15); // 48/64*40*0.5
      expect(Img2.asciiHtml(sample(), width: 20), contains('<span'));
    });

    test('combine, contact sheet, diff, mockups', () {
      final h = Img2.combine([sample(), sample(w: 32, h: 48)], gap: 4);
      expect(h.width, 64 + 4 + 32);
      final v = Img2.combine([sample(), sample()], vertical: true, gap: 2);
      expect(v.height, 48 + 2 + 48);
      final sheet = Img2.contactSheet(
        [('a.png', sample()), ('b.png', sample())],
        cols: 2,
        cellW: 200,
      );
      expect(sheet.width, greaterThan(400));
      final (diffImg, frac) = Img2.diff(sample(), sample());
      expect(frac, 0);
      expect(diffImg.width, 64);
      final (_, frac2) = Img2.diff(sample(), Img2.effect(sample(), 'invert'));
      expect(frac2, greaterThan(0.5));
      for (final kind in ['phone', 'laptop', 'browser', 'macos', 'windows']) {
        final m = Img2.mockup(
          sample(w: 320, h: 200),
          kind,
          label: 'example.com',
        );
        expect(m.height, greaterThan(200), reason: kind);
        expect(Img2.encode(m, 'png'), isNotEmpty, reason: kind);
      }
    });

    test('ico has multi-size header', () {
      final ico = Img2.makeIco(sample());
      expect(ico[0], 0);
      expect(ico[2], 1); // type ICO
      expect(ico[4], 6); // 6 sizes
    });

    test('zip round trip', () {
      final zip = Img2.zipFiles({
        'a.png': pngBytes(),
        'b.txt': Uint8List.fromList([1, 2]),
      });
      final back = ZipDecoder().decodeBytes(zip);
      expect(back.files.map((f) => f.name), containsAll(['a.png', 'b.txt']));
    });

    test('metadata text + sniff', () {
      final text = Img2.metadataText('x.png', pngBytes());
      expect(text, contains('64 × 48'));
      expect(text, contains('PNG chunks'));
      expect(Img2.sniffFormat(pngBytes()), 'PNG');
      expect(
        Img2.sniffFormat(
          Uint8List.fromList([
            0,
            0,
            0,
            24,
            ...'ftypavif'.codeUnits,
            0,
            0,
            0,
            0,
          ]),
        ),
        'AVIF',
      );
    });

    test('stripMetadata: JPEG APP1/COM removed losslessly', () {
      final jpg = img.encodeJpg(sample());
      // Splice an APP1 EXIF segment + COM after SOI.
      final exifPayload = 'Exif\x00\x00FAKEGPSDATA'.codeUnits;
      final app1 = [0xFF, 0xE1, 0, exifPayload.length + 2, ...exifPayload];
      final com = [0xFF, 0xFE, 0, 7, ...'hello'.codeUnits];
      final dirty = Uint8List.fromList([
        ...jpg.sublist(0, 2),
        ...app1,
        ...com,
        ...jpg.sublist(2),
      ]);
      expect(Img2.metadataText('x.jpg', dirty), contains('APP1'));
      final clean = Img2.stripMetadata(dirty);
      expect(clean.length, jpg.length);
      expect(Img2.decode(clean), isNotNull);
      expect(Img2.metadataText('x.jpg', clean), isNot(contains('APP1')));
    });

    test('stripMetadata: PNG text chunk removed, WebP EXIF removed', () {
      final png = pngBytes();
      // Build a tEXt chunk with a fake CRC (decoder may ignore CRC here,
      // but stripper must remove it regardless).
      final payload = 'Comment\x00secret-location'.codeUnits;
      final chunk = <int>[
        0,
        0,
        0,
        payload.length,
        ...'tEXt'.codeUnits,
        ...payload,
        0,
        0,
        0,
        0,
      ];
      final dirtyPng = Uint8List.fromList([
        ...png.sublist(0, 33),
        ...chunk,
        ...png.sublist(33),
      ]);
      final cleanPng = Img2.stripMetadata(dirtyPng);
      expect(cleanPng.length, png.length);
      expect(Img2.decode(cleanPng), isNotNull);

      final webp = Img2.encode(sample(), 'webp');
      final exifChunk = <int>[...'EXIF'.codeUnits, 4, 0, 0, 0, 1, 2, 3, 4];
      final dirtyWebp = Uint8List.fromList([...webp, ...exifChunk]);
      // Fix RIFF size.
      final size = dirtyWebp.length - 8;
      dirtyWebp[4] = size & 255;
      dirtyWebp[5] = (size >> 8) & 255;
      dirtyWebp[6] = (size >> 16) & 255;
      dirtyWebp[7] = (size >> 24) & 255;
      final cleanWebp = Img2.stripMetadata(dirtyWebp);
      expect(cleanWebp.length, webp.length);
      expect(Img2.decode(cleanWebp), isNotNull);
      expect(
        () => Img2.stripMetadata(Uint8List.fromList([1, 2, 3])),
        throwsFormatException,
      );
    });

    test('SVG rasterizer: rect/circle/path, viewBox scaling', () {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50">'
          '<rect x="0" y="0" width="100" height="50" fill="#ff0000"/>'
          '<circle cx="50" cy="25" r="10" fill="#0000ff"/>'
          '<path d="M0 50 L20 30 L40 50 Z" fill="#00ff00"/></svg>';
      final out = Img2.rasterizeSvg(svg, 200);
      expect(out, isNotNull);
      expect(out!.width, 200);
      expect(out.height, 100);
      final center = out.getPixel(100, 50);
      expect(center.b, greaterThan(200)); // blue circle
      final corner = out.getPixel(190, 10);
      expect(corner.r, greaterThan(200)); // red bg
      expect(Img2.rasterizeSvg('not svg', 100), isNull);
      // Stroke-only line + transform.
      const svg2 =
          '<svg viewBox="0 0 10 10"><g transform="translate(5 0)">'
          '<line x1="0" y1="5" x2="5" y2="5" stroke="#000" stroke-width="1"/></g></svg>';
      expect(Img2.rasterizeSvg(svg2, 100), isNotNull);
    });
  });

  group('widget smoke', () {
    Future<void> open(
      WidgetTester tester,
      String id, {
      PickedInput? input,
    }) async {
      final def = catImage2.firstWhere((t) => t.id == id);
      await tester.pumpWidget(MaterialApp(home: def.builder(input)));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text(def.nameEn), findsWidgets, reason: id);
      expect(tester.takeException(), isNull, reason: id);
    }

    testWidgets('several screens open with and without input', (tester) async {
      final input = PickedInput('sample.png', pngBytes());
      for (final id in [
        'blur-image',
        'batch-compressor',
        'avif-to-jpg',
        'image-effects',
        'image-filters',
        'browser-mockup',
        'color-extractor',
        'image-metadata',
        'svg-to-png',
        'remove-metadata',
        'image-compare',
        'image-viewer',
        'image-to-ascii-art',
        'duotone-effect',
        'image-resizer',
        'contact-sheet',
      ]) {
        await open(tester, id, input: input);
      }
      await open(tester, 'grayscale-image'); // no input
    });

    testWidgets('run grayscale end-to-end shows save/share', (tester) async {
      final def = catImage2.firstWhere((t) => t.id == 'grayscale-image');
      await tester.pumpWidget(
        MaterialApp(home: def.builder(PickedInput('sample.png', pngBytes()))),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.ensureVisible(find.text('Run'));
      await tester.tap(find.text('Run'));
      // compute() isolate needs real async time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 2)),
      );
      await tester.pump();
      await tester.scrollUntilVisible(find.text('Save'), 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pump();
      expect(find.text('Save'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
      expect(find.textContaining('sample-grayscale'), findsOneWidget);
    });

    testWidgets('metadata inspect shows dimensions', (tester) async {
      final def = catImage2.firstWhere((t) => t.id == 'image-dimensions');
      await tester.pumpWidget(
        MaterialApp(home: def.builder(PickedInput('sample.png', pngBytes()))),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.ensureVisible(find.text('Inspect'));
      await tester.tap(find.text('Inspect'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 2)),
      );
      await tester.pump();
      expect(find.textContaining('64 × 48'), findsWidgets);
    });
  });

  test('ascii bytes are utf8 text', () {
    final art = Img2.asciiArt(sample(), width: 20);
    expect(utf8.encode(art), isNotEmpty);
  });
}
