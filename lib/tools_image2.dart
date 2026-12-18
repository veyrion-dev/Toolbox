// Image tools, batch 2 (69 tools). All processing is on-device/offline
// using the `image` and `archive` packages only. Heavy work runs through
// compute() isolates. AVIF/HEIC/SVG limits are surfaced honestly in-app.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;

import 'core.dart';

const _gap = SizedBox(height: 14);
const _gapS = SizedBox(height: 8);
const _imgExts = ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif', 'tif', 'tiff'];

/// Named colors offered by tint/border/duotone tools (ARGB).
const img2Colors = <(String, String, int)>[
  ('أزرق', 'Blue', 0xFF0A84FF),
  ('أخضر', 'Green', 0xFF30D158),
  ('برتقالي', 'Orange', 0xFFFF9F0A),
  ('أحمر', 'Red', 0xFFFF453A),
  ('وردي', 'Pink', 0xFFFF2D78),
  ('بنفسجي', 'Violet', 0xFF5E5CE6),
  ('ذهبي', 'Gold', 0xFFC9A227),
  ('بني', 'Brown', 0xFF8B5A2B),
  ('أسود', 'Black', 0xFF1C1C1E),
  ('أبيض', 'White', 0xFFFFFFFF),
  ('رمادي', 'Gray', 0xFF8E8E93),
  ('سماوي', 'Teal', 0xFF30D5C8),
];

int _r(int argb) => (argb >> 16) & 255;
int _g(int argb) => (argb >> 8) & 255;
int _b(int argb) => argb & 255;
img.ColorRgba8 _col(int argb) =>
    img.ColorRgba8(_r(argb), _g(argb), _b(argb), (argb >> 24) & 255);
String hexOf(int argb) =>
    '#${_r(argb).toRadixString(16).padLeft(2, '0')}'
            '${_g(argb).toRadixString(16).padLeft(2, '0')}'
            '${_b(argb).toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();

/// Pure image engine (unit-tested in test/image2_test.dart).
class Img2 {
  static img.Image? decode(Uint8List bytes) {
    try {
      final d = img.decodeImage(bytes);
      if (d == null) return null;
      return img.bakeOrientation(d);
    } catch (_) {
      return null;
    }
  }

  static img.Image rgba(img.Image s) => s.numChannels == 4 && !s.hasPalette
      ? img.Image.from(s)
      : s.convert(numChannels: 4);

  static img.Image flatten(img.Image s, {int bg = 0xFFFFFFFF}) {
    final src = rgba(s);
    final out = img.Image(width: src.width, height: src.height, numChannels: 3);
    out.clear(_col(bg));
    img.compositeImage(out, src);
    return out;
  }

  static Uint8List encode(img.Image image, String fmt, {int quality = 88}) {
    switch (fmt) {
      case 'png':
        return img.encodePng(image);
      case 'webp':
        return img.encodeWebP(image, lossless: false, quality: quality);
      case 'bmp':
        return img.encodeBmp(flatten(image));
      case 'gif':
        return img.encodeGif(image);
      case 'ico':
        return makeIco(image);
      default: // jpg
        return img.encodeJpg(flatten(image), quality: quality);
    }
  }

  static String mimeOf(String fmt) => switch (fmt) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'gif' => 'image/gif',
    'ico' => 'image/x-icon',
    'zip' => 'application/zip',
    'txt' => 'text/plain',
    'html' => 'text/html',
    _ => 'image/jpeg',
  };

  static Uint8List zipFiles(Map<String, Uint8List> files) {
    final archive = Archive();
    files.forEach((name, bytes) {
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static img.Image cropRatio(
    img.Image s,
    double ratio, {
    double fx = 0.5,
    double fy = 0.5,
  }) {
    var w = s.width, h = (w / ratio).round();
    if (h > s.height) {
      h = s.height;
      w = (h * ratio).round();
    }
    w = w.clamp(1, s.width);
    h = h.clamp(1, s.height);
    final x = ((s.width - w) * fx.clamp(0, 1)).round();
    final y = ((s.height - h) * fy.clamp(0, 1)).round();
    return img.copyCrop(s, x: x, y: y, width: w, height: h);
  }

  static img.Image rounded(img.Image s, int radius) {
    final out = rgba(s);
    final r = radius.clamp(0, math.min(out.width, out.height) ~/ 2);
    if (r == 0) return out;
    for (final p in out) {
      final cx = p.x < r ? r : (p.x >= out.width - r ? out.width - r - 1 : p.x);
      final cy = p.y < r
          ? r
          : (p.y >= out.height - r ? out.height - r - 1 : p.y);
      final inCornerX = p.x < r || p.x >= out.width - r;
      final inCornerY = p.y < r || p.y >= out.height - r;
      if (inCornerX && inCornerY) {
        final dx = p.x - cx, dy = p.y - cy;
        final d = math.sqrt(dx * dx + dy * dy);
        if (d > r) {
          p.a = 0;
        } else if (d > r - 1.5) {
          p.a = (p.a * (r - d) / 1.5).round().clamp(0, 255);
        }
      }
    }
    return out;
  }

  static img.Image circleCrop(img.Image s, {int bg = 0}) {
    final side = math.min(s.width, s.height);
    final sq = img.copyCrop(
      s,
      x: (s.width - side) ~/ 2,
      y: (s.height - side) ~/ 2,
      width: side,
      height: side,
    );
    final out = rounded(sq, side ~/ 2);
    if (bg != 0) {
      final canvas = img.Image(width: side, height: side, numChannels: 4);
      canvas.clear(_col(bg));
      img.compositeImage(canvas, out);
      return canvas;
    }
    return out;
  }

  static img.Image borderFrame(
    img.Image s, {
    required int padding,
    required int color,
    bool shadow = false,
    int radius = 0,
  }) {
    final src = radius > 0 ? rounded(s, radius) : rgba(s);
    final extra = shadow ? math.max(8, padding ~/ 2) : 0;
    final w = src.width + padding * 2 + extra;
    final h = src.height + padding * 2 + extra;
    final canvas = img.Image(width: w, height: h, numChannels: 4);
    canvas.clear(_col(color));
    if (shadow) {
      final sh = img.Image(
        width: src.width,
        height: src.height,
        numChannels: 4,
      );
      sh.clear(img.ColorRgba8(0, 0, 0, 110));
      final blurred = img.gaussianBlur(sh, radius: math.max(2, extra ~/ 3));
      img.compositeImage(
        canvas,
        blurred,
        dstX: padding + extra ~/ 2,
        dstY: padding + extra ~/ 2,
      );
    }
    img.compositeImage(canvas, src, dstX: padding, dstY: padding);
    return canvas;
  }

  /// Color-vision-deficiency simulation (Machado-style matrices).
  static img.Image cvd(img.Image s, String type) {
    const m = <String, List<double>>{
      'protanopia': [0.567, 0.433, 0, 0.558, 0.442, 0, 0, 0.242, 0.758],
      'deuteranopia': [0.625, 0.375, 0, 0.7, 0.3, 0, 0, 0.3, 0.7],
      'tritanopia': [0.95, 0.05, 0, 0, 0.433, 0.567, 0, 0.475, 0.525],
      'achromatopsia': [
        0.299,
        0.587,
        0.114,
        0.299,
        0.587,
        0.114,
        0.299,
        0.587,
        0.114,
      ],
    };
    final k = m[type] ?? m['deuteranopia']!;
    final out = rgba(s);
    for (final p in out) {
      final r = p.r, g = p.g, b = p.b;
      p.r = (k[0] * r + k[1] * g + k[2] * b).round().clamp(0, 255);
      p.g = (k[3] * r + k[4] * g + k[5] * b).round().clamp(0, 255);
      p.b = (k[6] * r + k[7] * g + k[8] * b).round().clamp(0, 255);
    }
    return out;
  }

  static int cvdColor(int argb, String type) {
    final one = img.Image(width: 1, height: 1, numChannels: 4)
      ..clear(_col(argb));
    final p = cvd(one, type).getPixel(0, 0);
    return 0xFF000000 | (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt();
  }

  /// Dominant colors by 4-bit-per-channel histogram with true averages.
  static List<int> dominantColors(img.Image s, int count) {
    final small = s.width > 160 ? img.copyResize(s, width: 160) : s;
    final buckets = <int, List<int>>{}; // key -> [n, rSum, gSum, bSum]
    for (final p in small) {
      if (small.numChannels == 4 && p.a < 32) continue;
      final key =
          ((p.r.toInt() >> 4) << 8) |
          ((p.g.toInt() >> 4) << 4) |
          (p.b.toInt() >> 4);
      final e = buckets.putIfAbsent(key, () => [0, 0, 0, 0]);
      e[0]++;
      e[1] += p.r.toInt();
      e[2] += p.g.toInt();
      e[3] += p.b.toInt();
    }
    final sorted = buckets.values.toList()
      ..sort((a, b) => b[0].compareTo(a[0]));
    final out = <int>[];
    for (final e in sorted) {
      final c =
          0xFF000000 |
          ((e[1] ~/ e[0]) << 16) |
          ((e[2] ~/ e[0]) << 8) |
          (e[3] ~/ e[0]);
      // Skip near-duplicates of an already chosen color.
      final dup = out.any(
        (o) =>
            (_r(o) - _r(c)).abs() +
                (_g(o) - _g(c)).abs() +
                (_b(o) - _b(c)).abs() <
            36,
      );
      if (!dup) out.add(c);
      if (out.length >= count) break;
    }
    return out;
  }

  static img.Image paletteStrip(List<int> colors, {int w = 960, int h = 240}) {
    final out = img.Image(width: w, height: h, numChannels: 4);
    if (colors.isEmpty) return out;
    final cw = w ~/ colors.length;
    for (var i = 0; i < colors.length; i++) {
      img.fillRect(
        out,
        x1: i * cw,
        y1: 0,
        x2: i == colors.length - 1 ? w - 1 : (i + 1) * cw - 1,
        y2: h - 1,
        color: _col(colors[i]),
      );
      final lum =
          0.299 * _r(colors[i]) + 0.587 * _g(colors[i]) + 0.114 * _b(colors[i]);
      img.drawString(
        out,
        hexOf(colors[i]),
        font: img.arial24,
        x: i * cw + 10,
        y: h - 40,
        color: lum > 150
            ? img.ColorRgba8(20, 20, 20, 255)
            : img.ColorRgba8(255, 255, 255, 255),
      );
    }
    return out;
  }

  static String asciiArt(
    img.Image s, {
    int width = 100,
    bool invert = false,
    String charset = ' .:-=+*#%@',
  }) {
    final w = width.clamp(8, 400);
    final h = math.max(1, (s.height / s.width * w * 0.5).round());
    final small = img.copyResize(s, width: w, height: h);
    final buf = StringBuffer();
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = small.getPixel(x, y);
        var lum = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b) / 255;
        if (small.numChannels == 4) lum = lum * (p.a / 255) + (1 - p.a / 255);
        if (!invert) lum = 1 - lum;
        final idx = (lum * (charset.length - 1)).round().clamp(
          0,
          charset.length - 1,
        );
        buf.write(charset[idx]);
      }
      if (y < h - 1) buf.writeln();
    }
    return buf.toString();
  }

  static String asciiHtml(img.Image s, {int width = 80}) {
    final w = width.clamp(8, 200);
    final h = math.max(1, (s.height / s.width * w * 0.5).round());
    final small = img.copyResize(s, width: w, height: h);
    final buf = StringBuffer(
      '<!doctype html><html><body style="background:#111"><pre style="font:10px monospace;line-height:1">',
    );
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = small.getPixel(x, y);
        buf.write(
          '<span style="color:${hexOf(0xFF000000 | (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt())}">█</span>',
        );
      }
      buf.write('\n');
    }
    buf.write('</pre></body></html>');
    return buf.toString();
  }

  /// Apply a named effect. [amount] is 0..1-ish strength; [value] is the
  /// effect-specific slider (radius/levels/degrees/threshold…).
  static img.Image effect(
    img.Image src,
    String name, {
    double amount = 1,
    double value = 0,
    int color = 0xFF0A84FF,
    int color2 = 0xFFFF9F0A,
  }) {
    var s = rgba(src);
    switch (name) {
      case 'grayscale':
        return img.grayscale(s, amount: amount);
      case 'sepia':
        return img.sepia(s, amount: amount);
      case 'invert':
        return img.invert(s);
      case 'blur':
        return img.gaussianBlur(s, radius: math.max(1, value.round()));
      case 'sharpen':
        final k = 1 + amount * 4;
        return img.convolution(
          s,
          filter: [0, -k / 4, 0, -k / 4, 1 + k, -k / 4, 0, -k / 4, 0],
        );
      case 'emboss':
        return img.emboss(s, amount: amount);
      case 'edge':
        return img.sobel(s, amount: amount);
      case 'sketch':
        // Pencil: invert + blur + dodge against grayscale.
        final gray = img.grayscale(rgba(src));
        final inv = img.gaussianBlur(
          img.invert(img.Image.from(gray)),
          radius: math.max(2, value.round()),
        );
        final out = rgba(src);
        for (var y = 0; y < out.height; y++) {
          for (var x = 0; x < out.width; x++) {
            final g = gray.getPixel(x, y).r.toDouble();
            final b = inv.getPixel(x, y).r.toDouble();
            final v = b >= 255 ? 255 : (g * 255 / (255 - b)).clamp(0, 255);
            final mixed = 255 - (255 - v) * amount;
            final p = out.getPixel(x, y);
            p.r = mixed.round();
            p.g = mixed.round();
            p.b = mixed.round();
          }
        }
        return out;
      case 'halftone':
        return img.dotScreen(s, size: math.max(2, value));
      case 'colorHalftone':
        return img.colorHalftone(s, size: math.max(2, value));
      case 'duotone':
        for (final p in s) {
          final t = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b) / 255;
          p.r = (_r(color) + (_r(color2) - _r(color)) * t).round();
          p.g = (_g(color) + (_g(color2) - _g(color)) * t).round();
          p.b = (_b(color) + (_b(color2) - _b(color)) * t).round();
        }
        return s;
      case 'posterize':
        final levels = math.max(2, value.round());
        final step = 255 / (levels - 1);
        for (final p in s) {
          p.r = ((p.r / step).round() * step).round().clamp(0, 255);
          p.g = ((p.g / step).round() * step).round().clamp(0, 255);
          p.b = ((p.b / step).round() * step).round().clamp(0, 255);
        }
        return s;
      case 'pixelate':
        return img.pixelate(
          s,
          size: math.max(2, value.round()),
          mode: img.PixelateMode.average,
        );
      case 'solarize':
        return img.solarize(s, threshold: value.round().clamp(1, 254));
      case 'threshold':
        return img.luminanceThreshold(s, threshold: value.clamp(0.01, 0.99));
      case 'vignette':
        return img.vignette(s, start: 0.25, end: 0.9, amount: amount);
      case 'grain':
        return img.noise(
          s,
          value,
          type: img.NoiseType.gaussian,
          random: math.Random(42),
        );
      case 'gamma':
        return img.gamma(s, gamma: math.max(0.05, value));
      case 'hue':
        return img.adjustColor(s, hue: value);
      case 'colorize':
        return img.monochrome(s, color: _col(color), amount: amount);
      case 'tint':
        for (final p in s) {
          p.r = (p.r * (1 - amount) + _r(color) * amount * (p.r / 255 + 0.35))
              .round()
              .clamp(0, 255);
          p.g = (p.g * (1 - amount) + _g(color) * amount * (p.g / 255 + 0.35))
              .round()
              .clamp(0, 255);
          p.b = (p.b * (1 - amount) + _b(color) * amount * (p.b / 255 + 0.35))
              .round()
              .clamp(0, 255);
        }
        return s;
      default:
        return s;
    }
  }

  /// Named film-look filters.
  static img.Image filter(img.Image src, String name) {
    var s = rgba(src);
    switch (name) {
      case 'noir':
        return img.adjustColor(
          img.grayscale(s),
          contrast: 1.35,
          brightness: 0.95,
        );
      case 'warm':
        return img.adjustColor(s, saturation: 1.15, brightness: 1.05, hue: -8);
      case 'matte':
        return img.adjustColor(
          s,
          contrast: 0.82,
          saturation: 0.85,
          brightness: 1.08,
        );
      case 'cool':
        return img.adjustColor(s, saturation: 1.05, hue: 12, brightness: 1.02);
      case 'vintage':
        return img.adjustColor(
          img.sepia(s, amount: 0.55),
          contrast: 0.9,
          saturation: 0.8,
          brightness: 1.05,
        );
      case 'fade':
        return img.adjustColor(
          s,
          contrast: 0.75,
          brightness: 1.12,
          saturation: 0.7,
        );
      case 'vivid':
        return img.adjustColor(s, saturation: 1.45, contrast: 1.12);
      case 'mono':
        return img.grayscale(s);
      case 'golden':
        return img.adjustColor(
          img.sepia(s, amount: 0.35),
          saturation: 1.25,
          brightness: 1.08,
          hue: -5,
        );
      case 'arctic':
        return img.adjustColor(
          s,
          saturation: 0.75,
          brightness: 1.1,
          hue: 18,
          contrast: 0.95,
        );
      default:
        return s;
    }
  }

  static const effectNames = <(String, String, String)>[
    // (id, ar, en) — 21 effects for the Image Effects tool.
    ('grayscale', 'رمادي', 'Grayscale'),
    ('sepia', 'سيبيا', 'Sepia'),
    ('invert', 'عكس الألوان', 'Invert'),
    ('blur', 'تمويه', 'Blur'),
    ('sharpen', 'حدة', 'Sharpen'),
    ('emboss', 'نقش بارز', 'Emboss'),
    ('edge', 'كشف الحواف', 'Edge Detection'),
    ('sketch', 'رسم بقلم الرصاص', 'Pencil Sketch'),
    ('halftone', 'نقاط هافتون', 'Halftone'),
    ('colorHalftone', 'هافتون ملون', 'Color Halftone'),
    ('duotone', 'لونان', 'Duotone'),
    ('posterize', 'بوستر', 'Posterize'),
    ('pixelate', 'بكسلات', 'Pixelate'),
    ('solarize', 'سولارايز', 'Solarize'),
    ('threshold', 'أبيض وأسود', 'Threshold B/W'),
    ('vignette', 'تعتيم الحواف', 'Vignette'),
    ('grain', 'حبيبات فيلم', 'Film Grain'),
    ('gamma', 'جاما', 'Gamma'),
    ('hue', 'إزاحة اللون', 'Hue Shift'),
    ('colorize', 'تلوين', 'Colorize'),
    ('tint', 'صبغة', 'Tint'),
  ];

  static const filterNames = <(String, String, String)>[
    ('noir', 'نوار', 'Noir'),
    ('warm', 'دافئ', 'Warm'),
    ('matte', 'مطفأ', 'Matte'),
    ('cool', 'بارد', 'Cool'),
    ('vintage', 'قديم', 'Vintage'),
    ('fade', 'باهت', 'Fade'),
    ('vivid', 'حيوي', 'Vivid'),
    ('mono', 'أحادي', 'Mono'),
    ('golden', 'ذهبي', 'Golden'),
    ('arctic', 'قطبي', 'Arctic'),
  ];

  static img.Image combine(
    List<img.Image> images, {
    bool vertical = false,
    int gap = 0,
    int bg = 0xFFFFFFFF,
  }) {
    if (images.isEmpty) throw ArgumentError('no images');
    if (vertical) {
      final w = images.map((e) => e.width).reduce(math.max);
      final scaled = [
        for (final e in images)
          e.width == w
              ? e
              : img.copyResize(
                  e,
                  width: w,
                  interpolation: img.Interpolation.linear,
                ),
      ];
      final h =
          scaled.fold<int>(0, (a, e) => a + e.height) +
          gap * (scaled.length - 1);
      final out = img.Image(width: w, height: h, numChannels: 4)
        ..clear(_col(bg));
      var y = 0;
      for (final e in scaled) {
        img.compositeImage(out, e, dstY: y);
        y += e.height + gap;
      }
      return out;
    }
    final h = images.map((e) => e.height).reduce(math.max);
    final scaled = [
      for (final e in images)
        e.height == h
            ? e
            : img.copyResize(
                e,
                height: h,
                interpolation: img.Interpolation.linear,
              ),
    ];
    final w =
        scaled.fold<int>(0, (a, e) => a + e.width) + gap * (scaled.length - 1);
    final out = img.Image(width: w, height: h, numChannels: 4)..clear(_col(bg));
    var x = 0;
    for (final e in scaled) {
      img.compositeImage(out, e, dstX: x);
      x += e.width + gap;
    }
    return out;
  }

  static img.Image contactSheet(
    List<(String, img.Image)> items, {
    int cols = 3,
    int cellW = 400,
    bool captions = true,
    int bg = 0xFF1C1C1E,
  }) {
    final rows = (items.length / cols).ceil();
    final cellH = (cellW * 0.75).round();
    final capH = captions ? 34 : 0;
    final pad = 12;
    final w = cols * cellW + pad * (cols + 1);
    final h = rows * (cellH + capH) + pad * (rows + 1);
    final out = img.Image(width: w, height: h, numChannels: 4)..clear(_col(bg));
    for (var i = 0; i < items.length; i++) {
      final (name, image) = items[i];
      final cx = pad + (i % cols) * (cellW + pad);
      final cy = pad + (i ~/ cols) * (cellH + capH + pad);
      final scale = math.min(cellW / image.width, cellH / image.height);
      final tw = math.max(1, (image.width * scale).round());
      final th = math.max(1, (image.height * scale).round());
      final thumb = img.copyResize(
        image,
        width: tw,
        height: th,
        interpolation: img.Interpolation.linear,
      );
      img.compositeImage(
        out,
        thumb,
        dstX: cx + (cellW - tw) ~/ 2,
        dstY: cy + (cellH - th) ~/ 2,
      );
      if (captions) {
        final label = name.replaceAll(RegExp(r'[^\x20-\x7E]'), '?');
        final short = label.length > 42 ? '${label.substring(0, 40)}…' : label;
        img.drawString(
          out,
          short,
          font: img.arial14,
          x: cx + 4,
          y: cy + cellH + 8,
          color: img.ColorRgba8(240, 240, 240, 255),
        );
      }
    }
    return out;
  }

  /// Difference image + fraction of pixels that differ noticeably.
  static (img.Image, double) diff(
    img.Image a,
    img.Image b, {
    int tolerance = 24,
  }) {
    final w = math.min(a.width, b.width), h = math.min(a.height, b.height);
    final out = img.Image(width: w, height: h, numChannels: 4);
    var changed = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final pa = a.getPixel(x, y), pb = b.getPixel(x, y);
        final d = math.max(
          (pa.r - pb.r).abs(),
          math.max((pa.g - pb.g).abs(), (pa.b - pb.b).abs()),
        );
        if (d > tolerance) changed++;
        final v = (d * 3).clamp(0, 255).round();
        out.setPixelRgba(
          x,
          y,
          v,
          d > tolerance ? 60 : v,
          d > tolerance ? 60 : v,
          255,
        );
      }
    }
    return (out, w * h == 0 ? 0 : changed / (w * h));
  }

  static Uint8List makeIco(img.Image src) {
    final sq = cropRatio(src, 1);
    final base = img.copyResize(
      sq,
      width: 256,
      height: 256,
      interpolation: img.Interpolation.linear,
    );
    for (final size in [128, 64, 48, 32, 16]) {
      base.addFrame(
        img.copyResize(
          sq,
          width: size,
          height: size,
          interpolation: img.Interpolation.linear,
        ),
      );
    }
    return img.encodeIco(base);
  }

  /// Device/browser window mockups drawn around the screenshot.
  static img.Image mockup(img.Image s, String kind, {String label = ''}) {
    final src = rgba(s);
    switch (kind) {
      case 'phone':
        final bezel = math.max(14, src.width ~/ 28);
        final w = src.width + bezel * 2, h = src.height + bezel * 2;
        final out2 = img.Image(width: w, height: h, numChannels: 4);
        img.fillRect(
          out2,
          x1: 0,
          y1: 0,
          x2: w - 1,
          y2: h - 1,
          color: img.ColorRgba8(18, 18, 20, 255),
          radius: bezel * 1.6,
        );
        img.compositeImage(out2, rounded(src, bezel), dstX: bezel, dstY: bezel);
        // Notch / camera dot.
        img.fillCircle(
          out2,
          x: w ~/ 2,
          y: bezel + 14,
          radius: 7,
          color: img.ColorRgba8(10, 10, 12, 255),
        );
        return out2;
      case 'laptop':
        final bezel = math.max(16, src.width ~/ 40);
        final screenW = src.width + bezel * 2;
        final baseH = math.max(18, src.height ~/ 28);
        final w = screenW + bezel * 2;
        final h = src.height + bezel * 2 + baseH;
        final out = img.Image(width: w, height: h, numChannels: 4);
        img.fillRect(
          out,
          x1: bezel,
          y1: 0,
          x2: bezel + screenW - 1,
          y2: src.height + bezel * 2 - 1,
          color: img.ColorRgba8(22, 22, 26, 255),
          radius: bezel,
        );
        img.compositeImage(out, src, dstX: bezel * 2, dstY: bezel);
        img.fillRect(
          out,
          x1: 0,
          y1: h - baseH,
          x2: w - 1,
          y2: h - 1,
          color: img.ColorRgba8(58, 58, 64, 255),
          radius: baseH ~/ 2,
        );
        img.fillRect(
          out,
          x1: w ~/ 2 - 60,
          y1: h - baseH,
          x2: w ~/ 2 + 60,
          y2: h - baseH + 6,
          color: img.ColorRgba8(38, 38, 42, 255),
        );
        return out;
      case 'browser':
      case 'macos':
      case 'windows':
        final barH = math.max(44, src.width ~/ 22);
        final dark = kind != 'windows';
        final bar = dark
            ? img.ColorRgba8(38, 38, 44, 255)
            : img.ColorRgba8(240, 240, 242, 255);
        final fg = dark
            ? img.ColorRgba8(235, 235, 240, 255)
            : img.ColorRgba8(30, 30, 34, 255);
        final out = img.Image(
          width: src.width,
          height: src.height + barH,
          numChannels: 4,
        );
        img.fillRect(
          out,
          x1: 0,
          y1: 0,
          x2: src.width - 1,
          y2: barH - 1,
          color: bar,
        );
        if (kind == 'windows') {
          final title = label.isEmpty ? 'Window' : label;
          img.drawString(
            out,
            title,
            font: img.arial24,
            x: 16,
            y: barH ~/ 2 - 12,
            color: fg,
          );
          // Minimize / maximize / close glyphs.
          final y = barH ~/ 2;
          img.drawLine(
            out,
            x1: src.width - 130,
            y1: y,
            x2: src.width - 112,
            y2: y,
            color: fg,
            thickness: 2,
          );
          img.drawRect(
            out,
            x1: src.width - 86,
            y1: y - 8,
            x2: src.width - 68,
            y2: y + 8,
            color: fg,
            thickness: 2,
          );
          img.drawLine(
            out,
            x1: src.width - 44,
            y1: y - 9,
            x2: src.width - 26,
            y2: y + 9,
            color: fg,
            thickness: 2,
          );
          img.drawLine(
            out,
            x1: src.width - 44,
            y1: y + 9,
            x2: src.width - 26,
            y2: y - 9,
            color: fg,
            thickness: 2,
          );
        } else {
          final dots = [0xFFFF5F57, 0xFFFEBC2E, 0xFF28C840];
          for (var i = 0; i < 3; i++) {
            img.fillCircle(
              out,
              x: 26 + i * 34,
              y: barH ~/ 2,
              radius: 9,
              color: _col(dots[i]),
            );
          }
          if (kind == 'browser') {
            final pillX = 140, pillW = math.max(120, src.width - 220);
            img.fillRect(
              out,
              x1: pillX,
              y1: 10,
              x2: pillX + pillW,
              y2: barH - 11,
              color: img.ColorRgba8(255, 255, 255, 38),
              radius: (barH - 20) ~/ 2,
            );
            final url = label.isEmpty ? 'example.com' : label;
            img.drawString(
              out,
              url,
              font: img.arial24,
              x: pillX + 18,
              y: barH ~/ 2 - 12,
              color: fg,
            );
          } else if (label.isNotEmpty) {
            img.drawString(
              out,
              label,
              font: img.arial24,
              x: 140,
              y: barH ~/ 2 - 12,
              color: fg,
            );
          }
        }
        img.compositeImage(out, src, dstY: barH);
        return out;
      default:
        return src;
    }
  }

  // ---- Metadata inspection & lossless stripping ----

  static String sniffFormat(Uint8List b) {
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8) return 'JPEG';
    if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50) return 'PNG';
    if (b.length >= 12 &&
        String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') {
      return 'WebP';
    }
    if (b.length >= 6 && String.fromCharCodes(b.sublist(0, 3)) == 'GIF') {
      return 'GIF';
    }
    if (b.length >= 2 && b[0] == 0x42 && b[1] == 0x4D) return 'BMP';
    if (b.length >= 12 && String.fromCharCodes(b.sublist(4, 8)) == 'ftyp') {
      final brand = String.fromCharCodes(b.sublist(8, 12));
      if (brand.startsWith('avif') || brand.startsWith('avis')) return 'AVIF';
      if (brand.startsWith('hei') || brand.startsWith('mif')) {
        return 'HEIC/HEIF';
      }
      return 'ISO-BMFF ($brand)';
    }
    final head = utf8
        .decode(b.take(256).toList(), allowMalformed: true)
        .trimLeft();
    if (head.startsWith('<') && head.contains('<svg')) return 'SVG';
    return 'Unknown';
  }

  static String metadataText(String name, Uint8List bytes) {
    final lines = <String>[
      'File: $name',
      'Format (sniffed): ${sniffFormat(bytes)}',
      'Size: ${bytes.length} bytes',
    ];
    final decoded = decode(bytes);
    if (decoded != null) {
      lines.add('Dimensions: ${decoded.width} × ${decoded.height} px');
      lines.add(
        'Megapixels: ${(decoded.width * decoded.height / 1000000).toStringAsFixed(2)} MP',
      );
      lines.add(
        'Aspect ratio: ${(decoded.width / decoded.height).toStringAsFixed(3)}',
      );
      lines.add('Channels: ${decoded.numChannels}');
      lines.add('Frames: ${decoded.numFrames}');
      final exif = decoded.exif;
      final exifText = exif.toString().trim();
      if (exifText.isNotEmpty && exifText != 'ExifData') {
        lines.add('');
        lines.add('EXIF:');
        lines.add(exifText);
      } else {
        lines.add('EXIF: none found');
      }
    } else {
      lines.add(
        'Pixels: could not decode on-device (format may be AVIF/HEIC).',
      );
    }
    // Container-level chunks/segments (works even when pixels don't decode).
    final fmt = sniffFormat(bytes);
    if (fmt == 'JPEG') {
      lines.add('');
      lines.add('JPEG segments: ${_jpegSegments(bytes).join(', ')}');
      if (_jpegSegments(bytes).any((s) => s.contains('APP1'))) {
        lines.add('Note: APP1 usually carries EXIF/XMP (may include GPS).');
      }
    } else if (fmt == 'PNG') {
      lines.add('');
      lines.add('PNG chunks: ${_pngChunks(bytes).join(', ')}');
    } else if (fmt == 'WebP') {
      lines.add('');
      lines.add('WebP chunks: ${_webpChunks(bytes).join(', ')}');
    }
    return lines.join('\n');
  }

  static List<String> _jpegSegments(Uint8List b) {
    final out = <String>[];
    var i = 2;
    while (i + 4 <= b.length) {
      if (b[i] != 0xFF) break;
      final marker = b[i + 1];
      if (marker == 0xDA) {
        out.add('SOS (image data)');
        break;
      }
      if (marker == 0xD9) break;
      final len = (b[i + 2] << 8) | b[i + 3];
      if (len < 2) break;
      final name = switch (marker) {
        0xE0 => 'APP0/JFIF',
        0xE1 => 'APP1/EXIF-XMP',
        0xE2 => 'APP2/ICC',
        0xED => 'APP13/IPTC',
        0xEE => 'APP14/Adobe',
        0xFE => 'COM/comment',
        0xDB => 'DQT',
        0xC4 => 'DHT',
        0xC0 || 0xC2 => 'SOF',
        0xDD => 'DRI',
        _ => 'FF${marker.toRadixString(16).toUpperCase()}',
      };
      out.add('$name (${len + 2} B)');
      i += 2 + len;
    }
    return out;
  }

  static List<String> _pngChunks(Uint8List b) {
    final out = <String>[];
    var i = 8;
    while (i + 8 <= b.length) {
      final len = (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
      final type = String.fromCharCodes(b.sublist(i + 4, i + 8));
      out.add('$type ($len B)');
      if (type == 'IEND') break;
      i += 12 + len;
    }
    return out;
  }

  static List<String> _webpChunks(Uint8List b) {
    final out = <String>[];
    var i = 12;
    while (i + 8 <= b.length) {
      final type = String.fromCharCodes(b.sublist(i, i + 4));
      final len =
          b[i + 4] | (b[i + 5] << 8) | (b[i + 6] << 16) | (b[i + 7] << 24);
      out.add('$type ($len B)');
      i += 8 + len + (len.isOdd ? 1 : 0);
    }
    return out;
  }

  /// Losslessly strip metadata segments/chunks. JPEG: drops APP1 (EXIF/XMP),
  /// APP2 (ICC), APP13, APP14, COM. PNG: drops eXIf/tEXt/iTXt/zTXt/tIME.
  /// WebP: drops EXIF/XMP chunks and fixes the RIFF size + VP8X flags.
  /// Throws [FormatException] for other formats (caller may re-encode).
  static Uint8List stripMetadata(Uint8List b) {
    final fmt = sniffFormat(b);
    if (fmt == 'JPEG') {
      final out = BytesBuilder()..add([0xFF, 0xD8]);
      var i = 2;
      while (i + 4 <= b.length) {
        if (b[i] != 0xFF) throw const FormatException('Corrupt JPEG');
        final marker = b[i + 1];
        if (marker == 0xDA) {
          out.add(b.sublist(i)); // SOS + scan data + EOI, untouched
          return out.toBytes();
        }
        final len = (b[i + 2] << 8) | b[i + 3];
        if (len < 2 || i + 2 + len > b.length) {
          throw const FormatException('Corrupt JPEG');
        }
        const drop = {0xE1, 0xE2, 0xED, 0xEE, 0xFE};
        if (!drop.contains(marker)) out.add(b.sublist(i, i + 2 + len));
        i += 2 + len;
      }
      throw const FormatException('Corrupt JPEG: no scan data');
    }
    if (fmt == 'PNG') {
      final out = BytesBuilder()..add(b.sublist(0, 8));
      const drop = {'eXIf', 'tEXt', 'iTXt', 'zTXt', 'tIME'};
      var i = 8;
      while (i + 8 <= b.length) {
        final len =
            (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
        final type = String.fromCharCodes(b.sublist(i + 4, i + 8));
        final total = 12 + len;
        if (i + total > b.length) throw const FormatException('Corrupt PNG');
        if (!drop.contains(type)) out.add(b.sublist(i, i + total));
        i += total;
        if (type == 'IEND') break;
      }
      return out.toBytes();
    }
    if (fmt == 'WebP') {
      final chunks = BytesBuilder();
      var i = 12;
      while (i + 8 <= b.length) {
        final type = String.fromCharCodes(b.sublist(i, i + 4));
        final len =
            b[i + 4] | (b[i + 5] << 8) | (b[i + 6] << 16) | (b[i + 7] << 24);
        final total = 8 + len + (len.isOdd ? 1 : 0);
        if (i + total > b.length) throw const FormatException('Corrupt WebP');
        if (type != 'EXIF' && type != 'XMP ') {
          final chunk = Uint8List.fromList(b.sublist(i, i + total));
          if (type == 'VP8X' && len >= 1) {
            chunk[8] &= ~0x0C; // clear EXIF + XMP feature flags
          }
          chunks.add(chunk);
        }
        i += total;
      }
      final body = chunks.toBytes();
      final out = BytesBuilder()
        ..add('RIFF'.codeUnits)
        ..add(_le32(4 + body.length))
        ..add('WEBP'.codeUnits)
        ..add(body);
      return out.toBytes();
    }
    throw FormatException('Lossless strip not supported for $fmt');
  }

  static List<int> _le32(int v) => [
    v & 255,
    (v >> 8) & 255,
    (v >> 16) & 255,
    (v >> 24) & 255,
  ];

  // ---- Minimal SVG rasterizer (shapes + paths; no text/gradients) ----

  /// Rasterize basic SVG: rect/circle/ellipse/line/polyline/polygon/path
  /// (M L H V C S Q T A Z, absolute+relative), fill/stroke/opacity,
  /// viewBox scaling, transforms translate/scale/rotate. Text, gradients,
  /// filters and external references are NOT rendered (stated in-app).
  static img.Image? rasterizeSvg(String svg, int outWidth) {
    try {
      return _SvgRaster(svg).render(outWidth.clamp(16, 4096));
    } catch (_) {
      return null;
    }
  }
}

class _SvgRaster {
  final String svg;
  _SvgRaster(this.svg);

  double _attr(String attrs, String name, double def) {
    final m =
        RegExp('$name\\s*=\\s*"([^"]*)"').firstMatch(attrs) ??
        RegExp("$name\\s*=\\s*'([^']*)'").firstMatch(attrs);
    if (m == null) return def;
    return double.tryParse(m[1]!.replaceAll(RegExp(r'(px|pt)$'), '')) ?? def;
  }

  String? _attrS(String attrs, String name) {
    final m =
        RegExp('$name\\s*=\\s*"([^"]*)"').firstMatch(attrs) ??
        RegExp("$name\\s*=\\s*'([^']*)'").firstMatch(attrs);
    return m?[1];
  }

  int? _color(String? v, {double opacity = 1}) {
    if (v == null) return null;
    v = v.trim().toLowerCase();
    if (v == 'none' || v == 'transparent') return null;
    const named = {
      'black': 0x000000,
      'white': 0xFFFFFF,
      'red': 0xFF0000,
      'green': 0x008000,
      'blue': 0x0000FF,
      'yellow': 0xFFFF00,
      'orange': 0xFFA500,
      'purple': 0x800080,
      'pink': 0xFFC0CB,
      'gray': 0x808080,
      'grey': 0x808080,
      'cyan': 0x00FFFF,
      'magenta': 0xFF00FF,
      'lime': 0x00FF00,
      'teal': 0x008080,
      'navy': 0x000080,
      'maroon': 0x800000,
      'silver': 0xC0C0C0,
      'gold': 0xFFD700,
    };
    int rgb;
    if (named.containsKey(v)) {
      rgb = named[v]!;
    } else if (v.startsWith('#') && v.length == 4) {
      rgb = int.parse(v[1] * 2 + v[2] * 2 + v[3] * 2, radix: 16);
    } else if (v.startsWith('#') && v.length >= 7) {
      rgb = int.parse(v.substring(1, 7), radix: 16);
    } else if (v.startsWith('rgb')) {
      final nums = RegExp(r'[\d.]+')
          .allMatches(v)
          .map((e) => double.parse(e[0]!))
          .toList();
      if (nums.length < 3) return null;
      rgb =
          (nums[0].round().clamp(0, 255) << 16) |
          (nums[1].round().clamp(0, 255) << 8) |
          nums[2].round().clamp(0, 255);
      if (nums.length >= 4) opacity *= nums[3];
    } else {
      return null; // url(...) gradients etc. unsupported
    }
    return ((opacity.clamp(0, 1) * 255).round() << 24) | rgb;
  }

  String _style(String attrs, String name) {
    final style = _attrS(attrs, 'style') ?? '';
    final m = RegExp('$name\\s*:\\s*([^;]+)').firstMatch(style);
    return m?[1]?.trim() ?? _attrS(attrs, name) ?? '';
  }

  img.Image render(int outWidth) {
    final svgTag = RegExp(r'<svg([^>]*)>').firstMatch(svg);
    if (svgTag == null) throw const FormatException('No <svg> element');
    final attrs = svgTag[1]!;
    var vbX = 0.0, vbY = 0.0;
    var vbW = _attr(attrs, 'width', 300), vbH = _attr(attrs, 'height', 150);
    final vb = _attrS(attrs, 'viewBox');
    if (vb != null) {
      final p = vb
          .split(RegExp(r'[\s,]+'))
          .where((e) => e.isNotEmpty)
          .map(double.parse)
          .toList();
      if (p.length == 4) {
        vbX = p[0];
        vbY = p[1];
        vbW = p[2];
        vbH = p[3];
      }
    }
    if (vbW <= 0 || vbH <= 0) throw const FormatException('Bad viewBox');
    final scale = outWidth / vbW;
    final outH = math.max(1, (vbH * scale).round());
    final canvas = img.Image(width: outWidth, height: outH, numChannels: 4);

    // Walk elements in document order (flat; group transforms inherited
    // only via a simple stack on <g transform=...>).
    final tagRe = RegExp(
      r'<(/?)(svg|g|rect|circle|ellipse|line|polyline|polygon|path)\b([^>]*?)(/?)>',
    );
    var tx = -vbX * scale, ty = -vbY * scale, sx = scale, sy = scale, rot = 0.0;
    final stack = <(double, double, double, double, double)>[];
    (double, double) map(double x, double y) {
      var px = x * sx, py = y * sy;
      if (rot != 0) {
        final c = math.cos(rot), s = math.sin(rot);
        final rx = px * c - py * s, ry = px * s + py * c;
        px = rx;
        py = ry;
      }
      return (px + tx, py + ty);
    }

    void applyTransform(String? t) {
      if (t == null) return;
      for (final m in RegExp(
        r'(translate|scale|rotate)\s*\(([^)]*)\)',
      ).allMatches(t)) {
        final args = m[2]!
            .split(RegExp(r'[\s,]+'))
            .where((e) => e.isNotEmpty)
            .map(double.parse)
            .toList();
        switch (m[1]) {
          case 'translate':
            tx += (args.isNotEmpty ? args[0] : 0) * sx;
            ty += (args.length > 1 ? args[1] : 0) * sy;
          case 'scale':
            sx *= args.isNotEmpty ? args[0] : 1;
            sy *= args.length > 1 ? args[1] : (args.isNotEmpty ? args[0] : 1);
          case 'rotate':
            rot += (args.isNotEmpty ? args[0] : 0) * math.pi / 180;
        }
      }
    }

    void fillPoly(List<(double, double)> pts, int argb) {
      if (pts.length < 3) return;
      var minY = pts.map((p) => p.$2).reduce(math.min).floor();
      var maxY = pts.map((p) => p.$2).reduce(math.max).ceil();
      minY = minY.clamp(0, canvas.height - 1);
      maxY = maxY.clamp(0, canvas.height - 1);
      final col = _col(argb);
      for (var y = minY; y <= maxY; y++) {
        final yc = y + 0.5;
        final xs = <double>[];
        for (var i = 0; i < pts.length; i++) {
          final a = pts[i], b = pts[(i + 1) % pts.length];
          if ((a.$2 <= yc && b.$2 > yc) || (b.$2 <= yc && a.$2 > yc)) {
            xs.add(a.$1 + (yc - a.$2) / (b.$2 - a.$2) * (b.$1 - a.$1));
          }
        }
        xs.sort();
        for (var i = 0; i + 1 < xs.length; i += 2) {
          final x1 = xs[i].round().clamp(0, canvas.width - 1);
          final x2 = xs[i + 1].round().clamp(0, canvas.width - 1);
          if (x2 >= x1) {
            img.drawLine(canvas, x1: x1, y1: y, x2: x2, y2: y, color: col);
          }
        }
      }
    }

    void strokePoly(
      List<(double, double)> pts,
      int argb,
      double width, {
      bool close = false,
    }) {
      final col = _col(argb);
      final n = close ? pts.length : pts.length - 1;
      for (var i = 0; i < n; i++) {
        final a = pts[i], b = pts[(i + 1) % pts.length];
        img.drawLine(
          canvas,
          x1: a.$1.round(),
          y1: a.$2.round(),
          x2: b.$1.round(),
          y2: b.$2.round(),
          color: col,
          thickness: math.max(1, width.round()),
        );
      }
    }

    for (final m in tagRe.allMatches(svg)) {
      final closing = m[1] == '/';
      final tag = m[2]!;
      final a = m[3] ?? '';
      final selfClose = m[4] == '/';
      if (tag == 'svg') continue;
      if (tag == 'g') {
        if (closing) {
          if (stack.isNotEmpty) {
            (tx, ty, sx, sy, rot) = stack.removeLast();
          }
        } else if (!selfClose) {
          stack.add((tx, ty, sx, sy, rot));
          applyTransform(_attrS(a, 'transform'));
        }
        continue;
      }
      if (closing) continue;
      final saved = (tx, ty, sx, sy, rot);
      applyTransform(_attrS(a, 'transform'));
      final opacity = double.tryParse(_style(a, 'opacity')) ?? 1;
      final fillOp =
          opacity * (double.tryParse(_style(a, 'fill-opacity')) ?? 1);
      final strokeOp =
          opacity * (double.tryParse(_style(a, 'stroke-opacity')) ?? 1);
      final fillRaw = _style(a, 'fill');
      final fill = fillRaw.isEmpty
          ? _color('black', opacity: fillOp)
          : _color(fillRaw, opacity: fillOp);
      final stroke = _color(_style(a, 'stroke'), opacity: strokeOp);
      final strokeW =
          (double.tryParse(_style(a, 'stroke-width')) ?? 1) * sx.abs();

      List<(double, double)> shapePts() {
        switch (tag) {
          case 'rect':
            final x = _attr(a, 'x', 0), y = _attr(a, 'y', 0);
            final w = _attr(a, 'width', 0), h = _attr(a, 'height', 0);
            return [map(x, y), map(x + w, y), map(x + w, y + h), map(x, y + h)];
          case 'circle':
          case 'ellipse':
            final cx = _attr(a, 'cx', 0), cy = _attr(a, 'cy', 0);
            final rx = tag == 'circle' ? _attr(a, 'r', 0) : _attr(a, 'rx', 0);
            final ry = tag == 'circle' ? _attr(a, 'r', 0) : _attr(a, 'ry', 0);
            return [
              for (var i = 0; i < 72; i++)
                map(
                  cx + rx * math.cos(i * math.pi / 36),
                  cy + ry * math.sin(i * math.pi / 36),
                ),
            ];
          case 'line':
            return [
              map(_attr(a, 'x1', 0), _attr(a, 'y1', 0)),
              map(_attr(a, 'x2', 0), _attr(a, 'y2', 0)),
            ];
          case 'polyline':
          case 'polygon':
            final nums = RegExp(r'-?[\d.]+(?:e-?\d+)?')
                .allMatches(_attrS(a, 'points') ?? '')
                .map((e) => double.parse(e[0]!))
                .toList();
            return [
              for (var i = 0; i + 1 < nums.length; i += 2)
                map(nums[i], nums[i + 1]),
            ];
          case 'path':
            return _pathPoints(_attrS(a, 'd') ?? '', map);
          default:
            return [];
        }
      }

      final pts = shapePts();
      final closed = tag != 'line' && tag != 'polyline';
      if (fill != null && closed) fillPoly(pts, fill);
      if (stroke != null) {
        strokePoly(pts, stroke, strokeW, close: closed);
      } else if (tag == 'line' || tag == 'polyline') {
        // Lines with no stroke paint nothing in SVG; keep faithful.
      }
      (tx, ty, sx, sy, rot) = saved;
    }
    return canvas;
  }

  List<(double, double)> _pathPoints(
    String d,
    (double, double) Function(double, double) map,
  ) {
    final tokens = RegExp(r'[MLHVCSQTAZmlhvcsqtaz]|-?[\d.]+(?:e-?\d+)?')
        .allMatches(d)
        .map((e) => e[0]!)
        .toList();
    final pts = <(double, double)>[];
    var i = 0;
    var cmd = '';
    var cx = 0.0, cy = 0.0, startX = 0.0, startY = 0.0;
    var prevCx = 0.0, prevCy = 0.0;
    bool isCmd(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
    double next() => i < tokens.length ? double.parse(tokens[i++]) : 0;
    void lineTo(double x, double y) {
      cx = x;
      cy = y;
      pts.add(map(cx, cy));
    }

    void curve(double x1, double y1, double x2, double y2, double x, double y) {
      final x0 = cx, y0 = cy;
      for (var s = 1; s <= 24; s++) {
        final t = s / 24, u = 1 - t;
        final px =
            u * u * u * x0 +
            3 * u * u * t * x1 +
            3 * u * t * t * x2 +
            t * t * t * x;
        final py =
            u * u * u * y0 +
            3 * u * u * t * y1 +
            3 * u * t * t * y2 +
            t * t * t * y;
        pts.add(map(px, py));
      }
      prevCx = x2;
      prevCy = y2;
      cx = x;
      cy = y;
    }

    while (i < tokens.length) {
      if (isCmd(tokens[i])) {
        cmd = tokens[i++];
        if (cmd == 'Z' || cmd == 'z') {
          lineTo(startX, startY);
          continue;
        }
      }
      if (cmd.isEmpty) break;
      final rel = cmd == cmd.toLowerCase();
      final ox = rel ? cx : 0.0, oy = rel ? cy : 0.0;
      switch (cmd.toUpperCase()) {
        case 'M':
          final x = next() + ox, y = next() + oy;
          cx = x;
          cy = y;
          startX = x;
          startY = y;
          pts.add(map(cx, cy));
          cmd = rel ? 'l' : 'L';
        case 'L':
          lineTo(next() + ox, next() + oy);
        case 'H':
          lineTo(next() + ox, cy);
        case 'V':
          lineTo(cx, next() + oy);
        case 'C':
          curve(
            next() + ox,
            next() + oy,
            next() + ox,
            next() + oy,
            next() + ox,
            next() + oy,
          );
        case 'S':
          final x1 = 2 * cx - prevCx, y1 = 2 * cy - prevCy;
          curve(x1, y1, next() + ox, next() + oy, next() + ox, next() + oy);
        case 'Q':
          final qx = next() + ox, qy = next() + oy;
          final x = next() + ox, y = next() + oy;
          curve(
            cx + 2 / 3 * (qx - cx),
            cy + 2 / 3 * (qy - cy),
            x + 2 / 3 * (qx - x),
            y + 2 / 3 * (qy - y),
            x,
            y,
          );
        case 'T':
          final qx = 2 * cx - prevCx, qy = 2 * cy - prevCy;
          final x = next() + ox, y = next() + oy;
          curve(
            cx + 2 / 3 * (qx - cx),
            cy + 2 / 3 * (qy - cy),
            x + 2 / 3 * (qx - x),
            y + 2 / 3 * (qy - y),
            x,
            y,
          );
        case 'A':
          final rx = next(), ry = next();
          next(); // x-axis-rotation (ignored)
          next(); // large-arc flag
          next(); // sweep flag
          final x = next() + ox, y = next() + oy;
          // Approximate arc with a quadratic bulge.
          final mx = (cx + x) / 2, my = (cy + y) / 2;
          final bulge = math.max(rx, ry) * 0.4;
          final dx = x - cx, dy = y - cy;
          final len = math.max(1.0, math.sqrt(dx * dx + dy * dy));
          curve(
            mx - dy / len * bulge,
            my + dx / len * bulge,
            mx - dy / len * bulge,
            my + dx / len * bulge,
            x,
            y,
          );
        default:
          i = tokens.length;
      }
    }
    return pts;
  }
}

// ---------------------------------------------------------------------------
// Job runner (runs in an isolate via compute)
// ---------------------------------------------------------------------------

const _convertTargets = <String, String>{
  'avif-to-jpg': 'jpg',
  'avif-to-png': 'png',
  'bmp-to-png': 'png',
  'gif-to-png': 'png',
  'heic-to-jpg': 'jpg',
  'jpg-to-png': 'png',
  'jpg-to-webp': 'webp',
  'png-to-jpg': 'jpg',
  'png-to-webp': 'webp',
  'webp-to-jpg': 'jpg',
  'webp-to-png': 'png',
};

const _batchTools = {
  'batch-compressor',
  'batch-converter',
  'batch-crop-to-ratio',
  'batch-image-processor',
  'batch-resize',
  'batch-rotate',
  'rotate-flip-and-crop-batch',
  'remove-metadata',
};

bool img2IsMulti(String tool) =>
    _batchTools.contains(tool) ||
    _convertTargets.containsKey(tool) ||
    const {
      'contact-sheet',
      'image-combiner',
      'image-compare',
      'image-dimensions',
      'image-metadata',
      'image-viewer',
      'stitch-images-side-by-side',
      'stitch-screenshots-vertical',
    }.contains(tool);

List<String> img2Extensions(String tool) => switch (tool) {
  'avif-to-jpg' || 'avif-to-png' => ['avif'],
  'heic-to-jpg' => ['heic', 'heif'],
  'bmp-to-png' => ['bmp'],
  'gif-to-png' => ['gif'],
  'jpg-to-png' || 'jpg-to-webp' => ['jpg', 'jpeg'],
  'png-to-jpg' || 'png-to-webp' => ['png'],
  'webp-to-jpg' || 'webp-to-png' => ['webp'],
  'svg-to-png' => ['svg'],
  'image-to-ico' => ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif', 'svg'],
  _ => [..._imgExts, 'avif', 'heic', 'heif'],
};

img.Image _mustDecode(Uint8List bytes, String name) {
  final d = Img2.decode(bytes);
  if (d != null) return d;
  final fmt = Img2.sniffFormat(bytes);
  if (fmt == 'AVIF' || fmt == 'HEIC/HEIF') {
    throw FormatException(
      '$name is $fmt. This build\'s on-device decoder cannot decode '
      '$fmt yet, so the file was NOT converted (no fake output). '
      'Convert it to JPG/PNG first in your gallery app, then retry.',
    );
  }
  throw FormatException('Could not decode $name ($fmt).');
}

Map<String, Object?> _ok(
  Uint8List bytes,
  String name, {
  String? text,
  String? info,
}) => {'bytes': bytes, 'name': name, 'text': text, 'info': info, 'error': null};

Map<String, Object?> _runJob(Map<String, Object?> job) {
  try {
    return _runJobInner(job);
  } on FormatException catch (e) {
    return {'error': e.message};
  } catch (e) {
    return {'error': '$e'};
  }
}

Map<String, Object?> _runJobInner(Map<String, Object?> job) {
  final tool = job['tool']! as String;
  final names = (job['names']! as List).cast<String>();
  final bytesList = (job['bytesList']! as List).cast<Uint8List>();
  final num_ = (job['num']! as Map).cast<String, double>();
  final sel = (job['sel']! as Map).cast<String, String>();
  final tog = (job['tog']! as Map).cast<String, bool>();
  final text = (job['text']! as Map).cast<String, String>();
  double n(String k, double d) => num_[k] ?? d;
  String s(String k, String d) => sel[k] ?? d;
  bool t(String k, bool d) => tog[k] ?? d;
  final quality = n('quality', 88).round();
  final fmt = s('format', 'png');
  String outName(String src, String ext, [String suffix = '']) =>
      '${baseName(src)}$suffix.$ext';

  img.Image first() => _mustDecode(bytesList.first, names.first);
  List<img.Image> all() => [
    for (var i = 0; i < names.length; i++) _mustDecode(bytesList[i], names[i]),
  ];

  Map<String, Object?> single(
    img.Image image,
    String suffix, {
    String? useFmt,
    String? info,
    String? textOut,
  }) {
    final f = useFmt ?? fmt;
    return _ok(
      Img2.encode(image, f, quality: quality),
      outName(names.first, f, suffix),
      info: info,
      text: textOut,
    );
  }

  Map<String, Object?> batch(
    img.Image Function(img.Image, int) fn,
    String suffix,
    String useFmt,
  ) {
    final files = <String, Uint8List>{};
    final errors = <String>[];
    for (var i = 0; i < names.length; i++) {
      try {
        final out = fn(_mustDecode(bytesList[i], names[i]), i);
        var name = outName(names[i], useFmt, suffix);
        var k = 2;
        while (files.containsKey(name)) {
          name = outName(names[i], useFmt, '$suffix-${k++}');
        }
        files[name] = Img2.encode(out, useFmt, quality: quality);
      } on FormatException catch (e) {
        errors.add(e.message);
      }
    }
    if (files.isEmpty) {
      throw FormatException(
        errors.isEmpty ? 'No files processed.' : errors.join('\n'),
      );
    }
    final info =
        '${files.length}/${names.length} processed'
        '${errors.isEmpty ? '' : '\nSkipped:\n${errors.join('\n')}'}';
    if (files.length == 1 && !_batchTools.contains(tool)) {
      return _ok(files.values.first, files.keys.first, info: info);
    }
    return _ok(Img2.zipFiles(files), '$tool.zip', info: info);
  }

  // ---- Format converters (preset target, batch) ----
  final target = _convertTargets[tool];
  if (target != null) {
    return batch(
      (image, i) {
        final scale = n('scale', 100) / 100;
        if (scale < 0.999) {
          return img.copyResize(
            image,
            width: math.max(1, (image.width * scale).round()),
            interpolation: img.Interpolation.linear,
          );
        }
        return image;
      },
      '',
      target,
    );
  }

  switch (tool) {
    case 'batch-compressor':
      return batch(
        (image, i) {
          final maxW = n('maxWidth', 1920).round();
          return image.width > maxW
              ? img.copyResize(
                  image,
                  width: maxW,
                  interpolation: img.Interpolation.linear,
                )
              : image;
        },
        '-compressed',
        s('format', 'jpg'),
      );
    case 'batch-converter':
    case 'batch-image-processor':
      return batch(
        (image, i) {
          var out = image;
          final maxW = n('maxWidth', 0).round();
          if (maxW > 0 && out.width > maxW) {
            out = img.copyResize(
              out,
              width: maxW,
              interpolation: img.Interpolation.linear,
            );
          }
          final ratio = n('ratio', 0);
          if (tool == 'batch-image-processor' && ratio > 0) {
            out = Img2.cropRatio(out, ratio);
          }
          return out;
        },
        tool == 'batch-converter' ? '' : '-processed',
        s('format', 'jpg'),
      );
    case 'batch-crop-to-ratio':
      return batch(
        (image, i) => Img2.cropRatio(image, n('ratio', 1)),
        '-cropped',
        fmt,
      );
    case 'batch-resize':
      return batch(
        (image, i) {
          final mode = s('mode', 'width');
          if (mode == 'percent') {
            final p = n('percent', 50) / 100;
            return img.copyResize(
              image,
              width: math.max(1, (image.width * p).round()),
              height: math.max(1, (image.height * p).round()),
              interpolation: img.Interpolation.linear,
            );
          }
          if (mode == 'height') {
            return img.copyResize(
              image,
              height: n('height', 1080).round(),
              interpolation: img.Interpolation.linear,
            );
          }
          return img.copyResize(
            image,
            width: n('width', 1080).round(),
            interpolation: img.Interpolation.linear,
          );
        },
        '-resized',
        fmt,
      );
    case 'batch-rotate':
    case 'rotate-flip-and-crop-batch':
      return batch(
        (image, i) {
          var out = image;
          final angle = n('angle', 90);
          if (angle % 360 != 0) {
            out = img.copyRotate(
              out,
              angle: angle,
              interpolation: img.Interpolation.linear,
            );
          }
          if (t('flipH', false)) {
            out = img.flip(out, direction: img.FlipDirection.horizontal);
          }
          if (t('flipV', false)) {
            out = img.flip(out, direction: img.FlipDirection.vertical);
          }
          if (tool == 'rotate-flip-and-crop-batch') {
            final ratio = n('ratio', 0);
            if (ratio > 0) out = Img2.cropRatio(out, ratio);
            final pad = n('padding', 0).round();
            if (pad > 0) {
              out = Img2.borderFrame(
                out,
                padding: pad,
                color: img2Colors[n('color', 9).round().clamp(0, 11)].$3,
              );
            }
          }
          return out;
        },
        '-rotated',
        fmt,
      );
    case 'remove-metadata':
      final files = <String, Uint8List>{};
      final notes = <String>[];
      for (var i = 0; i < names.length; i++) {
        try {
          files[names[i]] = Img2.stripMetadata(bytesList[i]);
          notes.add(
            '${names[i]}: stripped losslessly '
            '(${bytesList[i].length} → ${files[names[i]]!.length} B)',
          );
        } on FormatException {
          // Fallback: decode + re-encode (metadata gone, pixels re-encoded).
          final decoded = _mustDecode(bytesList[i], names[i]);
          final name = outName(names[i], 'png', '-clean');
          files[name] = Img2.encode(decoded, 'png');
          notes.add(
            '${names[i]}: re-encoded to PNG (format has no '
            'lossless strip path here)',
          );
        }
      }
      if (files.length == 1) {
        return _ok(
          files.values.first,
          files.keys.first,
          info: notes.join('\n'),
        );
      }
      return _ok(
        Img2.zipFiles(files),
        'metadata-removed.zip',
        info: notes.join('\n'),
      );

    // ---- Single-image transforms ----
    case 'add-border-and-frame':
      return single(
        Img2.borderFrame(
          first(),
          padding: n('padding', 40).round(),
          color: img2Colors[n('color', 9).round().clamp(0, 11)].$3,
          shadow: t('shadow', false),
          radius: n('radius', 0).round(),
        ),
        '-framed',
      );
    case 'circle-crop':
      return single(
        Img2.circleCrop(
          first(),
          bg: t('transparent', true)
              ? 0
              : img2Colors[n('color', 9).round().clamp(0, 11)].$3,
        ),
        '-circle',
        useFmt: 'png',
      );
    case 'rounded-corners':
      return single(
        Img2.rounded(first(), n('radius', 48).round()),
        '-rounded',
        useFmt: 'png',
      );
    case 'image-cropper':
      return single(
        Img2.cropRatio(
          first(),
          n('ratio', 1),
          fx: n('fx', 50) / 100,
          fy: n('fy', 50) / 100,
        ),
        '-cropped',
      );
    case 'image-flipper':
      var out = first();
      if (t('flipH', true)) {
        out = img.flip(out, direction: img.FlipDirection.horizontal);
      }
      if (t('flipV', false)) {
        out = img.flip(out, direction: img.FlipDirection.vertical);
      }
      return single(out, '-flipped');
    case 'image-rotator':
      var out = first();
      final angle = n('angle', 0);
      if (angle % 360 != 0) {
        out = img.copyRotate(
          out,
          angle: angle,
          interpolation: img.Interpolation.linear,
        );
      }
      if (t('flipH', false)) {
        out = img.flip(out, direction: img.FlipDirection.horizontal);
      }
      if (t('flipV', false)) {
        out = img.flip(out, direction: img.FlipDirection.vertical);
      }
      if (t('cropCenter', false) && angle % 90 != 0) {
        // Straighten: center-crop 8% to hide rotated empty corners.
        out = img.copyCrop(
          out,
          x: (out.width * 0.04).round(),
          y: (out.height * 0.04).round(),
          width: (out.width * 0.92).round(),
          height: (out.height * 0.92).round(),
        );
      }
      return single(out, '-rotated');
    case 'image-resizer':
      final src = first();
      final mode = s('mode', 'pixels');
      img.Image out;
      if (mode == 'percent') {
        final p = n('percent', 50) / 100;
        out = img.copyResize(
          src,
          width: math.max(1, (src.width * p).round()),
          height: math.max(1, (src.height * p).round()),
          interpolation: img.Interpolation.linear,
        );
      } else {
        final w = int.tryParse(text['width'] ?? '') ?? src.width;
        final h = int.tryParse(text['height'] ?? '') ?? src.height;
        out = t('lock', true)
            ? img.copyResize(
                src,
                width: w.clamp(1, 12000),
                interpolation: img.Interpolation.linear,
              )
            : img.copyResize(
                src,
                width: w.clamp(1, 12000),
                height: h.clamp(1, 12000),
                interpolation: img.Interpolation.linear,
              );
      }
      return single(
        out,
        '-resized',
        info: '${src.width}×${src.height} → ${out.width}×${out.height}',
      );
    case 'image-optimizer':
      final src = first();
      final maxW = n('maxWidth', 1920).round();
      final out = src.width > maxW
          ? img.copyResize(
              src,
              width: maxW,
              interpolation: img.Interpolation.linear,
            )
          : src;
      final bytes = Img2.encode(out, 'webp', quality: quality);
      final pct = bytesList.first.isEmpty
          ? 0
          : (1 - bytes.length / bytesList.first.length) * 100;
      return _ok(
        bytes,
        outName(names.first, 'webp', '-optimized'),
        info:
            '${bytesList.first.length} B → ${bytes.length} B '
            '(${pct >= 0 ? '−' : '+'}${pct.abs().toStringAsFixed(1)}%) '
            'at ${out.width}×${out.height} WebP q$quality',
      );
    case 'image-splitter':
      final src = first();
      final rows = n('rows', 2).round().clamp(1, 12);
      final cols = n('cols', 2).round().clamp(1, 12);
      final files = <String, Uint8List>{};
      for (var r = 0; r < rows; r++) {
        for (var c = 0; c < cols; c++) {
          final x = (src.width * c / cols).round();
          final y = (src.height * r / rows).round();
          final w = (src.width * (c + 1) / cols).round() - x;
          final h = (src.height * (r + 1) / rows).round() - y;
          final tile = img.copyCrop(src, x: x, y: y, width: w, height: h);
          files['${baseName(names.first)}-r${r + 1}c${c + 1}.$fmt'] =
              Img2.encode(tile, fmt, quality: quality);
        }
      }
      return _ok(
        Img2.zipFiles(files),
        '${baseName(names.first)}-tiles.zip',
        info: '${rows * cols} tiles ($cols×$rows)',
      );
    case 'browser-mockup':
    case 'laptop-mockup':
    case 'macos-window-frame':
    case 'phone-mockup':
    case 'windows-window-frame':
      final kind = switch (tool) {
        'browser-mockup' => 'browser',
        'laptop-mockup' => 'laptop',
        'macos-window-frame' => 'macos',
        'phone-mockup' => 'phone',
        _ => 'windows',
      };
      final src = first();
      final maxW = n('maxWidth', 1600).round();
      final scaled = src.width > maxW
          ? img.copyResize(
              src,
              width: maxW,
              interpolation: img.Interpolation.linear,
            )
          : src;
      return single(
        Img2.mockup(scaled, kind, label: text['label'] ?? ''),
        '-mockup',
        useFmt: 'png',
      );
    case 'image-combiner':
    case 'stitch-images-side-by-side':
    case 'stitch-screenshots-vertical':
      final vertical =
          tool == 'stitch-screenshots-vertical' ||
          (tool == 'image-combiner' && s('direction', 'h') == 'v');
      final out = Img2.combine(
        all(),
        vertical: vertical,
        gap: n('gap', 0).round(),
        bg: img2Colors[n('color', 9).round().clamp(0, 11)].$3,
      );
      return _ok(
        Img2.encode(out, fmt, quality: quality),
        vertical ? 'stitched-vertical.$fmt' : 'combined.$fmt',
        info: '${names.length} images → ${out.width}×${out.height}',
      );
    case 'contact-sheet':
      final items = [
        for (var i = 0; i < names.length; i++)
          (names[i], _mustDecode(bytesList[i], names[i])),
      ];
      final out = Img2.contactSheet(
        items,
        cols: n('cols', 3).round().clamp(1, 8),
        cellW: n('cellW', 400).round(),
        captions: t('captions', true),
      );
      return _ok(
        Img2.encode(out, 'png'),
        'contact-sheet.png',
        info: '${items.length} images, ${out.width}×${out.height}',
      );
    case 'image-compare':
      if (names.length < 2) {
        throw const FormatException('Pick two images to compare.');
      }
      final a = _mustDecode(bytesList[0], names[0]);
      final b = _mustDecode(bytesList[1], names[1]);
      final mode = s('mode', 'diff');
      if (mode == 'side') {
        final h = math.min(a.height, b.height);
        final out = Img2.combine(
          [img.copyResize(a, height: h), img.copyResize(b, height: h)],
          gap: 8,
          bg: 0xFF1C1C1E,
        );
        return _ok(
          Img2.encode(out, 'png'),
          'compare-side-by-side.png',
          info: '${a.width}×${a.height} vs ${b.width}×${b.height}',
        );
      }
      final (diffImg, frac) = Img2.diff(
        a,
        b,
        tolerance: n('tolerance', 24).round(),
      );
      return _ok(
        Img2.encode(diffImg, 'png'),
        'compare-difference.png',
        info:
            '${(frac * 100).toStringAsFixed(2)}% of pixels differ '
            'beyond tolerance ${n('tolerance', 24).round()} '
            '(${a.width}×${a.height} vs ${b.width}×${b.height})',
      );

    // ---- Effects & filters ----
    case 'image-effects':
      final name = s('effect', 'grayscale');
      return single(
        Img2.effect(
          first(),
          name,
          amount: n('amount', 100) / 100,
          value: _effectValue(name, n('value', 50)),
          color: img2Colors[n('color', 0).round().clamp(0, 11)].$3,
          color2: img2Colors[n('color2', 2).round().clamp(0, 11)].$3,
        ),
        '-$name',
      );
    case 'image-filters':
      return single(
        Img2.filter(first(), s('filter', 'noir')),
        '-${s('filter', 'noir')}',
      );
    case 'black-and-white-threshold':
      return single(
        Img2.effect(first(), 'threshold', value: n('value', 50) / 100),
        '-bw',
      );
    case 'blur-image':
      return single(
        Img2.effect(first(), 'blur', value: n('value', 6)),
        '-blur',
      );
    case 'color-blindness-check-image':
      final src = first();
      final small = src.width > 900
          ? img.copyResize(
              src,
              width: 900,
              interpolation: img.Interpolation.linear,
            )
          : src;
      const types = [
        'protanopia',
        'deuteranopia',
        'tritanopia',
        'achromatopsia',
      ];
      final tiles = <(String, img.Image)>[
        ('Original', small),
        for (final ty in types) (ty, Img2.cvd(small, ty)),
      ];
      final sheet = Img2.contactSheet(
        tiles,
        cols: 2,
        cellW: 640,
        captions: true,
      );
      return _ok(
        Img2.encode(sheet, 'png'),
        'cvd-check.png',
        info: 'Original + protanopia, deuteranopia, tritanopia, achromatopsia',
      );
    case 'color-blindness-simulator':
      final type = s('cvd', 'deuteranopia');
      final out = Img2.cvd(first(), type);
      final palette = Img2.dominantColors(first(), 6);
      final lines = [
        'Simulating: $type',
        for (final c in palette)
          '${hexOf(c)} → ${hexOf(Img2.cvdColor(c, type))}',
      ];
      return single(out, '-$type', textOut: lines.join('\n'));
    case 'colorize-image':
      return single(
        Img2.effect(
          first(),
          'colorize',
          amount: n('amount', 80) / 100,
          color: img2Colors[n('color', 0).round().clamp(0, 11)].$3,
        ),
        '-colorized',
      );
    case 'duotone-effect':
      return single(
        Img2.effect(
          first(),
          'duotone',
          color: img2Colors[n('color', 5).round().clamp(0, 11)].$3,
          color2: img2Colors[n('color2', 2).round().clamp(0, 11)].$3,
        ),
        '-duotone',
      );
    case 'edge-detection':
      return single(
        Img2.effect(first(), 'edge', amount: n('amount', 100) / 100),
        '-edges',
      );
    case 'emboss-effect':
      return single(
        Img2.effect(first(), 'emboss', amount: n('amount', 100) / 100),
        '-emboss',
      );
    case 'film-grain':
      return single(
        Img2.effect(first(), 'grain', value: n('value', 18)),
        '-grain',
      );
    case 'gamma-correction':
      return single(
        Img2.effect(first(), 'gamma', value: n('value', 100) / 100),
        '-gamma',
      );
    case 'grayscale-image':
      return single(
        Img2.effect(first(), 'grayscale', amount: n('amount', 100) / 100),
        '-grayscale',
      );
    case 'halftone-generator':
      return single(
        Img2.effect(
          first(),
          t('color', false) ? 'colorHalftone' : 'halftone',
          value: n('value', 6),
        ),
        '-halftone',
      );
    case 'hue-shift':
      return single(Img2.effect(first(), 'hue', value: n('value', 90)), '-hue');
    case 'invert-colors':
      return single(Img2.effect(first(), 'invert'), '-inverted');
    case 'photo-to-pencil-sketch':
      return single(
        Img2.effect(
          first(),
          'sketch',
          amount: n('amount', 100) / 100,
          value: n('value', 6),
        ),
        '-sketch',
      );
    case 'pixelate-image':
      return single(
        Img2.effect(first(), 'pixelate', value: n('value', 12)),
        '-pixelated',
      );
    case 'posterize-image':
      return single(
        Img2.effect(first(), 'posterize', value: n('value', 5)),
        '-posterized',
      );
    case 'sepia-filter':
      return single(
        Img2.effect(first(), 'sepia', amount: n('amount', 100) / 100),
        '-sepia',
      );
    case 'sharpen-image':
      return single(
        Img2.effect(first(), 'sharpen', amount: n('amount', 60) / 100),
        '-sharp',
      );
    case 'solarize':
      return single(
        Img2.effect(first(), 'solarize', value: n('value', 128)),
        '-solarized',
      );
    case 'vignette':
      return single(
        Img2.effect(first(), 'vignette', amount: n('amount', 80) / 100),
        '-vignette',
      );

    // ---- Analysis ----
    case 'color-extractor':
    case 'palette-from-image':
      final colors = Img2.dominantColors(
        first(),
        n('count', 6).round().clamp(2, 12),
      );
      final hexes = colors.map(hexOf).toList();
      final css = StringBuffer(':root {\n');
      for (var i = 0; i < hexes.length; i++) {
        css.writeln('  --color-${i + 1}: ${hexes[i]};');
      }
      css.write('}');
      final textOut = tool == 'palette-from-image'
          ? '${hexes.join('\n')}\n\n$css'
          : hexes.join('\n');
      return _ok(
        Img2.encode(Img2.paletteStrip(colors), 'png'),
        tool == 'palette-from-image' ? 'palette.png' : 'colors.png',
        text: textOut,
        info: '${colors.length} dominant colors',
      );
    case 'image-dimensions':
      final lines = <String>[];
      for (var i = 0; i < names.length; i++) {
        final d = Img2.decode(bytesList[i]);
        if (d == null) {
          lines.add(
            '${names[i]}: ${Img2.sniffFormat(bytesList[i])}, '
            '${bytesList[i].length} B — pixels not decodable on-device',
          );
        } else {
          final gcd = _gcd(d.width, d.height);
          lines.add(
            '${names[i]}\n'
            '  ${d.width} × ${d.height} px • '
            '${(d.width * d.height / 1000000).toStringAsFixed(2)} MP • '
            'ratio ${d.width ~/ gcd}:${d.height ~/ gcd} '
            '(${(d.width / d.height).toStringAsFixed(3)}) • '
            '${Img2.sniffFormat(bytesList[i])} • ${bytesList[i].length} B',
          );
        }
      }
      return _ok(
        Uint8List.fromList(utf8.encode(lines.join('\n'))),
        'dimensions.txt',
        text: lines.join('\n'),
      );
    case 'image-metadata':
      final textOut = [
        for (var i = 0; i < names.length; i++)
          Img2.metadataText(names[i], bytesList[i]),
      ].join('\n\n---\n\n');
      return _ok(
        Uint8List.fromList(utf8.encode(textOut)),
        'metadata.txt',
        text: textOut,
      );
    case 'image-to-ascii-art':
      final src = first();
      final mode = s('mode', 'ascii');
      if (mode == 'html') {
        final html = Img2.asciiHtml(src, width: n('width', 80).round());
        return _ok(
          Uint8List.fromList(utf8.encode(html)),
          '${baseName(names.first)}-art.html',
          text: html,
          info: 'Colored HTML block art',
        );
      }
      final charset = switch (mode) {
        'blocks' => ' ░▒▓█',
        'braille' => ' ⠁⠂⠄⡀⢀⠠⠐⠈⠿',
        _ => ' .:-=+*#%@',
      };
      final art = Img2.asciiArt(
        src,
        width: n('width', 100).round(),
        invert: t('invert', false),
        charset: charset,
      );
      return _ok(
        Uint8List.fromList(utf8.encode(art)),
        '${baseName(names.first)}-ascii.txt',
        text: art,
        info: '${art.split('\n').length} lines',
      );
    case 'image-to-ico':
      img.Image src;
      if (Img2.sniffFormat(bytesList.first) == 'SVG') {
        final rendered = Img2.rasterizeSvg(
          utf8.decode(bytesList.first, allowMalformed: true),
          512,
        );
        if (rendered == null) {
          throw const FormatException(
            'Could not rasterize this SVG (basic shapes/paths only; '
            'no text/gradients).',
          );
        }
        src = rendered;
      } else {
        src = first();
      }
      return _ok(
        Img2.makeIco(src),
        '${baseName(names.first)}.ico',
        info: 'ICO with 256/128/64/48/32/16 px sizes',
      );
    case 'svg-to-png':
      final svgText = utf8.decode(bytesList.first, allowMalformed: true);
      final rendered = Img2.rasterizeSvg(svgText, n('width', 1024).round());
      if (rendered == null) {
        throw const FormatException(
          'Could not rasterize this SVG. Supported: rect/circle/ellipse/'
          'line/polyline/polygon/path with fill/stroke. Text, gradients, '
          'filters and external images are not rendered.',
        );
      }
      return _ok(
        Img2.encode(rendered, 'png'),
        '${baseName(names.first)}.png',
        info:
            '${rendered.width}×${rendered.height} PNG. Note: basic '
            'shapes/paths only — text/gradients are not rendered.',
      );
    case 'image-viewer':
      // Viewer is interactive in the UI; export = current image re-encoded.
      final idx = n('index', 0).round().clamp(0, names.length - 1);
      final src = _mustDecode(bytesList[idx], names[idx]);
      return _ok(
        Img2.encode(src, 'png'),
        outName(names[idx], 'png'),
        info: '${names[idx]}: ${src.width}×${src.height}',
      );
    default:
      throw FormatException('Unknown tool: $tool');
  }
}

double _effectValue(String name, double v) => switch (name) {
  'blur' || 'sketch' => 1 + v / 10, // 1..11
  'halftone' || 'colorHalftone' => 2 + v / 8,
  'pixelate' => 2 + v / 3,
  'posterize' => 2 + v / 8,
  'solarize' => v * 2.55,
  'threshold' => v / 100,
  'grain' => v / 2,
  'gamma' => 0.2 + v / 40,
  'hue' => v * 3.6 - 180,
  _ => v,
};

int _gcd(int a, int b) => b == 0 ? a : _gcd(b, a % b);

// ---------------------------------------------------------------------------
// Screen (one parametrized screen; controls differ per tool)
// ---------------------------------------------------------------------------

class Image2Screen extends StatefulWidget {
  final String toolId;
  final String titleAr;
  final String titleEn;
  final PickedInput? input;
  const Image2Screen({
    super.key,
    required this.toolId,
    required this.titleAr,
    required this.titleEn,
    this.input,
  });
  @override
  State<Image2Screen> createState() => _Image2ScreenState();
}

class _Image2ScreenState extends State<Image2Screen> {
  List<PickedInput> _inputs = [];
  final Map<String, double> _num = {};
  final Map<String, String> _sel = {};
  final Map<String, bool> _tog = {};
  final _widthCtl = TextEditingController();
  final _heightCtl = TextEditingController();
  final _labelCtl = TextEditingController();
  Uint8List? _result;
  String? _resultName;
  String? _resultText;
  String? _info;
  String? _error;
  bool _busy = false;
  int _viewerIndex = 0;
  double _comparePos = 0.5;

  String get tool => widget.toolId;
  bool get _multi => img2IsMulti(tool);

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _inputs = [widget.input!];
    _num.addAll({
      'quality': tool == 'image-optimizer' || tool == 'batch-compressor'
          ? 75
          : 88,
      'scale': 100,
      'maxWidth': tool == 'batch-image-processor' ? 0 : 1920,
      'padding': 40,
      'radius': 48,
      'color': 9,
      'color2': 2,
      'ratio': 1,
      'fx': 50,
      'fy': 50,
      'percent': 50,
      'width': 1080,
      'height': 1080,
      'angle': tool.startsWith('batch') || tool.contains('batch') ? 90 : 0,
      'gap': 0,
      'cols': 3,
      'rows': 2,
      'cellW': 400,
      'amount': 100,
      'value': 50,
      'count': 6,
      'tolerance': 24,
      'index': 0,
    });
    // Tool-specific slider defaults.
    switch (tool) {
      case 'blur-image':
        _num['value'] = 6;
      case 'film-grain':
        _num['value'] = 18;
      case 'gamma-correction':
        _num['value'] = 100;
      case 'halftone-generator':
        _num['value'] = 6;
      case 'hue-shift':
        _num['value'] = 90;
      case 'pixelate-image':
        _num['value'] = 12;
      case 'posterize-image':
        _num['value'] = 5;
      case 'solarize':
        _num['value'] = 128;
      case 'image-to-ascii-art':
        _num['width'] = 100;
      case 'svg-to-png':
        _num['width'] = 1024;
      case 'colorize-image':
        _num['color'] = 0;
        _num['amount'] = 80;
      case 'duotone-effect':
        _num['color'] = 5;
      case 'vignette':
        _num['amount'] = 80;
      case 'sharpen-image':
        _num['amount'] = 60;
      case 'add-border-and-frame':
        _num['radius'] = 0;
      case 'rotate-flip-and-crop-batch':
        _num['ratio'] = 0;
        _num['padding'] = 0;
      case 'batch-image-processor':
        _num['ratio'] = 0;
    }
    _sel.addAll({
      'format': _defaultFormat(),
      'mode': tool == 'image-compare' ? 'diff' : 'pixels',
      'direction': 'h',
      'effect': 'grayscale',
      'filter': 'noir',
      'cvd': 'deuteranopia',
    });
    if (tool == 'batch-resize') _sel['mode'] = 'width';
    if (tool == 'image-to-ascii-art') _sel['mode'] = 'ascii';
    _tog.addAll({
      'shadow': false,
      'transparent': true,
      'flipH': tool == 'image-flipper',
      'flipV': false,
      'lock': true,
      'captions': true,
      'color': false,
      'invert': false,
      'cropCenter': false,
    });
    _labelCtl.text = switch (tool) {
      'browser-mockup' => 'example.com',
      'windows-window-frame' || 'macos-window-frame' => 'My App',
      _ => '',
    };
  }

  String _defaultFormat() {
    if (_convertTargets.containsKey(tool)) return _convertTargets[tool]!;
    const pngTools = {
      'circle-crop',
      'rounded-corners',
      'browser-mockup',
      'laptop-mockup',
      'macos-window-frame',
      'phone-mockup',
      'windows-window-frame',
      'contact-sheet',
      'svg-to-png',
      'image-to-ico',
    };
    if (pngTools.contains(tool)) return 'png';
    return 'jpg';
  }

  @override
  void dispose() {
    _widthCtl.dispose();
    _heightCtl.dispose();
    _labelCtl.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final picked = await pickInputs(
      extensions: img2Extensions(tool),
      multiple: _multi,
    );
    if (picked.isEmpty || !mounted) return;
    setState(() {
      _inputs = _multi ? picked : [picked.first];
      _result = null;
      _resultName = null;
      _resultText = null;
      _info = null;
      _error = null;
      _viewerIndex = 0;
    });
    if (tool == 'image-resizer') _prefillDims();
  }

  Future<void> _prefillDims() async {
    final bytes = _inputs.first.bytes;
    final dims = await compute(_dimsOf, bytes);
    if (!mounted || dims == null) return;
    setState(() {
      _widthCtl.text = '${dims[0]}';
      _heightCtl.text = '${dims[1]}';
    });
  }

  Future<void> _run() async {
    if (_inputs.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    _num['index'] = _viewerIndex.toDouble();
    final res = await compute(_runJob, <String, Object?>{
      'tool': tool,
      'names': [for (final i in _inputs) i.name],
      'bytesList': [for (final i in _inputs) i.bytes],
      'num': Map<String, double>.from(_num),
      'sel': Map<String, String>.from(_sel),
      'tog': Map<String, bool>.from(_tog),
      'text': {
        'width': _widthCtl.text,
        'height': _heightCtl.text,
        'label': _labelCtl.text,
      },
    });
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = res['error'] as String?;
      _result = res['bytes'] as Uint8List?;
      _resultName = res['name'] as String?;
      _resultText = res['text'] as String?;
      _info = res['info'] as String?;
    });
  }

  String get _resultMime {
    final name = _resultName ?? '';
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : 'jpg';
    return Img2.mimeOf(ext);
  }

  Future<void> _export({required bool share}) async {
    final r = _result, name = _resultName;
    if (r == null || name == null) return;
    if (share) {
      await shareBytes(r, name, mimeType: _resultMime);
    } else {
      await saveBytes(context, r, name, mimeType: _resultMime);
    }
  }

  // ---- control helpers ----

  Widget _slider(
    String key,
    String ar,
    String en,
    double min,
    double max, {
    int? divisions,
    String Function(double)? format,
  }) {
    return LabeledSlider(
      label: tr(ar, en),
      value: _num[key] ?? min,
      min: min,
      max: max,
      divisions: divisions,
      format: format ?? (v) => '${v.round()}',
      onChanged: (v) => setState(() => _num[key] = v),
    );
  }

  Widget _seg(String key, List<(String, String, String)> options) {
    // (value, ar, en)
    return SegControl<String>(
      options: [for (final o in options) (o.$1, tr(o.$2, o.$3))],
      value: _sel[key] ?? options.first.$1,
      onChanged: (v) => setState(() => _sel[key] = v),
    );
  }

  Widget _toggle(String key, String ar, String en) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            tr(ar, en),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        Switch(
          value: _tog[key] ?? false,
          onChanged: (v) => setState(() => _tog[key] = v),
        ),
      ],
    );
  }

  Widget _colorRow(String key, String ar, String en) {
    final selected = (_num[key] ?? 0).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr(ar, en), style: const TextStyle(fontWeight: FontWeight.w600)),
        _gapS,
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i = 0; i < img2Colors.length; i++)
              PressScale(
                onTap: () => setState(() => _num[key] = i.toDouble()),
                child: Tooltip(
                  message: tr(img2Colors[i].$1, img2Colors[i].$2),
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: Color(img2Colors[i].$3),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: i == selected
                            ? kAccent
                            : Colors.white.withValues(alpha: 0.4),
                        width: i == selected ? 3 : 1,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) {
    return PressScale(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? kAccent : Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? kAccent : Colors.white.withValues(alpha: 0.25),
            width: 0.7,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : null,
          ),
        ),
      ),
    );
  }

  Widget _ratioSeg({bool allowOriginal = false}) {
    final options = <(double, String)>[
      if (allowOriginal) (0, tr('الأصلي', 'Original')),
      (1, '1:1'),
      (4 / 5, '4:5'),
      (3 / 4, '3:4'),
      (4 / 3, '4:3'),
      (16 / 9, '16:9'),
      (9 / 16, '9:16'),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final o in options)
          _chip(
            o.$2,
            (_num['ratio'] ?? 1) == o.$1,
            () => setState(() => _num['ratio'] = o.$1),
          ),
      ],
    );
  }

  Widget _formatSeg() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('صيغة الإخراج', 'Output format'),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        _gapS,
        _seg('format', const [
          ('jpg', 'JPG', 'JPG'),
          ('png', 'PNG', 'PNG'),
          ('webp', 'WebP', 'WebP'),
        ]),
        if (_sel['format'] != 'png') ...[
          _gapS,
          _slider('quality', 'الجودة', 'Quality', 5, 100, divisions: 19),
        ],
      ],
    );
  }

  List<Widget> _controls() {
    final c = <Widget>[];
    void add(Widget w) {
      c.add(w);
      c.add(_gapS);
    }

    if (_convertTargets.containsKey(tool)) {
      final target = _convertTargets[tool]!.toUpperCase();
      add(
        Text(
          tr(
            'يُحوَّل إلى $target. اختر عدة ملفات للحصول على ZIP.',
            'Converts to $target. Pick several files to get a ZIP.',
          ),
        ),
      );
      if (tool.startsWith('avif') || tool.startsWith('heic')) {
        add(
          _note(
            tr(
              'ملاحظة صادقة: فكّ ترميز AVIF/HEIC يعتمد على مفكّك الجهاز داخل التطبيق؛ إن تعذّر فكّ ملف ستظهر رسالة واضحة ولن يُنتج ملف وهمي.',
              'Honest note: AVIF/HEIC decoding depends on the on-device decoder; if a file cannot be decoded you will see a clear error — never a fake output.',
            ),
          ),
        );
      }
      if (target == 'JPG' || target == 'WEBP') {
        add(_slider('quality', 'الجودة', 'Quality', 5, 100, divisions: 19));
      }
      add(
        _slider(
          'scale',
          'تغيير الحجم',
          'Resize',
          10,
          100,
          divisions: 18,
          format: (v) => '${v.round()}%',
        ),
      );
      return c;
    }

    switch (tool) {
      case 'add-border-and-frame':
        add(
          _slider(
            'padding',
            'سماكة الإطار (بكسل)',
            'Border width (px)',
            0,
            300,
          ),
        );
        add(
          _slider(
            'radius',
            'استدارة زوايا الصورة',
            'Image corner radius',
            0,
            120,
          ),
        );
        add(_colorRow('color', 'لون الإطار', 'Frame color'));
        add(_toggle('shadow', 'ظل', 'Shadow'));
        add(_formatSeg());
      case 'batch-compressor':
        add(_slider('quality', 'الجودة', 'Quality', 5, 100, divisions: 19));
        add(
          _slider(
            'maxWidth',
            'العرض الأقصى',
            'Max width',
            320,
            3840,
            divisions: 44,
            format: (v) => '${v.round()} px',
          ),
        );
        add(_formatSeg());
      case 'batch-converter':
        add(_formatSeg());
        add(
          _slider(
            'maxWidth',
            'العرض الأقصى (0 = الأصلي)',
            'Max width (0 = original)',
            0,
            3840,
            divisions: 48,
            format: (v) => v == 0 ? '—' : '${v.round()} px',
          ),
        );
      case 'batch-image-processor':
        add(
          Text(
            tr(
              'تغيير حجم + قصّ + تحويل/ضغط، والناتج ZIP.',
              'Resize + crop + convert/compress, output as ZIP.',
            ),
          ),
        );
        add(_formatSeg());
        add(
          _slider(
            'maxWidth',
            'العرض الأقصى (0 = الأصلي)',
            'Max width (0 = original)',
            0,
            3840,
            divisions: 48,
            format: (v) => v == 0 ? '—' : '${v.round()} px',
          ),
        );
        add(
          Text(
            tr('قصّ بنسبة (اختياري)', 'Crop ratio (optional)'),
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        );
        add(_ratioSeg(allowOriginal: true));
      case 'batch-crop-to-ratio':
        add(_ratioSeg());
        add(_formatSeg());
      case 'batch-resize':
        add(
          _seg('mode', const [
            ('width', 'العرض', 'Width'),
            ('height', 'الارتفاع', 'Height'),
            ('percent', 'نسبة %', 'Percent'),
          ]),
        );
        if (_sel['mode'] == 'percent') {
          add(
            _slider(
              'percent',
              'النسبة',
              'Percent',
              5,
              200,
              format: (v) => '${v.round()}%',
            ),
          );
        } else if (_sel['mode'] == 'height') {
          add(
            _slider(
              'height',
              'الارتفاع (بكسل)',
              'Height (px)',
              64,
              3840,
              format: (v) => '${v.round()} px',
            ),
          );
        } else {
          add(
            _slider(
              'width',
              'العرض (بكسل)',
              'Width (px)',
              64,
              3840,
              format: (v) => '${v.round()} px',
            ),
          );
        }
        add(_formatSeg());
      case 'batch-rotate':
      case 'rotate-flip-and-crop-batch':
        add(
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final a in [0, 90, 180, 270])
                _chip(
                  '$a°',
                  (_num['angle'] ?? 90) == a,
                  () => setState(() => _num['angle'] = a.toDouble()),
                ),
            ],
          ),
        );
        add(_toggle('flipH', 'قلب أفقي', 'Flip horizontal'));
        add(_toggle('flipV', 'قلب رأسي', 'Flip vertical'));
        if (tool == 'rotate-flip-and-crop-batch') {
          add(
            Text(
              tr('قصّ بنسبة (اختياري)', 'Crop ratio (optional)'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          );
          add(_ratioSeg(allowOriginal: true));
          add(
            _slider(
              'padding',
              'إطار حول الصورة (بكسل)',
              'Frame padding (px)',
              0,
              160,
            ),
          );
          add(_colorRow('color', 'لون الإطار', 'Frame color'));
        }
        add(_formatSeg());
      case 'black-and-white-threshold':
        add(
          _slider(
            'value',
            'حدّ القطع',
            'Threshold',
            1,
            99,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_formatSeg());
      case 'blur-image':
        add(_slider('value', 'قوة التمويه', 'Blur radius', 1, 40));
        add(_formatSeg());
      case 'browser-mockup':
      case 'macos-window-frame':
      case 'windows-window-frame':
        add(
          TextField(
            controller: _labelCtl,
            decoration: fieldDeco(
              tool == 'browser-mockup'
                  ? tr('العنوان في شريط المتصفح', 'URL in the address bar')
                  : tr('عنوان النافذة', 'Window title'),
            ),
          ),
        );
        add(
          _slider(
            'maxWidth',
            'العرض الأقصى',
            'Max width',
            480,
            2560,
            divisions: 26,
            format: (v) => '${v.round()} px',
          ),
        );
      case 'laptop-mockup':
      case 'phone-mockup':
        add(
          _slider(
            'maxWidth',
            'العرض الأقصى',
            'Max width',
            480,
            2560,
            divisions: 26,
            format: (v) => '${v.round()} px',
          ),
        );
      case 'circle-crop':
        add(
          _toggle(
            'transparent',
            'خلفية شفافة (PNG)',
            'Transparent background (PNG)',
          ),
        );
        if (!(_tog['transparent'] ?? true)) {
          add(_colorRow('color', 'لون الخلفية', 'Background color'));
        }
      case 'color-blindness-check-image':
        add(
          Text(
            tr(
              'يُنتج شبكة: الأصلية + 4 أنواع عمى ألوان مع تسميات.',
              'Produces a labeled grid: original + 4 CVD types.',
            ),
          ),
        );
      case 'color-blindness-simulator':
        add(
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in const [
                ('protanopia', 'بروتانوبيا (أحمر)', 'Protanopia (red)'),
                ('deuteranopia', 'ديوتيرانوبيا (أخضر)', 'Deuteranopia (green)'),
                ('tritanopia', 'تريتانوبيا (أزرق)', 'Tritanopia (blue)'),
                ('achromatopsia', 'عمى ألوان كامل', 'Achromatopsia'),
              ])
                _chip(
                  tr(t.$2, t.$3),
                  _sel['cvd'] == t.$1,
                  () => setState(() => _sel['cvd'] = t.$1),
                ),
            ],
          ),
        );
        add(_formatSeg());
      case 'color-extractor':
      case 'palette-from-image':
        add(
          _slider(
            'count',
            'عدد الألوان',
            'Number of colors',
            2,
            12,
            divisions: 10,
          ),
        );
        if (tool == 'palette-from-image') {
          add(
            Text(
              tr(
                'الناتج: شريط ألوان PNG + أكواد HEX ومتغيرات CSS للنسخ.',
                'Output: palette strip PNG + HEX codes and CSS variables to copy.',
              ),
            ),
          );
        }
      case 'colorize-image':
        add(_colorRow('color', 'لون الصبغة', 'Tint color'));
        add(
          _slider(
            'amount',
            'القوة',
            'Strength',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_formatSeg());
      case 'contact-sheet':
        add(_slider('cols', 'الأعمدة', 'Columns', 1, 8, divisions: 7));
        add(
          _slider(
            'cellW',
            'عرض الخلية',
            'Cell width',
            200,
            800,
            divisions: 12,
            format: (v) => '${v.round()} px',
          ),
        );
        add(_toggle('captions', 'تسميات بأسماء الملفات', 'Filename captions'));
      case 'duotone-effect':
        add(_colorRow('color', 'لون الظلال', 'Shadow color'));
        add(_colorRow('color2', 'لون الإضاءات', 'Highlight color'));
        add(_formatSeg());
      case 'edge-detection':
      case 'emboss-effect':
      case 'grayscale-image':
      case 'sepia-filter':
        add(
          _slider(
            'amount',
            'القوة',
            'Strength',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_formatSeg());
      case 'film-grain':
        add(_slider('value', 'قوة الحبيبات', 'Grain strength', 1, 60));
        add(_formatSeg());
      case 'gamma-correction':
        add(
          _slider(
            'value',
            'جاما',
            'Gamma',
            20,
            300,
            format: (v) => (v / 100).toStringAsFixed(2),
          ),
        );
        add(_formatSeg());
      case 'halftone-generator':
        add(_toggle('color', 'هافتون ملون', 'Color halftone'));
        add(_slider('value', 'حجم النقاط', 'Dot size', 2, 20));
        add(_formatSeg());
      case 'hue-shift':
        add(
          _slider(
            'value',
            'إزاحة الدرجة',
            'Hue shift',
            -180,
            180,
            format: (v) => '${v.round()}°',
          ),
        );
        add(_formatSeg());
      case 'image-combiner':
        add(
          _seg('direction', const [
            ('h', 'جنبًا لجنب', 'Side by side'),
            ('v', 'مكدّسة رأسيًا', 'Stacked vertically'),
          ]),
        );
        add(_slider('gap', 'المسافة بين الصور', 'Gap between images', 0, 120));
        add(_colorRow('color', 'لون الخلفية/المسافة', 'Background/gap color'));
        add(_formatSeg());
      case 'stitch-images-side-by-side':
      case 'stitch-screenshots-vertical':
        add(_slider('gap', 'المسافة بين الصور', 'Gap between images', 0, 120));
        add(_colorRow('color', 'لون الخلفية/المسافة', 'Background/gap color'));
        add(_formatSeg());
      case 'image-compare':
        add(
          Text(
            tr(
              'اختر صورتين. حرّك المنزلق على المعاينة للمقارنة، أو صدّر الفرق.',
              'Pick two images. Drag the slider on the preview, or export the difference.',
            ),
          ),
        );
        add(
          _seg('mode', const [
            ('diff', 'صورة الفرق', 'Difference'),
            ('side', 'جنبًا لجنب', 'Side by side'),
          ]),
        );
        if (_sel['mode'] == 'diff') {
          add(
            _slider(
              'tolerance',
              'سماحية الفرق',
              'Difference tolerance',
              0,
              120,
            ),
          );
        }
      case 'image-cropper':
        add(_ratioSeg());
        add(
          _slider(
            'fx',
            'الموضع الأفقي',
            'Horizontal position',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(
          _slider(
            'fy',
            'الموضع الرأسي',
            'Vertical position',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_formatSeg());
      case 'image-dimensions':
        add(
          Text(
            tr(
              'اختر صورة أو أكثر لعرض الأبعاد والنسبة والميجابكسل.',
              'Pick one or more images for dimensions, ratio and megapixels.',
            ),
          ),
        );
      case 'image-effects':
        add(
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in Img2.effectNames)
                _chip(
                  tr(e.$2, e.$3),
                  _sel['effect'] == e.$1,
                  () => setState(() => _sel['effect'] = e.$1),
                ),
            ],
          ),
        );
        add(
          _slider(
            'amount',
            'القوة',
            'Strength',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_slider('value', 'المعامل', 'Parameter', 0, 100));
        add(
          _colorRow(
            'color',
            'اللون الأول (تلوين/لونان)',
            'Color 1 (colorize/duotone)',
          ),
        );
        add(_colorRow('color2', 'اللون الثاني (لونان)', 'Color 2 (duotone)'));
        add(_formatSeg());
      case 'image-filters':
        add(
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final f in Img2.filterNames)
                _chip(
                  tr(f.$2, f.$3),
                  _sel['filter'] == f.$1,
                  () => setState(() => _sel['filter'] = f.$1),
                ),
            ],
          ),
        );
        add(_formatSeg());
      case 'image-flipper':
        add(_toggle('flipH', 'قلب أفقي (مرآة)', 'Flip horizontal (mirror)'));
        add(_toggle('flipV', 'قلب رأسي', 'Flip vertical'));
        add(_formatSeg());
      case 'image-metadata':
        add(
          Text(
            tr(
              'يفحص EXIF والكاميرا وGPS والأبعاد وأجزاء الملف. لا يغادر أي شيء جهازك.',
              'Inspects EXIF, camera, GPS, dimensions and file segments. Nothing leaves your device.',
            ),
          ),
        );
      case 'image-optimizer':
        add(
          Text(
            tr(
              'ضغطة واحدة: WebP محسّن مع عرض التوفير الحقيقي.',
              'One click: optimized WebP with the real savings shown.',
            ),
          ),
        );
        add(
          _slider(
            'quality',
            'جودة WebP',
            'WebP quality',
            5,
            100,
            divisions: 19,
          ),
        );
        add(
          _slider(
            'maxWidth',
            'العرض الأقصى',
            'Max width',
            320,
            3840,
            divisions: 44,
            format: (v) => '${v.round()} px',
          ),
        );
      case 'image-resizer':
        add(
          _seg('mode', const [
            ('pixels', 'بالبكسل', 'Pixels'),
            ('percent', 'بنسبة %', 'Percent'),
          ]),
        );
        if (_sel['mode'] == 'percent') {
          add(
            _slider(
              'percent',
              'النسبة',
              'Percent',
              5,
              300,
              format: (v) => '${v.round()}%',
            ),
          );
        } else {
          add(
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _widthCtl,
                    keyboardType: TextInputType.number,
                    decoration: fieldDeco(tr('العرض (بكسل)', 'Width (px)')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _heightCtl,
                    keyboardType: TextInputType.number,
                    decoration: fieldDeco(tr('الارتفاع (بكسل)', 'Height (px)')),
                  ),
                ),
              ],
            ),
          );
          add(
            _toggle(
              'lock',
              'قفل نسبة الأبعاد (العرض يقود)',
              'Lock aspect ratio (width drives)',
            ),
          );
        }
        add(_formatSeg());
      case 'image-rotator':
        add(
          _slider(
            'angle',
            'زاوية التدوير',
            'Rotation angle',
            -180,
            180,
            format: (v) => '${v.round()}°',
          ),
        );
        add(
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final a in [-90, 0, 90, 180])
                _chip(
                  '$a°',
                  (_num['angle'] ?? 0) == a,
                  () => setState(() => _num['angle'] = a.toDouble()),
                ),
            ],
          ),
        );
        add(_toggle('flipH', 'قلب أفقي', 'Flip horizontal'));
        add(_toggle('flipV', 'قلب رأسي', 'Flip vertical'));
        add(
          _toggle(
            'cropCenter',
            'قصّ المركز لإخفاء زوايا الاستقامة',
            'Center-crop to hide straighten corners',
          ),
        );
        add(_formatSeg());
      case 'image-splitter':
        add(_slider('cols', 'الأعمدة', 'Columns', 1, 8, divisions: 7));
        add(_slider('rows', 'الصفوف', 'Rows', 1, 8, divisions: 7));
        add(_formatSeg());
        add(
          Text(
            tr(
              'الناتج: ZIP بكل القطع مرقّمة بالصف والعمود.',
              'Output: ZIP with every tile numbered by row/column.',
            ),
          ),
        );
      case 'image-to-ascii-art':
        add(
          _seg('mode', const [
            ('ascii', 'ASCII', 'ASCII'),
            ('blocks', 'كتل', 'Blocks'),
            ('braille', 'برايل', 'Braille'),
            ('html', 'HTML ملون', 'Color HTML'),
          ]),
        );
        add(
          _slider(
            'width',
            'العرض (حرف)',
            'Width (chars)',
            20,
            200,
            divisions: 36,
          ),
        );
        add(_toggle('invert', 'عكس الإضاءة', 'Invert brightness'));
      case 'image-to-ico':
        add(
          Text(
            tr(
              'يُنتج .ico متعدد المقاسات (256 حتى 16). يدعم PNG/JPG/SVG (أشكال أساسية).',
              'Produces a multi-size .ico (256 down to 16). Accepts PNG/JPG/SVG (basic shapes).',
            ),
          ),
        );
      case 'image-viewer':
        add(
          Text(
            tr(
              'اختر عدة صور، اسحب للتنقل، وقرّب بإصبعين. زر التشغيل يصدّر الصورة الحالية PNG.',
              'Pick several images, swipe to browse, pinch to zoom. Run exports the current image as PNG.',
            ),
          ),
        );
      case 'invert-colors':
        add(_formatSeg());
      case 'photo-to-pencil-sketch':
        add(
          _slider(
            'amount',
            'القوة',
            'Strength',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_slider('value', 'نعومة التظليل', 'Shading softness', 1, 20));
        add(_formatSeg());
      case 'pixelate-image':
        add(_slider('value', 'حجم الكتلة (بكسل)', 'Block size (px)', 2, 64));
        add(_formatSeg());
      case 'posterize-image':
        add(
          _slider(
            'value',
            'مستويات اللون',
            'Color levels',
            2,
            16,
            divisions: 14,
          ),
        );
        add(_formatSeg());
      case 'remove-metadata':
        add(
          _note(
            tr(
              'إزالة بلا فقدان لصور JPEG/PNG/WebP (تُحذف أجزاء EXIF/GPS/XMP فقط وتبقى البكسلات كما هي). الصيغ الأخرى تُعاد كتابتها PNG.',
              'Lossless for JPEG/PNG/WebP (only EXIF/GPS/XMP segments are removed; pixels untouched). Other formats are re-encoded to PNG.',
            ),
          ),
        );
      case 'rounded-corners':
        add(_slider('radius', 'نصف قطر الاستدارة', 'Corner radius', 0, 400));
        add(
          Text(
            tr(
              'الناتج PNG بخلفية شفافة.',
              'Output is PNG with transparent corners.',
            ),
          ),
        );
      case 'sharpen-image':
        add(
          _slider(
            'amount',
            'القوة',
            'Strength',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_formatSeg());
      case 'solarize':
        add(_slider('value', 'الحدّ', 'Threshold', 1, 254));
        add(_formatSeg());
      case 'svg-to-png':
        add(
          _slider(
            'width',
            'عرض الإخراج (بكسل)',
            'Output width (px)',
            64,
            4096,
            divisions: 63,
            format: (v) => '${v.round()} px',
          ),
        );
        add(
          _note(
            tr(
              'يدعم الأشكال والمسارات الأساسية مع التعبئة والحدود. النصوص والتدرجات والفلاتر والصور الخارجية لا تُرسم.',
              'Supports basic shapes/paths with fill/stroke. Text, gradients, filters and external images are not rendered.',
            ),
          ),
        );
      case 'vignette':
        add(
          _slider(
            'amount',
            'القوة',
            'Strength',
            0,
            100,
            format: (v) => '${v.round()}%',
          ),
        );
        add(_formatSeg());
      default:
        add(_formatSeg());
    }
    return c;
  }

  Widget _note(String text) => Glass(
    radius: 16,
    padding: const EdgeInsets.all(14),
    child: Row(
      children: [
        const Icon(Icons.info_outline, color: kAccent),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ],
    ),
  );

  Widget _preview() {
    if (tool == 'image-viewer' && _inputs.isNotEmpty) {
      return Column(
        children: [
          SizedBox(
            height: 420,
            child: PageView.builder(
              itemCount: _inputs.length,
              onPageChanged: (i) => setState(() => _viewerIndex = i),
              itemBuilder: (_, i) => InteractiveViewer(
                minScale: 0.5,
                maxScale: 6,
                child: Image.memory(
                  _inputs[i].bytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => Center(
                    child: Text(
                      tr('لا معاينة لهذه الصيغة', 'No preview for this format'),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _gapS,
          Text(
            '${_viewerIndex + 1}/${_inputs.length} • '
            '${_inputs[_viewerIndex].name} • '
            '${fmtBytes(_inputs[_viewerIndex].bytes.length)}',
          ),
        ],
      );
    }
    if (tool == 'image-compare' && _inputs.length >= 2 && _result == null) {
      return Column(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: 4 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(_inputs[1].bytes, fit: BoxFit.contain),
                  ClipRect(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: _comparePos,
                      child: Image.memory(
                        _inputs[0].bytes,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Slider(
            value: _comparePos,
            onChanged: (v) => setState(() => _comparePos = v),
          ),
          Text('${_inputs[0].name}  |  ${_inputs[1].name}'),
        ],
      );
    }
    final bytes = _result ?? (_inputs.isNotEmpty ? _inputs.first.bytes : null);
    if (bytes == null) return const SizedBox.shrink();
    final name = _resultName ?? _inputs.first.name;
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    if (!['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'].contains(ext)) {
      return _note(
        tr(
          'الناتج $name (${fmtBytes(bytes.length)}) جاهز للحفظ/المشاركة.',
          'Result $name (${fmtBytes(bytes.length)}) is ready to save/share.',
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 380),
        child: Image.memory(
          bytes,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _note(
            tr(
              'لا معاينة لهذه الصيغة، لكن الملف جاهز.',
              'No preview for this format, but the file is ready.',
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final runLabel = switch (tool) {
      'image-dimensions' || 'image-metadata' => tr('فحص', 'Inspect'),
      'color-extractor' ||
      'palette-from-image' => tr('استخراج الألوان', 'Extract colors'),
      'image-to-ascii-art' => tr('إنشاء الفن النصي', 'Create text art'),
      _ when _convertTargets.containsKey(tool) => tr('تحويل', 'Convert'),
      _ => tr('تشغيل', 'Run'),
    };
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          PickFileCard(
            label: _multi
                ? tr('اختر صورًا', 'Pick images')
                : tr('اختر صورة', 'Pick an image'),
            fileName: _inputs.isEmpty
                ? null
                : _inputs.length == 1
                ? '${_inputs.first.name} • ${fmtBytes(_inputs.first.bytes.length)}'
                : tr(
                    '${_inputs.length} ملفات مختارة',
                    '${_inputs.length} files chosen',
                  ),
            onPick: _pick,
          ),
          if (_inputs.length > 1) ...[
            _gapS,
            Text(
              _inputs.map((e) => e.name).join(' • '),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ],
          _gap,
          if (_inputs.isNotEmpty) ...[_preview(), _gap],
          ..._controls(),
          _gap,
          PrimaryButton(
            label: runLabel,
            icon: Icons.play_arrow,
            onTap: _inputs.isEmpty || _busy ? null : _run,
          ),
          if (_busy) ...[_gap, const LinearProgressIndicator()],
          if (_error != null) ...[
            _gap,
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, color: Color(0xFFFF453A)),
                  const SizedBox(width: 10),
                  Expanded(child: Text(_error!)),
                ],
              ),
            ),
          ],
          if (_info != null) ...[_gap, _note(_info!)],
          if (_resultText != null) ...[
            _gap,
            if (tool == 'color-extractor' || tool == 'palette-from-image')
              _paletteSwatches(_resultText!),
            OutputBox(text: _resultText!, maxLines: 18),
            _gapS,
            GhostButton(
              label: tr('نسخ النص', 'Copy text'),
              icon: Icons.copy,
              onTap: () => copyText(context, _resultText!),
            ),
          ],
          if (_result != null) ...[
            _gap,
            Text(
              '${_resultName ?? ''} • ${fmtBytes(_result!.length)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            _gapS,
            Row(
              children: [
                Expanded(
                  child: PrimaryButton(
                    label: tr('حفظ', 'Save'),
                    icon: Icons.save_alt,
                    onTap: _busy ? null : () => _export(share: false),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GhostButton(
                    label: tr('مشاركة', 'Share'),
                    icon: Icons.share,
                    onTap: _busy ? null : () => _export(share: true),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _paletteSwatches(String text) {
    final hexes = RegExp(r'#[0-9A-Fa-f]{6}')
        .allMatches(text)
        .map((m) => m[0]!.toUpperCase())
        .toSet()
        .toList();
    if (hexes.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final h in hexes)
            PressScale(
              onTap: () => copyText(context, h),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: Color(
                        0xFF000000 | int.parse(h.substring(1), radix: 16),
                      ),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.35),
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(h, style: const TextStyle(fontSize: 11)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

List<int>? _dimsOf(Uint8List bytes) {
  final d = Img2.decode(bytes);
  return d == null ? null : [d.width, d.height];
}
