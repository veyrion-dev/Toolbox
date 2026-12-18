import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:toolbox/cat_image3.dart';
import 'package:toolbox/tools_image3.dart';

img.Image solid(int w, int h, int r, int g, int b) {
  final image = img.Image(width: w, height: h, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(r, g, b, 255));
  return image;
}

void main() {
  test('catalogue has exactly the 25 spec tools', () {
    expect(catImage3.length, 25);
    expect(catImage3.map((t) => t.id).toSet().length, 25);
    expect(
      catImage3.map((t) => t.id),
      containsAll([
        'add-caption-to-image',
        'app-icon-generator',
        'blur-and-redact',
        'extract-pdf-images',
        'favicon-generator',
        'green-screen-remover',
        'image-watermark',
        'images-to-pdf',
        'meme-generator',
        'pdf-to-images',
        'pixelate',
        'remove-watermark-from-image',
        'signature-extractor',
        'sprite-sheet-generator',
      ]),
    );
    for (final tool in catImage3) {
      expect(tool.nameEn, isNotEmpty);
      expect(tool.nameAr, isNotEmpty);
      expect(tool.descEn, isNotEmpty);
      expect(tool.descAr, isNotEmpty);
      expect(tool.keywords, isNotEmpty);
    }
  });

  test('chroma key makes green transparent, keeps subject', () {
    final image = solid(40, 40, 0, 200, 0);
    img.fillRect(
      image,
      x1: 15,
      y1: 15,
      x2: 25,
      y2: 25,
      color: img.ColorRgba8(200, 30, 30, 255),
    );
    final out = keyOutColor(image, target: (0, 200, 0), tolerance: 0.2);
    expect(out.getPixel(2, 2).a, 0);
    expect(out.getPixel(20, 20).a, 255);
    expect(out.getPixel(20, 20).r, greaterThan(150));
  });

  test('white removal keys enclosed white too', () {
    final image = solid(30, 30, 255, 255, 255);
    img.drawRect(
      image,
      x1: 5,
      y1: 5,
      x2: 25,
      y2: 25,
      color: img.ColorRgba8(0, 0, 0, 255),
      thickness: 3,
    );
    final out = whiteToTransparent(image, threshold: 0.85);
    expect(out.getPixel(15, 15).a, 0); // inside the box
    expect(out.getPixel(5, 15).a, 255); // the stroke
  });

  test('signature extract keeps ink, trims paper', () {
    final image = solid(100, 60, 250, 250, 245);
    img.drawLine(
      image,
      x1: 30,
      y1: 40,
      x2: 70,
      y2: 20,
      color: img.ColorRgba8(10, 10, 60, 255),
      thickness: 3,
    );
    final out = signatureExtract(image, threshold: 0.55);
    expect(out.width, lessThan(100));
    expect(out.height, lessThan(60));
    var opaque = 0;
    for (final p in out) {
      if (p.a > 128) opaque++;
    }
    expect(opaque, greaterThan(20));
  });

  test('blur and pixelate only change the region', () {
    final image = solid(60, 60, 120, 120, 120);
    for (var y = 20; y < 40; y++) {
      for (var x = 20; x < 40; x++) {
        image.setPixelRgba(x, y, (x * 37) % 255, (y * 53) % 255, 90, 255);
      }
    }
    const region = (x: 0.33, y: 0.33, w: 0.34, h: 0.34);
    final blurred = blurRegion(image, region, radius: 8);
    expect(blurred.getPixel(2, 2).r, 120);
    expect(blurred.getPixel(30, 30).r, isNot(image.getPixel(30, 30).r));
    final pixelated = pixelateRegion(image, region, block: 10);
    expect(pixelated.getPixel(2, 2).r, 120);
    // Neighbouring pixels inside one block share a colour.
    expect(pixelated.getPixel(22, 22).r, pixelated.getPixel(25, 25).r);
  });

  test('inpaint fills a watermark area from surroundings', () {
    // Smooth horizontal gradient with a dark blob in the middle.
    final image = img.Image(width: 80, height: 60, numChannels: 4);
    for (var y = 0; y < 60; y++) {
      for (var x = 0; x < 80; x++) {
        image.setPixelRgba(x, y, 100 + x, 150, 200, 255);
      }
    }
    img.fillRect(
      image,
      x1: 35,
      y1: 25,
      x2: 45,
      y2: 35,
      color: img.ColorRgba8(0, 0, 0, 255),
    );
    final out = inpaintRegion(image, (x: 0.42, y: 0.4, w: 0.16, h: 0.2));
    final centre = out.getPixel(40, 30);
    expect(centre.r, greaterThan(110)); // near gradient value 140, not black
    expect(centre.g, greaterThan(120));
    expect(out.getPixel(2, 2).r, 102); // untouched
  });

  test('generators produce sized, non-blank images', () {
    final pattern = patternImage(
      width: 120,
      height: 90,
      kind: PatternKind.dots,
      fg: const Color(0xFF000000),
      bg: const Color(0xFFFFFFFF),
      cell: 30,
      thickness: 6,
    );
    expect(pattern.width, 120);
    expect(pattern.getPixel(15, 15).r, lessThan(60)); // a dot
    final mesh = meshGradientImage(
      width: 60,
      height: 40,
      colors: const [Color(0xFFFF0000), Color(0xFF0000FF)],
    );
    expect(mesh.getPixel(0, 0).a, 255);
    final noise = noiseTextureImage(
      width: 60,
      height: 40,
      dark: const Color(0xFF000000),
      light: const Color(0xFFFFFFFF),
    );
    final values = noise.map((p) => p.r.toInt()).toSet();
    expect(values.length, greaterThan(10));
    final bg = backgroundImage(
      width: 60,
      height: 90,
      kind: BackgroundKind.mesh,
      colors: const [Color(0xFF0A84FF), Color(0xFF30D5C8)],
    );
    expect(bg.height, 90);
    final placeholder = placeholderImage(
      width: 200,
      height: 100,
      bg: const Color(0xFFCCCCCC),
      fg: const Color(0xFF333333),
    );
    expect(placeholder.getPixel(0, 0).r, lessThan(90)); // border
  });

  test('css pattern is copyable CSS', () {
    final css = cssPattern(
      kind: PatternKind.grid,
      fg: const Color(0xFF112233),
      bg: const Color(0xFFFFFFFF),
      cell: 40,
      thickness: 2,
    );
    expect(css, contains('background-image:'));
    expect(css, contains('#112233'));
    expect(css, contains('40px 40px'));
  });

  test('icon packs contain the expected sizes', () {
    final src = solid(256, 256, 10, 132, 255);
    final app = appIconFiles(src);
    expect(app.keys, contains('ios/Icon-1024.png'));
    expect(app.keys, contains('android/mipmap-xxxhdpi/ic_launcher.png'));
    expect(app.keys, contains('play-store-icon-512.png'));
    final fav = faviconFiles(src);
    expect(fav.keys, contains('favicon.ico'));
    expect(fav['favicon.ico']!.sublist(0, 4), [0, 0, 1, 0]); // ICO magic
    expect(fav.keys, contains('apple-touch-icon.png'));
    expect(fav.keys, contains('site.webmanifest'));
    final icon = img.decodeImage(app['ios/Icon-180.png']!);
    expect(icon!.width, 180);
  });

  test('sprite packing places every sprite inside the sheet', () {
    final items = [
      ('a', solid(20, 10, 255, 0, 0)),
      ('b', solid(30, 30, 0, 255, 0)),
      ('c', solid(10, 40, 0, 0, 255)),
    ];
    final (sheet, entries) = packSprites(items, padding: 4);
    expect(entries.length, 3);
    for (final e in entries) {
      expect(e.x + e.w, lessThanOrEqualTo(sheet.width));
      expect(e.y + e.h, lessThanOrEqualTo(sheet.height));
    }
    expect(spriteCss(entries, 's.png'), contains('.sprite-a'));
    expect(
      jsonDecode(spriteJson(entries, sheet.width, sheet.height)),
      isA<Map>(),
    );
  });

  test('base64 data URI round-trips', () {
    final png = img.encodePng(solid(8, 8, 1, 2, 3));
    final uri = imageBase64(png, mime: 'image/png');
    expect(uri, startsWith('data:image/png;base64,'));
    expect(base64Decode(uri.split(',').last), png);
    final wrapped = imageBase64(png, mime: 'image/png', wrap: true);
    for (final line in wrapped.split('\n')) {
      expect(line.length, lessThanOrEqualTo(76 + 22));
    }
  });

  test('images to PDF, then extract and render back', () async {
    final red = img.encodePng(solid(120, 80, 220, 40, 40));
    final blue = img.encodeJpg(solid(90, 90, 40, 40, 220));
    final pdf = await imagesToPdf([red, blue], pageSize: 'a4');
    expect(String.fromCharCodes(pdf.sublist(0, 4)), '%PDF');

    final (images, skipped) = extractPdfImages(pdf);
    expect(images.length, greaterThanOrEqualTo(2));
    expect(skipped, 0);
    for (final image in images) {
      expect(image.width, greaterThan(0));
      expect(img.decodeImage(image.bytes), isNotNull);
    }

    final pages = renderPdfPages(pdf, dpi: 72);
    expect(pages.length, 2);
    // A4 at 72 DPI.
    expect(pages.first.width, inInclusiveRange(590, 600));
    expect(pages.first.height, inInclusiveRange(838, 848));
    // The red image is drawn somewhere near the centre.
    var foundRed = false;
    for (var y = 300; y < 540 && !foundRed; y += 6) {
      for (var x = 150; x < 450; x += 6) {
        final p = pages.first.getPixel(x, y);
        if (p.r > 160 && p.g < 110) foundRed = true;
      }
    }
    expect(foundRed, isTrue);
  });

  test('corner colour estimates the background', () {
    final image = solid(50, 50, 240, 240, 240);
    img.fillRect(
      image,
      x1: 20,
      y1: 20,
      x2: 30,
      y2: 30,
      color: img.ColorRgba8(0, 0, 0, 255),
    );
    final (r, g, b) = cornerColor(image);
    expect(r, greaterThan(230));
    expect(g, greaterThan(230));
    expect(b, greaterThan(230));
  });
}
