import 'dart:convert';
import 'dart:io' as io;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'core.dart';

// ---------------------------------------------------------------------------
// Image creative tools (batch 3). Everything runs on-device/offline.
// Text rendering uses the Flutter canvas (full Arabic/emoji support);
// pixel work uses the pure-Dart `image` package, usually in an isolate.
// ---------------------------------------------------------------------------

const _imgExts = ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif'];
const _gap = SizedBox(height: 14);
const _gapS = SizedBox(height: 8);

Widget _title(String text) => Padding(
  padding: const EdgeInsets.only(bottom: 8, top: 4),
  child: Text(
    text,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
  ),
);

Widget _note(String text) => Glass(
  radius: 16,
  padding: const EdgeInsets.all(14),
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Icon(Icons.info_outline, color: kAccent, size: 20),
      const SizedBox(width: 10),
      Expanded(child: Text(text, style: const TextStyle(fontSize: 13.5))),
    ],
  ),
);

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

Widget _saveShareRow({
  required bool enabled,
  required VoidCallback onSave,
  required VoidCallback onShare,
  String? saveLabel,
}) {
  return Row(
    children: [
      Expanded(
        child: PrimaryButton(
          label: saveLabel ?? tr('حفظ', 'Save'),
          icon: Icons.save_alt,
          onTap: enabled ? onSave : null,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: GhostButton(
          label: tr('مشاركة', 'Share'),
          icon: Icons.share,
          onTap: enabled ? onShare : null,
        ),
      ),
    ],
  );
}

const _palette = <Color>[
  Color(0xFF0A84FF),
  Color(0xFF30D158),
  Color(0xFFFF9F0A),
  Color(0xFFFF453A),
  Color(0xFFBF5AF2),
  Color(0xFF64D2FF),
  Color(0xFFFFD60A),
  Color(0xFF1C1C1E),
  Color(0xFFF2F2F7),
  Color(0xFFFFFFFF),
  Color(0xFF00C853),
  Color(0xFF000000),
];

Widget _colorRow(int selected, ValueChanged<int> onPick) {
  return Wrap(
    spacing: 10,
    runSpacing: 10,
    children: [
      for (var i = 0; i < _palette.length; i++)
        PressScale(
          onTap: () => onPick(i),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _palette[i],
              shape: BoxShape.circle,
              border: Border.all(
                color: i == selected
                    ? kAccent
                    : Colors.white.withValues(alpha: 0.35),
                width: i == selected ? 3.5 : 1,
              ),
            ),
          ),
        ),
    ],
  );
}

String _hexCss(Color c) {
  final v = c.toARGB32();
  return '#${(v & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
}

img.ColorRgba8 _rgba(Color c, [int? alpha]) {
  final v = c.toARGB32();
  return img.ColorRgba8(
    (v >> 16) & 255,
    (v >> 8) & 255,
    v & 255,
    alpha ?? ((v >> 24) & 255),
  );
}

Uint8List zipFiles(Map<String, Uint8List> files) {
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

// ---------------------------------------------------------------------------
// Pure pixel engines (unit-tested)
// ---------------------------------------------------------------------------

typedef RegionRect = ({double x, double y, double w, double h});

(int, int, int, int) _rectPx(img.Image image, RegionRect r) {
  final x = (r.x.clamp(0, 1) * image.width).round().clamp(0, image.width - 1);
  final y = (r.y.clamp(0, 1) * image.height).round().clamp(0, image.height - 1);
  final w = (r.w.clamp(0.01, 1) * image.width).round().clamp(
    1,
    image.width - x,
  );
  final h = (r.h.clamp(0.01, 1) * image.height).round().clamp(
    1,
    image.height - y,
  );
  return (x, y, w, h);
}

/// Average colour of the four corners (background estimate).
(int, int, int) cornerColor(img.Image image) {
  var r = 0, g = 0, b = 0, n = 0;
  final s = math.max(1, math.min(image.width, image.height) ~/ 20);
  for (final (cx, cy) in [
    (0, 0),
    (image.width - s, 0),
    (0, image.height - s),
    (image.width - s, image.height - s),
  ]) {
    for (var y = cy; y < cy + s; y++) {
      for (var x = cx; x < cx + s; x++) {
        final p = image.getPixel(x, y);
        r += p.r.toInt();
        g += p.g.toInt();
        b += p.b.toInt();
        n++;
      }
    }
  }
  return (r ~/ n, g ~/ n, b ~/ n);
}

/// Chroma / solid-colour key: pixels near [target] become transparent with a
/// soft feather band. Optional spill suppression desaturates the key colour
/// on remaining edge pixels. Classical keying — works on plain backgrounds,
/// not an AI cut-out.
img.Image keyOutColor(
  img.Image src, {
  required (int, int, int) target,
  double tolerance = 0.25,
  double feather = 0.12,
  bool spillSuppress = false,
}) {
  final out = img.Image(width: src.width, height: src.height, numChannels: 4);
  final maxDist = 441.67; // sqrt(3*255^2)
  final inner = tolerance.clamp(0, 1) * maxDist;
  final outer = inner + feather.clamp(0.001, 1) * maxDist;
  for (var y = 0; y < src.height; y++) {
    for (var x = 0; x < src.width; x++) {
      final p = src.getPixel(x, y);
      var r = p.r.toInt(), g = p.g.toInt(), b = p.b.toInt();
      final dr = r - target.$1, dg = g - target.$2, db = b - target.$3;
      final dist = math.sqrt(dr * dr + dg * dg + db * db);
      int a;
      if (dist <= inner) {
        a = 0;
      } else if (dist >= outer) {
        a = p.a.toInt();
      } else {
        a = ((dist - inner) / (outer - inner) * p.a).round();
      }
      if (spillSuppress && a > 0 && a < 255) {
        // Pull the dominant key channel toward the average of the others.
        final chans = [target.$1, target.$2, target.$3];
        final dom = chans.indexOf(chans.reduce(math.max));
        if (dom == 0) r = math.min(r, (g + b) ~/ 2 + 20);
        if (dom == 1) g = math.min(g, (r + b) ~/ 2 + 20);
        if (dom == 2) b = math.min(b, (r + g) ~/ 2 + 20);
      }
      out.setPixelRgba(x, y, r, g, b, a);
    }
  }
  return out;
}

/// White (or near-white) to transparent, including enclosed areas such as
/// the inside of letters, because it keys by colour, not flood fill.
img.Image whiteToTransparent(
  img.Image src, {
  double threshold = 0.85,
  double feather = 0.1,
}) {
  final out = img.Image(width: src.width, height: src.height, numChannels: 4);
  final lo = threshold.clamp(0, 1) * 255;
  final hi = math.min(255.0, lo + feather.clamp(0.001, 1) * 255);
  for (var y = 0; y < src.height; y++) {
    for (var x = 0; x < src.width; x++) {
      final p = src.getPixel(x, y);
      final mn = math.min(p.r, math.min(p.g, p.b)).toDouble();
      int a;
      if (mn >= hi) {
        a = 0;
      } else if (mn <= lo) {
        a = p.a.toInt();
      } else {
        a = ((hi - mn) / (hi - lo) * p.a).round();
      }
      out.setPixelRgba(x, y, p.r.toInt(), p.g.toInt(), p.b.toInt(), a);
    }
  }
  return out;
}

/// Signature off paper: dark ink becomes opaque (optionally recoloured),
/// paper becomes transparent; result is trimmed to the ink bounding box.
img.Image signatureExtract(
  img.Image src, {
  double threshold = 0.55,
  (int, int, int)? inkColor,
  bool trim = true,
}) {
  var out = img.Image(width: src.width, height: src.height, numChannels: 4);
  final t = threshold.clamp(0.05, 0.95) * 255;
  for (var y = 0; y < src.height; y++) {
    for (var x = 0; x < src.width; x++) {
      final p = src.getPixel(x, y);
      final lum = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
      final a = lum >= t ? 0 : ((t - lum) / t * 255).round().clamp(0, 255);
      final c = inkColor;
      out.setPixelRgba(
        x,
        y,
        c?.$1 ?? p.r.toInt(),
        c?.$2 ?? p.g.toInt(),
        c?.$3 ?? p.b.toInt(),
        a,
      );
    }
  }
  if (trim) {
    var minX = out.width, minY = out.height, maxX = -1, maxY = -1;
    for (var y = 0; y < out.height; y++) {
      for (var x = 0; x < out.width; x++) {
        if (out.getPixel(x, y).a > 12) {
          minX = math.min(minX, x);
          minY = math.min(minY, y);
          maxX = math.max(maxX, x);
          maxY = math.max(maxY, y);
        }
      }
    }
    if (maxX >= minX) {
      final pad = 8;
      final x0 = math.max(0, minX - pad);
      final y0 = math.max(0, minY - pad);
      out = img.copyCrop(
        out,
        x: x0,
        y: y0,
        width: math.min(out.width - x0, maxX - minX + 1 + pad * 2),
        height: math.min(out.height - y0, maxY - minY + 1 + pad * 2),
      );
    }
  }
  return out;
}

/// Gaussian-blur only [region] (fractions of the image), rest untouched.
img.Image blurRegion(img.Image src, RegionRect region, {int radius = 18}) {
  final (x, y, w, h) = _rectPx(src, region);
  final crop = img.copyCrop(src, x: x, y: y, width: w, height: h);
  final blurred = img.gaussianBlur(crop, radius: radius.clamp(1, 80));
  final out = img.Image.from(src);
  img.compositeImage(out, blurred, dstX: x, dstY: y);
  return out;
}

/// Pixelate only [region]; [block] is the mosaic cell size in px.
img.Image pixelateRegion(img.Image src, RegionRect region, {int block = 16}) {
  final (x, y, w, h) = _rectPx(src, region);
  final crop = img.copyCrop(src, x: x, y: y, width: w, height: h);
  final px = img.pixelate(crop, size: block.clamp(2, 128));
  final out = img.Image.from(src);
  img.compositeImage(out, px, dstX: x, dstY: y);
  return out;
}

/// Classical inpainting of [region]: a Coons-patch interpolation of the four
/// borders plus border-matched grain. Good for watermarks/objects on smooth
/// or lightly textured backgrounds; it is NOT AI inpainting and cannot
/// invent detail that was hidden.
img.Image inpaintRegion(img.Image src, RegionRect region, {int seed = 7}) {
  final (x0, y0, w, h) = _rectPx(src, region);
  final out = img.Image.from(src);
  (double, double, double) px(int x, int y) {
    final p = src.getPixel(
      x.clamp(0, src.width - 1),
      y.clamp(0, src.height - 1),
    );
    return (p.r.toDouble(), p.g.toDouble(), p.b.toDouble());
  }

  // Border samples just outside the region.
  final top = [for (var i = 0; i < w; i++) px(x0 + i, y0 - 1)];
  final bottom = [for (var i = 0; i < w; i++) px(x0 + i, y0 + h)];
  final left = [for (var j = 0; j < h; j++) px(x0 - 1, y0 + j)];
  final right = [for (var j = 0; j < h; j++) px(x0 + w, y0 + j)];
  // Grain amplitude from border variance.
  var mean = 0.0;
  for (final c in [...top, ...bottom]) {
    mean += (c.$1 + c.$2 + c.$3) / 3;
  }
  mean /= math.max(1, top.length + bottom.length);
  var variance = 0.0;
  for (final c in [...top, ...bottom]) {
    final d = (c.$1 + c.$2 + c.$3) / 3 - mean;
    variance += d * d;
  }
  final grain = math
      .sqrt(variance / math.max(1, top.length + bottom.length))
      .clamp(0, 14)
      .toDouble();
  final rng = math.Random(seed);
  for (var j = 0; j < h; j++) {
    final v = h == 1 ? 0.0 : j / (h - 1);
    for (var i = 0; i < w; i++) {
      final u = w == 1 ? 0.0 : i / (w - 1);
      double chan(int k) {
        double pick((double, double, double) c) =>
            k == 0 ? c.$1 : (k == 1 ? c.$2 : c.$3);
        final vert = pick(top[i]) * (1 - v) + pick(bottom[i]) * v;
        final horiz = pick(left[j]) * (1 - u) + pick(right[j]) * u;
        // Coons correction: subtract bilinear corner blend.
        final corner =
            pick(top[0]) * (1 - u) * (1 - v) +
            pick(top[w - 1]) * u * (1 - v) +
            pick(bottom[0]) * (1 - u) * v +
            pick(bottom[w - 1]) * u * v;
        return vert + horiz - corner;
      }

      final noise = (rng.nextDouble() - 0.5) * 2 * grain;
      out.setPixelRgba(
        x0 + i,
        y0 + j,
        (chan(0) + noise).round().clamp(0, 255),
        (chan(1) + noise).round().clamp(0, 255),
        (chan(2) + noise).round().clamp(0, 255),
        255,
      );
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Generators
// ---------------------------------------------------------------------------

enum PatternKind {
  dots,
  grid,
  stripes,
  diagonal,
  checks,
  waves,
  crosses,
  rings,
}

img.Image patternImage({
  required int width,
  required int height,
  required PatternKind kind,
  required Color fg,
  required Color bg,
  int cell = 48,
  int thickness = 6,
}) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  img.fill(image, color: _rgba(bg));
  final f = _rgba(fg);
  final c = math.max(8, cell);
  switch (kind) {
    case PatternKind.dots:
      for (var y = c ~/ 2; y < height + c; y += c) {
        for (var x = c ~/ 2; x < width + c; x += c) {
          img.fillCircle(
            image,
            x: x,
            y: y,
            radius: math.max(1, thickness),
            color: f,
            antialias: true,
          );
        }
      }
    case PatternKind.grid:
      for (var x = 0; x <= width; x += c) {
        img.fillRect(
          image,
          x1: x,
          y1: 0,
          x2: math.min(width - 1, x + thickness - 1),
          y2: height - 1,
          color: f,
        );
      }
      for (var y = 0; y <= height; y += c) {
        img.fillRect(
          image,
          x1: 0,
          y1: y,
          x2: width - 1,
          y2: math.min(height - 1, y + thickness - 1),
          color: f,
        );
      }
    case PatternKind.stripes:
      for (var x = 0; x < width; x += c) {
        img.fillRect(
          image,
          x1: x,
          y1: 0,
          x2: math.min(width - 1, x + thickness - 1),
          y2: height - 1,
          color: f,
        );
      }
    case PatternKind.diagonal:
      for (var d = -height; d < width + height; d += c) {
        img.drawLine(
          image,
          x1: d,
          y1: 0,
          x2: d + height,
          y2: height,
          color: f,
          thickness: thickness,
          antialias: true,
        );
      }
    case PatternKind.checks:
      for (var y = 0; y < height; y += c) {
        for (var x = 0; x < width; x += c) {
          if (((x ~/ c) + (y ~/ c)).isEven) {
            img.fillRect(
              image,
              x1: x,
              y1: y,
              x2: math.min(width - 1, x + c - 1),
              y2: math.min(height - 1, y + c - 1),
              color: f,
            );
          }
        }
      }
    case PatternKind.waves:
      for (var row = 0; row * c < height + c; row++) {
        final baseY = row * c + c ~/ 2;
        var prevX = 0;
        var prevY = baseY;
        for (var x = 4; x <= width; x += 4) {
          final y = baseY + (math.sin(x / c * math.pi * 2) * c / 4).round();
          img.drawLine(
            image,
            x1: prevX,
            y1: prevY,
            x2: x,
            y2: y,
            color: f,
            thickness: thickness,
            antialias: true,
          );
          prevX = x;
          prevY = y;
        }
      }
    case PatternKind.crosses:
      final arm = math.max(3, c ~/ 4);
      for (var y = c ~/ 2; y < height + c; y += c) {
        for (var x = c ~/ 2; x < width + c; x += c) {
          img.drawLine(
            image,
            x1: x - arm,
            y1: y,
            x2: x + arm,
            y2: y,
            color: f,
            thickness: thickness,
            antialias: true,
          );
          img.drawLine(
            image,
            x1: x,
            y1: y - arm,
            x2: x,
            y2: y + arm,
            color: f,
            thickness: thickness,
            antialias: true,
          );
        }
      }
    case PatternKind.rings:
      for (var y = c ~/ 2; y < height + c; y += c) {
        for (var x = c ~/ 2; x < width + c; x += c) {
          for (var t = 0; t < thickness; t++) {
            img.drawCircle(
              image,
              x: x,
              y: y,
              radius: math.max(2, c ~/ 3 - t),
              color: f,
              antialias: true,
            );
          }
        }
      }
  }
  return image;
}

/// Copyable CSS for the same pattern families (pure CSS, no image asset).
String cssPattern({
  required PatternKind kind,
  required Color fg,
  required Color bg,
  int cell = 48,
  int thickness = 6,
}) {
  final f = _hexCss(fg);
  final b = _hexCss(bg);
  final c = cell;
  final t = thickness;
  final (image, size) = switch (kind) {
    PatternKind.dots => (
      'radial-gradient(circle, $f ${t}px, transparent ${t + 1}px)',
      '${c}px ${c}px',
    ),
    PatternKind.grid => (
      'linear-gradient($f ${t}px, transparent ${t}px), '
          'linear-gradient(90deg, $f ${t}px, transparent ${t}px)',
      '${c}px ${c}px',
    ),
    PatternKind.stripes => (
      'repeating-linear-gradient(90deg, $f 0 ${t}px, transparent ${t}px ${c}px)',
      'auto',
    ),
    PatternKind.diagonal => (
      'repeating-linear-gradient(45deg, $f 0 ${t}px, transparent ${t}px ${c}px)',
      'auto',
    ),
    PatternKind.checks => (
      'repeating-conic-gradient($f 0% 25%, transparent 0% 50%)',
      '${c * 2}px ${c * 2}px',
    ),
    PatternKind.waves => (
      'radial-gradient(circle at 50% 0, transparent 70%, $f 71%, $f 76%, transparent 77%)',
      '${c}px ${c ~/ 2}px',
    ),
    PatternKind.crosses => (
      'linear-gradient($f ${t}px, transparent ${t}px), '
          'linear-gradient(90deg, $f ${t}px, transparent ${t}px)',
      '${c}px ${c}px',
    ),
    PatternKind.rings => (
      'radial-gradient(circle, transparent ${c ~/ 3 - t}px, $f ${c ~/ 3 - t + 1}px, $f ${c ~/ 3}px, transparent ${c ~/ 3 + 1}px)',
      '${c}px ${c}px',
    ),
  };
  final position = kind == PatternKind.crosses
      ? '\n  background-position: center;'
      : '';
  return '.pattern {\n'
      '  background-color: $b;\n'
      '  background-image: $image;\n'
      '  background-size: $size;$position\n'
      '}';
}

/// Mesh gradient: soft radial colour blobs blended per-pixel (inverse-
/// distance weighting), seeded so the user can shuffle layouts.
img.Image meshGradientImage({
  required int width,
  required int height,
  required List<Color> colors,
  int seed = 3,
  int blobs = 6,
}) {
  final rng = math.Random(seed);
  final pts = <(double, double, Color)>[
    for (var i = 0; i < blobs; i++)
      (rng.nextDouble(), rng.nextDouble(), colors[i % colors.length]),
  ];
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final u = x / width, v = y / height;
      var r = 0.0, g = 0.0, b = 0.0, wSum = 0.0;
      for (final (px, py, color) in pts) {
        final dx = (u - px) * width / math.max(width, height);
        final dy = (v - py) * height / math.max(width, height);
        final w = 1 / (dx * dx + dy * dy + 0.02);
        final cv = color.toARGB32();
        r += ((cv >> 16) & 255) * w;
        g += ((cv >> 8) & 255) * w;
        b += (cv & 255) * w;
        wSum += w;
      }
      image.setPixelRgba(
        x,
        y,
        (r / wSum).round().clamp(0, 255),
        (g / wSum).round().clamp(0, 255),
        (b / wSum).round().clamp(0, 255),
        255,
      );
    }
  }
  return image;
}

/// Value-noise (fBm) texture tinted between two colours, plus optional grain.
img.Image noiseTextureImage({
  required int width,
  required int height,
  required Color dark,
  required Color light,
  int seed = 5,
  double scale = 6,
  double grain = 0.25,
  bool monochrome = false,
}) {
  final rng = math.Random(seed);
  // Random lattice per octave, bilinearly interpolated with smoothstep.
  final octaves = <(int, List<double>)>[];
  var cells = math.max(2, scale.round());
  for (var o = 0; o < 4; o++) {
    octaves.add((
      cells,
      [for (var i = 0; i < (cells + 1) * (cells + 1); i++) rng.nextDouble()],
    ));
    cells *= 2;
  }
  double sample(double u, double v) {
    var total = 0.0, amp = 0.55, norm = 0.0;
    for (final (n, grid) in octaves) {
      final gx = u * n, gy = v * n;
      final x0 = gx.floor().clamp(0, n - 1), y0 = gy.floor().clamp(0, n - 1);
      var fx = gx - x0, fy = gy - y0;
      fx = fx * fx * (3 - 2 * fx);
      fy = fy * fy * (3 - 2 * fy);
      double at(int x, int y) => grid[y * (n + 1) + x];
      final top = at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx;
      final bot = at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx;
      total += (top * (1 - fy) + bot * fy) * amp;
      norm += amp;
      amp *= 0.55;
    }
    return total / norm;
  }

  final dv = dark.toARGB32(), lv = light.toARGB32();
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var t = sample(x / width, y / height);
      t = (t + (rng.nextDouble() - 0.5) * grain).clamp(0.0, 1.0);
      int mix(int shift) {
        final a = (dv >> shift) & 255, b = (lv >> shift) & 255;
        return (a + (b - a) * t).round().clamp(0, 255);
      }

      if (monochrome) {
        final v = (t * 255).round();
        image.setPixelRgba(x, y, v, v, v, 255);
      } else {
        image.setPixelRgba(x, y, mix(16), mix(8), mix(0), 255);
      }
    }
  }
  return image;
}

enum BackgroundKind { mesh, gradient, noise, pattern, glow }

/// Wallpaper/background composite of the generators above + vignette.
img.Image backgroundImage({
  required int width,
  required int height,
  required BackgroundKind kind,
  required List<Color> colors,
  int seed = 3,
}) {
  img.Image base;
  switch (kind) {
    case BackgroundKind.mesh:
      base = meshGradientImage(
        width: width,
        height: height,
        colors: colors,
        seed: seed,
      );
    case BackgroundKind.gradient:
      base = img.Image(width: width, height: height, numChannels: 4);
      final a = colors.first.toARGB32();
      final b = colors.last.toARGB32();
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final t = (x / width + y / height) / 2;
          int mix(int s) =>
              (((a >> s) & 255) + (((b >> s) & 255) - ((a >> s) & 255)) * t)
                  .round()
                  .clamp(0, 255);
          base.setPixelRgba(x, y, mix(16), mix(8), mix(0), 255);
        }
      }
    case BackgroundKind.noise:
      base = noiseTextureImage(
        width: width,
        height: height,
        dark: colors.first,
        light: colors.last,
        seed: seed,
      );
    case BackgroundKind.pattern:
      base = patternImage(
        width: width,
        height: height,
        kind: PatternKind.dots,
        fg: colors.last,
        bg: colors.first,
        cell: math.max(24, width ~/ 18),
        thickness: math.max(2, width ~/ 160),
      );
    case BackgroundKind.glow:
      base = meshGradientImage(
        width: width,
        height: height,
        colors: [const Color(0xFF05070F), ...colors],
        seed: seed,
        blobs: 5,
      );
  }
  // Gentle vignette.
  final cx = width / 2, cy = height / 2;
  final maxD = math.sqrt(cx * cx + cy * cy);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final d = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy)) / maxD;
      final f = 1 - 0.28 * d * d;
      final p = base.getPixel(x, y);
      base.setPixelRgba(
        x,
        y,
        (p.r * f).round().clamp(0, 255),
        (p.g * f).round().clamp(0, 255),
        (p.b * f).round().clamp(0, 255),
        255,
      );
    }
  }
  return base;
}

/// Placeholder base (fill + border + diagonals). Text is drawn by the screen
/// with the Flutter canvas so Arabic labels work too.
img.Image placeholderImage({
  required int width,
  required int height,
  required Color bg,
  required Color fg,
  bool diagonals = true,
}) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  img.fill(image, color: _rgba(bg));
  if (diagonals) {
    final line = _rgba(fg, 70);
    img.drawLine(
      image,
      x1: 0,
      y1: 0,
      x2: width - 1,
      y2: height - 1,
      color: line,
      thickness: 2,
    );
    img.drawLine(
      image,
      x1: width - 1,
      y1: 0,
      x2: 0,
      y2: height - 1,
      color: line,
      thickness: 2,
    );
  }
  img.drawRect(
    image,
    x1: 0,
    y1: 0,
    x2: width - 1,
    y2: height - 1,
    color: _rgba(fg),
    thickness: 2,
  );
  return image;
}

// ---------------------------------------------------------------------------
// Icons, sprites, base64
// ---------------------------------------------------------------------------

img.Image _squareIcon(img.Image src, int size, {Color? padColor}) {
  final canvas = img.Image(width: size, height: size, numChannels: 4);
  if (padColor != null) img.fill(canvas, color: _rgba(padColor));
  final scale = size / math.max(src.width, src.height);
  final w = math.max(1, (src.width * scale).round());
  final h = math.max(1, (src.height * scale).round());
  final resized = img.copyResize(
    src,
    width: w,
    height: h,
    interpolation: img.Interpolation.average,
  );
  img.compositeImage(
    canvas,
    resized,
    dstX: (size - w) ~/ 2,
    dstY: (size - h) ~/ 2,
  );
  return canvas;
}

/// Multi-resolution .ico (16/32/48) from a source image.
Uint8List buildIco(img.Image src) {
  final base = _squareIcon(src, 48);
  base.frames
    ..clear()
    ..add(base)
    ..add(_squareIcon(src, 32))
    ..add(_squareIcon(src, 16));
  return img.encodeIco(base);
}

/// All common iOS + Android launcher sizes as a filename→bytes map (zip it).
Map<String, Uint8List> appIconFiles(img.Image src) {
  final files = <String, Uint8List>{};
  const ios = [20, 29, 40, 58, 60, 76, 80, 87, 120, 152, 167, 180, 1024];
  for (final s in ios) {
    // iOS icons must be opaque.
    files['ios/Icon-$s.png'] = img.encodePng(
      _squareIcon(src, s, padColor: const Color(0xFFFFFFFF)),
    );
  }
  const android = {
    'mdpi': 48,
    'hdpi': 72,
    'xhdpi': 96,
    'xxhdpi': 144,
    'xxxhdpi': 192,
  };
  android.forEach((density, s) {
    files['android/mipmap-$density/ic_launcher.png'] = img.encodePng(
      _squareIcon(src, s),
    );
    files['android/mipmap-$density/ic_launcher_round.png'] = img.encodePng(
      _squareIcon(src, s),
    );
  });
  // Adaptive icon foreground (432) with safe-zone padding + Play store icon.
  final fg = img.Image(width: 432, height: 432, numChannels: 4);
  final inner = _squareIcon(src, 288);
  img.compositeImage(fg, inner, dstX: 72, dstY: 72);
  files['android/adaptive-foreground-432.png'] = img.encodePng(fg);
  files['play-store-icon-512.png'] = img.encodePng(
    _squareIcon(src, 512, padColor: const Color(0xFFFFFFFF)),
  );
  files['README.txt'] = Uint8List.fromList(
    utf8.encode(
      'iOS: drop ios/ PNGs into Assets.xcassets/AppIcon.appiconset.\n'
      'Android: copy mipmap-* folders into android/app/src/main/res/.\n'
      'Adaptive: use adaptive-foreground-432.png as the foreground layer.\n',
    ),
  );
  return files;
}

/// Favicon set: ICO + PNG sizes + Apple touch + PWA icons + HTML snippet.
Map<String, Uint8List> faviconFiles(img.Image src) {
  final files = <String, Uint8List>{'favicon.ico': buildIco(src)};
  for (final s in [16, 32, 48, 96, 192, 512]) {
    files['favicon-${s}x$s.png'] = img.encodePng(_squareIcon(src, s));
  }
  files['apple-touch-icon.png'] = img.encodePng(
    _squareIcon(src, 180, padColor: const Color(0xFFFFFFFF)),
  );
  files['site.webmanifest'] = Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'name': 'My App',
        'short_name': 'App',
        'icons': [
          {
            'src': '/favicon-192x192.png',
            'sizes': '192x192',
            'type': 'image/png',
          },
          {
            'src': '/favicon-512x512.png',
            'sizes': '512x512',
            'type': 'image/png',
          },
        ],
        'display': 'standalone',
      }),
    ),
  );
  files['head-snippet.html'] = Uint8List.fromList(
    utf8.encode(
      '<link rel="icon" href="/favicon.ico" sizes="any">\n'
      '<link rel="icon" type="image/png" sizes="32x32" href="/favicon-32x32.png">\n'
      '<link rel="icon" type="image/png" sizes="16x16" href="/favicon-16x16.png">\n'
      '<link rel="apple-touch-icon" href="/apple-touch-icon.png">\n'
      '<link rel="manifest" href="/site.webmanifest">\n',
    ),
  );
  return files;
}

typedef SpriteEntry = ({String name, int x, int y, int w, int h});

/// Shelf-pack images into one sheet; returns the sheet + placements.
(img.Image, List<SpriteEntry>) packSprites(
  List<(String, img.Image)> items, {
  int padding = 4,
  Color? background,
}) {
  if (items.isEmpty) {
    return (img.Image(width: 1, height: 1, numChannels: 4), const []);
  }
  final totalArea = items.fold<int>(
    0,
    (s, e) => s + (e.$2.width + padding) * (e.$2.height + padding),
  );
  final maxW = items.map((e) => e.$2.width).reduce(math.max);
  final sheetW = math.max(maxW + padding * 2, math.sqrt(totalArea).ceil());
  var x = padding, y = padding, rowH = 0;
  final entries = <SpriteEntry>[];
  for (final (name, image) in items) {
    if (x + image.width + padding > sheetW && x > padding) {
      x = padding;
      y += rowH + padding;
      rowH = 0;
    }
    entries.add((name: name, x: x, y: y, w: image.width, h: image.height));
    x += image.width + padding;
    rowH = math.max(rowH, image.height);
  }
  final sheetH = y + rowH + padding;
  final sheet = img.Image(width: sheetW, height: sheetH, numChannels: 4);
  if (background != null) img.fill(sheet, color: _rgba(background));
  for (var i = 0; i < items.length; i++) {
    img.compositeImage(
      sheet,
      items[i].$2,
      dstX: entries[i].x,
      dstY: entries[i].y,
    );
  }
  return (sheet, entries);
}

String spriteCss(List<SpriteEntry> entries, String sheetName) {
  final b = StringBuffer(
    '.sprite { background-image: url("$sheetName"); background-repeat: no-repeat; }\n',
  );
  for (final e in entries) {
    final cls = e.name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '-');
    b.writeln(
      '.sprite-$cls { width: ${e.w}px; height: ${e.h}px; '
      'background-position: -${e.x}px -${e.y}px; }',
    );
  }
  return b.toString();
}

String spriteJson(List<SpriteEntry> entries, int sheetW, int sheetH) {
  return const JsonEncoder.withIndent('  ').convert({
    'sheet': {'width': sheetW, 'height': sheetH},
    'sprites': {
      for (final e in entries)
        e.name: {'x': e.x, 'y': e.y, 'width': e.w, 'height': e.h},
    },
  });
}

String mimeForExt(String ext) => switch (ext.toLowerCase()) {
  'jpg' || 'jpeg' => 'image/jpeg',
  'png' => 'image/png',
  'webp' => 'image/webp',
  'gif' => 'image/gif',
  'bmp' => 'image/bmp',
  'svg' => 'image/svg+xml',
  'ico' => 'image/x-icon',
  _ => 'application/octet-stream',
};

/// Base64 (optionally a full data URI, optionally line-wrapped at 76 cols).
String imageBase64(
  Uint8List bytes, {
  required String mime,
  bool dataUri = true,
  bool wrap = false,
}) {
  var b64 = base64Encode(bytes);
  if (wrap) {
    final lines = <String>[];
    for (var i = 0; i < b64.length; i += 76) {
      lines.add(b64.substring(i, math.min(i + 76, b64.length)));
    }
    b64 = lines.join('\n');
  }
  return dataUri ? 'data:$mime;base64,$b64' : b64;
}

// ---------------------------------------------------------------------------
// PDF: embedded-image extraction, a classical page renderer, images→PDF.
// No PDF rasteriser ships with the allowed dependencies, so rendering is a
// small content-stream interpreter: vector paths, fills/strokes, embedded
// images and basic text. Shadings, patterns, transparency groups and
// clipping are approximated/ignored — disclosed in the UI.
// ---------------------------------------------------------------------------

class PdfExtractedImage {
  final String name;
  final Uint8List bytes;
  final int width;
  final int height;
  const PdfExtractedImage(this.name, this.bytes, this.width, this.height);
}

class _PdfObj {
  final int num;
  final String dict;
  final Uint8List? stream;
  const _PdfObj(this.num, this.dict, this.stream);
}

Map<int, _PdfObj> _parsePdfObjects(Uint8List bytes) {
  final s = String.fromCharCodes(bytes);
  if (s.contains('/Encrypt')) {
    throw const FormatException('encrypted');
  }
  final objs = <int, _PdfObj>{};
  final re = RegExp(r'(\d+)\s+\d+\s+obj\b');
  for (final m in re.allMatches(s)) {
    final num = int.parse(m.group(1)!);
    final end = s.indexOf('endobj', m.end);
    if (end < 0) continue;
    final body = s.substring(m.end, end);
    final streamIdx = body.indexOf('stream');
    String dict;
    Uint8List? stream;
    if (streamIdx >= 0 && !body.startsWith('endstream', streamIdx)) {
      dict = body.substring(0, streamIdx);
      var start = m.end + streamIdx + 6;
      if (start < bytes.length && bytes[start] == 13) start++;
      if (start < bytes.length && bytes[start] == 10) start++;
      final lengthMatch = RegExp(r'/Length\s+(\d+)').firstMatch(dict);
      if (lengthMatch != null) {
        final len = int.parse(lengthMatch.group(1)!);
        final stop = math.min(bytes.length, start + len);
        stream = Uint8List.sublistView(bytes, start, stop);
      } else {
        final endStream = s.indexOf('endstream', start);
        var stop = endStream < 0 ? bytes.length : endStream;
        while (stop > start &&
            (bytes[stop - 1] == 10 || bytes[stop - 1] == 13)) {
          stop--;
        }
        stream = Uint8List.sublistView(bytes, start, stop);
      }
    } else {
      dict = body;
    }
    objs[num] = _PdfObj(num, dict, stream);
  }
  return objs;
}

int? _dictInt(String dict, String key) {
  final m = RegExp('/$key\\s+(-?\\d+)').firstMatch(dict);
  return m == null ? null : int.parse(m.group(1)!);
}

List<String> _dictFilters(String dict) {
  final m = RegExp(r'/Filter\s*(\[[^\]]*\]|/[A-Za-z0-9]+)').firstMatch(dict);
  if (m == null) return const [];
  return RegExp(r'/([A-Za-z0-9]+)')
      .allMatches(m.group(1)!)
      .map((e) => e.group(1)!)
      .toList();
}

Uint8List _ascii85Decode(Uint8List data) {
  final out = <int>[];
  var group = <int>[];
  for (final byte in data) {
    if (byte == 0x7A && group.isEmpty) {
      out.addAll([0, 0, 0, 0]); // 'z'
      continue;
    }
    if (byte < 33 || byte > 117) continue;
    group.add(byte - 33);
    if (group.length == 5) {
      var v = 0;
      for (final g in group) {
        v = v * 85 + g;
      }
      out.addAll([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
      group = [];
    }
  }
  if (group.isNotEmpty) {
    final n = group.length;
    while (group.length < 5) {
      group.add(84);
    }
    var v = 0;
    for (final g in group) {
      v = v * 85 + g;
    }
    out.addAll(
      [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255].take(n - 1),
    );
  }
  return Uint8List.fromList(out);
}

Uint8List _runLengthDecode(Uint8List data) {
  final out = <int>[];
  var i = 0;
  while (i < data.length) {
    final len = data[i++];
    if (len == 128) break;
    if (len < 128) {
      out.addAll(data.sublist(i, math.min(data.length, i + len + 1)));
      i += len + 1;
    } else if (i < data.length) {
      out.addAll(List.filled(257 - len, data[i++]));
    }
  }
  return Uint8List.fromList(out);
}

/// Decode a stream's filters. Returns null for filters we cannot decode
/// (CCITT/JBIG2); DCT/JPX data is returned raw for the caller to keep.
Uint8List? _decodeStream(_PdfObj obj) {
  final stream = obj.stream;
  if (stream == null) return null;
  var data = stream;
  for (final filter in _dictFilters(obj.dict)) {
    switch (filter) {
      case 'FlateDecode' || 'Fl':
        try {
          data = Uint8List.fromList(io.ZLibDecoder().convert(data));
        } catch (_) {
          return null;
        }
      case 'ASCIIHexDecode' || 'AHx':
        final hex = String.fromCharCodes(data)
            .replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
        final even = hex.length.isOdd ? '${hex}0' : hex;
        data = Uint8List.fromList([
          for (var i = 0; i < even.length; i += 2)
            int.parse(even.substring(i, i + 2), radix: 16),
        ]);
      case 'ASCII85Decode' || 'A85':
        data = _ascii85Decode(data);
      case 'RunLengthDecode' || 'RL':
        data = _runLengthDecode(data);
      case 'DCTDecode' || 'DCT' || 'JPXDecode':
        return data; // already an encoded image
      default:
        return null;
    }
  }
  return data;
}

/// Undo PNG/TIFF predictors used with FlateDecode image data.
Uint8List _undoPredictor(Uint8List data, String dict, int rowBytes, int bpp) {
  final predictor = _dictInt(dict, 'Predictor') ?? 1;
  if (predictor <= 1) return data;
  if (predictor == 2) {
    // TIFF horizontal differencing (8-bit components assumed).
    final out = Uint8List.fromList(data);
    for (var row = 0; row * rowBytes < out.length; row++) {
      final base = row * rowBytes;
      for (var i = bpp; i < rowBytes && base + i < out.length; i++) {
        out[base + i] = (out[base + i] + out[base + i - bpp]) & 255;
      }
    }
    return out;
  }
  // PNG predictors: each row prefixed with a filter-type byte.
  final stride = rowBytes + 1;
  final rows = data.length ~/ stride;
  final out = Uint8List(rows * rowBytes);
  for (var row = 0; row < rows; row++) {
    final filter = data[row * stride];
    for (var i = 0; i < rowBytes; i++) {
      final raw = data[row * stride + 1 + i];
      final left = i >= bpp ? out[row * rowBytes + i - bpp] : 0;
      final up = row > 0 ? out[(row - 1) * rowBytes + i] : 0;
      final upLeft = (row > 0 && i >= bpp)
          ? out[(row - 1) * rowBytes + i - bpp]
          : 0;
      var v = raw;
      switch (filter) {
        case 1:
          v = raw + left;
        case 2:
          v = raw + up;
        case 3:
          v = raw + ((left + up) >> 1);
        case 4:
          final p = left + up - upLeft;
          final pa = (p - left).abs(), pb = (p - up).abs();
          final pc = (p - upLeft).abs();
          final pred = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft);
          v = raw + pred;
      }
      out[row * rowBytes + i] = v & 255;
    }
  }
  return out;
}

/// Convert raw PDF image samples to an RGBA image. Null when unsupported.
img.Image? _pdfImageToRgba(_PdfObj obj, Map<int, _PdfObj> objs) {
  final w = _dictInt(obj.dict, 'Width') ?? _dictInt(obj.dict, 'W');
  final h = _dictInt(obj.dict, 'Height') ?? _dictInt(obj.dict, 'H');
  if (w == null || h == null || w <= 0 || h <= 0) return null;
  final filters = _dictFilters(obj.dict);
  if (filters.contains('DCTDecode') || filters.contains('DCT')) {
    final raw = obj.stream;
    if (raw == null) return null;
    try {
      return img.decodeImage(raw);
    } catch (_) {
      return null;
    }
  }
  final data = _decodeStream(obj);
  if (data == null) return null;
  final isMask = RegExp(r'/ImageMask\s+true').hasMatch(obj.dict);
  final bpc = _dictInt(obj.dict, 'BitsPerComponent') ?? (isMask ? 1 : 8);
  // Colour space / component count.
  var comps = 3;
  List<int>? palette;
  var indexed = false;
  final cs = obj.dict;
  if (isMask) {
    comps = 1;
  } else if (cs.contains('/DeviceGray') || cs.contains('/CalGray')) {
    comps = 1;
  } else if (cs.contains('/DeviceCMYK')) {
    comps = 4;
  } else if (cs.contains('/Indexed') || cs.contains('/I ')) {
    indexed = true;
    comps = 1;
    final hexMatch = RegExp(r'<([0-9A-Fa-f\s]+)>').firstMatch(cs);
    if (hexMatch != null) {
      final hex = hexMatch.group(1)!.replaceAll(RegExp(r'\s'), '');
      palette = [
        for (var i = 0; i + 1 < hex.length; i += 2)
          int.parse(hex.substring(i, i + 2), radix: 16),
      ];
    }
  } else if (cs.contains('/ICCBased')) {
    final ref = RegExp(r'/ICCBased\s+(\d+)\s+\d+\s+R').firstMatch(cs);
    final profile = ref == null ? null : objs[int.parse(ref.group(1)!)];
    comps = _dictInt(profile?.dict ?? '', 'N') ?? 3;
  }
  final rowBytes = (w * comps * bpc + 7) ~/ 8;
  final bpp = math.max(1, (comps * bpc + 7) ~/ 8);
  final raw = _undoPredictor(data, obj.dict, rowBytes, bpp);
  if (raw.length < rowBytes * h) return null;
  int sample(int x, int y, int c) {
    final bitPos = (y * rowBytes * 8) + (x * comps + c) * bpc;
    if (bpc == 8) return raw[bitPos ~/ 8];
    if (bpc == 16) return raw[bitPos ~/ 8];
    var v = 0;
    for (var i = 0; i < bpc; i++) {
      final bp = bitPos + i;
      v = (v << 1) | ((raw[bp ~/ 8] >> (7 - bp % 8)) & 1);
    }
    final maxV = (1 << bpc) - 1;
    return (v * 255 / maxV).round();
  }

  final image = img.Image(width: w, height: h, numChannels: 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (isMask) {
        final v = sample(x, y, 0);
        image.setPixelRgba(x, y, 0, 0, 0, v == 0 ? 255 : 0);
      } else if (indexed && palette != null) {
        final idx = (sample(x, y, 0) / 255 * ((palette.length ~/ 3) - 1))
            .round();
        final base = math.min(idx * 3, math.max(0, palette.length - 3));
        image.setPixelRgba(
          x,
          y,
          palette[base],
          palette[base + 1],
          palette[base + 2],
          255,
        );
      } else if (comps == 1) {
        final v = sample(x, y, 0);
        image.setPixelRgba(x, y, v, v, v, 255);
      } else if (comps == 4) {
        final c = sample(x, y, 0), m = sample(x, y, 1);
        final yy = sample(x, y, 2), k = sample(x, y, 3);
        image.setPixelRgba(
          x,
          y,
          (255 - math.min(255, c + k)),
          (255 - math.min(255, m + k)),
          (255 - math.min(255, yy + k)),
          255,
        );
      } else {
        image.setPixelRgba(
          x,
          y,
          sample(x, y, 0),
          sample(x, y, 1),
          sample(x, y, 2),
          255,
        );
      }
    }
  }
  // Soft mask (transparency) if present.
  final smaskRef = RegExp(r'/SMask\s+(\d+)\s+\d+\s+R').firstMatch(obj.dict);
  if (smaskRef != null) {
    final smaskObj = objs[int.parse(smaskRef.group(1)!)];
    if (smaskObj != null) {
      final mask = _pdfImageToRgba(smaskObj, objs);
      if (mask != null) {
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final mx = (x * mask.width / w).floor();
            final my = (y * mask.height / h).floor();
            final p = image.getPixel(x, y);
            image.setPixelRgba(
              x,
              y,
              p.r.toInt(),
              p.g.toInt(),
              p.b.toInt(),
              mask.getPixel(mx, my).r.toInt(),
            );
          }
        }
      }
    }
  }
  return image;
}

/// Extract embedded images. JPEGs are copied losslessly; raw/flate images
/// are rebuilt as PNG. Returns (images, skippedUnsupportedCount).
(List<PdfExtractedImage>, int) extractPdfImages(Uint8List bytes) {
  final objs = _parsePdfObjects(bytes);
  final out = <PdfExtractedImage>[];
  var skipped = 0;
  var index = 0;
  final sorted = objs.values.toList()..sort((a, b) => a.num.compareTo(b.num));
  for (final obj in sorted) {
    if (!RegExp(r'/Subtype\s*/Image\b').hasMatch(obj.dict)) continue;
    if (obj.stream == null) continue;
    final w = _dictInt(obj.dict, 'Width') ?? 0;
    final h = _dictInt(obj.dict, 'Height') ?? 0;
    final filters = _dictFilters(obj.dict);
    index++;
    if (filters.contains('DCTDecode') || filters.contains('DCT')) {
      out.add(
        PdfExtractedImage(
          'image-$index-${w}x$h.jpg',
          Uint8List.fromList(obj.stream!),
          w,
          h,
        ),
      );
    } else if (filters.contains('JPXDecode')) {
      out.add(
        PdfExtractedImage(
          'image-$index-${w}x$h.jp2',
          Uint8List.fromList(obj.stream!),
          w,
          h,
        ),
      );
    } else {
      final image = _pdfImageToRgba(obj, objs);
      if (image == null) {
        skipped++;
      } else {
        out.add(
          PdfExtractedImage(
            'image-$index-${w}x$h.png',
            img.encodePng(image),
            w,
            h,
          ),
        );
      }
    }
  }
  return (out, skipped);
}

// --- Classical PDF page renderer -------------------------------------------

typedef _Mat = (double, double, double, double, double, double);

_Mat _matMul(_Mat m, _Mat n) => (
  m.$1 * n.$1 + m.$2 * n.$3,
  m.$1 * n.$2 + m.$2 * n.$4,
  m.$3 * n.$1 + m.$4 * n.$3,
  m.$3 * n.$2 + m.$4 * n.$4,
  m.$5 * n.$1 + m.$6 * n.$3 + n.$5,
  m.$5 * n.$2 + m.$6 * n.$4 + n.$6,
);

(double, double) _matApply(_Mat m, double x, double y) =>
    (m.$1 * x + m.$3 * y + m.$5, m.$2 * x + m.$4 * y + m.$6);

_Mat? _matInvert(_Mat m) {
  final det = m.$1 * m.$4 - m.$2 * m.$3;
  if (det.abs() < 1e-12) return null;
  return (
    m.$4 / det,
    -m.$2 / det,
    -m.$3 / det,
    m.$1 / det,
    (m.$3 * m.$6 - m.$4 * m.$5) / det,
    (m.$2 * m.$5 - m.$1 * m.$6) / det,
  );
}

class _GState {
  _Mat ctm;
  (int, int, int) fill = (0, 0, 0);
  (int, int, int) stroke = (0, 0, 0);
  double lineWidth = 1;
  _GState(this.ctm);
  _GState clone() => _GState(ctm)
    ..fill = fill
    ..stroke = stroke
    ..lineWidth = lineWidth;
}

List<Object> _tokenizeContent(String s) {
  final tokens = <Object>[];
  var i = 0;
  bool isWs(int c) =>
      c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
  bool isDelim(int c) => '()<>[]{}/%'.contains(String.fromCharCode(c));
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (isWs(c)) {
      i++;
      continue;
    }
    if (c == 0x25) {
      // % comment
      while (i < s.length && s.codeUnitAt(i) != 10) {
        i++;
      }
      continue;
    }
    if (c == 0x28) {
      // (string)
      i++;
      final buf = StringBuffer();
      var depth = 1;
      while (i < s.length && depth > 0) {
        final ch = s.codeUnitAt(i);
        if (ch == 0x5C && i + 1 < s.length) {
          final next = s[i + 1];
          buf.write(switch (next) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            '(' => '(',
            ')' => ')',
            r'\' => r'\',
            _ => next,
          });
          i += 2;
        } else if (ch == 0x28) {
          depth++;
          buf.write('(');
          i++;
        } else if (ch == 0x29) {
          depth--;
          if (depth > 0) buf.write(')');
          i++;
        } else {
          buf.writeCharCode(ch);
          i++;
        }
      }
      tokens.add(('str', buf.toString()));
      continue;
    }
    if (c == 0x3C && i + 1 < s.length && s.codeUnitAt(i + 1) != 0x3C) {
      final end = s.indexOf('>', i);
      if (end < 0) break;
      final hex = s
          .substring(i + 1, end)
          .replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
      final even = hex.length.isOdd ? '${hex}0' : hex;
      final buf = StringBuffer();
      for (var j = 0; j + 1 < even.length; j += 2) {
        buf.writeCharCode(int.parse(even.substring(j, j + 2), radix: 16));
      }
      tokens.add(('str', buf.toString()));
      i = end + 1;
      continue;
    }
    if (c == 0x5B || c == 0x5D || c == 0x3C || c == 0x3E) {
      // Brackets / dict markers: emit as operator-like tokens, merging << >>.
      if ((c == 0x3C || c == 0x3E) &&
          i + 1 < s.length &&
          s.codeUnitAt(i + 1) == c) {
        tokens.add(s.substring(i, i + 2));
        i += 2;
      } else {
        tokens.add(String.fromCharCode(c));
        i++;
      }
      continue;
    }
    if (c == 0x2F) {
      // /Name
      i++;
      final nameStart = i;
      while (i < s.length &&
          !isWs(s.codeUnitAt(i)) &&
          !isDelim(s.codeUnitAt(i))) {
        i++;
      }
      tokens.add(('name', s.substring(nameStart, i)));
      continue;
    }
    final start = i;
    while (i < s.length &&
        !isWs(s.codeUnitAt(i)) &&
        !isDelim(s.codeUnitAt(i))) {
      i++;
    }
    if (start == i) {
      i++;
      continue;
    }
    final word = s.substring(start, i);
    final numVal = double.tryParse(word);
    tokens.add(numVal ?? word);
  }
  return tokens;
}

Map<String, int> _xobjectRefs(String dict, Map<int, _PdfObj> objs) {
  var source = dict;
  final resRef = RegExp(r'/Resources\s+(\d+)\s+\d+\s+R').firstMatch(dict);
  if (resRef != null) {
    source = objs[int.parse(resRef.group(1)!)]?.dict ?? dict;
  }
  final xoIdx = source.indexOf('/XObject');
  if (xoIdx < 0) return const {};
  final rest = source.substring(xoIdx);
  final xoRef = RegExp(r'^/XObject\s+(\d+)\s+\d+\s+R').firstMatch(rest);
  final xoDict = xoRef != null
      ? (objs[int.parse(xoRef.group(1)!)]?.dict ?? '')
      : rest;
  final refs = <String, int>{};
  for (final m in RegExp(
    r'/([A-Za-z0-9_.-]+)\s+(\d+)\s+\d+\s+R',
  ).allMatches(xoDict)) {
    refs[m.group(1)!] = int.parse(m.group(2)!);
  }
  return refs;
}

void _fillPolygons(
  img.Image canvas,
  List<List<(double, double)>> subpaths,
  (int, int, int) color,
) {
  var minY = canvas.height, maxY = -1;
  for (final path in subpaths) {
    for (final p in path) {
      minY = math.min(minY, p.$2.floor());
      maxY = math.max(maxY, p.$2.ceil());
    }
  }
  minY = math.max(0, minY);
  maxY = math.min(canvas.height - 1, maxY);
  final c = img.ColorRgba8(color.$1, color.$2, color.$3, 255);
  for (var y = minY; y <= maxY; y++) {
    final crossings = <double>[];
    for (final path in subpaths) {
      for (var i = 0; i < path.length; i++) {
        final (x1, y1) = path[i];
        final (x2, y2) = path[(i + 1) % path.length];
        if ((y1 <= y && y2 > y) || (y2 <= y && y1 > y)) {
          crossings.add(x1 + (y - y1) / (y2 - y1) * (x2 - x1));
        }
      }
    }
    crossings.sort();
    for (var i = 0; i + 1 < crossings.length; i += 2) {
      final x0 = math.max(0, crossings[i].round());
      final x1 = math.min(canvas.width - 1, crossings[i + 1].round());
      if (x1 >= x0) {
        img.fillRect(canvas, x1: x0, y1: y, x2: x1, y2: y, color: c);
      }
    }
  }
}

void _drawPdfImage(img.Image canvas, img.Image image, _Mat full) {
  final corners = [
    _matApply(full, 0, 0),
    _matApply(full, 1, 0),
    _matApply(full, 0, 1),
    _matApply(full, 1, 1),
  ];
  final minX = corners.map((c) => c.$1).reduce(math.min).floor();
  final maxX = corners.map((c) => c.$1).reduce(math.max).ceil();
  final minY = corners.map((c) => c.$2).reduce(math.min).floor();
  final maxY = corners.map((c) => c.$2).reduce(math.max).ceil();
  final inv = _matInvert(full);
  if (inv == null) return;
  for (var y = math.max(0, minY); y <= math.min(canvas.height - 1, maxY); y++) {
    for (
      var x = math.max(0, minX);
      x <= math.min(canvas.width - 1, maxX);
      x++
    ) {
      final (u, v) = _matApply(inv, x.toDouble(), y.toDouble());
      if (u < 0 || u > 1 || v < 0 || v > 1) continue;
      final sx = (u * (image.width - 1)).round();
      final sy = ((1 - v) * (image.height - 1)).round();
      final p = image.getPixel(sx, sy);
      if (p.a == 0) continue;
      if (p.a == 255) {
        canvas.setPixelRgba(x, y, p.r.toInt(), p.g.toInt(), p.b.toInt(), 255);
      } else {
        final d = canvas.getPixel(x, y);
        final a = p.a / 255;
        canvas.setPixelRgba(
          x,
          y,
          (p.r * a + d.r * (1 - a)).round(),
          (p.g * a + d.g * (1 - a)).round(),
          (p.b * a + d.b * (1 - a)).round(),
          255,
        );
      }
    }
  }
}

void _drawPdfText(
  img.Image canvas,
  String text,
  double x,
  double baselineY,
  double fontPx,
  (int, int, int) color,
) {
  final clean = text.replaceAll(RegExp(r'[^\x20-\x7E]'), '');
  if (clean.trim().isEmpty || fontPx < 4) return;
  final tmp = img.Image(
    width: math.max(8, clean.length * 30),
    height: 60,
    numChannels: 4,
  );
  img.drawString(
    tmp,
    clean,
    font: img.arial48,
    x: 0,
    y: 2,
    color: img.ColorRgba8(color.$1, color.$2, color.$3, 255),
  );
  // Trim empty right side.
  var maxX = 0;
  for (var yy = 0; yy < tmp.height; yy++) {
    for (var xx = tmp.width - 1; xx > maxX; xx--) {
      if (tmp.getPixel(xx, yy).a > 0) {
        maxX = xx;
        break;
      }
    }
  }
  if (maxX == 0) return;
  final cropped = img.copyCrop(tmp, x: 0, y: 0, width: maxX + 1, height: 60);
  final targetH = math.max(4, fontPx.round());
  final scaled = img.copyResize(
    cropped,
    height: targetH,
    interpolation: img.Interpolation.linear,
  );
  img.compositeImage(
    canvas,
    scaled,
    dstX: x.round(),
    dstY: (baselineY - targetH * 0.82).round(),
  );
}

void _runContent(
  img.Image canvas,
  String content,
  Map<String, int> xobjects,
  Map<int, _PdfObj> objs,
  _Mat pageMat,
  int depth,
) {
  final tokens = _tokenizeContent(content);
  var gs = _GState(pageMat);
  final stack = <_GState>[];
  var path = <List<(double, double)>>[];
  List<(double, double)>? current;
  (double, double)? curPoint;
  final operands = <Object>[];
  var fontSize = 12.0;
  var textMat = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);
  var lineMat = textMat;
  var leading = 0.0;

  List<double> nums(int n) {
    final vals = operands.whereType<double>().toList();
    return vals.length >= n ? vals.sublist(vals.length - n) : vals;
  }

  (double, double) pt(double x, double y) => _matApply(gs.ctm, x, y);

  void closeCurrent() {
    if (current != null && current!.length > 1) path.add(current!);
    current = null;
  }

  for (var ti = 0; ti < tokens.length; ti++) {
    final token = tokens[ti];
    if (token is! String) {
      operands.add(token);
      continue;
    }
    final op = token;
    switch (op) {
      case '[':
        operands.add(op);
      case ']':
        final arr = <Object>[];
        while (operands.isNotEmpty && operands.last != '[') {
          arr.insert(0, operands.removeLast());
        }
        if (operands.isNotEmpty) operands.removeLast();
        operands.add(arr);
      case 'q':
        stack.add(gs.clone());
      case 'Q':
        if (stack.isNotEmpty) gs = stack.removeLast();
      case 'cm':
        final n = nums(6);
        if (n.length == 6) {
          gs.ctm = _matMul((n[0], n[1], n[2], n[3], n[4], n[5]), gs.ctm);
        }
      case 'w':
        final n = nums(1);
        if (n.isNotEmpty) gs.lineWidth = n[0];
      case 'rg':
        final n = nums(3);
        if (n.length == 3) {
          gs.fill = (
            (n[0] * 255).round().clamp(0, 255),
            (n[1] * 255).round().clamp(0, 255),
            (n[2] * 255).round().clamp(0, 255),
          );
        }
      case 'RG':
        final n = nums(3);
        if (n.length == 3) {
          gs.stroke = (
            (n[0] * 255).round().clamp(0, 255),
            (n[1] * 255).round().clamp(0, 255),
            (n[2] * 255).round().clamp(0, 255),
          );
        }
      case 'g':
        final n = nums(1);
        if (n.isNotEmpty) {
          final v = (n[0] * 255).round().clamp(0, 255);
          gs.fill = (v, v, v);
        }
      case 'G':
        final n = nums(1);
        if (n.isNotEmpty) {
          final v = (n[0] * 255).round().clamp(0, 255);
          gs.stroke = (v, v, v);
        }
      case 'k':
        final n = nums(4);
        if (n.length == 4) {
          gs.fill = (
            (255 * (1 - math.min(1, n[0] + n[3]))).round(),
            (255 * (1 - math.min(1, n[1] + n[3]))).round(),
            (255 * (1 - math.min(1, n[2] + n[3]))).round(),
          );
        }
      case 'K':
        final n = nums(4);
        if (n.length == 4) {
          gs.stroke = (
            (255 * (1 - math.min(1, n[0] + n[3]))).round(),
            (255 * (1 - math.min(1, n[1] + n[3]))).round(),
            (255 * (1 - math.min(1, n[2] + n[3]))).round(),
          );
        }
      case 'sc' || 'scn':
        final n = operands.whereType<double>().toList();
        if (n.length == 1) {
          final v = (n[0] * 255).round().clamp(0, 255);
          gs.fill = (v, v, v);
        } else if (n.length == 3) {
          gs.fill = (
            (n[0] * 255).round().clamp(0, 255),
            (n[1] * 255).round().clamp(0, 255),
            (n[2] * 255).round().clamp(0, 255),
          );
        } else if (n.length == 4) {
          gs.fill = (
            (255 * (1 - math.min(1, n[0] + n[3]))).round(),
            (255 * (1 - math.min(1, n[1] + n[3]))).round(),
            (255 * (1 - math.min(1, n[2] + n[3]))).round(),
          );
        }
      case 'SC' || 'SCN':
        final n = operands.whereType<double>().toList();
        if (n.length == 3) {
          gs.stroke = (
            (n[0] * 255).round().clamp(0, 255),
            (n[1] * 255).round().clamp(0, 255),
            (n[2] * 255).round().clamp(0, 255),
          );
        }
      case 'm':
        final n = nums(2);
        if (n.length == 2) {
          closeCurrent();
          curPoint = pt(n[0], n[1]);
          current = [curPoint];
        }
      case 'l':
        final n = nums(2);
        if (n.length == 2) {
          curPoint = pt(n[0], n[1]);
          current ??= [];
          current!.add(curPoint);
        }
      case 'c':
        final n = nums(6);
        if (n.length == 6 && curPoint != null) {
          final p0 = curPoint;
          final p1 = pt(n[0], n[1]), p2 = pt(n[2], n[3]), p3 = pt(n[4], n[5]);
          current ??= [p0];
          for (var s = 1; s <= 16; s++) {
            final t = s / 16, mt = 1 - t;
            current!.add((
              mt * mt * mt * p0.$1 +
                  3 * mt * mt * t * p1.$1 +
                  3 * mt * t * t * p2.$1 +
                  t * t * t * p3.$1,
              mt * mt * mt * p0.$2 +
                  3 * mt * mt * t * p1.$2 +
                  3 * mt * t * t * p2.$2 +
                  t * t * t * p3.$2,
            ));
          }
          curPoint = p3;
        }
      case 'v' || 'y':
        final n = nums(4);
        if (n.length == 4) {
          curPoint = pt(n[2], n[3]);
          current ??= [];
          current!.add(curPoint);
        }
      case 'h':
        if (current != null && current!.isNotEmpty) {
          current!.add(current!.first);
        }
      case 're':
        final n = nums(4);
        if (n.length == 4) {
          closeCurrent();
          path.add([
            pt(n[0], n[1]),
            pt(n[0] + n[2], n[1]),
            pt(n[0] + n[2], n[1] + n[3]),
            pt(n[0], n[1] + n[3]),
          ]);
        }
      case 'f' || 'f*' || 'F':
        closeCurrent();
        _fillPolygons(canvas, path, gs.fill);
        path = [];
      case 'S' || 's':
        closeCurrent();
        final scale = math.sqrt(gs.ctm.$1 * gs.ctm.$1 + gs.ctm.$2 * gs.ctm.$2);
        for (final sub in path) {
          for (var i = 0; i + 1 < sub.length; i++) {
            img.drawLine(
              canvas,
              x1: sub[i].$1.round(),
              y1: sub[i].$2.round(),
              x2: sub[i + 1].$1.round(),
              y2: sub[i + 1].$2.round(),
              color: img.ColorRgba8(
                gs.stroke.$1,
                gs.stroke.$2,
                gs.stroke.$3,
                255,
              ),
              thickness: math.max(1, gs.lineWidth * scale),
              antialias: true,
            );
          }
        }
        path = [];
      case 'B' || 'B*' || 'b' || 'b*':
        closeCurrent();
        _fillPolygons(canvas, path, gs.fill);
        path = [];
      case 'n':
        closeCurrent();
        path = [];
      case 'Do':
        final name = operands
            .whereType<(String, String)>()
            .where((e) => e.$1 == 'name')
            .map((e) => e.$2)
            .lastOrNull;
        final ref = name == null ? null : xobjects[name];
        final obj = ref == null ? null : objs[ref];
        if (obj != null) {
          if (RegExp(r'/Subtype\s*/Image\b').hasMatch(obj.dict)) {
            final image = _pdfImageToRgba(obj, objs);
            if (image != null) _drawPdfImage(canvas, image, gs.ctm);
          } else if (depth < 4) {
            // Form XObject: recurse with its matrix + resources.
            var formMat = gs.ctm;
            final matrixMatch = RegExp(r'/Matrix\s*\[([^\]]+)\]')
                .firstMatch(obj.dict);
            if (matrixMatch != null) {
              final vals = matrixMatch
                  .group(1)!
                  .trim()
                  .split(RegExp(r'\s+'))
                  .map(double.tryParse)
                  .whereType<double>()
                  .toList();
              if (vals.length == 6) {
                formMat = _matMul((
                  vals[0],
                  vals[1],
                  vals[2],
                  vals[3],
                  vals[4],
                  vals[5],
                ), gs.ctm);
              }
            }
            final data = _decodeStream(obj);
            if (data != null) {
              _runContent(
                canvas,
                String.fromCharCodes(data),
                {...xobjects, ..._xobjectRefs(obj.dict, objs)},
                objs,
                formMat,
                depth + 1,
              );
            }
          }
        }
      case 'BT':
        textMat = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);
        lineMat = textMat;
      case 'Tf':
        final n = nums(1);
        if (n.isNotEmpty) fontSize = n[0];
      case 'TL':
        final n = nums(1);
        if (n.isNotEmpty) leading = n[0];
      case 'Td' || 'TD':
        final n = nums(2);
        if (n.length == 2) {
          if (op == 'TD') leading = -n[1];
          lineMat = _matMul((1.0, 0.0, 0.0, 1.0, n[0], n[1]), lineMat);
          textMat = lineMat;
        }
      case 'Tm':
        final n = nums(6);
        if (n.length == 6) {
          textMat = (n[0], n[1], n[2], n[3], n[4], n[5]);
          lineMat = textMat;
        }
      case 'T*':
        lineMat = _matMul((1.0, 0.0, 0.0, 1.0, 0.0, -leading), lineMat);
        textMat = lineMat;
      case 'Tj' || "'" || '"':
        if (op != 'Tj') {
          lineMat = _matMul((1.0, 0.0, 0.0, 1.0, 0.0, -leading), lineMat);
          textMat = lineMat;
        }
        final str = operands
            .whereType<(String, String)>()
            .where((e) => e.$1 == 'str')
            .map((e) => e.$2)
            .lastOrNull;
        if (str != null) {
          final full = _matMul(textMat, gs.ctm);
          final (tx, ty) = _matApply(full, 0, 0);
          final scaleY = math.sqrt(full.$3 * full.$3 + full.$4 * full.$4);
          _drawPdfText(canvas, str, tx, ty, fontSize * scaleY, gs.fill);
        }
      case 'TJ':
        final arr = operands.whereType<List<Object>>().lastOrNull;
        if (arr != null) {
          final buf = StringBuffer();
          for (final el in arr) {
            if (el is (String, String) && el.$1 == 'str') buf.write(el.$2);
            if (el is double && el < -180) buf.write(' ');
          }
          final full = _matMul(textMat, gs.ctm);
          final (tx, ty) = _matApply(full, 0, 0);
          final scaleY = math.sqrt(full.$3 * full.$3 + full.$4 * full.$4);
          _drawPdfText(
            canvas,
            buf.toString(),
            tx,
            ty,
            fontSize * scaleY,
            gs.fill,
          );
        }
      case 'BI':
        // Inline image: skip to EI (not rendered; disclosed limitation).
        while (ti + 1 < tokens.length && tokens[ti + 1] != 'EI') {
          ti++;
        }
        ti++;
      default:
        break; // gs, sh, W, clip, colour-space ops: approximated/ignored
    }
    operands.clear();
  }
}

List<_PdfObj> _pdfPages(Map<int, _PdfObj> objs) {
  final pages = <_PdfObj>[];
  final visited = <int>{};
  void walk(int num) {
    if (!visited.add(num)) return;
    final obj = objs[num];
    if (obj == null) return;
    if (RegExp(r'/Type\s*/Page(?![a-zA-Z])').hasMatch(obj.dict)) {
      pages.add(obj);
      return;
    }
    final kids = RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(obj.dict);
    if (kids != null) {
      for (final m in RegExp(r'(\d+)\s+\d+\s+R').allMatches(kids.group(1)!)) {
        walk(int.parse(m.group(1)!));
      }
    }
  }

  final roots = objs.values
      .where((o) => RegExp(r'/Type\s*/Pages\b').hasMatch(o.dict))
      .toList();
  for (final root in roots) {
    walk(root.num);
    if (pages.isNotEmpty) break;
  }
  if (pages.isEmpty) {
    final found =
        objs.values
            .where(
              (o) =>
                  RegExp(r'/Type\s*/Page(?![a-zA-Z])').hasMatch(o.dict) ||
                  (o.dict.contains('/Contents') &&
                      o.dict.contains('/MediaBox') &&
                      !o.dict.contains('/Pages')),
            )
            .toList()
          ..sort((a, b) => a.num.compareTo(b.num));
    pages.addAll(found);
  }
  return pages;
}

/// Render each page to an image at [dpi] (72–300) with the classical
/// renderer. Throws FormatException('encrypted'|'no-pages').
List<img.Image> renderPdfPages(Uint8List bytes, {int dpi = 150}) {
  final objs = _parsePdfObjects(bytes);
  final pages = _pdfPages(objs);
  if (pages.isEmpty) throw const FormatException('no-pages');
  final scale = dpi.clamp(36, 300) / 72;
  final out = <img.Image>[];
  for (final page in pages) {
    var mediaBox = RegExp(r'/MediaBox\s*\[([^\]]+)\]')
        .firstMatch(page.dict)
        ?.group(1);
    mediaBox ??= objs.values
        .map(
          (o) =>
              RegExp(r'/MediaBox\s*\[([^\]]+)\]').firstMatch(o.dict)?.group(1),
        )
        .whereType<String>()
        .firstOrNull;
    final dims = (mediaBox ?? '0 0 612 792')
        .trim()
        .split(RegExp(r'\s+'))
        .map(double.tryParse)
        .whereType<double>()
        .toList();
    final pw_ = dims.length == 4 ? (dims[2] - dims[0]).abs() : 612.0;
    final ph = dims.length == 4 ? (dims[3] - dims[1]).abs() : 792.0;
    final w = math.max(1, (pw_ * scale).round());
    final h = math.max(1, (ph * scale).round());
    final canvas = img.Image(width: w, height: h, numChannels: 4);
    img.fill(canvas, color: img.ColorRgba8(255, 255, 255, 255));
    final pageMat = (scale, 0.0, 0.0, -scale, 0.0, h.toDouble());
    // Contents: single ref or array of refs.
    final contentRefs = <int>[];
    final contentsMatch = RegExp(r'/Contents\s*(\[[^\]]*\]|\d+\s+\d+\s+R)')
        .firstMatch(page.dict);
    if (contentsMatch != null) {
      for (final m in RegExp(
        r'(\d+)\s+\d+\s+R',
      ).allMatches(contentsMatch.group(1)!)) {
        contentRefs.add(int.parse(m.group(1)!));
      }
    }
    final xobjects = _xobjectRefs(page.dict, objs);
    for (final ref in contentRefs) {
      final obj = objs[ref];
      if (obj == null) continue;
      final data = _decodeStream(obj);
      if (data == null) continue;
      _runContent(
        canvas,
        String.fromCharCodes(data),
        xobjects,
        objs,
        pageMat,
        0,
      );
    }
    final rotate = _dictInt(page.dict, 'Rotate') ?? 0;
    out.add(
      rotate % 360 == 0 ? canvas : img.copyRotate(canvas, angle: -rotate),
    );
  }
  return out;
}

/// Images → one PDF (one image per page).
Future<Uint8List> imagesToPdf(
  List<Uint8List> images, {
  String pageSize = 'a4', // a4 | letter | fit
  bool landscape = false,
  double marginPt = 36,
}) async {
  final doc = pw.Document();
  for (final bytes in images) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) continue;
    final image = pw.MemoryImage(bytes);
    if (pageSize == 'fit') {
      final format = PdfPageFormat(
        decoded.width * 72 / 150,
        decoded.height * 72 / 150,
        marginAll: 0,
      );
      doc.addPage(
        pw.Page(
          pageFormat: format,
          build: (_) => pw.Image(image, fit: pw.BoxFit.cover),
        ),
      );
    } else {
      var format = pageSize == 'letter'
          ? PdfPageFormat.letter
          : PdfPageFormat.a4;
      if (landscape) format = format.landscape;
      doc.addPage(
        pw.Page(
          pageFormat: format.copyWith(
            marginLeft: marginPt,
            marginRight: marginPt,
            marginTop: marginPt,
            marginBottom: marginPt,
          ),
          build: (_) =>
              pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
        ),
      );
    }
  }
  return doc.save();
}

// ---------------------------------------------------------------------------
// Screens
// ---------------------------------------------------------------------------

class _CheckerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 14.0;
    final light = Paint()..color = const Color(0xFFF2F2F7);
    final dark = Paint()..color = const Color(0xFFD1D1D6);
    canvas.drawRect(Offset.zero & size, light);
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = 0; x * cell < size.width; x++) {
        if ((x + y).isOdd) {
          canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell), dark);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

abstract class _BaseState<T extends StatefulWidget> extends State<T> {
  PickedInput? input;
  Uint8List? result;
  String resultName = 'result.png';
  String resultMime = 'image/png';
  bool busy = false;
  String? error;

  void setInput(PickedInput? value) {
    setState(() {
      input = value;
      result = null;
      error = null;
    });
  }

  Future<void> pickImage() async {
    final picked = await pickOne(extensions: _imgExts);
    if (picked != null && mounted) setInput(picked);
  }

  Future<void> runJob(
    Future<Uint8List?> Function() job, {
    required String name,
    String mime = 'image/png',
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes = await job();
      if (!mounted) return;
      if (bytes == null) {
        setState(
          () => error = tr(
            'تعذّرت معالجة هذا الملف. جرّب صورة أخرى.',
            'Could not process this file. Try another image.',
          ),
        );
      } else {
        setState(() {
          result = bytes;
          resultName = name;
          resultMime = mime;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget pickCard([String? label]) => PickFileCard(
    label: label ?? tr('اختر صورة', 'Pick an image'),
    fileName: input?.name,
    onPick: pickImage,
  );

  Widget preview(Uint8List bytes, {bool checker = false, double maxH = 340}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Stack(
        children: [
          if (checker)
            Positioned.fill(child: CustomPaint(painter: _CheckerPainter())),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: maxH,
              minWidth: double.infinity,
            ),
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget resultSection({bool checker = false, String? saveLabel}) {
    if (busy) {
      return const Column(
        children: [LinearProgressIndicator(), SizedBox(height: 14)],
      );
    }
    if (error != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Glass(
            radius: 16,
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: Color(0xFFFF453A)),
                const SizedBox(width: 10),
                Expanded(child: Text(error!)),
              ],
            ),
          ),
          _gap,
        ],
      );
    }
    final bytes = result;
    if (bytes == null) return const SizedBox.shrink();
    final isImage = resultMime.startsWith('image/');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isImage) preview(bytes, checker: checker),
        if (isImage) _gapS,
        Text(
          '$resultName · ${fmtBytes(bytes.length)}',
          style: const TextStyle(fontSize: 13),
        ),
        _gap,
        _saveShareRow(
          enabled: true,
          saveLabel: saveLabel,
          onSave: () =>
              saveBytes(context, bytes, resultName, mimeType: resultMime),
          onShare: () => shareBytes(bytes, resultName, mimeType: resultMime),
        ),
        _gap,
      ],
    );
  }

  Widget switchRow(String label, bool value, ValueChanged<bool> onChanged) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}

// --- Canvas text rendering (Arabic + emoji safe) ---------------------------

Future<ui.Image> _decodeUiImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

TextPainter _textPainter(
  String text, {
  required double fontSize,
  required Color color,
  required double maxWidth,
  FontWeight weight = FontWeight.w700,
  TextAlign align = TextAlign.center,
  Color? strokeColor,
  double strokeWidth = 0,
}) {
  final style = TextStyle(
    fontSize: fontSize,
    fontWeight: weight,
    color: strokeColor == null ? color : null,
    foreground: strokeColor == null
        ? null
        : (Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth
            ..color = strokeColor),
    height: 1.15,
  );
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: align,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  return painter;
}

void _paintTextBlock(
  Canvas canvas,
  String text,
  Rect box, {
  required double fontSize,
  required Color color,
  FontWeight weight = FontWeight.w700,
  Color? strokeColor,
  double strokeWidth = 0,
  double opacity = 1,
}) {
  if (text.trim().isEmpty) return;
  canvas.save();
  if (opacity < 1) {
    canvas.saveLayer(
      box.inflate(fontSize),
      Paint()..color = Colors.white.withValues(alpha: opacity),
    );
  }
  if (strokeColor != null) {
    final stroke = _textPainter(
      text,
      fontSize: fontSize,
      color: color,
      maxWidth: box.width,
      weight: weight,
      strokeColor: strokeColor,
      strokeWidth: strokeWidth,
    );
    stroke.paint(
      canvas,
      Offset(box.left, box.top + (box.height - stroke.height) / 2),
    );
  }
  final painter = _textPainter(
    text,
    fontSize: fontSize,
    color: color,
    maxWidth: box.width,
    weight: weight,
  );
  painter.paint(
    canvas,
    Offset(box.left, box.top + (box.height - painter.height) / 2),
  );
  if (opacity < 1) canvas.restore();
  canvas.restore();
}

Future<Uint8List?> _canvasToPng(
  int width,
  int height,
  void Function(Canvas canvas, Size size) draw,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  draw(canvas, Size(width.toDouble(), height.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data?.buffer.asUint8List();
}

// --- Text overlay tools: caption / text / meme / watermark ------------------

enum TextOverlayMode { caption, text, meme, watermark }

class TextOverlayScreen extends StatefulWidget {
  final PickedInput? input;
  final TextOverlayMode mode;
  const TextOverlayScreen({super.key, this.input, required this.mode});
  @override
  State<TextOverlayScreen> createState() => _TextOverlayScreenState();
}

class _TextOverlayScreenState extends _BaseState<TextOverlayScreen> {
  final _main = TextEditingController();
  final _second = TextEditingController();
  double _fontScale = 7; // % of image width
  int _color = 9; // white
  String _position = 'bottom';
  bool _barDark = true;
  bool _tiled = false;
  double _opacity = 45;
  double _rotation = -30;
  List<PickedInput> _many = const [];

  @override
  void initState() {
    super.initState();
    input = widget.input;
    _main.text = switch (widget.mode) {
      TextOverlayMode.caption => '',
      TextOverlayMode.text => '',
      TextOverlayMode.meme => '',
      TextOverlayMode.watermark => '© My Brand',
    };
    if (widget.mode == TextOverlayMode.caption) _color = 9;
    if (widget.mode == TextOverlayMode.text) _position = 'center';
  }

  @override
  void dispose() {
    _main.dispose();
    _second.dispose();
    super.dispose();
  }

  String get _titleText => switch (widget.mode) {
    TextOverlayMode.caption => tr('إضافة تعليق للصورة', 'Add Caption to Image'),
    TextOverlayMode.text => tr('إضافة نص للصورة', 'Add Text to Image'),
    TextOverlayMode.meme => tr('صانع الميمات', 'Meme Generator'),
    TextOverlayMode.watermark => tr('علامة مائية للصورة', 'Image Watermark'),
  };

  Future<Uint8List?> _renderOne(Uint8List bytes) async {
    final image = await _decodeUiImage(bytes);
    final scale = math.min(1.0, 4096 / math.max(image.width, image.height));
    final w = (image.width * scale).round();
    final h = (image.height * scale).round();
    final fontSize = math.max(12.0, w * _fontScale / 100);
    final color = _palette[_color];
    switch (widget.mode) {
      case TextOverlayMode.caption:
        final pad = w * 0.05;
        final measure = _textPainter(
          _main.text.trim(),
          fontSize: fontSize,
          color: color,
          maxWidth: w - pad * 2,
        );
        final barH = (measure.height + pad * 1.2).round();
        return _canvasToPng(w, h + barH, (canvas, size) {
          canvas.drawRect(
            Offset.zero & size,
            Paint()..color = _barDark ? const Color(0xFF111114) : Colors.white,
          );
          final imgY = _position == 'top' ? barH.toDouble() : 0.0;
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            Rect.fromLTWH(0, imgY, w.toDouble(), h.toDouble()),
            Paint(),
          );
          final barY = _position == 'top' ? 0.0 : h.toDouble();
          _paintTextBlock(
            canvas,
            _main.text.trim(),
            Rect.fromLTWH(pad, barY, w - pad * 2, barH.toDouble()),
            fontSize: fontSize,
            color: _barDark ? Colors.white : const Color(0xFF111114),
          );
        });
      case TextOverlayMode.text:
        return _canvasToPng(w, h, (canvas, size) {
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
            Paint(),
          );
          final boxH = h * 0.34;
          final y = switch (_position) {
            'top' => h * 0.03,
            'center' => (h - boxH) / 2,
            _ => h - boxH - h * 0.03,
          };
          _paintTextBlock(
            canvas,
            _main.text.trim(),
            Rect.fromLTWH(w * 0.05, y, w * 0.9, boxH),
            fontSize: fontSize,
            color: color,
            strokeColor: Colors.black.withValues(alpha: 0.55),
            strokeWidth: fontSize / 14,
          );
        });
      case TextOverlayMode.meme:
        return _canvasToPng(w, h, (canvas, size) {
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
            Paint(),
          );
          final boxH = h * 0.3;
          _paintTextBlock(
            canvas,
            _main.text.trim().toUpperCase(),
            Rect.fromLTWH(w * 0.04, h * 0.02, w * 0.92, boxH),
            fontSize: fontSize,
            color: Colors.white,
            weight: FontWeight.w900,
            strokeColor: Colors.black,
            strokeWidth: fontSize / 9,
          );
          _paintTextBlock(
            canvas,
            _second.text.trim().toUpperCase(),
            Rect.fromLTWH(w * 0.04, h - boxH - h * 0.02, w * 0.92, boxH),
            fontSize: fontSize,
            color: Colors.white,
            weight: FontWeight.w900,
            strokeColor: Colors.black,
            strokeWidth: fontSize / 9,
          );
        });
      case TextOverlayMode.watermark:
        return _canvasToPng(w, h, (canvas, size) {
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(
              0,
              0,
              image.width.toDouble(),
              image.height.toDouble(),
            ),
            Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
            Paint(),
          );
          final text = _main.text.trim();
          if (_tiled) {
            final stepX = w / 3, stepY = h / 4;
            for (var row = 0; row < 4; row++) {
              for (var col = 0; col < 3; col++) {
                canvas.save();
                canvas.translate(stepX * (col + 0.5), stepY * (row + 0.5));
                canvas.rotate(_rotation * math.pi / 180);
                _paintTextBlock(
                  canvas,
                  text,
                  Rect.fromCenter(
                    center: Offset.zero,
                    width: stepX * 1.15,
                    height: fontSize * 1.6,
                  ),
                  fontSize: fontSize,
                  color: color,
                  opacity: _opacity / 100,
                );
                canvas.restore();
              }
            }
          } else {
            final boxW = w * 0.7;
            final boxH = fontSize * 1.8;
            final (x, y) = switch (_position) {
              'top' => (w * 0.05, h * 0.03),
              'center' => ((w - boxW) / 2, (h - boxH) / 2),
              _ => (w - boxW - w * 0.05, h - boxH - h * 0.03),
            };
            canvas.save();
            canvas.translate(x + boxW / 2, y + boxH / 2);
            canvas.rotate(_rotation * math.pi / 180);
            _paintTextBlock(
              canvas,
              text,
              Rect.fromCenter(center: Offset.zero, width: boxW, height: boxH),
              fontSize: fontSize,
              color: color,
              opacity: _opacity / 100,
            );
            canvas.restore();
          }
        });
    }
  }

  Future<void> _process() async {
    if (widget.mode == TextOverlayMode.watermark && _many.isNotEmpty) {
      await runJob(
        () async {
          final files = <String, Uint8List>{};
          for (final file in _many) {
            final out = await _renderOne(file.bytes);
            if (out != null) {
              files['${baseName(file.name)}-watermarked.png'] = out;
            }
          }
          return files.isEmpty ? null : zipFiles(files);
        },
        name: 'watermarked-images.zip',
        mime: 'application/zip',
      );
      return;
    }
    final current = input;
    if (current == null) return;
    await runJob(
      () => _renderOne(current.bytes),
      name: '${baseName(current.name)}-${widget.mode.name}.png',
    );
  }

  @override
  Widget build(BuildContext context) {
    final mode = widget.mode;
    final ready = input != null || _many.isNotEmpty;
    return ToolScaffold(
      title: _titleText,
      child: ToolBody(
        children: [
          pickCard(),
          if (mode == TextOverlayMode.watermark) ...[
            _gapS,
            GhostButton(
              label: _many.isEmpty
                  ? tr(
                      'أو اختر عدة صور دفعة واحدة',
                      'Or pick many images at once',
                    )
                  : tr(
                      '${_many.length} صورة مختارة (الناتج ZIP)',
                      '${_many.length} images chosen (ZIP output)',
                    ),
              icon: Icons.photo_library,
              onTap: () async {
                final files = await pickInputs(
                  extensions: _imgExts,
                  multiple: true,
                );
                if (files.isNotEmpty && mounted) {
                  setState(() {
                    _many = files;
                    result = null;
                  });
                }
              },
            ),
          ],
          _gap,
          if (input != null) ...[preview(input!.bytes), _gap],
          TextField(
            controller: _main,
            maxLines: mode == TextOverlayMode.caption ? 3 : 2,
            decoration: fieldDeco(switch (mode) {
              TextOverlayMode.caption => tr('نص التعليق', 'Caption text'),
              TextOverlayMode.text => tr('النص', 'Text'),
              TextOverlayMode.meme => tr('النص العلوي', 'Top text'),
              TextOverlayMode.watermark => tr(
                'نص العلامة المائية',
                'Watermark text',
              ),
            }),
          ),
          if (mode == TextOverlayMode.meme) ...[
            _gapS,
            TextField(
              controller: _second,
              maxLines: 2,
              decoration: fieldDeco(tr('النص السفلي', 'Bottom text')),
            ),
          ],
          _gap,
          LabeledSlider(
            label: tr('حجم الخط', 'Font size'),
            value: _fontScale,
            min: 3,
            max: 16,
            format: (v) => '${v.toStringAsFixed(1)}%',
            onChanged: (v) => setState(() => _fontScale = v),
          ),
          if (mode == TextOverlayMode.caption) ...[
            _gapS,
            SegControl<String>(
              options: [
                ('bottom', tr('شريط أسفل الصورة', 'Bar below')),
                ('top', tr('شريط أعلى الصورة', 'Bar above')),
              ],
              value: _position,
              onChanged: (v) => setState(() => _position = v),
            ),
            _gapS,
            SegControl<bool>(
              options: [
                (true, tr('شريط داكن', 'Dark bar')),
                (false, tr('شريط فاتح', 'Light bar')),
              ],
              value: _barDark,
              onChanged: (v) => setState(() => _barDark = v),
            ),
          ],
          if (mode == TextOverlayMode.text) ...[
            _title(tr('لون النص', 'Text colour')),
            _colorRow(_color, (i) => setState(() => _color = i)),
            _gapS,
            SegControl<String>(
              options: [
                ('top', tr('أعلى', 'Top')),
                ('center', tr('الوسط', 'Center')),
                ('bottom', tr('أسفل', 'Bottom')),
              ],
              value: _position,
              onChanged: (v) => setState(() => _position = v),
            ),
          ],
          if (mode == TextOverlayMode.watermark) ...[
            _title(tr('لون العلامة', 'Watermark colour')),
            _colorRow(_color, (i) => setState(() => _color = i)),
            _gapS,
            switchRow(
              tr(
                'تكرار العلامة على الصورة كلها',
                'Tile across the whole image',
              ),
              _tiled,
              (v) => setState(() => _tiled = v),
            ),
            if (!_tiled)
              SegControl<String>(
                options: [
                  ('top', tr('أعلى يسار', 'Top left')),
                  ('center', tr('الوسط', 'Center')),
                  ('bottom', tr('أسفل يمين', 'Bottom right')),
                ],
                value: _position,
                onChanged: (v) => setState(() => _position = v),
              ),
            LabeledSlider(
              label: tr('الشفافية', 'Opacity'),
              value: _opacity,
              min: 10,
              max: 100,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _opacity = v),
            ),
            LabeledSlider(
              label: tr('الدوران', 'Rotation'),
              value: _rotation,
              min: -60,
              max: 60,
              format: (v) => '${v.round()}°',
              onChanged: (v) => setState(() => _rotation = v),
            ),
          ],
          _gap,
          PrimaryButton(
            label: tr('إنشاء الصورة', 'Create image'),
            icon: Icons.auto_fix_high,
            onTap: ready && !busy ? _process : null,
          ),
          _gap,
          resultSection(),
        ],
      ),
    );
  }
}

// --- Region tools: blur / pixelate / inpaint --------------------------------

enum RegionMode { blur, pixelate, inpaint }

Uint8List? _regionJob(Map<String, Object?> a) {
  try {
    var image = img.decodeImage(a['bytes']! as Uint8List);
    if (image == null) return null;
    image = img.bakeOrientation(image);
    final region = (
      x: a['x']! as double,
      y: a['y']! as double,
      w: a['w']! as double,
      h: a['h']! as double,
    );
    final strength = a['strength']! as int;
    final out = switch (a['mode']! as String) {
      'blur' => blurRegion(image, region, radius: strength),
      'pixelate' => pixelateRegion(image, region, block: strength),
      _ => inpaintRegion(image, region),
    };
    return img.encodePng(out);
  } catch (_) {
    return null;
  }
}

class RegionScreen extends StatefulWidget {
  final PickedInput? input;
  final RegionMode mode;
  const RegionScreen({super.key, this.input, required this.mode});
  @override
  State<RegionScreen> createState() => _RegionScreenState();
}

class _RegionScreenState extends _BaseState<RegionScreen> {
  double _x = 30, _y = 30, _w = 40, _h = 25;
  double _strength = 18;
  Size? _dims;

  @override
  void initState() {
    super.initState();
    input = widget.input;
    if (widget.mode == RegionMode.pixelate) _strength = 16;
    if (input != null) _loadDims(input!);
  }

  Future<void> _loadDims(PickedInput file) async {
    try {
      final image = await _decodeUiImage(file.bytes);
      if (mounted) {
        setState(
          () => _dims = Size(image.width.toDouble(), image.height.toDouble()),
        );
      }
    } catch (_) {
      if (mounted) setState(() => _dims = null);
    }
  }

  @override
  Future<void> pickImage() async {
    final picked = await pickOne(extensions: _imgExts);
    if (picked != null && mounted) {
      setInput(picked);
      await _loadDims(picked);
    }
  }

  String get _titleText => switch (widget.mode) {
    RegionMode.blur => tr('تمويه وإخفاء', 'Blur & Redact'),
    RegionMode.pixelate => tr('بكسلة منطقة', 'Pixelate'),
    RegionMode.inpaint => tr(
      'إزالة علامة مائية من صورة',
      'Remove Watermark from Image',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final current = input;
    return ToolScaffold(
      title: _titleText,
      child: ToolBody(
        children: [
          pickCard(),
          _gap,
          if (widget.mode == RegionMode.inpaint) ...[
            _note(
              tr(
                'إصلاح كلاسيكي (ليس ذكاءً اصطناعيًا): تُملأ المنطقة المحددة من ألوان وحواف ما حولها. يعمل جيدًا على الخلفيات الناعمة أو خفيفة الملمس، ولا يستطيع اختراع تفاصيل كانت مخفية.',
                'Classical inpainting (not AI): the marked region is filled from the colours and edges around it. Works well on smooth or lightly textured backgrounds; it cannot invent detail that was hidden.',
              ),
            ),
            _gap,
          ],
          if (current != null && _dims != null) ...[
            LayoutBuilder(
              builder: (context, constraints) {
                final aspect = _dims!.width / _dims!.height;
                var displayW = constraints.maxWidth;
                var displayH = displayW / aspect;
                if (displayH > 360) {
                  displayH = 360;
                  displayW = displayH * aspect;
                }
                return Center(
                  child: SizedBox(
                    width: displayW,
                    height: displayH,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: Image.memory(
                              current.bytes,
                              fit: BoxFit.fill,
                              gaplessPlayback: true,
                            ),
                          ),
                        ),
                        Positioned(
                          left: displayW * _x / 100,
                          top: displayH * _y / 100,
                          width: displayW * _w / 100,
                          height: displayH * _h / 100,
                          child: Container(
                            decoration: BoxDecoration(
                              color: kAccent.withValues(alpha: 0.25),
                              border: Border.all(color: kAccent, width: 2),
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            _gapS,
            Text(
              '${_dims!.width.round()}×${_dims!.height.round()} · '
              '${tr('حرّك المنزلقات لتحديد المنطقة', 'Move the sliders to place the region')}',
              style: const TextStyle(fontSize: 13),
            ),
            _gap,
          ],
          LabeledSlider(
            label: tr('الموضع الأفقي', 'Horizontal position'),
            value: _x,
            min: 0,
            max: 95,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() => _x = math.min(v, 100 - _w)),
          ),
          LabeledSlider(
            label: tr('الموضع الرأسي', 'Vertical position'),
            value: _y,
            min: 0,
            max: 95,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() => _y = math.min(v, 100 - _h)),
          ),
          LabeledSlider(
            label: tr('عرض المنطقة', 'Region width'),
            value: _w,
            min: 5,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() {
              _w = v;
              _x = math.min(_x, 100 - _w);
            }),
          ),
          LabeledSlider(
            label: tr('ارتفاع المنطقة', 'Region height'),
            value: _h,
            min: 5,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() {
              _h = v;
              _y = math.min(_y, 100 - _h);
            }),
          ),
          if (widget.mode != RegionMode.inpaint)
            LabeledSlider(
              label: widget.mode == RegionMode.blur
                  ? tr('قوة التمويه', 'Blur strength')
                  : tr('حجم مربع البكسلة', 'Pixel block size'),
              value: _strength,
              min: 4,
              max: 64,
              format: (v) => '${v.round()}px',
              onChanged: (v) => setState(() => _strength = v),
            ),
          _gap,
          PrimaryButton(
            label: switch (widget.mode) {
              RegionMode.blur => tr('تمويه المنطقة', 'Blur region'),
              RegionMode.pixelate => tr('بكسلة المنطقة', 'Pixelate region'),
              RegionMode.inpaint => tr('إصلاح المنطقة', 'Inpaint region'),
            },
            icon: Icons.crop_free,
            onTap: current == null || busy
                ? null
                : () => runJob(
                    () => compute<Map<String, Object?>, Uint8List?>(_regionJob, <String, Object?>{
                      'bytes': current.bytes,
                      'mode': widget.mode.name,
                      'x': _x / 100,
                      'y': _y / 100,
                      'w': _w / 100,
                      'h': _h / 100,
                      'strength': _strength.round(),
                    }),
                    name: '${baseName(current.name)}-${widget.mode.name}.png',
                  ),
          ),
          _gap,
          resultSection(),
        ],
      ),
    );
  }
}

// --- Background keying: green screen / solid / white / signature ------------

enum KeyMode { green, solid, white, signature }

Uint8List? _keyJob(Map<String, Object?> a) {
  try {
    var image = img.decodeImage(a['bytes']! as Uint8List);
    if (image == null) return null;
    image = img.bakeOrientation(image);
    final tolerance = a['tolerance']! as double;
    final feather = a['feather']! as double;
    final out = switch (a['mode']! as String) {
      'green' => keyOutColor(
        image,
        target: (a['r']! as int, a['g']! as int, a['b']! as int),
        tolerance: tolerance,
        feather: feather,
        spillSuppress: a['spill']! as bool,
      ),
      'solid' => keyOutColor(
        image,
        target: (a['auto']! as bool)
            ? cornerColor(image)
            : (a['r']! as int, a['g']! as int, a['b']! as int),
        tolerance: tolerance,
        feather: feather,
        spillSuppress: a['spill']! as bool,
      ),
      'white' => whiteToTransparent(
        image,
        threshold: tolerance,
        feather: feather,
      ),
      _ => signatureExtract(
        image,
        threshold: tolerance,
        inkColor: (a['ink']! as int) < 0
            ? null
            : (
                (a['ink']! as int) >> 16 & 255,
                (a['ink']! as int) >> 8 & 255,
                (a['ink']! as int) & 255,
              ),
        trim: a['trim']! as bool,
      ),
    };
    return img.encodePng(out);
  } catch (_) {
    return null;
  }
}

class KeyScreen extends StatefulWidget {
  final PickedInput? input;
  final KeyMode mode;
  const KeyScreen({super.key, this.input, required this.mode});
  @override
  State<KeyScreen> createState() => _KeyScreenState();
}

class _KeyScreenState extends _BaseState<KeyScreen> {
  double _tolerance = 28;
  double _feather = 12;
  bool _spill = true;
  bool _auto = true;
  bool _trim = true;
  int _color = 10; // green
  int _ink = -1; // original

  @override
  void initState() {
    super.initState();
    input = widget.input;
    switch (widget.mode) {
      case KeyMode.white:
        _tolerance = 85;
        _feather = 10;
      case KeyMode.signature:
        _tolerance = 55;
      case KeyMode.solid:
        _color = 9;
      case KeyMode.green:
        break;
    }
  }

  String get _titleText => switch (widget.mode) {
    KeyMode.green => tr('إزالة الشاشة الخضراء', 'Green Screen Remover'),
    KeyMode.solid => tr('إزالة خلفية صلبة', 'Remove Solid Background'),
    KeyMode.white => tr('إزالة الخلفية البيضاء', 'Remove White Background'),
    KeyMode.signature => tr('استخراج التوقيع', 'Signature Extractor'),
  };

  @override
  Widget build(BuildContext context) {
    final current = input;
    final mode = widget.mode;
    return ToolScaffold(
      title: _titleText,
      child: ToolBody(
        children: [
          pickCard(),
          _gap,
          _note(
            tr(
              'إزالة كلاسيكية بالألوان (ليست قصًّا بالذكاء الاصطناعي): تعمل على الخلفيات الموحّدة اللون. الناتج PNG شفاف.',
              'Classical colour keying (not AI cut-out): works on plain, even-coloured backgrounds. Output is a transparent PNG.',
            ),
          ),
          _gap,
          if (current != null) ...[preview(current.bytes), _gap],
          if (mode == KeyMode.green || mode == KeyMode.solid) ...[
            if (mode == KeyMode.solid)
              switchRow(
                tr(
                  'اكتشاف لون الخلفية من الزوايا تلقائيًا',
                  'Auto-detect background colour from corners',
                ),
                _auto,
                (v) => setState(() => _auto = v),
              ),
            if (mode == KeyMode.green || !_auto) ...[
              _title(
                mode == KeyMode.green
                    ? tr('لون الشاشة', 'Screen colour')
                    : tr('لون الخلفية', 'Background colour'),
              ),
              _colorRow(_color, (i) => setState(() => _color = i)),
              _gapS,
            ],
            switchRow(
              tr('تقليل تسرّب اللون على الحواف', 'Spill suppression on edges'),
              _spill,
              (v) => setState(() => _spill = v),
            ),
          ],
          if (mode == KeyMode.signature) ...[
            _title(tr('لون الحبر', 'Ink colour')),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _chip(
                  tr('الأصلي', 'Original'),
                  _ink == -1,
                  () => setState(() => _ink = -1),
                ),
                _chip(
                  tr('أسود', 'Black'),
                  _ink == 0x000000,
                  () => setState(() => _ink = 0x000000),
                ),
                _chip(
                  tr('أزرق', 'Blue'),
                  _ink == 0x0A3D91,
                  () => setState(() => _ink = 0x0A3D91),
                ),
              ],
            ),
            _gapS,
            switchRow(
              tr('قصّ الحواف الفارغة', 'Trim empty borders'),
              _trim,
              (v) => setState(() => _trim = v),
            ),
          ],
          LabeledSlider(
            label: switch (mode) {
              KeyMode.white => tr('حدّ البياض', 'Whiteness threshold'),
              KeyMode.signature => tr('حساسية الحبر', 'Ink sensitivity'),
              _ => tr('التسامح اللوني', 'Colour tolerance'),
            },
            value: _tolerance,
            min: 2,
            max: 98,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() => _tolerance = v),
          ),
          if (mode != KeyMode.signature)
            LabeledSlider(
              label: tr('نعومة الحواف', 'Edge feather'),
              value: _feather,
              min: 1,
              max: 40,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _feather = v),
            ),
          _gap,
          PrimaryButton(
            label: tr('إزالة الخلفية', 'Remove background'),
            icon: Icons.content_cut,
            onTap: current == null || busy
                ? null
                : () {
                    final v = _palette[_color].toARGB32();
                    runJob(
                      () => compute<Map<String, Object?>, Uint8List?>(_keyJob, <String, Object?>{
                        'bytes': current.bytes,
                        'mode': mode.name,
                        'tolerance': _tolerance / 100,
                        'feather': _feather / 100,
                        'spill': _spill,
                        'auto': _auto,
                        'trim': _trim,
                        'ink': _ink,
                        'r': (v >> 16) & 255,
                        'g': (v >> 8) & 255,
                        'b': v & 255,
                      }),
                      name: '${baseName(current.name)}-transparent.png',
                    );
                  },
          ),
          _gap,
          resultSection(checker: true),
        ],
      ),
    );
  }
}

// --- Generators: background / mesh / noise / pattern / CSS / placeholder ----

enum GeneratorMode { background, mesh, noise, pattern, cssPattern, placeholder }

const _colorSets = <(String, String, List<Color>)>[
  (
    'محيط',
    'Ocean',
    [
      Color(0xFF0A84FF),
      Color(0xFF30D5C8),
      Color(0xFF64D2FF),
      Color(0xFF5E5CE6),
    ],
  ),
  (
    'غروب',
    'Sunset',
    [
      Color(0xFFFF7A45),
      Color(0xFFFF2D78),
      Color(0xFFFFD60A),
      Color(0xFFBF5AF2),
    ],
  ),
  (
    'غابة',
    'Forest',
    [
      Color(0xFF0B6E4F),
      Color(0xFF7ED957),
      Color(0xFF30D158),
      Color(0xFFB8E986),
    ],
  ),
  (
    'ليل',
    'Night',
    [
      Color(0xFF0B1226),
      Color(0xFF2C3E70),
      Color(0xFF5E5CE6),
      Color(0xFF64D2FF),
    ],
  ),
  (
    'خوخي',
    'Peach',
    [
      Color(0xFFFFC3A0),
      Color(0xFFFF8FA3),
      Color(0xFFFFE3B3),
      Color(0xFFFF7A45),
    ],
  ),
  (
    'أحادي',
    'Mono',
    [
      Color(0xFF1C1C1E),
      Color(0xFF636366),
      Color(0xFFAEAEB2),
      Color(0xFFF2F2F7),
    ],
  ),
];

Uint8List? _generatorJob(Map<String, Object?> a) {
  try {
    if (a['mode'] == 'convert') {
      final decoded = img.decodeImage(a['srcBytes']! as Uint8List);
      if (decoded == null) return null;
      return switch (a['format']! as String) {
        'jpg' => img.encodeJpg(decoded, quality: 92),
        'webp' => img.encodeWebP(decoded, lossless: false, quality: 92),
        _ => img.encodePng(decoded),
      };
    }
    final w = a['w']! as int;
    final h = a['h']! as int;
    final colors = (a['colors']! as List<int>).map(Color.new).toList();
    final seed = a['seed']! as int;
    final image = switch (a['mode']! as String) {
      'background' => backgroundImage(
        width: w,
        height: h,
        kind: BackgroundKind.values[a['kind']! as int],
        colors: colors,
        seed: seed,
      ),
      'mesh' => meshGradientImage(
        width: w,
        height: h,
        colors: colors,
        seed: seed,
        blobs: a['blobs']! as int,
      ),
      'noise' => noiseTextureImage(
        width: w,
        height: h,
        dark: colors.first,
        light: colors.last,
        seed: seed,
        scale: a['scale']! as double,
        grain: a['grain']! as double,
        monochrome: a['mono']! as bool,
      ),
      'pattern' || 'cssPattern' => patternImage(
        width: w,
        height: h,
        kind: PatternKind.values[a['kind']! as int],
        fg: colors.last,
        bg: colors.first,
        cell: a['cell']! as int,
        thickness: a['thickness']! as int,
      ),
      _ => placeholderImage(
        width: w,
        height: h,
        bg: colors.first,
        fg: colors.last,
        diagonals: a['diagonals']! as bool,
      ),
    };
    return switch (a['format']! as String) {
      'jpg' => img.encodeJpg(image, quality: 92),
      'webp' => img.encodeWebP(image, lossless: false, quality: 92),
      _ => img.encodePng(image),
    };
  } catch (_) {
    return null;
  }
}

class GeneratorScreen extends StatefulWidget {
  final PickedInput? input;
  final GeneratorMode mode;
  const GeneratorScreen({super.key, this.input, required this.mode});
  @override
  State<GeneratorScreen> createState() => _GeneratorScreenState();
}

class _GeneratorScreenState extends _BaseState<GeneratorScreen> {
  double _w = 1080;
  double _h = 1080;
  int _set = 0;
  int _seed = 3;
  int _kind = 0;
  double _cell = 48;
  double _thickness = 6;
  double _blobs = 6;
  double _scale = 6;
  double _grain = 25;
  bool _mono = false;
  bool _diagonals = true;
  String _format = 'png';
  final _placeholderText = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.mode == GeneratorMode.background) {
      _w = 1080;
      _h = 1920;
    }
    if (widget.mode == GeneratorMode.placeholder) {
      _w = 800;
      _h = 600;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _generate());
  }

  @override
  void dispose() {
    _placeholderText.dispose();
    super.dispose();
  }

  String get _titleText => switch (widget.mode) {
    GeneratorMode.background => tr('مولّد الخلفيات', 'Background Generator'),
    GeneratorMode.mesh => tr('مولّد التدرج الشبكي', 'Mesh Gradient Generator'),
    GeneratorMode.noise => tr('مولّد ملمس الضوضاء', 'Noise Texture Generator'),
    GeneratorMode.pattern => tr('مولّد الأنماط', 'Pattern Generator'),
    GeneratorMode.cssPattern => tr('مولّد أنماط CSS', 'CSS Pattern Generator'),
    GeneratorMode.placeholder => tr(
      'مولّد الصور المؤقتة',
      'Placeholder Image Generator',
    ),
  };

  String get _css => cssPattern(
    kind: PatternKind.values[_kind],
    fg: _colorSets[_set].$3.last,
    bg: _colorSets[_set].$3.first,
    cell: _cell.round(),
    thickness: _thickness.round(),
  );

  Future<void> _generate() async {
    final mode = widget.mode;
    final colors = _colorSets[_set].$3;
    await runJob(
      () async {
        var bytes = await compute<Map<String, Object?>, Uint8List?>(_generatorJob, <String, Object?>{
          'mode': mode.name,
          'w': _w.round(),
          'h': _h.round(),
          'colors': colors.map((c) => c.toARGB32()).toList(),
          'seed': _seed,
          'kind': _kind,
          'cell': _cell.round(),
          'thickness': _thickness.round(),
          'blobs': _blobs.round(),
          'scale': _scale,
          'grain': _grain / 100,
          'mono': _mono,
          'diagonals': _diagonals,
          'format': mode == GeneratorMode.placeholder ? 'png' : _format,
        });
        if (bytes == null) return null;
        if (mode == GeneratorMode.placeholder) {
          final label = _placeholderText.text.trim().isEmpty
              ? '${_w.round()} × ${_h.round()}'
              : _placeholderText.text.trim();
          final base = await _decodeUiImage(bytes);
          bytes = await _canvasToPng(_w.round(), _h.round(), (canvas, size) {
            canvas.drawImage(base, Offset.zero, Paint());
            _paintTextBlock(
              canvas,
              label,
              Rect.fromLTWH(
                size.width * 0.06,
                size.height * 0.3,
                size.width * 0.88,
                size.height * 0.4,
              ),
              fontSize: math.max(16, math.min(_w, _h) * 0.09),
              color: colors.last,
            );
          });
          if (bytes != null && _format != 'png') {
            bytes = await compute<Map<String, Object?>, Uint8List?>(_generatorJob, <String, Object?>{
              'mode': 'convert',
              'w': 1,
              'h': 1,
              'colors': const <int>[],
              'seed': 0,
              'kind': 0,
              'cell': 8,
              'thickness': 1,
              'blobs': 1,
              'scale': 1.0,
              'grain': 0.0,
              'mono': false,
              'diagonals': false,
              'format': _format,
              'srcBytes': bytes,
            });
          }
        }
        return bytes;
      },
      name: '${mode.name}-${_w.round()}x${_h.round()}.$_format',
      mime: mimeForExt(_format),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mode = widget.mode;
    return ToolScaffold(
      title: _titleText,
      child: ToolBody(
        children: [
          resultSection(),
          _title(tr('مجموعة الألوان', 'Colour set')),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (var i = 0; i < _colorSets.length; i++)
                PressScale(
                  onTap: () => setState(() => _set = i),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 56,
                        height: 40,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: _colorSets[i].$3),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: i == _set ? kAccent : Colors.transparent,
                            width: 3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        tr(_colorSets[i].$1, _colorSets[i].$2),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          _gap,
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip(
                tr('مربع 1024', 'Square 1024'),
                _w == 1024 && _h == 1024,
                () {
                  setState(() {
                    _w = 1024;
                    _h = 1024;
                  });
                },
              ),
              _chip('1080×1920', _w == 1080 && _h == 1920, () {
                setState(() {
                  _w = 1080;
                  _h = 1920;
                });
              }),
              _chip('1920×1080', _w == 1920 && _h == 1080, () {
                setState(() {
                  _w = 1920;
                  _h = 1080;
                });
              }),
              _chip('800×600', _w == 800 && _h == 600, () {
                setState(() {
                  _w = 800;
                  _h = 600;
                });
              }),
              _chip('512×512', _w == 512 && _h == 512, () {
                setState(() {
                  _w = 512;
                  _h = 512;
                });
              }),
            ],
          ),
          _gapS,
          LabeledSlider(
            label: tr('العرض', 'Width'),
            value: _w,
            min: 128,
            max: 2048,
            divisions: 60,
            format: (v) => '${v.round()}px',
            onChanged: (v) => setState(() => _w = v),
          ),
          LabeledSlider(
            label: tr('الارتفاع', 'Height'),
            value: _h,
            min: 128,
            max: 2048,
            divisions: 60,
            format: (v) => '${v.round()}px',
            onChanged: (v) => setState(() => _h = v),
          ),
          if (mode == GeneratorMode.background) ...[
            _title(tr('النوع', 'Style')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < BackgroundKind.values.length; i++)
                  _chip(
                    tr(
                      const ['شبكي', 'تدرج', 'ضوضاء', 'نقاط', 'توهج'][i],
                      const ['Mesh', 'Gradient', 'Noise', 'Dots', 'Glow'][i],
                    ),
                    _kind == i,
                    () => setState(() => _kind = i),
                  ),
              ],
            ),
            _gapS,
          ],
          if (mode == GeneratorMode.pattern ||
              mode == GeneratorMode.cssPattern) ...[
            _title(tr('النمط', 'Pattern')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < PatternKind.values.length; i++)
                  _chip(
                    tr(
                      const [
                        'نقاط',
                        'شبكة',
                        'خطوط',
                        'مائل',
                        'مربعات',
                        'موجات',
                        'صلبان',
                        'حلقات',
                      ][i],
                      const [
                        'Dots',
                        'Grid',
                        'Stripes',
                        'Diagonal',
                        'Checks',
                        'Waves',
                        'Crosses',
                        'Rings',
                      ][i],
                    ),
                    _kind == i,
                    () => setState(() => _kind = i),
                  ),
              ],
            ),
            _gapS,
            LabeledSlider(
              label: tr('حجم الخلية', 'Cell size'),
              value: _cell,
              min: 16,
              max: 160,
              format: (v) => '${v.round()}px',
              onChanged: (v) => setState(() => _cell = v),
            ),
            LabeledSlider(
              label: tr('السماكة', 'Thickness'),
              value: _thickness,
              min: 1,
              max: 32,
              format: (v) => '${v.round()}px',
              onChanged: (v) => setState(() => _thickness = v),
            ),
          ],
          if (mode == GeneratorMode.mesh)
            LabeledSlider(
              label: tr('عدد البقع اللونية', 'Colour blobs'),
              value: _blobs,
              min: 3,
              max: 10,
              divisions: 7,
              format: (v) => '${v.round()}',
              onChanged: (v) => setState(() => _blobs = v),
            ),
          if (mode == GeneratorMode.noise) ...[
            LabeledSlider(
              label: tr('مقياس الضوضاء', 'Noise scale'),
              value: _scale,
              min: 2,
              max: 16,
              format: (v) => v.toStringAsFixed(0),
              onChanged: (v) => setState(() => _scale = v),
            ),
            LabeledSlider(
              label: tr('الحبيبات', 'Grain'),
              value: _grain,
              min: 0,
              max: 80,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _grain = v),
            ),
            switchRow(
              tr('أبيض وأسود', 'Monochrome'),
              _mono,
              (v) => setState(() => _mono = v),
            ),
          ],
          if (mode == GeneratorMode.placeholder) ...[
            TextField(
              controller: _placeholderText,
              decoration: fieldDeco(
                tr('النص (اتركه فارغًا للأبعاد)', 'Text (empty = dimensions)'),
              ),
            ),
            _gapS,
            switchRow(
              tr('خطوط قطرية', 'Diagonal lines'),
              _diagonals,
              (v) => setState(() => _diagonals = v),
            ),
          ],
          _gapS,
          SegControl<String>(
            options: const [('png', 'PNG'), ('jpg', 'JPG'), ('webp', 'WebP')],
            value: _format,
            onChanged: (v) => setState(() => _format = v),
          ),
          _gap,
          Row(
            children: [
              Expanded(
                child: PrimaryButton(
                  label: tr('توليد', 'Generate'),
                  icon: Icons.auto_awesome,
                  onTap: busy ? null : _generate,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GhostButton(
                  label: tr('خلط', 'Shuffle'),
                  icon: Icons.shuffle,
                  onTap: busy
                      ? null
                      : () {
                          setState(() => _seed = math.Random().nextInt(100000));
                          _generate();
                        },
                ),
              ),
            ],
          ),
          if (mode == GeneratorMode.cssPattern) ...[
            _gap,
            _title(tr('كود CSS (انسخه والصقه)', 'CSS code (copy & paste)')),
            OutputBox(text: _css, maxLines: 10),
            _gapS,
            GhostButton(
              label: tr('نسخ CSS', 'Copy CSS'),
              icon: Icons.copy,
              onTap: () => copyText(context, _css),
            ),
          ],
        ],
      ),
    );
  }
}

// --- Icons: app icon / favicon / letter-emoji favicon -----------------------

enum IconMode { appIcon, favicon, letter }

Uint8List? _iconZipJob(Map<String, Object?> a) {
  try {
    final image = img.decodeImage(a['bytes']! as Uint8List);
    if (image == null) return null;
    final files = (a['mode']! as String) == 'appIcon'
        ? appIconFiles(img.bakeOrientation(image))
        : faviconFiles(img.bakeOrientation(image));
    return zipFiles(files);
  } catch (_) {
    return null;
  }
}

class IconScreen extends StatefulWidget {
  final PickedInput? input;
  final IconMode mode;
  const IconScreen({super.key, this.input, required this.mode});
  @override
  State<IconScreen> createState() => _IconScreenState();
}

class _IconScreenState extends _BaseState<IconScreen> {
  final _letter = TextEditingController(text: 'A');
  int _bg = 0;
  int _fg = 9;
  String _shape = 'rounded';
  Uint8List? _rendered;

  @override
  void initState() {
    super.initState();
    input = widget.input;
    if (widget.mode == IconMode.letter) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _renderLetter());
    }
  }

  @override
  void dispose() {
    _letter.dispose();
    super.dispose();
  }

  String get _titleText => switch (widget.mode) {
    IconMode.appIcon => tr('مولّد أيقونة التطبيق', 'App Icon Generator'),
    IconMode.favicon => tr('مولّد أيقونة الموقع', 'Favicon Generator'),
    IconMode.letter => tr('أيقونة حرف / إيموجي', 'Letter / Emoji Favicon'),
  };

  Future<void> _renderLetter() async {
    const size = 512;
    final bytes = await _canvasToPng(size, size, (canvas, s) {
      final rect = Offset.zero & s;
      final paint = Paint()..color = _palette[_bg];
      switch (_shape) {
        case 'circle':
          canvas.drawCircle(s.center(Offset.zero), size / 2, paint);
        case 'square':
          canvas.drawRect(rect, paint);
        default:
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(112)),
            paint,
          );
      }
      final text = _letter.text.trim().isEmpty ? 'A' : _letter.text.trim();
      _paintTextBlock(
        canvas,
        text,
        Rect.fromLTWH(24, 24, size - 48, size - 48),
        fontSize: text.length <= 2 ? 300 : 190,
        color: _palette[_fg],
        weight: FontWeight.w900,
      );
    });
    if (mounted) {
      setState(() {
        _rendered = bytes;
        result = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = widget.mode;
    return ToolScaffold(
      title: _titleText,
      child: ToolBody(
        children: [
          if (mode != IconMode.letter) ...[
            pickCard(tr('اختر الشعار / الصورة', 'Pick logo / image')),
            _gap,
            _note(
              mode == IconMode.appIcon
                  ? tr(
                      'يُنتج ملف ZIP فيه كل مقاسات iOS وAndroid (mipmap) وأيقونة متكيفة وأيقونة متجر Play.',
                      'Produces a ZIP with all iOS sizes, Android mipmap densities, an adaptive foreground and the Play store icon.',
                    )
                  : tr(
                      'يُنتج ملف ZIP فيه favicon.ico ومقاسات PNG وأيقونة Apple وPWA وملف manifest ومقتطف HTML جاهز.',
                      'Produces a ZIP with favicon.ico, PNG sizes, Apple touch icon, PWA icons, a web manifest and a ready HTML snippet.',
                    ),
            ),
            _gap,
            if (input != null) ...[preview(input!.bytes, maxH: 220), _gap],
            PrimaryButton(
              label: tr('توليد الحزمة (ZIP)', 'Generate pack (ZIP)'),
              icon: Icons.apps,
              onTap: input == null || busy
                  ? null
                  : () => runJob(
                      () => compute<Map<String, Object?>, Uint8List?>(_iconZipJob, <String, Object?>{
                        'bytes': input!.bytes,
                        'mode': mode.name,
                      }),
                      name: mode == IconMode.appIcon
                          ? 'app-icons.zip'
                          : 'favicons.zip',
                      mime: 'application/zip',
                    ),
            ),
          ] else ...[
            if (_rendered != null) ...[
              Center(
                child: SizedBox(
                  width: 180,
                  height: 180,
                  child: preview(_rendered!, checker: true, maxH: 180),
                ),
              ),
              _gap,
            ],
            TextField(
              controller: _letter,
              maxLength: 4,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 28),
              decoration: fieldDeco(
                tr('حرف أو أحرف أو إيموجي', 'Letter, initials or emoji'),
              ),
              onChanged: (_) => _renderLetter(),
            ),
            _gapS,
            _title(tr('لون الخلفية', 'Background colour')),
            _colorRow(_bg, (i) {
              setState(() => _bg = i);
              _renderLetter();
            }),
            _gapS,
            _title(tr('لون الحرف', 'Letter colour')),
            _colorRow(_fg, (i) {
              setState(() => _fg = i);
              _renderLetter();
            }),
            _gapS,
            SegControl<String>(
              options: [
                ('rounded', tr('مستديرة', 'Rounded')),
                ('circle', tr('دائرة', 'Circle')),
                ('square', tr('مربع', 'Square')),
              ],
              value: _shape,
              onChanged: (v) {
                setState(() => _shape = v);
                _renderLetter();
              },
            ),
            _gap,
            PrimaryButton(
              label: tr(
                'توليد حزمة الأيقونات (ZIP)',
                'Generate favicon pack (ZIP)',
              ),
              icon: Icons.apps,
              onTap: _rendered == null || busy
                  ? null
                  : () => runJob(
                      () => compute<Map<String, Object?>, Uint8List?>(_iconZipJob, <String, Object?>{
                        'bytes': _rendered!,
                        'mode': 'favicon',
                      }),
                      name: 'letter-favicons.zip',
                      mime: 'application/zip',
                    ),
            ),
            _gapS,
            GhostButton(
              label: tr('حفظ PNG واحدة (512)', 'Save single PNG (512)'),
              icon: Icons.save_alt,
              onTap: _rendered == null
                  ? null
                  : () => saveBytes(
                      context,
                      _rendered!,
                      'favicon-512.png',
                      mimeType: 'image/png',
                    ),
            ),
          ],
          _gap,
          resultSection(),
        ],
      ),
    );
  }
}

// --- Sprite sheet ------------------------------------------------------------

Map<String, Object?>? _spriteJob(Map<String, Object?> a) {
  try {
    final names = (a['names']! as List).cast<String>();
    final allBytes = (a['bytes']! as List).cast<Uint8List>();
    final items = <(String, img.Image)>[];
    for (var i = 0; i < names.length; i++) {
      final decoded = img.decodeImage(allBytes[i]);
      if (decoded != null) {
        items.add((baseName(names[i]), img.bakeOrientation(decoded)));
      }
    }
    if (items.isEmpty) return null;
    final bgValue = a['bg']! as int;
    final (sheet, entries) = packSprites(
      items,
      padding: a['padding']! as int,
      background: bgValue < 0 ? null : Color(bgValue),
    );
    final png = img.encodePng(sheet);
    final css = spriteCss(entries, 'sprite-sheet.png');
    final json = spriteJson(entries, sheet.width, sheet.height);
    return {
      'png': png,
      'css': css,
      'json': json,
      'zip': zipFiles({
        'sprite-sheet.png': png,
        'sprite-sheet.css': Uint8List.fromList(utf8.encode(css)),
        'sprite-sheet.json': Uint8List.fromList(utf8.encode(json)),
      }),
      'count': entries.length,
      'w': sheet.width,
      'h': sheet.height,
    };
  } catch (_) {
    return null;
  }
}

class SpriteScreen extends StatefulWidget {
  final PickedInput? input;
  const SpriteScreen({super.key, this.input});
  @override
  State<SpriteScreen> createState() => _SpriteScreenState();
}

class _SpriteScreenState extends _BaseState<SpriteScreen> {
  List<PickedInput> _files = const [];
  double _padding = 4;
  int _bg = -1;
  String _codeKind = 'css';
  Map<String, Object?>? _packed;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _files = [widget.input!];
  }

  Future<void> _generate() async {
    if (_files.isEmpty || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final packed = await compute<Map<String, Object?>, Map<String, Object?>?>(_spriteJob, <String, Object?>{
        'names': _files.map((f) => f.name).toList(),
        'bytes': _files.map((f) => f.bytes).toList(),
        'padding': _padding.round(),
        'bg': _bg,
      });
      if (!mounted) return;
      setState(() {
        _packed = packed;
        if (packed == null) {
          error = tr(
            'تعذّرت قراءة الصور المختارة.',
            'Could not read the chosen images.',
          );
        }
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final packed = _packed;
    return ToolScaffold(
      title: tr('مولّد لوحة السبرايت', 'Sprite Sheet Generator'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر الأيقونات / الإطارات', 'Pick icons / frames'),
            fileName: _files.isEmpty
                ? null
                : tr('${_files.length} ملف', '${_files.length} files'),
            onPick: () async {
              final files = await pickInputs(
                extensions: _imgExts,
                multiple: true,
              );
              if (files.isNotEmpty && mounted) {
                setState(() {
                  _files = files;
                  _packed = null;
                });
              }
            },
          ),
          _gap,
          for (var i = 0; i < _files.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        _files[i].bytes,
                        width: 36,
                        height: 36,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _files[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() {
                        _files = [..._files]..removeAt(i);
                        _packed = null;
                      }),
                    ),
                  ],
                ),
              ),
            ),
          LabeledSlider(
            label: tr('المسافة بين العناصر', 'Padding between sprites'),
            value: _padding,
            min: 0,
            max: 32,
            format: (v) => '${v.round()}px',
            onChanged: (v) => setState(() => _padding = v),
          ),
          _title(tr('الخلفية', 'Background')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip(
                tr('شفافة', 'Transparent'),
                _bg == -1,
                () => setState(() => _bg = -1),
              ),
              _chip(
                tr('بيضاء', 'White'),
                _bg == 0xFFFFFFFF,
                () => setState(() => _bg = 0xFFFFFFFF),
              ),
              _chip(
                tr('سوداء', 'Black'),
                _bg == 0xFF000000,
                () => setState(() => _bg = 0xFF000000),
              ),
            ],
          ),
          _gap,
          PrimaryButton(
            label: tr('تجميع اللوحة', 'Pack sprite sheet'),
            icon: Icons.grid_view,
            onTap: _files.isEmpty || busy ? null : _generate,
          ),
          _gap,
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.redAccent)),
          if (packed != null) ...[
            preview(packed['png']! as Uint8List, checker: true),
            _gapS,
            Text(
              '${packed['count']} sprites · ${packed['w']}×${packed['h']} · '
              '${fmtBytes((packed['png']! as Uint8List).length)}',
              style: const TextStyle(fontSize: 13),
            ),
            _gap,
            Row(
              children: [
                Expanded(
                  child: PrimaryButton(
                    label: tr('حفظ PNG', 'Save PNG'),
                    icon: Icons.save_alt,
                    onTap: () => saveBytes(
                      context,
                      packed['png']! as Uint8List,
                      'sprite-sheet.png',
                      mimeType: 'image/png',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GhostButton(
                    label: tr(
                      'حفظ ZIP (PNG+CSS+JSON)',
                      'Save ZIP (PNG+CSS+JSON)',
                    ),
                    icon: Icons.folder_zip,
                    onTap: () => saveBytes(
                      context,
                      packed['zip']! as Uint8List,
                      'sprite-sheet.zip',
                      mimeType: 'application/zip',
                    ),
                  ),
                ),
              ],
            ),
            _gap,
            SegControl<String>(
              options: const [('css', 'CSS'), ('json', 'JSON')],
              value: _codeKind,
              onChanged: (v) => setState(() => _codeKind = v),
            ),
            _gapS,
            OutputBox(text: packed[_codeKind]! as String, maxLines: 12),
            _gapS,
            GhostButton(
              label: tr('نسخ الكود', 'Copy code'),
              icon: Icons.copy,
              onTap: () => copyText(context, packed[_codeKind]! as String),
            ),
          ],
        ],
      ),
    );
  }
}

// --- Image to Base64 ---------------------------------------------------------

Map<String, Object?>? _base64Job(Map<String, Object?> a) {
  try {
    var bytes = a['bytes']! as Uint8List;
    var mime = a['mime']! as String;
    final format = a['format']! as String;
    final maxWidth = a['maxWidth']! as int;
    if (format != 'original' || maxWidth > 0) {
      var image = img.decodeImage(bytes);
      if (image == null) return null;
      image = img.bakeOrientation(image);
      if (maxWidth > 0 && image.width > maxWidth) {
        image = img.copyResize(
          image,
          width: maxWidth,
          interpolation: img.Interpolation.linear,
        );
      }
      if (format == 'jpg') {
        bytes = img.encodeJpg(image, quality: 85);
        mime = 'image/jpeg';
      } else {
        bytes = img.encodePng(image);
        mime = 'image/png';
      }
    }
    final text = imageBase64(
      bytes,
      mime: mime,
      dataUri: a['dataUri']! as bool,
      wrap: a['wrap']! as bool,
    );
    return {'text': text, 'bytes': bytes.length, 'mime': mime};
  } catch (_) {
    return null;
  }
}

class Base64Screen extends StatefulWidget {
  final PickedInput? input;
  const Base64Screen({super.key, this.input});
  @override
  State<Base64Screen> createState() => _Base64ScreenState();
}

class _Base64ScreenState extends _BaseState<Base64Screen> {
  bool _dataUri = true;
  bool _wrap = false;
  String _format = 'original';
  double _maxWidth = 0;
  Map<String, Object?>? _encoded;

  @override
  void initState() {
    super.initState();
    input = widget.input;
  }

  Future<void> _encode() async {
    final current = input;
    if (current == null || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final encoded = await compute<Map<String, Object?>, Map<String, Object?>?>(_base64Job, <String, Object?>{
        'bytes': current.bytes,
        'mime': mimeForExt(current.ext),
        'format': _format,
        'maxWidth': _maxWidth.round(),
        'dataUri': _dataUri,
        'wrap': _wrap,
      });
      if (!mounted) return;
      setState(() {
        _encoded = encoded;
        if (encoded == null) {
          error = tr('تعذّرت قراءة الصورة.', 'Could not read the image.');
        }
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final encoded = _encoded;
    final text = encoded?['text'] as String?;
    return ToolScaffold(
      title: tr('صورة إلى Base64', 'Image to Base64'),
      child: ToolBody(
        children: [
          pickCard(),
          _gap,
          if (input != null) ...[preview(input!.bytes, maxH: 220), _gap],
          switchRow(
            tr('رابط بيانات كامل (data URI)', 'Full data URI'),
            _dataUri,
            (v) => setState(() => _dataUri = v),
          ),
          switchRow(
            tr('تقسيم الأسطر كل 76 حرفًا', 'Wrap lines at 76 chars'),
            _wrap,
            (v) => setState(() => _wrap = v),
          ),
          _gapS,
          _title(tr('الصيغة قبل الترميز', 'Format before encoding')),
          SegControl<String>(
            options: [
              ('original', tr('الأصلية', 'Original')),
              ('png', 'PNG'),
              ('jpg', 'JPG'),
            ],
            value: _format,
            onChanged: (v) => setState(() => _format = v),
          ),
          LabeledSlider(
            label: tr('أقصى عرض (0 = الأصلي)', 'Max width (0 = original)'),
            value: _maxWidth,
            min: 0,
            max: 1920,
            divisions: 48,
            format: (v) => v == 0 ? '—' : '${v.round()}px',
            onChanged: (v) => setState(() => _maxWidth = v),
          ),
          _gap,
          PrimaryButton(
            label: tr('ترميز', 'Encode'),
            icon: Icons.code,
            onTap: input == null || busy ? null : _encode,
          ),
          _gap,
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.redAccent)),
          if (text != null && encoded != null) ...[
            Text(
              '${tr('حجم الصورة', 'Image size')}: ${fmtBytes(encoded['bytes']! as int)} · '
              '${tr('طول النص', 'Text length')}: ${text.length} '
              '${tr('حرف', 'chars')} (+${((text.length / (encoded['bytes']! as int) - 1) * 100).toStringAsFixed(0)}%)',
              style: const TextStyle(fontSize: 13),
            ),
            _gapS,
            OutputBox(
              text: text.length > 1500 ? '${text.substring(0, 1500)}…' : text,
              maxLines: 8,
            ),
            _gapS,
            Row(
              children: [
                Expanded(
                  child: PrimaryButton(
                    label: tr('نسخ', 'Copy'),
                    icon: Icons.copy,
                    onTap: () => copyText(context, text),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GhostButton(
                    label: tr('نسخ كوسم HTML', 'Copy as HTML img'),
                    icon: Icons.html,
                    onTap: () => copyText(
                      context,
                      '<img src="${_dataUri ? text : 'data:${encoded['mime']};base64,$text'}" alt="">',
                    ),
                  ),
                ),
              ],
            ),
            _gapS,
            Row(
              children: [
                Expanded(
                  child: GhostButton(
                    label: tr('حفظ كملف نصي', 'Save as text file'),
                    icon: Icons.save_alt,
                    onTap: () => saveBytes(
                      context,
                      Uint8List.fromList(utf8.encode(text)),
                      '${baseName(input!.name)}-base64.txt',
                      mimeType: 'text/plain',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: GhostButton(
                    label: tr('مشاركة', 'Share'),
                    icon: Icons.share,
                    onTap: () => shareBytes(
                      Uint8List.fromList(utf8.encode(text)),
                      '${baseName(input!.name)}-base64.txt',
                      mimeType: 'text/plain',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// --- PDF image tools: extract / render pages / images to PDF ----------------

enum PdfImageMode { extract, toImages }

Map<String, Object?> _pdfImagesJob(Map<String, Object?> a) {
  try {
    final bytes = a['bytes']! as Uint8List;
    if ((a['mode']! as String) == 'extract') {
      final (images, skipped) = extractPdfImages(bytes);
      return {
        'names': images.map((e) => e.name).toList(),
        'bytes': images.map((e) => e.bytes).toList(),
        'dims': images.map((e) => '${e.width}×${e.height}').toList(),
        'skipped': skipped,
      };
    }
    final pages = renderPdfPages(bytes, dpi: a['dpi']! as int);
    final format = a['format']! as String;
    final names = <String>[];
    final out = <Uint8List>[];
    final dims = <String>[];
    for (var i = 0; i < pages.length; i++) {
      names.add('page-${i + 1}.$format');
      dims.add('${pages[i].width}×${pages[i].height}');
      out.add(switch (format) {
        'jpg' => img.encodeJpg(pages[i], quality: 90),
        'webp' => img.encodeWebP(pages[i], lossless: false, quality: 90),
        _ => img.encodePng(pages[i]),
      });
    }
    return {'names': names, 'bytes': out, 'dims': dims, 'skipped': 0};
  } on FormatException catch (e) {
    return {'error': e.message};
  } catch (e) {
    return {'error': '$e'};
  }
}

class PdfImagesScreen extends StatefulWidget {
  final PickedInput? input;
  final PdfImageMode mode;
  const PdfImagesScreen({super.key, this.input, required this.mode});
  @override
  State<PdfImagesScreen> createState() => _PdfImagesScreenState();
}

class _PdfImagesScreenState extends _BaseState<PdfImagesScreen> {
  double _dpi = 150;
  String _format = 'png';
  Map<String, Object?>? _output;

  @override
  void initState() {
    super.initState();
    input = widget.input;
  }

  Future<void> _pickPdf() async {
    final picked = await pickOne(extensions: ['pdf']);
    if (picked != null && mounted) {
      setState(() {
        input = picked;
        _output = null;
        error = null;
      });
    }
  }

  Future<void> _process() async {
    final current = input;
    if (current == null || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final output = await compute<Map<String, Object?>, Map<String, Object?>>(_pdfImagesJob, <String, Object?>{
        'bytes': current.bytes,
        'mode': widget.mode.name,
        'dpi': _dpi.round(),
        'format': _format,
      });
      if (!mounted) return;
      setState(() {
        if (output['error'] != null) {
          error = switch (output['error']) {
            'encrypted' => tr(
              'الملف محمي بكلمة مرور؛ افتحه أولًا بأداة فتح PDF.',
              'File is password-protected; unlock it first.',
            ),
            'no-pages' => tr(
              'لم يتم العثور على صفحات في هذا الملف.',
              'No pages found in this file.',
            ),
            _ => '${output['error']}',
          };
          _output = null;
        } else {
          _output = output;
        }
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final extract = widget.mode == PdfImageMode.extract;
    final output = _output;
    final names = (output?['names'] as List?)?.cast<String>() ?? const [];
    final allBytes = (output?['bytes'] as List?)?.cast<Uint8List>() ?? const [];
    final dims = (output?['dims'] as List?)?.cast<String>() ?? const [];
    return ToolScaffold(
      title: extract
          ? tr('استخراج صور PDF', 'Extract PDF Images')
          : tr('PDF إلى صور', 'PDF to Images'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر ملف PDF', 'Choose a PDF file'),
            fileName: input?.name,
            onPick: _pickPdf,
          ),
          _gap,
          _note(
            extract
                ? tr(
                    'تُستخرج الصور المضمّنة بجودتها الأصلية (JPEG تُنسخ دون إعادة ضغط). الصور بصيغ نادرة مثل JBIG2/CCITT قد تُتخطى ويُذكر عددها.',
                    'Embedded images are extracted at original quality (JPEGs copied losslessly). Rare encodings such as JBIG2/CCITT may be skipped and counted.',
                  )
                : tr(
                    'عارض كلاسيكي على الجهاز: يرسم النصوص والمتجهات والصور المضمّنة. التدرجات المعقدة والشفافية والقصّ قد تُبسَّط، والخطوط تُرسم بخط بديل مقروء.',
                    'Classical on-device renderer: draws text, vectors and embedded images. Complex shadings, transparency and clipping may be simplified; fonts use a readable substitute.',
                  ),
          ),
          _gap,
          if (!extract) ...[
            LabeledSlider(
              label: tr('الدقة', 'Resolution'),
              value: _dpi,
              min: 72,
              max: 300,
              divisions: 4,
              format: (v) => '${v.round()} DPI',
              onChanged: (v) => setState(() => _dpi = v),
            ),
            SegControl<String>(
              options: const [('png', 'PNG'), ('jpg', 'JPG'), ('webp', 'WebP')],
              value: _format,
              onChanged: (v) => setState(() => _format = v),
            ),
            _gap,
          ],
          PrimaryButton(
            label: extract
                ? tr('استخراج الصور', 'Extract images')
                : tr('تحويل الصفحات', 'Convert pages'),
            icon: extract ? Icons.photo_library : Icons.picture_as_pdf,
            onTap: input == null || busy ? null : _process,
          ),
          _gap,
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(error!, style: const TextStyle(color: Colors.redAccent)),
          if (output != null) ...[
            Text(
              names.isEmpty
                  ? tr(
                      'لا توجد صور مضمّنة في هذا الملف.',
                      'No embedded images in this file.',
                    )
                  : '${names.length} ${extract ? tr('صورة', 'images') : tr('صفحة', 'pages')}'
                        '${(output['skipped']! as int) > 0 ? ' · ${output['skipped']} ${tr('تُخطيت لصيغة غير مدعومة', 'skipped (unsupported encoding)')}' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            _gapS,
            if (names.isNotEmpty)
              _saveShareRow(
                enabled: true,
                saveLabel: tr('حفظ الكل ZIP', 'Save all (ZIP)'),
                onSave: () => saveBytes(
                  context,
                  zipFiles({
                    for (var i = 0; i < names.length; i++)
                      names[i]: allBytes[i],
                  }),
                  '${baseName(input!.name)}-${extract ? 'images' : 'pages'}.zip',
                  mimeType: 'application/zip',
                ),
                onShare: () => shareBytes(
                  zipFiles({
                    for (var i = 0; i < names.length; i++)
                      names[i]: allBytes[i],
                  }),
                  '${baseName(input!.name)}-${extract ? 'images' : 'pages'}.zip',
                  mimeType: 'application/zip',
                ),
              ),
            _gap,
            for (var i = 0; i < names.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Glass(
                  radius: 16,
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.memory(
                          allBytes[i],
                          width: 64,
                          height: 64,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const SizedBox(
                            width: 64,
                            height: 64,
                            child: Icon(Icons.image_not_supported),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              names[i],
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${dims[i]} · ${fmtBytes(allBytes[i].length)}',
                              style: const TextStyle(fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.save_alt),
                        onPressed: () => saveBytes(
                          context,
                          allBytes[i],
                          names[i],
                          mimeType: mimeForExt(names[i].split('.').last),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.share),
                        onPressed: () => shareBytes(
                          allBytes[i],
                          names[i],
                          mimeType: mimeForExt(names[i].split('.').last),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

Future<Uint8List?> _imagesToPdfJob(Map<String, Object?> a) async {
  try {
    return await imagesToPdf(
      (a['bytes']! as List).cast<Uint8List>(),
      pageSize: a['pageSize']! as String,
      landscape: a['landscape']! as bool,
      marginPt: a['margin']! as double,
    );
  } catch (_) {
    return null;
  }
}

class ImagesToPdfScreen extends StatefulWidget {
  final PickedInput? input;
  const ImagesToPdfScreen({super.key, this.input});
  @override
  State<ImagesToPdfScreen> createState() => _ImagesToPdfScreenState();
}

class _ImagesToPdfScreenState extends _BaseState<ImagesToPdfScreen> {
  List<PickedInput> _files = const [];
  String _pageSize = 'a4';
  bool _landscape = false;
  double _margin = 36;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _files = [widget.input!];
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('صور إلى PDF', 'Images to PDF'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر الصور', 'Pick images'),
            fileName: _files.isEmpty
                ? null
                : tr(
                    '${_files.length} صورة = ${_files.length} صفحة',
                    '${_files.length} images = ${_files.length} pages',
                  ),
            onPick: () async {
              final files = await pickInputs(
                extensions: _imgExts,
                multiple: true,
              );
              if (files.isNotEmpty && mounted) {
                setState(() {
                  _files = files;
                  result = null;
                });
              }
            },
          ),
          _gap,
          for (var i = 0; i < _files.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Text(
                      '${i + 1}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        _files[i].bytes,
                        width: 36,
                        height: 36,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _files[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_upward, size: 18),
                      onPressed: i == 0
                          ? null
                          : () => setState(() {
                              final list = [..._files];
                              final tmp = list[i - 1];
                              list[i - 1] = list[i];
                              list[i] = tmp;
                              _files = list;
                            }),
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_downward, size: 18),
                      onPressed: i == _files.length - 1
                          ? null
                          : () => setState(() {
                              final list = [..._files];
                              final tmp = list[i + 1];
                              list[i + 1] = list[i];
                              list[i] = tmp;
                              _files = list;
                            }),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() {
                        _files = [..._files]..removeAt(i);
                        result = null;
                      }),
                    ),
                  ],
                ),
              ),
            ),
          _title(tr('حجم الصفحة', 'Page size')),
          SegControl<String>(
            options: [
              ('a4', 'A4'),
              ('letter', 'Letter'),
              ('fit', tr('حسب الصورة', 'Fit image')),
            ],
            value: _pageSize,
            onChanged: (v) => setState(() => _pageSize = v),
          ),
          if (_pageSize != 'fit') ...[
            switchRow(
              tr('أفقي', 'Landscape'),
              _landscape,
              (v) => setState(() => _landscape = v),
            ),
            LabeledSlider(
              label: tr('الهامش', 'Margin'),
              value: _margin,
              min: 0,
              max: 72,
              format: (v) => '${v.round()}pt',
              onChanged: (v) => setState(() => _margin = v),
            ),
          ],
          _gap,
          PrimaryButton(
            label: tr('إنشاء PDF', 'Create PDF'),
            icon: Icons.picture_as_pdf,
            onTap: _files.isEmpty || busy
                ? null
                : () => runJob(
                    () => compute<Map<String, Object?>, Uint8List?>(
                      _imagesToPdfJob,
                      <String, Object?>{
                        'bytes': _files.map((f) => f.bytes).toList(),
                        'pageSize': _pageSize,
                        'landscape': _landscape,
                        'margin': _margin,
                      },
                    ),
                    name: 'images.pdf',
                    mime: 'application/pdf',
                  ),
          ),
          _gap,
          resultSection(),
        ],
      ),
    );
  }
}
