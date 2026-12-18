// Design + Social tools (batch 9, 58 tools). English primary via tr().
// Everything runs on-device with existing deps only (image package + Flutter).
// Disclosed subsets: SVG rendering covers rect/circle/ellipse/line/polyline/
// polygon/path(M L H V C S Q T A Z)/text with fill+stroke; CSS Playground
// previews a declaration subset (no browser engine); PNG->SVG tracing is a
// quantized rectangle-run trace (or exact base64 embed).
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'core.dart';
import 'engines.dart';

typedef Rgb = (int, int, int);

Widget _sp([double h = 14]) => SizedBox(height: h);
Widget _title(String s) => Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: Text(
    s,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
  ),
);
String _n(double v) {
  if (!v.isFinite) return '—';
  if (v == v.roundToDouble() && v.abs() < 1e12) return v.toInt().toString();
  var s = v.toStringAsFixed(3);
  s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  return s;
}

double _num(String s, [double d = 0]) =>
    double.tryParse(s.trim().replaceAll(',', '.')) ?? d;

Color _col(Rgb c, [double a = 1]) =>
    Color.fromRGBO(c.$1, c.$2, c.$3, a.clamp(0, 1).toDouble());
String _hex(Rgb c) => ColorTools.hex(c.$1, c.$2, c.$3);

/// Pure, testable logic for the design/social batch.
class DesignLogic {
  // ---- colour ----
  static Rgb parseColor(String s, [Rgb fallback = (10, 132, 255)]) {
    var t = s.trim().toLowerCase();
    final names = <String, Rgb>{
      'black': (0, 0, 0),
      'white': (255, 255, 255),
      'red': (255, 0, 0),
      'green': (0, 128, 0),
      'blue': (0, 0, 255),
      'yellow': (255, 255, 0),
      'orange': (255, 165, 0),
      'purple': (128, 0, 128),
      'pink': (255, 192, 203),
      'gray': (128, 128, 128),
      'grey': (128, 128, 128),
      'teal': (0, 128, 128),
      'navy': (0, 0, 128),
      'cyan': (0, 255, 255),
      'magenta': (255, 0, 255),
    };
    if (names.containsKey(t)) return names[t]!;
    if (t.startsWith('#') && t.length == 4) {
      t = '#${t[1]}${t[1]}${t[2]}${t[2]}${t[3]}${t[3]}';
    }
    final h = ColorTools.parseHex(t);
    if (h != null) return h;
    final m = RegExp(r'rgb\(\s*(\d+)[,\s]+(\d+)[,\s]+(\d+)').firstMatch(t);
    if (m != null) {
      return (
        int.parse(m[1]!).clamp(0, 255),
        int.parse(m[2]!).clamp(0, 255),
        int.parse(m[3]!).clamp(0, 255),
      );
    }
    final hsl = RegExp(r'hsl\(\s*([\d.]+)[,\s]+([\d.]+)%[,\s]+([\d.]+)%')
        .firstMatch(t);
    if (hsl != null) {
      return hslToRgb(
        double.parse(hsl[1]!),
        double.parse(hsl[2]!) / 100,
        double.parse(hsl[3]!) / 100,
      );
    }
    return fallback;
  }

  static (double, double, double) rgbToHsl(Rgb c) {
    final r = c.$1 / 255, g = c.$2 / 255, b = c.$3 / 255;
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    final l = (mx + mn) / 2;
    if (mx == mn) return (0, 0, l);
    final d = mx - mn;
    final s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
    double h;
    if (mx == r) {
      h = ((g - b) / d + (g < b ? 6 : 0)) * 60;
    } else if (mx == g) {
      h = ((b - r) / d + 2) * 60;
    } else {
      h = ((r - g) / d + 4) * 60;
    }
    return (h, s, l);
  }

  static Rgb hslToRgb(double h, double s, double l) {
    h = ((h % 360) + 360) % 360;
    s = s.clamp(0, 1).toDouble();
    l = l.clamp(0, 1).toDouble();
    final c = (1 - (2 * l - 1).abs()) * s;
    final x = c * (1 - ((h / 60) % 2 - 1).abs());
    final m = l - c / 2;
    final (r, g, b) = switch (h) {
      < 60 => (c, x, 0.0),
      < 120 => (x, c, 0.0),
      < 180 => (0.0, c, x),
      < 240 => (0.0, x, c),
      < 300 => (x, 0.0, c),
      _ => (c, 0.0, x),
    };
    return (
      ((r + m) * 255).round(),
      ((g + m) * 255).round(),
      ((b + m) * 255).round(),
    );
  }

  /// Harmony palettes: complementary, analogous, triadic, split, tetradic,
  /// monochromatic, shades, tints, tones, scale (50..950 style).
  static Map<String, List<Rgb>> harmonies(Rgb base) {
    final (h, s, l) = rgbToHsl(base);
    Rgb at(double dh, [double? ss, double? ll]) =>
        hslToRgb(h + dh, ss ?? s, ll ?? l);
    return {
      'Complementary': [base, at(180)],
      'Analogous': [at(-60), at(-30), base, at(30), at(60)],
      'Triadic': [base, at(120), at(240)],
      'Split complementary': [base, at(150), at(210)],
      'Tetradic': [base, at(90), at(180), at(270)],
      'Monochromatic': [
        for (final ll in [0.15, 0.3, 0.45, 0.6, 0.75, 0.9]) at(0, s, ll),
      ],
      'Shades': [for (var i = 0; i <= 4; i++) at(0, s, l * (1 - i * 0.18))],
      'Tints': [for (var i = 0; i <= 4; i++) at(0, s, l + (1 - l) * i * 0.18)],
      'Tones': [for (var i = 0; i <= 4; i++) at(0, s * (1 - i * 0.2), l)],
      'Scale 50–950': [
        for (final ll in [
          0.97,
          0.93,
          0.86,
          0.76,
          0.64,
          0.52,
          0.42,
          0.33,
          0.25,
          0.17,
          0.1,
        ])
          at(0, math.max(s, 0.25), ll),
      ],
    };
  }

  static double _lum(Rgb c) {
    double f(int v) {
      final x = v / 255;
      return x <= 0.03928
          ? x / 12.92
          : math.pow((x + 0.055) / 1.055, 2.4).toDouble();
    }

    return 0.2126 * f(c.$1) + 0.7152 * f(c.$2) + 0.0722 * f(c.$3);
  }

  static double contrastRatio(Rgb a, Rgb b) {
    final la = _lum(a), lb = _lum(b);
    final hi = math.max(la, lb), lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Machado-style simulation matrices (severity 1.0).
  static Rgb simulateColorBlind(Rgb c, String type) {
    final m = switch (type) {
      'protanopia' => [0.567, 0.433, 0.0, 0.558, 0.442, 0.0, 0.0, 0.242, 0.758],
      'deuteranopia' => [0.625, 0.375, 0.0, 0.7, 0.3, 0.0, 0.0, 0.3, 0.7],
      'tritanopia' => [0.95, 0.05, 0.0, 0.0, 0.433, 0.567, 0.0, 0.475, 0.525],
      _ => [0.299, 0.587, 0.114, 0.299, 0.587, 0.114, 0.299, 0.587, 0.114],
    };
    int ch(int i) =>
        (m[i] * c.$1 + m[i + 1] * c.$2 + m[i + 2] * c.$3).round().clamp(0, 255);
    return (ch(0), ch(3), ch(6));
  }

  /// Dominant colours from decoded image bytes (popularity in 4-bit buckets,
  /// bucket colour = mean of its pixels). Returns up to [count].
  static List<Rgb> extractPalette(Uint8List bytes, {int count = 8}) {
    final image = img.decodeImage(bytes);
    if (image == null) return const [];
    final small = img.copyResize(
      image,
      width: math.min(160, image.width),
      height: math.max(1, (160 * image.height / image.width).round()),
      interpolation: img.Interpolation.average,
    );
    final buckets = <int, List<int>>{}; // key -> [n, sumR, sumG, sumB]
    for (var y = 0; y < small.height; y++) {
      for (var x = 0; x < small.width; x++) {
        final p = small.getPixel(x, y);
        if (p.a < 128) continue;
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
    }
    final sorted = buckets.values.toList()
      ..sort((a, b) => b[0].compareTo(a[0]));
    final out = <Rgb>[];
    for (final e in sorted) {
      final c = (e[1] ~/ e[0], e[2] ~/ e[0], e[3] ~/ e[0]);
      // Skip near-duplicates so the palette stays varied.
      if (out.any(
        (o) =>
            (o.$1 - c.$1).abs() + (o.$2 - c.$2).abs() + (o.$3 - c.$3).abs() <
            36,
      )) {
        continue;
      }
      out.add(c);
      if (out.length >= count) break;
    }
    return out;
  }

  // ---- geometry / units ----
  static (int, int) reducedRatio(double w, double h) {
    int gcd(int a, int b) => b == 0 ? a : gcd(b, a % b);
    final wi = w.round(), hi = h.round();
    if (wi <= 0 || hi <= 0) return (0, 0);
    final g = gcd(wi, hi);
    return (wi ~/ g, hi ~/ g);
  }

  static String nearestRatioName(double w, double h) {
    if (h == 0) return '—';
    final r = w / h;
    const known = {
      '1:1': 1.0,
      '4:3': 4 / 3,
      '3:2': 1.5,
      '16:9': 16 / 9,
      '16:10': 1.6,
      '21:9': 21 / 9,
      '9:16': 9 / 16,
      '3:4': 0.75,
      '2:3': 2 / 3,
      '1.91:1': 1.91,
      '4:5': 0.8,
      '5:4': 1.25,
      '2:1': 2.0,
      '3:1': 3.0,
    };
    var best = '', bd = 1e9;
    known.forEach((k, v) {
      final d = (r - v).abs() / v;
      if (d < bd) {
        bd = d;
        best = k;
      }
    });
    return bd < 0.02 ? best : '≈ $best';
  }

  /// CSS clamp() for a size that is [minPx] at [minVw] viewport and
  /// [maxPx] at [maxVw] viewport (linear interpolation in vw).
  static String clampCss(
    double minPx,
    double maxPx,
    double minVw,
    double maxVw, {
    double root = 16,
  }) {
    if (maxVw == minVw) return '${_n(minPx / root)}rem';
    final slope = (maxPx - minPx) / (maxVw - minVw) * 100; // vw units
    final intercept = minPx - slope / 100 * minVw;
    final sign = intercept < 0 ? '-' : '+';
    return 'clamp(${_n(minPx / root)}rem, ${_n(intercept.abs() / root)}rem $sign '
        '${_n(slope)}vw, ${_n(maxPx / root)}rem)';
  }

  static List<(String, double)> typeScale(double base, double ratio) {
    const names = ['xs', 'sm', 'base', 'lg', 'xl', '2xl', '3xl', '4xl', '5xl'];
    return [
      for (var i = 0; i < names.length; i++)
        (names[i], base * math.pow(ratio, i - 2).toDouble()),
    ];
  }

  static double snapToGrid(double v, double grid) =>
      grid == 0 ? v : (v / grid).round() * grid;

  // ---- CSS text ----
  static String formatCss(String css) {
    var s = css.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    final out = StringBuffer();
    var depth = 0;
    var buf = StringBuffer();
    void flush(String end) {
      final t = buf.toString().trim();
      buf = StringBuffer();
      if (t.isEmpty) return;
      out.writeln('${'  ' * depth}$t$end');
    }

    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == '{') {
        flush(' {');
        depth++;
      } else if (ch == '}') {
        flush(';');
        depth = math.max(0, depth - 1);
        out.writeln('${'  ' * depth}}');
      } else if (ch == ';') {
        flush(';');
      } else {
        buf.write(ch);
      }
    }
    flush('');
    return out.toString().trim();
  }

  static String minifyCss(String css) {
    var s = css.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    s = s.replaceAllMapped(RegExp(r'\s*([{}:;,>+~])\s*'), (m) => m[1]!);
    s = s.replaceAll(';}', '}').replaceAll(RegExp(r'\b0(px|em|rem|%)\b'), '0');
    s = s.replaceAllMapped(
      RegExp(r'#([0-9a-fA-F])\1([0-9a-fA-F])\2([0-9a-fA-F])\3\b'),
      (m) => '#${m[1]}${m[2]}${m[3]}'.toLowerCase(),
    );
    return s.trim();
  }

  /// Parse `prop: value;` declarations (playground subset).
  static Map<String, String> parseDeclarations(String css) {
    // Accept either bare declarations or a rule block; take inner block.
    var s = css;
    final open = s.indexOf('{'), close = s.lastIndexOf('}');
    if (open >= 0 && close > open) s = s.substring(open + 1, close);
    final out = <String, String>{};
    for (final part in s.split(';')) {
      final i = part.indexOf(':');
      if (i <= 0) continue;
      out[part.substring(0, i).trim().toLowerCase()] = part
          .substring(i + 1)
          .trim();
    }
    return out;
  }

  static double cssPx(String? v, [double d = 0]) {
    if (v == null) return d;
    final m = RegExp(r'(-?[\d.]+)(px|rem|em)?').firstMatch(v.trim());
    if (m == null) return d;
    var x = double.tryParse(m[1]!) ?? d;
    if (m[2] == 'rem' || m[2] == 'em') x *= 16;
    return x;
  }

  // ---- URLs ----
  static const trackingParams = {
    'utm_source',
    'utm_medium',
    'utm_campaign',
    'utm_term',
    'utm_content',
    'fbclid',
    'gclid',
    'dclid',
    'msclkid',
    'mc_cid',
    'mc_eid',
    'igshid',
    'ref',
    'ref_src',
    'si',
    'feature',
    '_ga',
    'yclid',
    'twclid',
    'li_fat_id',
    'mkt_tok',
    'vero_id',
    'wickedid',
    'rb_clickid',
    's_cid',
    'oly_anon_id',
  };

  static String cleanUrl(String url, {bool keepUtm = false}) {
    final u = Uri.tryParse(url.trim());
    if (u == null || !u.hasScheme) return url.trim();
    final kept = <String, String>{};
    u.queryParameters.forEach((k, v) {
      final lk = k.toLowerCase();
      if (trackingParams.contains(lk) && !(keepUtm && lk.startsWith('utm_'))) {
        return;
      }
      kept[k] = v;
    });
    return u.replace(queryParameters: kept.isEmpty ? null : kept).toString();
  }

  static String buildUtm(
    String url, {
    String source = '',
    String medium = '',
    String campaign = '',
    String term = '',
    String content = '',
  }) {
    var base = url.trim();
    if (base.isNotEmpty && !base.contains('://')) base = 'https://$base';
    final u = Uri.tryParse(base);
    if (u == null) return base;
    final q = {...u.queryParameters};
    void put(String k, String v) {
      if (v.trim().isNotEmpty) {
        q[k] = v.trim().toLowerCase().replaceAll(' ', '_');
      }
    }

    put('utm_source', source);
    put('utm_medium', medium);
    put('utm_campaign', campaign);
    put('utm_term', term);
    put('utm_content', content);
    return u.replace(queryParameters: q.isEmpty ? null : q).toString();
  }

  // ---- social text ----
  static String formatHashtag(String raw) {
    final words = raw
        .replaceAll('#', ' ')
        .split(RegExp(r'[^A-Za-z0-9\u0600-\u06FF]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '';
    final body = words.map((w) => w[0].toUpperCase() + w.substring(1)).join();
    return '#$body';
  }

  static List<String> formatHashtags(String input) {
    // Comma-separated input keeps multi-word phrases together
    // ("golden hour, travel" -> #GoldenHour #Travel); without commas,
    // whitespace separates individual hashtags ("#a #b").
    final parts = input.contains(',') || input.contains('،')
        ? input.split(RegExp(r'[,،\n]+'))
        : input.split(RegExp(r'\s+'));
    final seen = <String>{};
    final out = <String>[];
    for (final part in parts) {
      final sub = part.contains('#') ? part.split(RegExp(r'(?=#)')) : [part];
      for (final piece in sub) {
        final h = formatHashtag(piece);
        if (h.length > 1 && seen.add(h.toLowerCase())) out.add(h);
      }
    }
    return out;
  }

  /// Hashtag ideas from keywords: singles, pairs, and common suffixes.
  static List<String> generateHashtags(String keywords) {
    final words = keywords
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9\u0600-\u06FF]+'))
        .where((w) => w.length > 1)
        .toSet()
        .toList();
    final out = <String>[];
    void add(String s) {
      final h = formatHashtag(s);
      if (h.length > 2 && !out.contains(h)) out.add(h);
    }

    for (final w in words) {
      add(w);
    }
    for (var i = 0; i + 1 < words.length; i++) {
      add('${words[i]} ${words[i + 1]}');
    }
    if (words.isNotEmpty) {
      for (final suf in [
        'tips',
        'daily',
        'community',
        'life',
        'lovers',
        'hub',
        'world',
      ]) {
        add('${words.first} $suf');
      }
      add('best ${words.first}');
      add('${words.first} of instagram');
    }
    return out.take(30).toList();
  }

  static List<String> extractHashtags(String text) {
    final seen = <String>{};
    return [
      for (final m in RegExp(
        r'#[\p{L}\p{N}_]+',
        unicode: true,
      ).allMatches(text))
        if (seen.add(m[0]!.toLowerCase())) m[0]!,
    ];
  }

  static List<String> extractMentions(String text) {
    final seen = <String>{};
    return [
      for (final m in RegExp(r'(?<![\w.])@[A-Za-z0-9_.]+').allMatches(text))
        if (seen.add(m[0]!.toLowerCase())) m[0]!,
    ];
  }

  /// Split into numbered posts of at most [limit] chars (incl. " i/n" suffix).
  /// Splits on sentence, then word boundaries; hard-splits overlong words.
  static List<String> splitThread(
    String text,
    int limit, {
    bool numbering = true,
  }) {
    final clean = text.trim().replaceAll(RegExp(r'[ \t]+'), ' ');
    if (clean.isEmpty || limit < 20) return const [];
    // Reserve room for the suffix; iterate because n affects suffix length.
    var reserve = numbering ? 6 : 0;
    List<String> chunks;
    while (true) {
      chunks = _chunk(clean, limit - reserve);
      if (!numbering) break;
      final need = ' ${chunks.length}/${chunks.length}'.length;
      if (need <= reserve) break;
      reserve = need;
    }
    if (!numbering || chunks.length == 1) return chunks;
    return [
      for (var i = 0; i < chunks.length; i++)
        '${chunks[i]} ${i + 1}/${chunks.length}',
    ];
  }

  static List<String> _chunk(String text, int limit) {
    final units = <String>[];
    for (final para in text.split(RegExp(r'\n+'))) {
      for (final sent in para.split(RegExp(r'(?<=[.!?؟])\s+'))) {
        if (sent.trim().isNotEmpty) units.add(sent.trim());
      }
    }
    final out = <String>[];
    var cur = '';
    void push() {
      if (cur.isNotEmpty) out.add(cur);
      cur = '';
    }

    for (final u in units) {
      if (u.length > limit) {
        push();
        var rest = u;
        while (rest.length > limit) {
          var cut = rest.lastIndexOf(' ', limit);
          if (cut < limit ~/ 2) cut = limit;
          out.add(rest.substring(0, cut).trim());
          rest = rest.substring(cut).trim();
        }
        cur = rest;
      } else if (cur.isEmpty) {
        cur = u;
      } else if (cur.length + 1 + u.length <= limit) {
        cur = '$cur $u';
      } else {
        push();
        cur = u;
      }
    }
    push();
    return out;
  }

  static String captionFormat(
    String text, {
    bool moveHashtags = true,
    bool blankLine = true,
  }) {
    var tags = extractHashtags(text);
    var body = text;
    if (moveHashtags && tags.isNotEmpty) {
      body = body.replaceAll(RegExp(r'#[\p{L}\p{N}_]+', unicode: true), '');
    } else {
      tags = const [];
    }
    body = body
        .split('\n')
        .map((l) => l.trim().replaceAll(RegExp(r' {2,}'), ' '))
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    // Instagram-safe blank lines use an invisible separator line.
    if (blankLine) body = body.replaceAll('\n\n', '\n\u2800\n');
    if (tags.isEmpty) return body;
    return '$body\n\u2800\n${tags.join(' ')}';
  }

  static String lineBreakFormat(String text, String mode) {
    final lines = text.split('\n').map((l) => l.trimRight()).toList();
    return switch (mode) {
      'preserve' =>
        lines
            .map((l) => l.trim().isEmpty ? '\u2800' : l)
            .join('\n')
            .replaceAll(RegExp(r'(\u2800\n){2,}'), '\u2800\n'),
      'single' => lines.where((l) => l.trim().isNotEmpty).join('\n'),
      'double' => lines.where((l) => l.trim().isNotEmpty).join('\n\n'),
      'spaces' =>
        lines.map((l) => l.trim()).where((l) => l.isNotEmpty).join(' '),
      _ => text,
    };
  }

  static const socialLimits = <String, int>{
    'X / Twitter post': 280,
    'X Premium post': 25000,
    'Instagram caption': 2200,
    'Instagram bio': 150,
    'Threads post': 500,
    'LinkedIn post': 3000,
    'Facebook post': 63206,
    'TikTok caption': 2200,
    'YouTube title': 100,
    'YouTube description': 5000,
    'Bluesky post': 300,
    'Mastodon post': 500,
  };

  static List<String> bioIdeas(String name, String role, String keywords) {
    final kw = keywords
        .split(RegExp(r'[,\s]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    final tags = kw.take(3).map((w) => '#${w.replaceAll('#', '')}').join(' ');
    final n = name.trim().isEmpty ? 'Your Name' : name.trim();
    final r = role.trim().isEmpty ? 'Creator' : role.trim();
    return [
      '$n | $r\nHelping you ${kw.isEmpty ? 'grow every day' : 'with ${kw.join(', ')}'} ✨\nDM for collabs 📩',
      '$r 🚀\n${kw.map((w) => '• $w').join('\n')}\nNew posts every week 👇',
      'Hi, I\'m $n 👋\n$r sharing ${kw.isEmpty ? 'ideas' : kw.join(' + ')}\n$tags',
      '$r | ${kw.join(' · ')}\nBuilding in public. Follow the journey 🌱',
      '✨ $n ✨\n$r\n${kw.isEmpty ? '' : 'Obsessed with ${kw.first}. '}Let\'s connect!',
    ];
  }

  static List<String> usernameIdeas(String name, String keyword) {
    final base = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final kw = keyword.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (base.isEmpty) return const [];
    final out = <String>{};
    for (final s in [
      base,
      '$base.$kw',
      '${base}_$kw',
      'the$base',
      'its$base',
      '$base.official',
      '${base}hq',
      'get$base',
      '$base.daily',
      '$kw.$base',
      '${base}lab',
      'by$base',
      '$base.studio',
      '${base}creates',
      'hello$base',
    ]) {
      if (s.length >= 3 &&
          s.length <= 30 &&
          !s.endsWith('.') &&
          !s.endsWith('_')) {
        out.add(s);
      }
    }
    return out.toList();
  }

  // ---- lorem ----
  static const _loremWords =
      'lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod '
      'tempor incididunt ut labore et dolore magna aliqua enim ad minim veniam '
      'quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo '
      'consequat duis aute irure in reprehenderit voluptate velit esse cillum '
      'fugiat nulla pariatur excepteur sint occaecat cupidatat non proident '
      'sunt culpa qui officia deserunt mollit anim id est laborum perspiciatis '
      'unde omnis iste natus error voluptatem accusantium doloremque laudantium';
  static final _arabicWords =
      'هذا نص تجريبي يستخدم في التصميم لمعاينة شكل الخط وتوزيع المساحات قبل '
      'وضع المحتوى الحقيقي يساعد المصمم على رؤية التوازن البصري للصفحة '
      'واختبار القراءة في مختلف الأحجام والشاشات دون الانشغال بالمعنى';

  static String lorem({
    int paragraphs = 3,
    int sentences = 4,
    bool arabic = false,
    int seed = 42,
  }) {
    final words = (arabic ? _arabicWords : _loremWords).split(' ');
    final rnd = math.Random(seed);
    String sentence() {
      final n = 6 + rnd.nextInt(9);
      final ws = [for (var i = 0; i < n; i++) words[rnd.nextInt(words.length)]];
      var s = ws.join(' ');
      if (!arabic) s = s[0].toUpperCase() + s.substring(1);
      return '$s.';
    }

    return [
      for (var p = 0; p < paragraphs; p++)
        [for (var i = 0; i < sentences; i++) sentence()].join(' '),
    ].join('\n\n');
  }

  // ---- SVG ----
  static Map<String, Object?> inspectSvg(String svg) {
    final tags = RegExp(r'<([a-zA-Z][\w:-]*)')
        .allMatches(svg)
        .map((m) => m[1]!)
        .toList();
    final counts = <String, int>{};
    for (final t in tags) {
      counts[t] = (counts[t] ?? 0) + 1;
    }
    String? attr(String name) =>
        RegExp('$name\\s*=\\s*"([^"]*)"').firstMatch(svg)?[1] ??
        RegExp("$name\\s*=\\s*'([^']*)'").firstMatch(svg)?[1];
    final vb = attr('viewBox');
    final safety = <String>[
      if (RegExp(r'<script', caseSensitive: false).hasMatch(svg))
        'script element',
      if (RegExp(r'\bon\w+\s*=', caseSensitive: false).hasMatch(svg))
        'event handler attributes',
      if (RegExp(
        r'(href|xlink:href)\s*=\s*"(https?:|//|javascript:)',
        caseSensitive: false,
      ).hasMatch(svg))
        'external/javascript links',
      if (RegExp(r'<foreignObject', caseSensitive: false).hasMatch(svg))
        'foreignObject',
      if (RegExp(r'<!ENTITY', caseSensitive: false).hasMatch(svg))
        'XML entities (XXE risk)',
    ];
    return {
      'isSvg': svg.contains('<svg'),
      'bytes': utf8.encode(svg).length,
      'viewBox': vb,
      'width': attr('width'),
      'height': attr('height'),
      'elements': counts,
      'elementCount': tags.length,
      'safety': safety,
      'hasTitle': svg.contains('<title'),
      'colors': RegExp(r'#[0-9a-fA-F]{3,8}\b')
          .allMatches(svg)
          .map((m) => m[0]!.toUpperCase())
          .toSet()
          .toList(),
    };
  }

  static String optimizeSvg(
    String svg, {
    bool stripMetadata = true,
    bool roundNumbers = true,
    int precision = 2,
  }) {
    var s = svg;
    s = s.replaceAll(RegExp(r'<\?xml.*?\?>', dotAll: true), '');
    s = s.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
    s = s.replaceAll(RegExp(r'<!DOCTYPE[^>]*(\[[^\]]*\])?>', dotAll: true), '');
    if (stripMetadata) {
      s = s.replaceAll(RegExp(r'<metadata.*?</metadata>', dotAll: true), '');
      s = s.replaceAll(
        RegExp(r'\s+xmlns:(sodipodi|inkscape|rdf|cc|dc)="[^"]*"'),
        '',
      );
      s = s.replaceAll(RegExp(r'\s+(sodipodi|inkscape):[\w-]+="[^"]*"'), '');
      s = s.replaceAll(RegExp(r'\s+data-name="[^"]*"'), '');
    }
    // Remove empty groups / defs.
    s = s.replaceAll(RegExp(r'<(g|defs)(\s[^>]*)?>\s*</\1>'), '');
    if (roundNumbers) {
      s = s.replaceAllMapped(RegExp(r'-?\d+\.\d{3,}'), (m) {
        var v = double.parse(m[0]!).toStringAsFixed(precision);
        v = v.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
        return v == '-0' ? '0' : v;
      });
    }
    s = s.replaceAll(RegExp(r'>\s+<'), '><');
    s = s.replaceAll(RegExp(r'\s{2,}'), ' ');
    s = s.replaceAll(RegExp(r'\s+/>'), '/>');
    return s.trim();
  }

  static String buildSvgShape(
    String shape,
    Rgb fill,
    Rgb stroke,
    double strokeWidth,
    String text, {
    int size = 512,
  }) {
    final f = _hex(fill), st = _hex(stroke);
    final common = 'fill="$f" stroke="$st" stroke-width="${_n(strokeWidth)}"';
    final body = switch (shape) {
      'circle' => '<circle cx="256" cy="256" r="200" $common/>',
      'rounded-rect' =>
        '<rect x="56" y="106" width="400" height="300" rx="48" $common/>',
      'triangle' => '<polygon points="256,56 456,436 56,436" $common/>',
      'star' => '<polygon points="${_starPoints(256, 256, 210, 88)}" $common/>',
      'heart' =>
        '<path d="M256 440 C120 330 56 240 56 160 C56 90 110 48 168 48 C214 48 246 76 256 104 C266 76 298 48 344 48 C402 48 456 90 456 160 C456 240 392 330 256 440 Z" $common/>',
      'blob' =>
        '<path d="M420 150 C470 260 420 400 300 445 C180 490 60 410 48 290 C36 170 130 60 255 52 C340 47 385 80 420 150 Z" $common/>',
      _ => '<rect x="56" y="56" width="400" height="400" $common/>',
    };
    final label = text.trim().isEmpty
        ? ''
        : '<text x="256" y="272" font-family="Inter, sans-serif" font-size="56" '
              'font-weight="700" text-anchor="middle" fill="${_hex(stroke)}">'
              '${_xmlEscape(text.trim())}</text>';
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" '
        'width="$size" height="$size">$body$label</svg>';
  }

  static String _starPoints(double cx, double cy, double rOut, double rIn) {
    final pts = <String>[];
    for (var i = 0; i < 10; i++) {
      final r = i.isEven ? rOut : rIn;
      final a = -math.pi / 2 + i * math.pi / 5;
      pts.add('${_n(cx + r * math.cos(a))},${_n(cy + r * math.sin(a))}');
    }
    return pts.join(' ');
  }

  static String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  /// PNG -> SVG: quantized horizontal-run rectangle trace (disclosed subset),
  /// or exact base64 embed when [embed] is true.
  static String pngToSvg(
    Uint8List bytes, {
    int cellsWide = 64,
    bool embed = false,
  }) {
    final image = img.decodeImage(bytes);
    if (image == null) return '';
    if (embed) {
      final b64 = base64Encode(img.encodePng(image));
      return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${image.width} '
          '${image.height}" width="${image.width}" height="${image.height}">'
          '<image width="${image.width}" height="${image.height}" '
          'href="data:image/png;base64,$b64"/></svg>';
    }
    final w = math.min(cellsWide, image.width);
    final h = math.max(1, (w * image.height / image.width).round());
    final small = img.copyResize(
      image,
      width: w,
      height: h,
      interpolation: img.Interpolation.average,
    );
    String keyOf(img.Pixel p) {
      if (p.a < 128) return '';
      int q(num v) => (v.toInt() >> 5) << 5 | 16;
      return _hex((q(p.r), q(p.g), q(p.b)));
    }

    final rects = StringBuffer();
    for (var y = 0; y < h; y++) {
      var x = 0;
      while (x < w) {
        final k = keyOf(small.getPixel(x, y));
        var x2 = x + 1;
        while (x2 < w && keyOf(small.getPixel(x2, y)) == k) {
          x2++;
        }
        if (k.isNotEmpty) {
          rects.write(
            '<rect x="$x" y="$y" width="${x2 - x}" height="1" fill="$k"/>',
          );
        }
        x = x2;
      }
    }
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w $h" '
        'shape-rendering="crispEdges">$rects</svg>';
  }
}

// ---------- Unicode text styles ----------
String _mapRanges(
  String s, {
  int? upper,
  int? lower,
  int? digit,
  Map<String, String> ex = const {},
}) {
  final b = StringBuffer();
  for (final r in s.runes) {
    final ch = String.fromCharCode(r);
    if (ex.containsKey(ch)) {
      b.write(ex[ch]);
    } else if (upper != null && r >= 0x41 && r <= 0x5A) {
      b.writeCharCode(upper + r - 0x41);
    } else if (lower != null && r >= 0x61 && r <= 0x7A) {
      b.writeCharCode(lower + r - 0x61);
    } else if (digit != null && r >= 0x30 && r <= 0x39) {
      b.writeCharCode(digit + r - 0x30);
    } else {
      b.write(ch);
    }
  }
  return b.toString();
}

const _smallCapsMap = {
  'a': 'ᴀ',
  'b': 'ʙ',
  'c': 'ᴄ',
  'd': 'ᴅ',
  'e': 'ᴇ',
  'f': 'ꜰ',
  'g': 'ɢ',
  'h': 'ʜ',
  'i': 'ɪ',
  'j': 'ᴊ',
  'k': 'ᴋ',
  'l': 'ʟ',
  'm': 'ᴍ',
  'n': 'ɴ',
  'o': 'ᴏ',
  'p': 'ᴘ',
  'q': 'ǫ',
  'r': 'ʀ',
  's': 'ꜱ',
  't': 'ᴛ',
  'u': 'ᴜ',
  'v': 'ᴠ',
  'w': 'ᴡ',
  'x': 'x',
  'y': 'ʏ',
  'z': 'ᴢ',
};
const _upsideMap = {
  'a': 'ɐ',
  'b': 'q',
  'c': 'ɔ',
  'd': 'p',
  'e': 'ǝ',
  'f': 'ɟ',
  'g': 'ƃ',
  'h': 'ɥ',
  'i': 'ᴉ',
  'j': 'ɾ',
  'k': 'ʞ',
  'l': 'ʅ',
  'm': 'ɯ',
  'n': 'u',
  'o': 'o',
  'p': 'd',
  'q': 'b',
  'r': 'ɹ',
  's': 's',
  't': 'ʇ',
  'u': 'n',
  'v': 'ʌ',
  'w': 'ʍ',
  'x': 'x',
  'y': 'ʎ',
  'z': 'z',
  'A': '∀',
  'B': '𐐒',
  'C': 'Ɔ',
  'D': 'ᗡ',
  'E': 'Ǝ',
  'F': 'Ⅎ',
  'G': 'פ',
  'H': 'H',
  'I': 'I',
  'J': 'ſ',
  'K': 'ʞ',
  'L': '˥',
  'M': 'W',
  'N': 'N',
  'O': 'O',
  'P': 'Ԁ',
  'Q': 'Ό',
  'R': 'ᴚ',
  'S': 'S',
  'T': '⊥',
  'U': '∩',
  'V': 'Λ',
  'W': 'M',
  'X': 'X',
  'Y': '⅄',
  'Z': 'Z',
  '1': 'Ɩ',
  '2': 'ᄅ',
  '3': 'Ɛ',
  '4': 'ㄣ',
  '5': 'Ƽ',
  '6': '9',
  '7': 'ㄥ',
  '8': '8',
  '9': '6',
  '0': '0',
  '.': '˙',
  ',': "'",
  '?': '¿',
  '!': '¡',
  '(': ')',
  ')': '(',
  '[': ']',
  ']': '[',
  '{': '}',
  '}': '{',
  '<': '>',
  '>': '<',
  '&': '⅋',
  '_': '‾',
};

String _circled(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    if (r >= 0x41 && r <= 0x5A) {
      b.writeCharCode(0x24B6 + r - 0x41);
    } else if (r >= 0x61 && r <= 0x7A) {
      b.writeCharCode(0x24D0 + r - 0x61);
    } else if (r == 0x30) {
      b.writeCharCode(0x24EA);
    } else if (r >= 0x31 && r <= 0x39) {
      b.writeCharCode(0x2460 + r - 0x31);
    } else {
      b.writeCharCode(r);
    }
  }
  return b.toString();
}

String _combining(String s, int mark) => s.runes
    .map(
      (r) => r == 0x20 || r == 0x0A
          ? String.fromCharCode(r)
          : '${String.fromCharCode(r)}${String.fromCharCode(mark)}',
    )
    .join();

/// Named Unicode styles. `fancy` exposes all of them (>= 30).
final Map<String, String Function(String)> unicodeStyles = {
  'Bold': (s) => _mapRanges(s, upper: 0x1D400, lower: 0x1D41A, digit: 0x1D7CE),
  'Italic': (s) =>
      _mapRanges(s, upper: 0x1D434, lower: 0x1D44E, ex: const {'h': 'ℎ'}),
  'Bold Italic': (s) => _mapRanges(s, upper: 0x1D468, lower: 0x1D482),
  'Script': (s) => _mapRanges(
    s,
    upper: 0x1D49C,
    lower: 0x1D4B6,
    ex: const {
      'B': 'ℬ',
      'E': 'ℰ',
      'F': 'ℱ',
      'H': 'ℋ',
      'I': 'ℐ',
      'L': 'ℒ',
      'M': 'ℳ',
      'R': 'ℛ',
      'e': 'ℯ',
      'g': 'ℊ',
      'o': 'ℴ',
    },
  ),
  'Bold Script': (s) => _mapRanges(s, upper: 0x1D4D0, lower: 0x1D4EA),
  'Fraktur': (s) => _mapRanges(
    s,
    upper: 0x1D504,
    lower: 0x1D51E,
    ex: const {'C': 'ℭ', 'H': 'ℌ', 'I': 'ℑ', 'R': 'ℜ', 'Z': 'ℨ'},
  ),
  'Bold Fraktur': (s) => _mapRanges(s, upper: 0x1D56C, lower: 0x1D586),
  'Double-struck': (s) => _mapRanges(
    s,
    upper: 0x1D538,
    lower: 0x1D552,
    digit: 0x1D7D8,
    ex: const {
      'C': 'ℂ',
      'H': 'ℍ',
      'N': 'ℕ',
      'P': 'ℙ',
      'Q': 'ℚ',
      'R': 'ℝ',
      'Z': 'ℤ',
    },
  ),
  'Monospace': (s) =>
      _mapRanges(s, upper: 0x1D670, lower: 0x1D68A, digit: 0x1D7F6),
  'Sans': (s) => _mapRanges(s, upper: 0x1D5A0, lower: 0x1D5BA, digit: 0x1D7E2),
  'Sans Bold': (s) =>
      _mapRanges(s, upper: 0x1D5D4, lower: 0x1D5EE, digit: 0x1D7EC),
  'Sans Italic': (s) => _mapRanges(s, upper: 0x1D608, lower: 0x1D622),
  'Sans Bold Italic': (s) => _mapRanges(s, upper: 0x1D63C, lower: 0x1D656),
  'Circled': _circled,
  'Negative Circled': (s) => _mapRanges(s.toUpperCase(), upper: 0x1F150),
  'Squared': (s) => _mapRanges(s.toUpperCase(), upper: 0x1F130),
  'Negative Squared': (s) => _mapRanges(s.toUpperCase(), upper: 0x1F170),
  'Parenthesized': (s) => _mapRanges(s.toLowerCase(), lower: 0x249C),
  'Fullwidth': (s) =>
      _mapRanges(s, upper: 0xFF21, lower: 0xFF41, digit: 0xFF10),
  'Small Caps': (s) =>
      s.toLowerCase().split('').map((c) => _smallCapsMap[c] ?? c).join(),
  'Upside Down': (s) =>
      s.split('').reversed.map((c) => _upsideMap[c] ?? c).join(),
  'Strikethrough': (s) => _combining(s, 0x0336),
  'Underline': (s) => _combining(s, 0x0332),
  'Double Underline': (s) => _combining(s, 0x0333),
  'Slash': (s) => _combining(s, 0x0338),
  'Wavy': (s) => _combining(s, 0x0334),
  'Spaced': (s) => s.split('').join(' '),
  'Sparkles': (s) => '✨ $s ✨',
  'Stars': (s) => '★ $s ★',
  'Hearts': (s) => '♥ $s ♥',
  'Brackets': (s) => '',
  'Wave Decor': (s) => '〜 $s 〜',
  'Crown': (s) => '♛ $s ♛',
  'Music': (s) => '♪ $s ♪',
};

// ---------- shared widgets ----------
class _ColorField extends StatefulWidget {
  final String label;
  final Rgb value;
  final ValueChanged<Rgb> onChanged;
  const _ColorField({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  @override
  State<_ColorField> createState() => _ColorFieldState();
}

class _ColorFieldState extends State<_ColorField> {
  late final _c = TextEditingController(text: _hex(widget.value));
  static const _swatches = <Rgb>[
    (10, 132, 255),
    (48, 209, 88),
    (255, 69, 58),
    (255, 159, 10),
    (191, 90, 242),
    (255, 55, 95),
    (100, 210, 255),
    (255, 214, 10),
    (0, 0, 0),
    (255, 255, 255),
    (142, 142, 147),
    (28, 28, 30),
  ];
  @override
  void didUpdateWidget(_ColorField old) {
    super.didUpdateWidget(old);
    if (_hex(widget.value) != _c.text.toUpperCase()) {
      _c.text = _hex(widget.value);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (h, s, l) = DesignLogic.rgbToHsl(widget.value);
    return Glass(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _col(widget.value),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.black26),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _c,
                  decoration: fieldDeco(widget.label, hint: '#0A84FF'),
                  onChanged: (v) {
                    final p = ColorTools.parseHex(
                      v.trim().length == 4
                          ? '#${v.trim()[1]}${v.trim()[1]}${v.trim()[2]}${v.trim()[2]}${v.trim()[3]}${v.trim()[3]}'
                          : v,
                    );
                    if (p != null) widget.onChanged(p);
                  },
                ),
              ),
              IconButton(
                icon: const Icon(Icons.casino_outlined),
                tooltip: tr('عشوائي', 'Random'),
                onPressed: () {
                  final r = math.Random();
                  widget.onChanged((
                    r.nextInt(256),
                    r.nextInt(256),
                    r.nextInt(256),
                  ));
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final sw in _swatches)
                PressScale(
                  onTap: () => widget.onChanged(sw),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: _col(sw),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.black26),
                    ),
                  ),
                ),
            ],
          ),
          LabeledSlider(
            label: tr('درجة اللون', 'Hue'),
            value: h,
            min: 0,
            max: 360,
            format: (v) => '${v.round()}°',
            onChanged: (v) => widget.onChanged(
              DesignLogic.hslToRgb(
                v,
                math.max(s, 0.35),
                l == 0 || l == 1 ? 0.5 : l,
              ),
            ),
          ),
          LabeledSlider(
            label: tr('التشبع', 'Saturation'),
            value: s * 100,
            min: 0,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) =>
                widget.onChanged(DesignLogic.hslToRgb(h, v / 100, l)),
          ),
          LabeledSlider(
            label: tr('الإضاءة', 'Lightness'),
            value: l * 100,
            min: 0,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) =>
                widget.onChanged(DesignLogic.hslToRgb(h, s, v / 100)),
          ),
        ],
      ),
    );
  }
}

Widget _numField(
  TextEditingController c,
  String label, {
  String? hint,
  ValueChanged<String>? onChanged,
}) => TextField(
  controller: c,
  keyboardType: const TextInputType.numberWithOptions(
    decimal: true,
    signed: true,
  ),
  onChanged: onChanged,
  decoration: fieldDeco(label, hint: hint),
);

Widget _textField(
  TextEditingController c,
  String label, {
  String? hint,
  int maxLines = 1,
  ValueChanged<String>? onChanged,
}) => TextField(
  controller: c,
  maxLines: maxLines,
  onChanged: onChanged,
  decoration: fieldDeco(label, hint: hint),
);

/// CSS output with copy + share.
class _CssOut extends StatelessWidget {
  final String css;
  const _CssOut(this.css);
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('CSS'),
        OutputBox(text: css, maxLines: 16),
        _sp(10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            PrimaryButton(
              label: tr('نسخ CSS', 'Copy CSS'),
              icon: Icons.copy,
              onTap: () => copyText(context, css),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: () => shareText(css),
            ),
          ],
        ),
      ],
    );
  }
}

Widget _previewBox(Widget child, {Color? bg}) => Glass(
  radius: 18,
  padding: const EdgeInsets.all(20),
  child: Container(
    height: 190,
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      gradient: bg == null
          ? const LinearGradient(colors: [Color(0xFF0A84FF), Color(0xFF30D158)])
          : null,
    ),
    alignment: Alignment.center,
    child: child,
  ),
);

Widget _note(String en, String ar) => Padding(
  padding: const EdgeInsets.only(top: 10),
  child: Text(
    tr(ar, en),
    style: const TextStyle(fontSize: 12.5, color: Colors.grey),
  ),
);

Widget _statRow(List<(String, String)> stats) => Wrap(
  spacing: 10,
  runSpacing: 10,
  children: [
    for (final (label, value) in stats)
      Glass(
        radius: 14,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
  ],
);

Future<void> _saveOrShare(
  BuildContext context,
  Uint8List bytes,
  String name, {
  String mime = 'image/png',
}) async {
  await showModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.save_alt),
            title: Text(tr('حفظ الملف', 'Save file')),
            onTap: () {
              Navigator.pop(sheet);
              saveBytes(context, bytes, name, mimeType: mime);
            },
          ),
          ListTile(
            leading: const Icon(Icons.share),
            title: Text(tr('مشاركة', 'Share')),
            onTap: () {
              Navigator.pop(sheet);
              shareBytes(bytes, name, mimeType: mime);
            },
          ),
        ],
      ),
    ),
  );
}

// ---------- calculators ----------
class AspectRatioScreen extends StatefulWidget {
  const AspectRatioScreen({super.key});
  @override
  State<AspectRatioScreen> createState() => _AspectRatioState();
}

class _AspectRatioState extends State<AspectRatioScreen> {
  final _w = TextEditingController(text: '1920');
  final _h = TextEditingController(text: '1080');
  final _nw = TextEditingController(text: '1280');
  final _nh = TextEditingController();
  @override
  void dispose() {
    for (final c in [_w, _h, _nw, _nh]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = _num(_w.text), h = _num(_h.text);
    final (rw, rh) = DesignLogic.reducedRatio(w, h);
    final ratio = h == 0 ? 0.0 : w / h;
    final nw = _num(_nw.text), nh = _num(_nh.text);
    final outH = ratio == 0 ? 0.0 : nw / ratio;
    final outW = nh * ratio;
    return ToolScaffold(
      title: tr('حاسبة نسبة الأبعاد', 'Aspect Ratio Calculator'),
      child: ToolBody(
        children: [
          Row(
            children: [
              Expanded(
                child: _numField(
                  _w,
                  tr('العرض', 'Width'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _numField(
                  _h,
                  tr('الارتفاع', 'Height'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, pw, ph) in [
                ('16:9', 1920.0, 1080.0),
                ('4:3', 1600.0, 1200.0),
                ('1:1', 1080.0, 1080.0),
                ('9:16', 1080.0, 1920.0),
                ('21:9', 2560.0, 1080.0),
                ('3:2', 1800.0, 1200.0),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: w == pw && h == ph,
                  onSelected: (_) => setState(() {
                    _w.text = _n(pw);
                    _h.text = _n(ph);
                  }),
                ),
            ],
          ),
          _sp(),
          if (w > 0 && h > 0) ...[
            Center(
              child: Container(
                width: 240,
                height: (240 / ratio).clamp(40, 320).toDouble(),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFF0A84FF), Color(0xFF30D158)],
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Text(
                  '$rw:$rh',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            _sp(),
            _statRow([
              (tr('النسبة المختصرة', 'Reduced ratio'), '$rw:$rh'),
              (
                tr('الأقرب المعروفة', 'Nearest standard'),
                DesignLogic.nearestRatioName(w, h),
              ),
              (tr('عشري', 'Decimal'), _n(ratio)),
              (tr('بكسل', 'Megapixels'), '${_n(w * h / 1e6)} MP'),
            ]),
            _sp(),
            _title(
              tr('تغيير الحجم مع الحفاظ على النسبة', 'Resize keeping ratio'),
            ),
            Row(
              children: [
                Expanded(
                  child: _numField(
                    _nw,
                    tr('عرض جديد', 'New width'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _numField(
                    _nh,
                    tr('أو ارتفاع جديد', 'Or new height'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            _sp(),
            _statRow([
              ('${_n(nw)} × ?', '${_n(nw)} × ${_n(outH)}'),
              ('? × ${_n(nh)}', '${_n(outW)} × ${_n(nh)}'),
            ]),
            _sp(),
            _CssOut('.box {\n  aspect-ratio: $rw / $rh;\n  width: 100%;\n}'),
          ],
        ],
      ),
    );
  }
}

class DpiScreen extends StatefulWidget {
  const DpiScreen({super.key});
  @override
  State<DpiScreen> createState() => _DpiState();
}

class _DpiState extends State<DpiScreen> {
  final _pxW = TextEditingController(text: '3000');
  final _pxH = TextEditingController(text: '2000');
  final _dpi = TextEditingController(text: '300');
  final _inW = TextEditingController(text: '10');
  @override
  void dispose() {
    for (final c in [_pxW, _pxH, _dpi, _inW]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pxW = _num(_pxW.text),
        pxH = _num(_pxH.text),
        dpi = _num(_dpi.text, 300);
    final inW = dpi == 0 ? 0.0 : pxW / dpi, inH = dpi == 0 ? 0.0 : pxH / dpi;
    final wantIn = _num(_inW.text);
    final needPx = wantIn * dpi;
    String quality(double d) => d >= 300
        ? tr('ممتاز للطباعة', 'Excellent for print')
        : d >= 200
        ? tr('جيد للطباعة', 'Good for print')
        : d >= 150
        ? tr('مقبول', 'Acceptable')
        : tr('منخفض — للشاشة فقط', 'Low — screen only');
    return ToolScaffold(
      title: tr('DPI وحجم الطباعة', 'DPI & Print Size'),
      child: ToolBody(
        children: [
          Row(
            children: [
              Expanded(
                child: _numField(
                  _pxW,
                  tr('العرض (بكسل)', 'Width (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _numField(
                  _pxH,
                  tr('الارتفاع (بكسل)', 'Height (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(),
          Wrap(
            spacing: 8,
            children: [
              for (final d in [72, 96, 150, 200, 300, 600])
                ChoiceChip(
                  label: Text('$d DPI'),
                  selected: dpi == d.toDouble(),
                  onSelected: (_) => setState(() => _dpi.text = '$d'),
                ),
            ],
          ),
          _sp(),
          _numField(_dpi, 'DPI / PPI', onChanged: (_) => setState(() {})),
          _sp(),
          _statRow([
            (
              tr('حجم الطباعة (بوصة)', 'Print size (in)'),
              '${_n(inW)} × ${_n(inH)}',
            ),
            (
              tr('حجم الطباعة (سم)', 'Print size (cm)'),
              '${_n(inW * 2.54)} × ${_n(inH * 2.54)}',
            ),
            (tr('الجودة', 'Quality'), quality(dpi)),
          ]),
          _sp(),
          _title(tr('كم بكسل أحتاج؟', 'Pixels needed for a print width')),
          _numField(
            _inW,
            tr('العرض المطلوب (بوصة)', 'Wanted width (in)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _statRow([
            (tr('بكسل مطلوب', 'Pixels needed'), '${_n(needPx)} px'),
            (tr('عند 300 DPI', 'At 300 DPI'), '${_n(wantIn * 300)} px'),
            (tr('عند 150 DPI', 'At 150 DPI'), '${_n(wantIn * 150)} px'),
          ]),
          _sp(),
          _statRow([
            for (final (name, pw, ph) in [
              ('A4 @300', 2480.0, 3508.0),
              ('A5 @300', 1748.0, 2480.0),
              ('Letter @300', 2550.0, 3300.0),
              ('4×6in @300', 1200.0, 1800.0),
              ('8×10in @300', 2400.0, 3000.0),
            ])
              (name, '${_n(pw)}×${_n(ph)}'),
          ]),
        ],
      ),
    );
  }
}

/// Shared fluid-size tool (responsive font + clamp generator).
class ClampScreen extends StatefulWidget {
  final bool fontMode;
  const ClampScreen({super.key, this.fontMode = false});
  @override
  State<ClampScreen> createState() => _ClampState();
}

class _ClampState extends State<ClampScreen> {
  final _min = TextEditingController(text: '16');
  final _max = TextEditingController(text: '32');
  final _minVw = TextEditingController(text: '360');
  final _maxVw = TextEditingController(text: '1440');
  double _previewVw = 800;
  @override
  void dispose() {
    for (final c in [_min, _max, _minVw, _maxVw]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final minPx = _num(_min.text, 16), maxPx = _num(_max.text, 32);
    final minVw = _num(_minVw.text, 360), maxVw = _num(_maxVw.text, 1440);
    final css = DesignLogic.clampCss(minPx, maxPx, minVw, maxVw);
    final t = maxVw == minVw
        ? 0.0
        : ((_previewVw - minVw) / (maxVw - minVw)).clamp(0, 1).toDouble();
    final size = minPx + (maxPx - minPx) * t;
    final prop = widget.fontMode ? 'font-size' : 'width';
    return ToolScaffold(
      title: widget.fontMode
          ? tr('حاسبة الخط المتجاوب', 'Responsive Font Calculator')
          : tr('مولّد CSS clamp()', 'CSS clamp() Generator'),
      child: ToolBody(
        children: [
          Row(
            children: [
              Expanded(
                child: _numField(
                  _min,
                  tr('الأدنى (px)', 'Min size (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _numField(
                  _max,
                  tr('الأقصى (px)', 'Max size (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(),
          Row(
            children: [
              Expanded(
                child: _numField(
                  _minVw,
                  tr('عرض شاشة الأدنى', 'At viewport (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _numField(
                  _maxVw,
                  tr('عرض شاشة الأقصى', 'At viewport (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(),
          LabeledSlider(
            label: tr('معاينة عرض الشاشة', 'Preview viewport'),
            value: _previewVw,
            min: 280,
            max: 1920,
            format: (v) => '${v.round()}px → ${_n(size)}px',
            onChanged: (v) => setState(() => _previewVw = v),
          ),
          _previewBox(
            widget.fontMode
                ? Text(
                    tr('خط متجاوب سلس', 'Fluid responsive type'),
                    style: TextStyle(
                      fontSize: size,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                    textAlign: TextAlign.center,
                  )
                : Container(
                    width: size * 4,
                    height: 56,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${_n(size)}px',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
          ),
          _sp(),
          _CssOut('.fluid {\n  $prop: $css;\n}'),
        ],
      ),
    );
  }
}

class SpacingScreen extends StatefulWidget {
  const SpacingScreen({super.key});
  @override
  State<SpacingScreen> createState() => _SpacingState();
}

class _SpacingState extends State<SpacingScreen> {
  double _base = 4;
  double _root = 16;
  @override
  Widget build(BuildContext context) {
    final steps = <double>[
      0,
      0.5,
      1,
      1.5,
      2,
      3,
      4,
      5,
      6,
      8,
      10,
      12,
      16,
      20,
      24,
    ];
    final css = StringBuffer(':root {\n');
    for (final s in steps) {
      css.writeln(
        '  --space-${_n(s).replaceAll('.', '-')}: ${_n(s * _base / _root)}rem;'
        ' /* ${_n(s * _base)}px */',
      );
    }
    css.write('}');
    return ToolScaffold(
      title: tr('حاسبة المسافات', 'Spacing Calculator'),
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('الوحدة الأساسية', 'Base unit'),
            value: _base,
            min: 2,
            max: 16,
            divisions: 14,
            format: (v) => '${_n(v)}px',
            onChanged: (v) => setState(() => _base = v),
          ),
          LabeledSlider(
            label: tr('حجم خط الجذر', 'Root font size'),
            value: _root,
            min: 10,
            max: 24,
            divisions: 14,
            format: (v) => '${_n(v)}px',
            onChanged: (v) => setState(() => _root = v),
          ),
          for (final s in steps)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(width: 92, child: Text('${_n(s * _base)}px')),
                  Container(
                    width: (s * _base * 1.6).clamp(2, 220).toDouble(),
                    height: 18,
                    decoration: BoxDecoration(
                      color: kAccent,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text('${_n(s * _base / _root)}rem'),
                ],
              ),
            ),
          _sp(),
          _CssOut(css.toString()),
        ],
      ),
    );
  }
}

class TypeScaleScreen extends StatefulWidget {
  const TypeScaleScreen({super.key});
  @override
  State<TypeScaleScreen> createState() => _TypeScaleState();
}

class _TypeScaleState extends State<TypeScaleScreen> {
  double _base = 16;
  double _ratio = 1.25;
  @override
  Widget build(BuildContext context) {
    final scale = DesignLogic.typeScale(_base, _ratio);
    final css = StringBuffer(':root {\n');
    for (final (name, px) in scale) {
      css.writeln('  --text-$name: ${_n(px / 16)}rem; /* ${_n(px)}px */');
    }
    css.write('}');
    return ToolScaffold(
      title: tr('مقياس الخطوط', 'Type Scale'),
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('الحجم الأساسي', 'Base size'),
            value: _base,
            min: 12,
            max: 24,
            divisions: 24,
            format: (v) => '${_n(v)}px',
            onChanged: (v) => setState(() => _base = v),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, r) in [
                ('Minor 1.2', 1.2),
                ('Major 1.25', 1.25),
                ('Perfect 1.333', 1.333),
                ('Golden 1.618', 1.618),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _ratio == r,
                  onSelected: (_) => setState(() => _ratio = r),
                ),
            ],
          ),
          _sp(),
          for (final (name, px) in scale.reversed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  SizedBox(
                    width: 108,
                    child: Text(
                      '$name · ${_n(px)}px',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      tr('عنوان تجريبي', 'Sample heading'),
                      style: TextStyle(
                        fontSize: px.clamp(10, 54).toDouble(),
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          _sp(),
          _CssOut(css.toString()),
        ],
      ),
    );
  }
}

class Grid8Screen extends StatefulWidget {
  const Grid8Screen({super.key});
  @override
  State<Grid8Screen> createState() => _Grid8State();
}

class _Grid8State extends State<Grid8Screen> {
  final _input = TextEditingController(text: '13, 27, 42, 100, 7');
  double _grid = 8;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final values = _input.text
        .split(RegExp(r'[^0-9.\-]+'))
        .where((s) => s.isNotEmpty)
        .map((s) => double.tryParse(s) ?? 0)
        .toList();
    return ToolScaffold(
      title: tr('حاسبة شبكة 8px', '8px Grid Calculator'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('القيم (مفصولة بفواصل)', 'Values (comma separated)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          SegControl<double>(
            options: const [(4, '4pt'), (8, '8pt'), (10, '10pt')],
            value: _grid,
            onChanged: (v) => setState(() => _grid = v),
          ),
          _sp(),
          for (final v in values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Text(
                      '${_n(v)}px → ',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    Text(
                      '${_n(DesignLogic.snapToGrid(v, _grid))}px',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: kAccent,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${_n((v / _grid).floor() * _grid)} / ${_n((v / _grid).ceil() * _grid)}',
                      style: const TextStyle(color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ),
          _note(
            'Middle value is the nearest grid step; right side shows floor / ceil.',
            'القيمة الوسطى هي أقرب خطوة شبكة؛ واليمين الأرضية/السقف.',
          ),
          _sp(),
          _CssOut(
            '/* snapped to ${_n(_grid)}pt grid */\n'
            '${values.map((v) => '/* ${_n(v)}px */ ${_n(DesignLogic.snapToGrid(v, _grid))}px;').join('\n')}',
          ),
        ],
      ),
    );
  }
}

class GoldenRatioScreen extends StatefulWidget {
  const GoldenRatioScreen({super.key});
  @override
  State<GoldenRatioScreen> createState() => _GoldenState();
}

class _GoldenState extends State<GoldenRatioScreen> {
  final _total = TextEditingController(text: '1200');
  final _base = TextEditingController(text: '16');
  @override
  void dispose() {
    _total.dispose();
    _base.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const phi = 1.6180339887;
    final total = _num(_total.text, 1200);
    final big = total / phi, small = total - big;
    final base = _num(_base.text, 16);
    return ToolScaffold(
      title: tr('حاسبة النسبة الذهبية', 'Golden Ratio Calculator'),
      child: ToolBody(
        children: [
          _numField(
            _total,
            tr('العرض الكلي (px)', 'Total width (px)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Row(
            children: [
              Expanded(
                flex: 1618,
                child: Container(
                  height: 120,
                  decoration: const BoxDecoration(
                    color: kAccent,
                    borderRadius: BorderRadius.horizontal(
                      left: Radius.circular(14),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _n(big),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 18,
                    ),
                  ),
                ),
              ),
              Expanded(
                flex: 1000,
                child: Container(
                  height: 120,
                  decoration: const BoxDecoration(
                    color: kAccent2,
                    borderRadius: BorderRadius.horizontal(
                      right: Radius.circular(14),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _n(small),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 18,
                    ),
                  ),
                ),
              ),
            ],
          ),
          _sp(),
          _statRow([
            ('φ', '1.618'),
            (tr('الجزء الكبير', 'Larger part'), '${_n(big)}px'),
            (tr('الجزء الصغير', 'Smaller part'), '${_n(small)}px'),
            (
              tr('النسبة المئوية', 'Split %'),
              '${_n(big / total * 100)} / ${_n(small / total * 100)}',
            ),
          ]),
          _sp(),
          _title(tr('مقياس خطوط ذهبي', 'Golden type scale')),
          _numField(
            _base,
            tr('الحجم الأساسي (px)', 'Base size (px)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          for (var i = -2; i <= 4; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${_n(base * math.pow(phi, i).toDouble())}px — ${tr('عنوان', 'Heading')}',
                style: TextStyle(
                  fontSize: (base * math.pow(phi, i).toDouble())
                      .clamp(9, 48)
                      .toDouble(),
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          _sp(),
          _CssOut(
            '.layout {\n  display: grid;\n'
            '  grid-template-columns: ${_n(big)}px ${_n(small)}px;\n'
            '  /* or: 1.618fr 1fr */\n}',
          ),
        ],
      ),
    );
  }
}

class PxRemScreen extends StatefulWidget {
  const PxRemScreen({super.key});
  @override
  State<PxRemScreen> createState() => _PxRemState();
}

class _PxRemState extends State<PxRemScreen> {
  final _px = TextEditingController(text: '24');
  final _rem = TextEditingController(text: '1.5');
  double _root = 16;
  @override
  void dispose() {
    _px.dispose();
    _rem.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final px = _num(_px.text), rem = _num(_rem.text);
    return ToolScaffold(
      title: tr('محول px ⇄ rem/em', 'px ⇄ rem / em Converter'),
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('حجم خط الجذر', 'Root font size'),
            value: _root,
            min: 10,
            max: 24,
            divisions: 28,
            format: (v) => '${_n(v)}px',
            onChanged: (v) => setState(() => _root = v),
          ),
          Row(
            children: [
              Expanded(
                child: _numField(
                  _px,
                  'px',
                  onChanged: (v) => setState(() {
                    _rem.text = _n(_num(v) / _root);
                  }),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Icon(Icons.swap_horiz),
              ),
              Expanded(
                child: _numField(
                  _rem,
                  'rem / em',
                  onChanged: (v) => setState(() {
                    _px.text = _n(_num(v) * _root);
                  }),
                ),
              ),
            ],
          ),
          _sp(),
          _statRow([
            ('px → rem', '${_n(px)}px = ${_n(px / _root)}rem'),
            ('rem → px', '${_n(rem)}rem = ${_n(rem * _root)}px'),
            ('px → em', '${_n(px)}px = ${_n(px / _root)}em'),
            ('% of root', '${_n(px / _root * 100)}%'),
          ]),
          _sp(),
          _title(tr('جدول سريع', 'Quick table')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final v in [4, 8, 12, 14, 16, 18, 20, 24, 32, 40, 48, 64])
                Chip(label: Text('${v}px = ${_n(v / _root)}rem')),
            ],
          ),
          _sp(),
          _CssOut('font-size: ${_n(px / _root)}rem; /* ${_n(px)}px */'),
        ],
      ),
    );
  }
}

class ViewportScreen extends StatefulWidget {
  const ViewportScreen({super.key});
  @override
  State<ViewportScreen> createState() => _ViewportState();
}

class _ViewportState extends State<ViewportScreen> {
  final _vw = TextEditingController(text: '390');
  final _vh = TextEditingController(text: '844');
  final _val = TextEditingController(text: '50');
  String _unit = 'vw';
  @override
  void dispose() {
    for (final c in [_vw, _vh, _val]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vw = _num(_vw.text, 390),
        vh = _num(_vh.text, 844),
        val = _num(_val.text);
    double base(String u) => switch (u) {
      'vw' => vw,
      'vh' => vh,
      'vmin' => math.min(vw, vh),
      _ => math.max(vw, vh),
    };
    final px = val / 100 * base(_unit);
    return ToolScaffold(
      title: tr('حاسبة وحدات الشاشة', 'Viewport Unit Calculator'),
      child: ToolBody(
        children: [
          Row(
            children: [
              Expanded(
                child: _numField(
                  _vw,
                  tr('عرض الشاشة (px)', 'Viewport width (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _numField(
                  _vh,
                  tr('ارتفاع الشاشة (px)', 'Viewport height (px)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, w, h) in [
                ('iPhone 390×844', 390.0, 844.0),
                ('Android 412×915', 412.0, 915.0),
                ('Tablet 820×1180', 820.0, 1180.0),
                ('Desktop 1440×900', 1440.0, 900.0),
                ('Full HD 1920×1080', 1920.0, 1080.0),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: vw == w && vh == h,
                  onSelected: (_) => setState(() {
                    _vw.text = _n(w);
                    _vh.text = _n(h);
                  }),
                ),
            ],
          ),
          _sp(),
          Row(
            children: [
              Expanded(
                child: _numField(
                  _val,
                  tr('القيمة', 'Value'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SegControl<String>(
                  options: const [
                    ('vw', 'vw'),
                    ('vh', 'vh'),
                    ('vmin', 'vmin'),
                    ('vmax', 'vmax'),
                  ],
                  value: _unit,
                  onChanged: (v) => setState(() => _unit = v),
                ),
              ),
            ],
          ),
          _sp(),
          _statRow([
            ('${_n(val)}$_unit', '${_n(px)}px'),
            ('1vw', '${_n(vw / 100)}px'),
            ('1vh', '${_n(vh / 100)}px'),
            ('100vmin', '${_n(math.min(vw, vh))}px'),
            ('100vmax', '${_n(math.max(vw, vh))}px'),
          ]),
          _sp(),
          _CssOut(
            '.hero {\n  width: ${_n(val)}$_unit; /* ${_n(px)}px on ${_n(vw)}×${_n(vh)} */\n'
            '  min-height: 100dvh;\n}',
          ),
          _note(
            'dvh/svh/lvh handle mobile browser chrome; plain vh can jump when the URL bar hides.',
            'وحدات dvh/svh/lvh تتعامل مع شريط متصفح الجوال؛ vh العادية قد تقفز.',
          ),
        ],
      ),
    );
  }
}

// ---------- CSS generators ----------
class BorderRadiusScreen extends StatefulWidget {
  const BorderRadiusScreen({super.key});
  @override
  State<BorderRadiusScreen> createState() => _BorderRadiusState();
}

class _BorderRadiusState extends State<BorderRadiusScreen> {
  double _tl = 24, _trr = 24, _br = 24, _bl = 24;
  bool _link = true, _percent = false;
  Rgb _color = (10, 132, 255);
  @override
  Widget build(BuildContext context) {
    final u = _percent ? '%' : 'px';
    final css =
        'border-radius: ${_n(_tl)}$u ${_n(_trr)}$u ${_n(_br)}$u ${_n(_bl)}$u;';
    Radius r(double v) => Radius.circular(_percent ? v * 2.2 : v);
    Widget slider(String label, double v, ValueChanged<double> f) =>
        LabeledSlider(
          label: label,
          value: v,
          min: 0,
          max: _percent ? 100 : 160,
          format: (x) => '${x.round()}$u',
          onChanged: (x) => setState(() {
            if (_link) {
              _tl = _trr = _br = _bl = x;
            } else {
              f(x);
            }
          }),
        );
    return ToolScaffold(
      title: tr('انحناء الحواف', 'Border Radius'),
      child: ToolBody(
        children: [
          _previewBox(
            Container(
              width: 220,
              height: 140,
              decoration: BoxDecoration(
                color: _col(_color),
                borderRadius: BorderRadius.only(
                  topLeft: r(_tl),
                  topRight: r(_trr),
                  bottomRight: r(_br),
                  bottomLeft: r(_bl),
                ),
              ),
            ),
            bg: const Color(0xFF1C1C1E),
          ),
          _sp(),
          Row(
            children: [
              Expanded(child: Text(tr('ربط الزوايا', 'Link corners'))),
              Switch(value: _link, onChanged: (v) => setState(() => _link = v)),
              const SizedBox(width: 8),
              SegControl<bool>(
                options: const [(false, 'px'), (true, '%')],
                value: _percent,
                onChanged: (v) => setState(() => _percent = v),
              ),
            ],
          ),
          slider(tr('أعلى اليسار', 'Top-left'), _tl, (v) => _tl = v),
          slider(tr('أعلى اليمين', 'Top-right'), _trr, (v) => _trr = v),
          slider(tr('أسفل اليمين', 'Bottom-right'), _br, (v) => _br = v),
          slider(tr('أسفل اليسار', 'Bottom-left'), _bl, (v) => _bl = v),
          _ColorField(
            label: tr('لون المعاينة', 'Preview colour'),
            value: _color,
            onChanged: (c) => setState(() => _color = c),
          ),
          _sp(),
          _CssOut('.card {\n  $css\n}'),
        ],
      ),
    );
  }
}

class BlobScreen extends StatefulWidget {
  const BlobScreen({super.key});
  @override
  State<BlobScreen> createState() => _BlobState();
}

class _BlobState extends State<BlobScreen> {
  List<double> _v = [62, 38, 46, 54, 60, 45, 55, 40];
  Rgb _a = (191, 90, 242), _b = (10, 132, 255);
  bool _animate = true;
  String get _radius =>
      '${_v.sublist(0, 4).map((e) => '${e.round()}%').join(' ')} / '
      '${_v.sublist(4).map((e) => '${e.round()}%').join(' ')}';
  @override
  Widget build(BuildContext context) {
    final css =
        '.blob {\n  width: 320px;\n  height: 320px;\n'
        '  background: linear-gradient(135deg, ${_hex(_a)}, ${_hex(_b)});\n'
        '  border-radius: $_radius;\n'
        '${_animate ? '  animation: morph 8s ease-in-out infinite;\n}\n@keyframes morph {\n'
                  '  0%, 100% { border-radius: $_radius; }\n'
                  '  50% { border-radius: 40% 60% 55% 45% / 55% 40% 60% 45%; }\n}' : '}'}';
    return ToolScaffold(
      title: tr('مولّد أشكال Blob', 'CSS Blob Generator'),
      child: ToolBody(
        children: [
          _previewBox(
            AnimatedContainer(
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeOutBack,
              width: 170,
              height: 170,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [_col(_a), _col(_b)]),
                borderRadius: BorderRadius.only(
                  topLeft: Radius.elliptical(_v[0] * 1.7, _v[4] * 1.7),
                  topRight: Radius.elliptical(_v[1] * 1.7, _v[5] * 1.7),
                  bottomRight: Radius.elliptical(_v[2] * 1.7, _v[6] * 1.7),
                  bottomLeft: Radius.elliptical(_v[3] * 1.7, _v[7] * 1.7),
                ),
              ),
            ),
            bg: const Color(0xFF1C1C1E),
          ),
          _sp(),
          Wrap(
            spacing: 10,
            children: [
              PrimaryButton(
                label: tr('شكل عشوائي', 'Random blob'),
                icon: Icons.casino,
                onTap: () => setState(() {
                  final r = math.Random();
                  _v = [
                    for (var i = 0; i < 8; i++) 25 + r.nextInt(55).toDouble(),
                  ];
                }),
              ),
              GhostButton(
                label: _animate
                    ? tr('إيقاف الحركة', 'Animation on')
                    : tr('تشغيل الحركة', 'Animation off'),
                icon: Icons.animation,
                onTap: () => setState(() => _animate = !_animate),
              ),
            ],
          ),
          _sp(),
          for (var i = 0; i < 8; i++)
            LabeledSlider(
              label: '${tr('نقطة', 'Point')} ${i + 1}',
              value: _v[i],
              min: 5,
              max: 95,
              format: (x) => '${x.round()}%',
              onChanged: (x) => setState(() => _v[i] = x),
            ),
          _ColorField(
            label: tr('لون البداية', 'Gradient start'),
            value: _a,
            onChanged: (c) => setState(() => _a = c),
          ),
          _sp(),
          _ColorField(
            label: tr('لون النهاية', 'Gradient end'),
            value: _b,
            onChanged: (c) => setState(() => _b = c),
          ),
          _sp(),
          _CssOut(css),
        ],
      ),
    );
  }
}

class ButtonGenScreen extends StatefulWidget {
  const ButtonGenScreen({super.key});
  @override
  State<ButtonGenScreen> createState() => _ButtonGenState();
}

class _ButtonGenState extends State<ButtonGenScreen> {
  Rgb _bg = (10, 132, 255), _fg = (255, 255, 255), _bg2 = (191, 90, 242);
  double _radius = 14, _padY = 14, _padX = 28, _font = 16, _shadow = 12;
  bool _gradient = false, _outline = false;
  final _label = TextEditingController(text: 'Get started');
  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bgCss = _outline
        ? 'transparent'
        : _gradient
        ? 'linear-gradient(135deg, ${_hex(_bg)}, ${_hex(_bg2)})'
        : _hex(_bg);
    final css =
        '.btn {\n'
        '  display: inline-block;\n'
        '  padding: ${_n(_padY)}px ${_n(_padX)}px;\n'
        '  background: $bgCss;\n'
        '  color: ${_hex(_outline ? _bg : _fg)};\n'
        '  font-size: ${_n(_font)}px;\n  font-weight: 600;\n'
        '  border: ${_outline ? '2px solid ${_hex(_bg)}' : 'none'};\n'
        '  border-radius: ${_n(_radius)}px;\n'
        '  box-shadow: 0 ${_n(_shadow / 2)}px ${_n(_shadow)}px ${_hex(_bg)}55;\n'
        '  cursor: pointer;\n  transition: transform .18s ease, box-shadow .18s ease;\n}\n'
        '.btn:hover {\n  transform: translateY(-2px);\n'
        '  box-shadow: 0 ${_n(_shadow * 0.75)}px ${_n(_shadow * 1.6)}px ${_hex(_bg)}66;\n}\n'
        '.btn:active { transform: scale(0.97); }';
    return ToolScaffold(
      title: tr('مولّد أزرار CSS', 'CSS Button Generator'),
      child: ToolBody(
        children: [
          _previewBox(
            PressScale(
              onTap: () => snack(context, tr('زر يعمل!', 'Button works!')),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: _padX,
                  vertical: _padY,
                ),
                decoration: BoxDecoration(
                  color: _outline
                      ? Colors.transparent
                      : (_gradient ? null : _col(_bg)),
                  gradient: !_outline && _gradient
                      ? LinearGradient(colors: [_col(_bg), _col(_bg2)])
                      : null,
                  borderRadius: BorderRadius.circular(_radius),
                  border: _outline
                      ? Border.all(color: _col(_bg), width: 2)
                      : null,
                  boxShadow: [
                    BoxShadow(
                      color: _col(_bg, 0.35),
                      offset: Offset(0, _shadow / 2),
                      blurRadius: _shadow,
                    ),
                  ],
                ),
                child: Text(
                  _label.text.isEmpty ? 'Button' : _label.text,
                  style: TextStyle(
                    color: _col(_outline ? _bg : _fg),
                    fontSize: _font,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            bg: const Color(0xFFF2F2F7),
          ),
          _sp(),
          _textField(
            _label,
            tr('نص الزر', 'Button label'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Row(
            children: [
              Expanded(child: Text(tr('تدرّج لوني', 'Gradient'))),
              Switch(
                value: _gradient,
                onChanged: (v) => setState(() => _gradient = v),
              ),
              Expanded(child: Text(tr('إطار فقط', 'Outline'))),
              Switch(
                value: _outline,
                onChanged: (v) => setState(() => _outline = v),
              ),
            ],
          ),
          for (final (label, v, mn, mx, f)
              in <(String, double, double, double, ValueChanged<double>)>[
                (
                  tr('انحناء الحواف', 'Radius'),
                  _radius,
                  0,
                  40,
                  (x) => _radius = x,
                ),
                (
                  tr('حشوة عمودية', 'Padding Y'),
                  _padY,
                  4,
                  32,
                  (x) => _padY = x,
                ),
                (tr('حشوة أفقية', 'Padding X'), _padX, 8, 64, (x) => _padX = x),
                (tr('حجم الخط', 'Font size'), _font, 11, 28, (x) => _font = x),
                (tr('الظل', 'Shadow'), _shadow, 0, 40, (x) => _shadow = x),
              ])
            LabeledSlider(
              label: label,
              value: v,
              min: mn,
              max: mx,
              format: (x) => '${x.round()}px',
              onChanged: (x) => setState(() => f(x)),
            ),
          _ColorField(
            label: tr('لون الخلفية', 'Background'),
            value: _bg,
            onChanged: (c) => setState(() => _bg = c),
          ),
          _sp(),
          if (_gradient) ...[
            _ColorField(
              label: tr('لون التدرج الثاني', 'Gradient end'),
              value: _bg2,
              onChanged: (c) => setState(() => _bg2 = c),
            ),
            _sp(),
          ],
          _ColorField(
            label: tr('لون النص', 'Text colour'),
            value: _fg,
            onChanged: (c) => setState(() => _fg = c),
          ),
          _sp(),
          _CssOut(css),
        ],
      ),
    );
  }
}

class NoiseScreen extends StatefulWidget {
  const NoiseScreen({super.key});
  @override
  State<NoiseScreen> createState() => _NoiseState();
}

class _NoiseState extends State<NoiseScreen> {
  double _freq = 0.8, _opacity = 0.35;
  int _seed = 7;
  Rgb _bg = (28, 28, 30);
  @override
  Widget build(BuildContext context) {
    final svg =
        "<svg xmlns='http://www.w3.org/2000/svg' width='200' height='200'>"
        "<filter id='n'><feTurbulence type='fractalNoise' "
        "baseFrequency='${_n(_freq)}' numOctaves='3' seed='$_seed' stitchTiles='stitch'/>"
        "<feColorMatrix type='saturate' values='0'/></filter>"
        "<rect width='100%' height='100%' filter='url(%23n)' opacity='${_n(_opacity)}'/></svg>";
    final uri = Uri.encodeComponent(svg).replaceAll('%20', ' ');
    final css =
        '.noise {\n  background-color: ${_hex(_bg)};\n'
        '  background-image: url("data:image/svg+xml,$uri");\n}';
    return ToolScaffold(
      title: tr('مولّد ضوضاء CSS', 'CSS Noise Generator'),
      child: ToolBody(
        children: [
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(6),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: CustomPaint(
                size: const Size(double.infinity, 190),
                painter: _NoisePainter(_bg, _freq, _opacity, _seed),
              ),
            ),
          ),
          _sp(),
          LabeledSlider(
            label: tr('خشونة الحبيبات', 'Grain frequency'),
            value: _freq,
            min: 0.1,
            max: 1.6,
            format: (v) => _n(v),
            onChanged: (v) => setState(() => _freq = v),
          ),
          LabeledSlider(
            label: tr('الشفافية', 'Opacity'),
            value: _opacity * 100,
            min: 2,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() => _opacity = v / 100),
          ),
          PrimaryButton(
            label: tr('بذرة عشوائية', 'Random seed'),
            icon: Icons.casino,
            onTap: () => setState(() => _seed = math.Random().nextInt(999)),
          ),
          _sp(),
          _ColorField(
            label: tr('لون الخلفية', 'Background'),
            value: _bg,
            onChanged: (c) => setState(() => _bg = c),
          ),
          _sp(),
          _CssOut(css),
          _note(
            'Inline SVG feTurbulence — no image file needed; tiles seamlessly.',
            'ضوضاء SVG مضمّنة — بدون ملف صورة وتتكرر بسلاسة.',
          ),
        ],
      ),
    );
  }
}

class _NoisePainter extends CustomPainter {
  final Rgb bg;
  final double freq, opacity;
  final int seed;
  const _NoisePainter(this.bg, this.freq, this.opacity, this.seed);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _col(bg));
    final rnd = math.Random(seed);
    final cell = (6 - freq * 3).clamp(1.2, 6).toDouble();
    final paint = Paint();
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = 0.0; x < size.width; x += cell) {
        final v = rnd.nextInt(256);
        paint.color = Color.fromRGBO(v, v, v, opacity);
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_NoisePainter old) =>
      old.bg != bg ||
      old.freq != freq ||
      old.opacity != opacity ||
      old.seed != seed;
}

class GlassGenScreen extends StatefulWidget {
  const GlassGenScreen({super.key});
  @override
  State<GlassGenScreen> createState() => _GlassGenState();
}

class _GlassGenState extends State<GlassGenScreen> {
  double _blur = 16, _alpha = 0.18, _radius = 20, _border = 0.35;
  Rgb _tint = (255, 255, 255);
  @override
  Widget build(BuildContext context) {
    final rgba = 'rgba(${_tint.$1}, ${_tint.$2}, ${_tint.$3}, ${_n(_alpha)})';
    final css =
        '.glass {\n  background: $rgba;\n'
        '  backdrop-filter: blur(${_n(_blur)}px) saturate(160%);\n'
        '  -webkit-backdrop-filter: blur(${_n(_blur)}px) saturate(160%);\n'
        '  border: 1px solid rgba(255, 255, 255, ${_n(_border)});\n'
        '  border-radius: ${_n(_radius)}px;\n'
        '  box-shadow: 0 8px 32px rgba(0, 0, 0, 0.18);\n}\n'
        '@supports not (backdrop-filter: blur(1px)) {\n'
        '  .glass { background: rgba(${_tint.$1}, ${_tint.$2}, ${_tint.$3}, 0.92); }\n}';
    return ToolScaffold(
      title: tr('مولّد الزجاجية', 'Glassmorphism Generator'),
      child: ToolBody(
        children: [
          _previewBox(
            ClipRRect(
              borderRadius: BorderRadius.circular(_radius),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: _blur, sigmaY: _blur),
                child: Container(
                  width: 230,
                  height: 120,
                  decoration: BoxDecoration(
                    color: _col(_tint, _alpha),
                    borderRadius: BorderRadius.circular(_radius),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: _border),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: const Text(
                    'Glass card',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
          _sp(),
          for (final (label, v, mn, mx, fmt, f)
              in <
                (
                  String,
                  double,
                  double,
                  double,
                  String Function(double),
                  ValueChanged<double>,
                )
              >[
                (
                  tr('الضبابية', 'Blur'),
                  _blur,
                  0,
                  40,
                  (x) => '${x.round()}px',
                  (x) => _blur = x,
                ),
                (
                  tr('شفافية اللون', 'Tint alpha'),
                  _alpha * 100,
                  2,
                  80,
                  (x) => '${x.round()}%',
                  (x) => _alpha = x / 100,
                ),
                (
                  tr('انحناء الحواف', 'Radius'),
                  _radius,
                  0,
                  48,
                  (x) => '${x.round()}px',
                  (x) => _radius = x,
                ),
                (
                  tr('شفافية الإطار', 'Border alpha'),
                  _border * 100,
                  0,
                  100,
                  (x) => '${x.round()}%',
                  (x) => _border = x / 100,
                ),
              ])
            LabeledSlider(
              label: label,
              value: v,
              min: mn,
              max: mx,
              format: fmt,
              onChanged: (x) => setState(() => f(x)),
            ),
          _ColorField(
            label: tr('لون الزجاج', 'Tint'),
            value: _tint,
            onChanged: (c) => setState(() => _tint = c),
          ),
          _sp(),
          _CssOut(css),
        ],
      ),
    );
  }
}

class NeoBrutalScreen extends StatefulWidget {
  const NeoBrutalScreen({super.key});
  @override
  State<NeoBrutalScreen> createState() => _NeoBrutalState();
}

class _NeoBrutalState extends State<NeoBrutalScreen> {
  Rgb _bg = (255, 214, 10), _ink = (0, 0, 0);
  double _border = 3, _shadow = 8, _radius = 0;
  @override
  Widget build(BuildContext context) {
    final css =
        '.brutal {\n  background: ${_hex(_bg)};\n  color: ${_hex(_ink)};\n'
        '  border: ${_n(_border)}px solid ${_hex(_ink)};\n'
        '  border-radius: ${_n(_radius)}px;\n'
        '  box-shadow: ${_n(_shadow)}px ${_n(_shadow)}px 0 ${_hex(_ink)};\n'
        '  padding: 16px 24px;\n  font-weight: 800;\n'
        '  transition: transform .12s ease, box-shadow .12s ease;\n}\n'
        '.brutal:hover {\n  transform: translate(-2px, -2px);\n'
        '  box-shadow: ${_n(_shadow + 2)}px ${_n(_shadow + 2)}px 0 ${_hex(_ink)};\n}\n'
        '.brutal:active {\n  transform: translate(${_n(_shadow)}px, ${_n(_shadow)}px);\n'
        '  box-shadow: 0 0 0 ${_hex(_ink)};\n}';
    return ToolScaffold(
      title: tr('مولّد النيو-بروتاليزم', 'Neo-Brutalism Generator'),
      child: ToolBody(
        children: [
          _previewBox(
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 18),
              decoration: BoxDecoration(
                color: _col(_bg),
                borderRadius: BorderRadius.circular(_radius),
                border: Border.all(color: _col(_ink), width: _border),
                boxShadow: [
                  BoxShadow(
                    color: _col(_ink),
                    offset: Offset(_shadow, _shadow),
                  ),
                ],
              ),
              child: Text(
                'BRUTAL',
                style: TextStyle(
                  color: _col(_ink),
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            bg: const Color(0xFFF6F1E7),
          ),
          _sp(),
          for (final (label, v, mn, mx, f)
              in <(String, double, double, double, ValueChanged<double>)>[
                (
                  tr('سمك الإطار', 'Border width'),
                  _border,
                  1,
                  8,
                  (x) => _border = x,
                ),
                (
                  tr('إزاحة الظل الصلب', 'Hard shadow offset'),
                  _shadow,
                  0,
                  24,
                  (x) => _shadow = x,
                ),
                (
                  tr('انحناء الحواف', 'Radius'),
                  _radius,
                  0,
                  32,
                  (x) => _radius = x,
                ),
              ])
            LabeledSlider(
              label: label,
              value: v,
              min: mn,
              max: mx,
              format: (x) => '${x.round()}px',
              onChanged: (x) => setState(() => f(x)),
            ),
          Wrap(
            spacing: 8,
            children: [
              for (final c in <Rgb>[
                (255, 214, 10),
                (255, 105, 180),
                (0, 229, 255),
                (124, 255, 107),
                (255, 140, 0),
                (200, 170, 255),
              ])
                PressScale(
                  onTap: () => setState(() => _bg = c),
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: _col(c),
                      border: Border.all(color: Colors.black, width: 2),
                    ),
                  ),
                ),
            ],
          ),
          _sp(),
          _ColorField(
            label: tr('لون الخلفية', 'Background'),
            value: _bg,
            onChanged: (c) => setState(() => _bg = c),
          ),
          _sp(),
          _ColorField(
            label: tr('لون الحبر', 'Ink'),
            value: _ink,
            onChanged: (c) => setState(() => _ink = c),
          ),
          _sp(),
          _CssOut(css),
        ],
      ),
    );
  }
}

class NeumorphScreen extends StatefulWidget {
  const NeumorphScreen({super.key});
  @override
  State<NeumorphScreen> createState() => _NeumorphState();
}

class _NeumorphState extends State<NeumorphScreen> {
  Rgb _base = (224, 229, 236);
  double _distance = 12, _blur = 24, _radius = 24, _intensity = 0.55;
  bool _inset = false;
  Rgb _shade(double f) {
    final (h, s, l) = DesignLogic.rgbToHsl(_base);
    return DesignLogic.hslToRgb(h, s, (l + f).clamp(0, 1).toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final dark = _shade(-0.16 * _intensity - 0.04);
    final light = _shade(0.14 * _intensity + 0.04);
    final insetCss = _inset ? 'inset ' : '';
    final css =
        '.soft {\n  background: ${_hex(_base)};\n'
        '  border-radius: ${_n(_radius)}px;\n'
        '  box-shadow: $insetCss${_n(_distance)}px ${_n(_distance)}px ${_n(_blur)}px ${_hex(dark)},\n'
        '              $insetCss-${_n(_distance)}px -${_n(_distance)}px ${_n(_blur)}px ${_hex(light)};\n}';
    return ToolScaffold(
      title: tr('مولّد النيومورفيزم', 'Neumorphism Generator'),
      child: ToolBody(
        children: [
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(6),
            child: Container(
              height: 200,
              decoration: BoxDecoration(
                color: _col(_base),
                borderRadius: BorderRadius.circular(14),
              ),
              alignment: Alignment.center,
              child: Container(
                width: 190,
                height: 120,
                decoration: BoxDecoration(
                  color: _col(_base),
                  borderRadius: BorderRadius.circular(_radius),
                  boxShadow: _inset
                      ? const []
                      : [
                          BoxShadow(
                            color: _col(dark),
                            offset: Offset(_distance, _distance),
                            blurRadius: _blur,
                          ),
                          BoxShadow(
                            color: _col(light),
                            offset: Offset(-_distance, -_distance),
                            blurRadius: _blur,
                          ),
                        ],
                  border: _inset
                      ? Border.all(color: _col(dark), width: 2)
                      : null,
                ),
                alignment: Alignment.center,
                child: Text(
                  _inset ? 'Pressed' : 'Soft UI',
                  style: TextStyle(
                    color: _col(_shade(-0.45)),
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
          _sp(),
          Row(
            children: [
              Expanded(
                child: Text(tr('مضغوط للداخل (inset)', 'Inset / pressed')),
              ),
              Switch(
                value: _inset,
                onChanged: (v) => setState(() => _inset = v),
              ),
            ],
          ),
          for (final (label, v, mn, mx, fmt, f)
              in <
                (
                  String,
                  double,
                  double,
                  double,
                  String Function(double),
                  ValueChanged<double>,
                )
              >[
                (
                  tr('المسافة', 'Distance'),
                  _distance,
                  2,
                  32,
                  (x) => '${x.round()}px',
                  (x) => _distance = x,
                ),
                (
                  tr('الضبابية', 'Blur'),
                  _blur,
                  4,
                  64,
                  (x) => '${x.round()}px',
                  (x) => _blur = x,
                ),
                (
                  tr('انحناء الحواف', 'Radius'),
                  _radius,
                  0,
                  60,
                  (x) => '${x.round()}px',
                  (x) => _radius = x,
                ),
                (
                  tr('الشدة', 'Intensity'),
                  _intensity * 100,
                  5,
                  100,
                  (x) => '${x.round()}%',
                  (x) => _intensity = x / 100,
                ),
              ])
            LabeledSlider(
              label: label,
              value: v,
              min: mn,
              max: mx,
              format: fmt,
              onChanged: (x) => setState(() => f(x)),
            ),
          _ColorField(
            label: tr('اللون الأساسي', 'Base colour'),
            value: _base,
            onChanged: (c) => setState(() => _base = c),
          ),
          _sp(),
          _CssOut(css),
          _note(
            'Preview approximates inset with an inner border; the CSS uses true inset shadows.',
            'المعاينة تقرّب inset بإطار داخلي؛ CSS يستخدم ظلال inset حقيقية.',
          ),
        ],
      ),
    );
  }
}

class ShadowScreen extends StatefulWidget {
  final bool textMode;
  const ShadowScreen({super.key, this.textMode = false});
  @override
  State<ShadowScreen> createState() => _ShadowState();
}

class _ShadowState extends State<ShadowScreen> {
  double _x = 0, _y = 12, _blur = 24, _spread = -6, _alpha = 0.28;
  int _layers = 1;
  bool _inset = false, _threeD = false;
  Rgb _color = (0, 0, 0);
  final _text = TextEditingController(text: 'Shadow');
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  List<(double, double, double, double)> get _layerList {
    if (_threeD && widget.textMode) {
      return [
        for (var i = 1; i <= 8; i++) (i.toDouble(), i.toDouble(), 0.0, 0.0),
      ];
    }
    return [
      for (var i = 1; i <= _layers; i++)
        (
          _x * i / _layers,
          _y * i / _layers,
          _blur * i / _layers,
          _spread * i / _layers,
        ),
    ];
  }

  String get _cssValue => _layerList
      .map(
        (l) => widget.textMode
            ? '${_n(l.$1)}px ${_n(l.$2)}px ${_n(l.$3)}px rgba(${_color.$1}, ${_color.$2}, ${_color.$3}, ${_n(_alpha)})'
            : '${_inset ? 'inset ' : ''}${_n(l.$1)}px ${_n(l.$2)}px ${_n(l.$3)}px ${_n(l.$4)}px rgba(${_color.$1}, ${_color.$2}, ${_color.$3}, ${_n(_alpha)})',
      )
      .join(',\n    ');

  @override
  Widget build(BuildContext context) {
    final shadows = [
      for (final l in _layerList)
        Shadow(
          color: _col(_color, _alpha),
          offset: Offset(l.$1, l.$2),
          blurRadius: l.$3,
        ),
    ];
    return ToolScaffold(
      title: widget.textMode
          ? tr('مولّد ظل النص', 'Text Shadow Generator')
          : tr('مولّد الظلال', 'Shadow Generator'),
      child: ToolBody(
        children: [
          _previewBox(
            widget.textMode
                ? Text(
                    _text.text.isEmpty ? 'Shadow' : _text.text,
                    style: TextStyle(
                      fontSize: 44,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                      shadows: shadows,
                    ),
                  )
                : Container(
                    width: 200,
                    height: 120,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [
                        for (final l in _layerList)
                          BoxShadow(
                            color: _col(_color, _alpha),
                            offset: Offset(l.$1, l.$2),
                            blurRadius: l.$3,
                            spreadRadius: l.$4,
                          ),
                      ],
                    ),
                    alignment: Alignment.center,
                    child: const Text(
                      'Card',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
            bg: widget.textMode ? null : const Color(0xFFF2F2F7),
          ),
          _sp(),
          if (widget.textMode) ...[
            _textField(
              _text,
              tr('النص', 'Text'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(),
            Row(
              children: [
                Expanded(
                  child: Text(tr('تأثير ثلاثي الأبعاد', '3D stacked effect')),
                ),
                Switch(
                  value: _threeD,
                  onChanged: (v) => setState(() => _threeD = v),
                ),
              ],
            ),
          ] else
            Row(
              children: [
                Expanded(child: Text('Inset')),
                Switch(
                  value: _inset,
                  onChanged: (v) => setState(() => _inset = v),
                ),
              ],
            ),
          for (final (label, v, mn, mx, fmt, f)
              in <
                (
                  String,
                  double,
                  double,
                  double,
                  String Function(double),
                  ValueChanged<double>,
                )
              >[
                (
                  tr('إزاحة أفقية', 'Offset X'),
                  _x,
                  -60,
                  60,
                  (x) => '${x.round()}px',
                  (x) => _x = x,
                ),
                (
                  tr('إزاحة عمودية', 'Offset Y'),
                  _y,
                  -60,
                  60,
                  (x) => '${x.round()}px',
                  (x) => _y = x,
                ),
                (
                  tr('الضبابية', 'Blur'),
                  _blur,
                  0,
                  90,
                  (x) => '${x.round()}px',
                  (x) => _blur = x,
                ),
                if (!widget.textMode)
                  (
                    tr('الانتشار', 'Spread'),
                    _spread,
                    -40,
                    40,
                    (x) => '${x.round()}px',
                    (x) => _spread = x,
                  ),
                (
                  tr('الشفافية', 'Opacity'),
                  _alpha * 100,
                  2,
                  100,
                  (x) => '${x.round()}%',
                  (x) => _alpha = x / 100,
                ),
                (
                  tr('عدد الطبقات', 'Layers'),
                  _layers.toDouble(),
                  1,
                  6,
                  (x) => '${x.round()}',
                  (x) => _layers = x.round(),
                ),
              ])
            LabeledSlider(
              label: label,
              value: v,
              min: mn,
              max: mx,
              format: fmt,
              onChanged: (x) => setState(() => f(x)),
            ),
          _ColorField(
            label: tr('لون الظل', 'Shadow colour'),
            value: _color,
            onChanged: (c) => setState(() => _color = c),
          ),
          _sp(),
          _CssOut(
            '.${widget.textMode ? 'title' : 'card'} {\n'
            '  ${widget.textMode ? 'text-shadow' : 'box-shadow'}: $_cssValue;\n}',
          ),
        ],
      ),
    );
  }
}

// ---------- palette / contrast / fonts ----------
class PaletteScreen extends StatefulWidget {
  const PaletteScreen({super.key});
  @override
  State<PaletteScreen> createState() => _PaletteState();
}

class _PaletteState extends State<PaletteScreen> {
  Rgb _base = (10, 132, 255);
  List<Rgb> _extracted = const [];
  String? _fileName;

  Widget _swatch(Rgb c, {double h = 64}) => PressScale(
    onTap: () => copyText(context, _hex(c)),
    child: Container(
      height: h,
      decoration: BoxDecoration(
        color: _col(c),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black12),
      ),
      alignment: Alignment.bottomCenter,
      padding: const EdgeInsets.only(bottom: 5),
      child: Text(
        _hex(c),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color:
              DesignLogic.contrastRatio(c, (255, 255, 255)) >
                  DesignLogic.contrastRatio(c, (0, 0, 0))
              ? Colors.white
              : Colors.black,
        ),
      ),
    ),
  );

  Widget _row(String name, List<Rgb> colors) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _title(name)),
            IconButton(
              icon: const Icon(Icons.copy_all, size: 19),
              tooltip: tr('نسخ الكل', 'Copy all'),
              onPressed: () => copyText(context, colors.map(_hex).join(', ')),
            ),
          ],
        ),
        Row(
          children: [
            for (final c in colors) ...[
              Expanded(child: _swatch(c)),
              const SizedBox(width: 6),
            ],
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final harmonies = DesignLogic.harmonies(_base);
    final cssVars = StringBuffer(':root {\n');
    final scale = harmonies['Scale 50–950']!;
    const stops = [50, 100, 200, 300, 400, 500, 600, 700, 800, 900, 950];
    for (var i = 0; i < stops.length; i++) {
      cssVars.writeln('  --brand-${stops[i]}: ${_hex(scale[i])};');
    }
    cssVars.write('}');
    return ToolScaffold(
      title: tr('مولّد لوحات الألوان', 'Palette Generator'),
      child: ToolBody(
        children: [
          _ColorField(
            label: tr('اللون الأساسي', 'Base colour'),
            value: _base,
            onChanged: (c) => setState(() => _base = c),
          ),
          _sp(),
          for (final e in harmonies.entries) _row(e.key, e.value),
          _title(tr('استخراج من صورة', 'Extract from image')),
          PickFileCard(
            label: tr('اختر صورة', 'Pick an image'),
            fileName: _fileName,
            onPick: () async {
              final f = await pickOne(
                extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
              );
              if (f == null) return;
              final pal = DesignLogic.extractPalette(f.bytes, count: 8);
              setState(() {
                _fileName = f.name;
                _extracted = pal;
              });
              if (pal.isEmpty && context.mounted) {
                snack(
                  context,
                  tr('تعذّرت قراءة الصورة', 'Could not read that image'),
                );
              }
            },
          ),
          if (_extracted.isNotEmpty) ...[
            _sp(),
            _row(tr('ألوان الصورة', 'Image palette'), _extracted),
            Wrap(
              spacing: 10,
              children: [
                GhostButton(
                  label: tr('استخدام أول لون كأساسي', 'Use first as base'),
                  icon: Icons.colorize,
                  onTap: () => setState(() => _base = _extracted.first),
                ),
              ],
            ),
          ],
          _sp(),
          _CssOut(cssVars.toString()),
          _note('Tap any swatch to copy its hex.', 'اضغط أي لون لنسخ قيمته.'),
        ],
      ),
    );
  }
}

class ContrastScreen extends StatefulWidget {
  const ContrastScreen({super.key});
  @override
  State<ContrastScreen> createState() => _ContrastState();
}

class _ContrastState extends State<ContrastScreen> {
  Rgb _fg = (28, 28, 30), _bg = (255, 255, 255);
  @override
  Widget build(BuildContext context) {
    final ratio = DesignLogic.contrastRatio(_fg, _bg);
    Widget badge(String label, bool pass) => Chip(
      avatar: Icon(
        pass ? Icons.check_circle : Icons.cancel,
        size: 17,
        color: pass ? Colors.green : Colors.red,
      ),
      label: Text(label),
    );
    return ToolScaffold(
      title: tr('فاحص التباين', 'Contrast Checker'),
      child: ToolBody(
        children: [
          Container(
            padding: const EdgeInsets.all(22),
            decoration: BoxDecoration(
              color: _col(_bg),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.black12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('عنوان كبير 24px', 'Large heading 24px'),
                  style: TextStyle(
                    color: _col(_fg),
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  tr(
                    'نص عادي بحجم 16px لاختبار قابلية القراءة في الواجهات.',
                    'Normal 16px body text to test interface readability.',
                  ),
                  style: TextStyle(color: _col(_fg), fontSize: 16),
                ),
              ],
            ),
          ),
          _sp(),
          _statRow([
            (
              tr('نسبة التباين', 'Contrast ratio'),
              '${ratio.toStringAsFixed(2)} : 1',
            ),
            (
              'WCAG',
              ratio >= 7
                  ? 'AAA'
                  : ratio >= 4.5
                  ? 'AA'
                  : ratio >= 3
                  ? 'AA large only'
                  : tr('لا يجتاز', 'Fails'),
            ),
          ]),
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              badge('AA normal ≥4.5', ratio >= 4.5),
              badge('AA large ≥3', ratio >= 3),
              badge('AAA normal ≥7', ratio >= 7),
              badge('AAA large ≥4.5', ratio >= 4.5),
            ],
          ),
          _sp(),
          _ColorField(
            label: tr('لون النص', 'Text colour'),
            value: _fg,
            onChanged: (c) => setState(() => _fg = c),
          ),
          _sp(),
          _ColorField(
            label: tr('لون الخلفية', 'Background'),
            value: _bg,
            onChanged: (c) => setState(() => _bg = c),
          ),
          _sp(),
          GhostButton(
            label: tr('تبديل اللونين', 'Swap colours'),
            icon: Icons.swap_vert,
            onTap: () => setState(() {
              final t = _fg;
              _fg = _bg;
              _bg = t;
            }),
          ),
          _sp(),
          _title(tr('محاكاة عمى الألوان', 'Colour-vision simulation')),
          for (final (type, label) in [
            ('protanopia', 'Protanopia (red-blind)'),
            ('deuteranopia', 'Deuteranopia (green-blind)'),
            ('tritanopia', 'Tritanopia (blue-blind)'),
            ('achromatopsia', 'Achromatopsia (no colour)'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(child: Text(label)),
                  Container(
                    width: 110,
                    height: 40,
                    decoration: BoxDecoration(
                      color: _col(DesignLogic.simulateColorBlind(_bg, type)),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.black12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      'Aa 123',
                      style: TextStyle(
                        color: _col(DesignLogic.simulateColorBlind(_fg, type)),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${DesignLogic.contrastRatio(DesignLogic.simulateColorBlind(_fg, type), DesignLogic.simulateColorBlind(_bg, type)).toStringAsFixed(2)}:1',
                  ),
                ],
              ),
            ),
          _sp(),
          _CssOut(
            '.text {\n  color: ${_hex(_fg)};\n  background: ${_hex(_bg)};\n'
            '  /* contrast ${ratio.toStringAsFixed(2)}:1 */\n}',
          ),
        ],
      ),
    );
  }
}

const _fontPairs = <(String, String, String)>[
  // (heading, body, note) — bundled Inter/PlexArabic + common system names.
  ('Inter', 'Inter', 'Bundled — clean product UI'),
  ('PlexArabic', 'PlexArabic', 'Bundled — Arabic + Latin'),
  ('Georgia', 'Inter', 'Serif display + sans body (system Georgia)'),
  ('Playfair Display', 'Inter', 'Elegant editorial (webfont name)'),
  ('Montserrat', 'Inter', 'Geometric headings (webfont name)'),
  ('Space Grotesk', 'Inter', 'Techy headings (webfont name)'),
  ('DM Serif Display', 'DM Sans', 'Warm editorial (webfont names)'),
  ('Archivo Black', 'Inter', 'Poster headings (webfont name)'),
  ('monospace', 'Inter', 'Code-flavoured headings (system mono)'),
  ('serif', 'sans-serif', 'System serif + system sans'),
];

class FontPairingScreen extends StatefulWidget {
  const FontPairingScreen({super.key});
  @override
  State<FontPairingScreen> createState() => _FontPairingState();
}

class _FontPairingState extends State<FontPairingScreen> {
  int _sel = 0;
  final _heading = TextEditingController(text: 'Design that ships');
  final _body = TextEditingController(
    text:
        'Good typography is invisible. Pair a characterful heading with a '
        'quiet, readable body face and let hierarchy do the work.',
  );
  @override
  void dispose() {
    _heading.dispose();
    _body.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (head, body, _) = _fontPairs[_sel];
    final css =
        "h1, h2, h3 { font-family: '$head', sans-serif; }\n"
        "body { font-family: '$body', sans-serif; }\n"
        '/* Webfont names need @font-face / Google Fonts in production. */';
    return ToolScaffold(
      title: tr('تنسيق الخطوط', 'Font Pairing'),
      child: ToolBody(
        children: [
          _textField(
            _heading,
            tr('العنوان', 'Heading'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _textField(
            _body,
            tr('النص', 'Body text'),
            maxLines: 3,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _heading.text,
                  style: TextStyle(
                    fontFamily: head,
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _body.text,
                  style: TextStyle(fontFamily: body, fontSize: 16, height: 1.5),
                ),
              ],
            ),
          ),
          _sp(),
          for (var i = 0; i < _fontPairs.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: PressScale(
                onTap: () => setState(() => _sel = i),
                child: Glass(
                  radius: 14,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _sel == i
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: kAccent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${_fontPairs[i].$1} + ${_fontPairs[i].$2}',
                              style: TextStyle(
                                fontFamily: _fontPairs[i].$1,
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              _fontPairs[i].$3,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          _CssOut(css),
          _note(
            'Inter and PlexArabic are bundled in the app and preview exactly. '
                'Other names preview with the closest device font; load the real '
                'webfont in your project for an exact match.',
            'خطا Inter وPlexArabic مضمّنان ويعاينان بدقة. بقية الأسماء تعاين بأقرب خط بالجهاز.',
          ),
        ],
      ),
    );
  }
}

class FontPreviewScreen extends StatefulWidget {
  const FontPreviewScreen({super.key});
  @override
  State<FontPreviewScreen> createState() => _FontPreviewState();
}

class _FontPreviewState extends State<FontPreviewScreen> {
  String _family = 'Inter';
  String? _fileName;
  double _size = 28;
  FontWeight _weight = FontWeight.w400;
  final _text = TextEditingController(
    text:
        'The quick brown fox jumps over the lazy dog 0123456789\n'
        'أبجدية عربية للمعاينة ١٢٣٤٥',
  );
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _loadFontFile() async {
    final f = await pickOne(extensions: ['ttf', 'otf']);
    if (f == null) return;
    final family = 'UserFont${DateTime.now().millisecondsSinceEpoch}';
    try {
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.view(f.bytes.buffer)));
      await loader.load();
      setState(() {
        _family = family;
        _fileName = f.name;
      });
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر تحميل الخط: $e', 'Font load failed: $e'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('معاينة الخطوط', 'Font Preview'),
      child: ToolBody(
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final f in [
                'Inter',
                'PlexArabic',
                'serif',
                'sans-serif',
                'monospace',
              ])
                ChoiceChip(
                  label: Text(f),
                  selected: _family == f,
                  onSelected: (_) => setState(() {
                    _family = f;
                    _fileName = null;
                  }),
                ),
            ],
          ),
          _sp(),
          PickFileCard(
            label: tr(
              'معاينة ملف خط (.ttf / .otf)',
              'Preview a font file (.ttf / .otf)',
            ),
            fileName: _fileName,
            onPick: _loadFontFile,
          ),
          _sp(),
          _textField(
            _text,
            tr('نص المعاينة', 'Preview text'),
            maxLines: 3,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          LabeledSlider(
            label: tr('الحجم', 'Size'),
            value: _size,
            min: 10,
            max: 72,
            format: (v) => '${v.round()}px',
            onChanged: (v) => setState(() => _size = v),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, w) in [
                ('Regular', FontWeight.w400),
                ('Medium', FontWeight.w500),
                ('SemiBold', FontWeight.w600),
                ('Bold', FontWeight.w700),
                ('Black', FontWeight.w900),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _weight == w,
                  onSelected: (_) => setState(() => _weight = w),
                ),
            ],
          ),
          _sp(),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(20),
            child: Text(
              _text.text,
              style: TextStyle(
                fontFamily: _family,
                fontSize: _size,
                fontWeight: _weight,
                height: 1.4,
              ),
            ),
          ),
          _sp(),
          for (final s in [12.0, 16.0, 20.0, 28.0, 40.0])
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 52,
                    child: Text(
                      '${s.round()}px',
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'AaBbGg 123 مرحبا',
                      style: TextStyle(
                        fontFamily: _family,
                        fontSize: s,
                        fontWeight: _weight,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          _note(
            'Loaded font files stay on-device and are used only for this preview.',
            'ملفات الخط تبقى على الجهاز وتستخدم للمعاينة فقط.',
          ),
        ],
      ),
    );
  }
}

// ---------- CSS formatter / playground / code image ----------
class CssFormatterScreen extends StatefulWidget {
  const CssFormatterScreen({super.key});
  @override
  State<CssFormatterScreen> createState() => _CssFormatterState();
}

class _CssFormatterState extends State<CssFormatterScreen> {
  final _input = TextEditingController(
    text:
        '.card{display:flex;gap:16px;padding:24px;background:#ffffff;'
        'border-radius:16px;box-shadow:0 8px 24px rgba(0,0,0,.12)}'
        '.card h2{margin:0;font-size:24px;color:#111111}',
  );
  bool _minify = false;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final out = _minify
        ? DesignLogic.minifyCss(_input.text)
        : DesignLogic.formatCss(_input.text);
    final saved = _input.text.length - out.length;
    return ToolScaffold(
      title: tr('منسّق CSS', 'CSS Formatter'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            'CSS',
            maxLines: 8,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          SegControl<bool>(
            options: [
              (false, tr('تنسيق', 'Beautify')),
              (true, tr('تصغير', 'Minify')),
            ],
            value: _minify,
            onChanged: (v) => setState(() => _minify = v),
          ),
          _sp(),
          _statRow([
            (tr('قبل', 'Before'), '${_input.text.length} chars'),
            (tr('بعد', 'After'), '${out.length} chars'),
            (tr('الفرق', 'Difference'), saved >= 0 ? '−$saved' : '+${-saved}'),
          ]),
          _sp(),
          _CssOut(out),
        ],
      ),
    );
  }
}

const _playgroundPresets = <String, (String, String)>{
  // name -> (declarations, full CSS snippet)
  'Card': (
    'background: #ffffff;\ncolor: #111111;\npadding: 24px;\nborder-radius: 16px;\n'
        'box-shadow: 0 12px 32px rgba(0,0,0,0.18);\nfont-size: 18px;',
    '.card {\n  background: #fff;\n  padding: 24px;\n  border-radius: 16px;\n'
        '  box-shadow: 0 12px 32px rgba(0,0,0,.18);\n}',
  ),
  'Flex row': (
    'display: flex;\ngap: 12px;\njustify-content: space-between;\nalign-items: center;\n'
        'background: #0A84FF;\ncolor: #ffffff;\npadding: 18px;\nborder-radius: 14px;',
    '.row {\n  display: flex;\n  gap: 12px;\n  justify-content: space-between;\n'
        '  align-items: center;\n}',
  ),
  'Grid': (
    'display: grid;\ngrid-template-columns: 1fr 1fr 1fr;\ngap: 12px;\n'
        'background: #1C1C1E;\ncolor: #ffffff;\npadding: 18px;\nborder-radius: 14px;',
    '.grid {\n  display: grid;\n  grid-template-columns: repeat(3, 1fr);\n  gap: 12px;\n}',
  ),
  'Gradient': (
    'background: linear-gradient(135deg, #BF5AF2, #0A84FF, #30D158);\n'
        'color: #ffffff;\npadding: 28px;\nborder-radius: 20px;\nfont-size: 22px;',
    '.hero {\n  background: linear-gradient(135deg, #BF5AF2, #0A84FF, #30D158);\n'
        '  border-radius: 20px;\n}',
  ),
  'Animation': (
    'background: #FF375F;\ncolor: #ffffff;\npadding: 22px;\nborder-radius: 999px;\n'
        'animation: pulse 1.6s ease-in-out infinite;',
    '.pulse { animation: pulse 1.6s ease-in-out infinite; }\n'
        '@keyframes pulse {\n  0%, 100% { transform: scale(1); }\n'
        '  50% { transform: scale(1.06); }\n}',
  ),
  'Clip-path': (
    'background: #FF9F0A;\ncolor: #111111;\npadding: 30px;\n'
        'clip-path: polygon(0 0, 100% 0, 100% 78%, 50% 100%, 0 78%);',
    '.banner {\n  clip-path: polygon(0 0, 100% 0, 100% 78%, 50% 100%, 0 78%);\n}',
  ),
};

class CssPlaygroundScreen extends StatefulWidget {
  const CssPlaygroundScreen({super.key});
  @override
  State<CssPlaygroundScreen> createState() => _CssPlaygroundState();
}

class _CssPlaygroundState extends State<CssPlaygroundScreen>
    with SingleTickerProviderStateMixin {
  final _css = TextEditingController(text: _playgroundPresets['Card']!.$1);
  final _text = TextEditingController(text: 'Hello, CSS!');
  String _preset = 'Card';
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat(reverse: true);
  @override
  void dispose() {
    _css.dispose();
    _text.dispose();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DesignLogic.parseDeclarations(_css.text);
    final bgRaw = d['background'] ?? d['background-color'] ?? '#0A84FF';
    final gradientColors = RegExp(r'#[0-9a-fA-F]{6}')
        .allMatches(bgRaw)
        .map((m) => _col(DesignLogic.parseColor(m[0]!)))
        .toList();
    final isGradient = bgRaw.contains('gradient') && gradientColors.length >= 2;
    final fg = _col(
      DesignLogic.parseColor(d['color'] ?? '#FFFFFF', (255, 255, 255)),
    );
    final radius = DesignLogic.cssPx(
      d['border-radius'],
      14,
    ).clamp(0, 120).toDouble();
    final padding = DesignLogic.cssPx(
      d['padding']?.split(' ').first,
      20,
    ).clamp(0, 80).toDouble();
    final fontSize = DesignLogic.cssPx(
      d['font-size'],
      18,
    ).clamp(9, 60).toDouble();
    final display = d['display'] ?? 'block';
    final gap = DesignLogic.cssPx(d['gap'], 12).clamp(0, 48).toDouble();
    final animated = (d['animation'] ?? '').contains('pulse');
    final clip = (d['clip-path'] ?? '').contains('polygon');

    Widget inner;
    final label = Text(
      _text.text.isEmpty ? 'Preview' : _text.text,
      style: TextStyle(
        color: fg,
        fontSize: fontSize,
        fontWeight: FontWeight.w700,
      ),
      textAlign: TextAlign.center,
    );
    if (display == 'flex') {
      inner = Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          label,
          SizedBox(width: gap),
          Icon(Icons.arrow_forward, color: fg),
        ],
      );
    } else if (display == 'grid') {
      inner = Row(
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) SizedBox(width: gap),
            Expanded(
              child: Container(
                height: 64,
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  '${i + 1}',
                  style: TextStyle(color: fg, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ],
      );
    } else {
      inner = label;
    }

    Widget box = Container(
      width: double.infinity,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: isGradient ? null : _col(DesignLogic.parseColor(bgRaw)),
        gradient: isGradient ? LinearGradient(colors: gradientColors) : null,
        borderRadius: BorderRadius.circular(radius),
        border: d.containsKey('border')
            ? Border.all(
                color: _col(
                  DesignLogic.parseColor(
                    RegExp(r'#[0-9a-fA-F]{6}').firstMatch(d['border']!)?[0] ??
                        '#000000',
                  ),
                ),
                width: DesignLogic.cssPx(
                  d['border'],
                  1,
                ).clamp(0.5, 10).toDouble(),
              )
            : null,
        boxShadow: d.containsKey('box-shadow')
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.25),
                  offset: const Offset(0, 10),
                  blurRadius: 24,
                ),
              ]
            : null,
      ),
      child: inner,
    );
    if (clip) {
      box = ClipPath(clipper: const _BannerClipper(), child: box);
    }
    if (animated) {
      box = AnimatedBuilder(
        animation: _anim,
        builder: (_, child) => Transform.scale(
          scale: 1 + 0.05 * Curves.easeInOut.transform(_anim.value),
          child: child,
        ),
        child: box,
      );
    }

    final fullCss =
        '.preview {\n${_css.text.trim().split('\n').map((l) => '  ${l.trim()}').join('\n')}\n}';
    return ToolScaffold(
      title: tr('ملعب CSS', 'CSS Playground'),
      child: ToolBody(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final name in _playgroundPresets.keys)
                ChoiceChip(
                  label: Text(name),
                  selected: _preset == name,
                  onSelected: (_) => setState(() {
                    _preset = name;
                    _css.text = _playgroundPresets[name]!.$1;
                  }),
                ),
            ],
          ),
          _sp(),
          Glass(radius: 18, padding: const EdgeInsets.all(18), child: box),
          _sp(),
          _textField(
            _text,
            tr('نص المعاينة', 'Preview text'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _textField(
            _css,
            tr('خصائص CSS', 'CSS declarations'),
            maxLines: 9,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _CssOut(fullCss),
          _note(
            'Live preview covers a declaration subset (background/gradient, color, '
                'padding, radius, border, shadow, font-size, flex, grid, pulse '
                'animation, polygon clip-path) — it is not a browser engine. '
                'The exported CSS is complete and standard.',
            'المعاينة تغطي مجموعة خصائص (خلفية/تدرج، لون، حشوة، انحناء، إطار، ظل، خط، flex، grid، نبض، قص) وليست محرك متصفح. CSS المصدّر كامل وقياسي.',
          ),
        ],
      ),
    );
  }
}

class _BannerClipper extends CustomClipper<Path> {
  const _BannerClipper();
  @override
  Path getClip(Size size) => Path()
    ..moveTo(0, 0)
    ..lineTo(size.width, 0)
    ..lineTo(size.width, size.height * 0.78)
    ..lineTo(size.width / 2, size.height)
    ..lineTo(0, size.height * 0.78)
    ..close();
  @override
  bool shouldReclip(_BannerClipper old) => false;
}

/// Simple syntax highlighter for code-to-image (keywords/strings/comments/numbers).
List<(String, Color)> highlightLine(String line, {required bool dark}) {
  const keywords = {
    'const',
    'let',
    'var',
    'function',
    'return',
    'if',
    'else',
    'for',
    'while',
    'class',
    'import',
    'from',
    'export',
    'new',
    'void',
    'int',
    'double',
    'bool',
    'String',
    'final',
    'async',
    'await',
    'def',
    'print',
    'public',
    'static',
    'extends',
    'switch',
    'case',
    'break',
    'true',
    'false',
    'null',
    'this',
    'in',
    'of',
    'try',
    'catch',
    'throw',
    'enum',
    'override',
  };
  final base = dark ? const Color(0xFFE6EDF3) : const Color(0xFF24292F);
  final kw = dark ? const Color(0xFFFF7B72) : const Color(0xFFCF222E);
  final str = dark ? const Color(0xFFA5D6FF) : const Color(0xFF0A3069);
  final com = dark ? const Color(0xFF8B949E) : const Color(0xFF6E7781);
  final numC = dark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
  final out = <(String, Color)>[];
  final re = RegExp(
    r'''(//.*$|#.*$)|("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|`(?:[^`\\]|\\.)*`)|\b(\d+(?:\.\d+)?)\b|([A-Za-z_$][\w$]*)''',
  );
  var pos = 0;
  for (final m in re.allMatches(line)) {
    if (m.start > pos) out.add((line.substring(pos, m.start), base));
    if (m[1] != null) {
      out.add((m[1]!, com));
    } else if (m[2] != null) {
      out.add((m[2]!, str));
    } else if (m[3] != null) {
      out.add((m[3]!, numC));
    } else if (m[4] != null) {
      out.add((m[4]!, keywords.contains(m[4]) ? kw : base));
    }
    pos = m.end;
  }
  if (pos < line.length) out.add((line.substring(pos), base));
  if (out.isEmpty) out.add(('', base));
  return out;
}

class CodeToImageScreen extends StatefulWidget {
  const CodeToImageScreen({super.key});
  @override
  State<CodeToImageScreen> createState() => _CodeToImageState();
}

class _CodeToImageState extends State<CodeToImageScreen> {
  final _code = TextEditingController(
    text:
        'void main() {\n  final palette = ["#0A84FF", "#30D158"];\n'
        '  // ship it\n  print("Hello, Toolbox!");\n}',
  );
  final _title = TextEditingController(text: 'main.dart');
  bool _dark = true, _lineNumbers = true;
  Rgb _frame = (191, 90, 242), _frame2 = (10, 132, 255);
  bool _busy = false;
  @override
  void dispose() {
    _code.dispose();
    _title.dispose();
    super.dispose();
  }

  Future<Uint8List> _render() async {
    final lines = _code.text.split('\n');
    const scale = 2.0;
    const fontSize = 15.0 * scale;
    const lineH = 22.0 * scale;
    const pad = 36.0 * scale;
    const headerH = 44.0 * scale;
    final width = 880.0 * scale;
    final height = headerH + pad + lines.length * lineH + pad * 0.7;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final rect = Rect.fromLTWH(0, 0, width, height);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(Offset.zero, Offset(width, height), [
          _col(_frame),
          _col(_frame2),
        ]),
    );
    final win = RRect.fromRectAndRadius(
      rect.deflate(pad * 0.55),
      Radius.circular(18 * scale),
    );
    canvas.drawRRect(
      win,
      Paint()..color = _dark ? const Color(0xFF0D1117) : Colors.white,
    );
    // window dots + title
    for (var i = 0; i < 3; i++) {
      canvas.drawCircle(
        Offset(
          pad * 0.55 + 26 * scale + i * 24 * scale,
          pad * 0.55 + headerH / 2,
        ),
        7 * scale,
        Paint()
          ..color = const [
            Color(0xFFFF5F57),
            Color(0xFFFEBC2E),
            Color(0xFF28C840),
          ][i],
      );
    }
    final titlePainter = TextPainter(
      text: TextSpan(
        text: _title.text,
        style: TextStyle(
          fontSize: 14 * scale,
          color: _dark ? const Color(0xFF8B949E) : const Color(0xFF57606A),
          fontFamily: 'Inter',
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    titlePainter.paint(
      canvas,
      Offset(
        (width - titlePainter.width) / 2,
        pad * 0.55 + headerH / 2 - titlePainter.height / 2,
      ),
    );
    var y = pad * 0.55 + headerH + 14 * scale;
    for (var i = 0; i < lines.length; i++) {
      var x = pad * 0.55 + 26 * scale;
      if (_lineNumbers) {
        final np = TextPainter(
          text: TextSpan(
            text: '${i + 1}',
            style: TextStyle(
              fontSize: fontSize,
              fontFamily: 'monospace',
              color: _dark ? const Color(0xFF484F58) : const Color(0xFFAFB8C1),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        np.paint(canvas, Offset(x + 34 * scale - np.width, y));
        x += 52 * scale;
      }
      final spans = highlightLine(lines[i], dark: _dark);
      final tp = TextPainter(
        text: TextSpan(
          children: [
            for (final (text, color) in spans)
              TextSpan(
                text: text,
                style: TextStyle(
                  fontSize: fontSize,
                  fontFamily: 'monospace',
                  color: color,
                ),
              ),
          ],
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: width - x - pad);
      tp.paint(canvas, Offset(x, y));
      y += lineH;
    }
    final image = await recorder.endRecording().toImage(
      width.round(),
      height.round(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  @override
  Widget build(BuildContext context) {
    final lines = _code.text.split('\n');
    return ToolScaffold(
      title: tr('الكود إلى صورة', 'Code to Image'),
      child: ToolBody(
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [_col(_frame), _col(_frame2)]),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _dark ? const Color(0xFF0D1117) : Colors.white,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      for (final c in const [
                        Color(0xFFFF5F57),
                        Color(0xFFFEBC2E),
                        Color(0xFF28C840),
                      ]) ...[
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: c,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                      ],
                      const SizedBox(width: 6),
                      Text(
                        _title.text,
                        style: TextStyle(
                          color: _dark
                              ? const Color(0xFF8B949E)
                              : const Color(0xFF57606A),
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < lines.length; i++)
                          RichText(
                            text: TextSpan(
                              children: [
                                if (_lineNumbers)
                                  TextSpan(
                                    text: '${i + 1}  ',
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 13,
                                      color: _dark
                                          ? const Color(0xFF484F58)
                                          : const Color(0xFFAFB8C1),
                                    ),
                                  ),
                                for (final (text, color) in highlightLine(
                                  lines[i],
                                  dark: _dark,
                                ))
                                  TextSpan(
                                    text: text,
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 13,
                                      color: color,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          _sp(),
          _textField(
            _title,
            tr('عنوان النافذة', 'Window title'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _textField(
            _code,
            tr('الكود', 'Code'),
            maxLines: 9,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Row(
            children: [
              Expanded(child: Text(tr('وضع داكن', 'Dark theme'))),
              Switch(value: _dark, onChanged: (v) => setState(() => _dark = v)),
              Expanded(child: Text(tr('أرقام الأسطر', 'Line numbers'))),
              Switch(
                value: _lineNumbers,
                onChanged: (v) => setState(() => _lineNumbers = v),
              ),
            ],
          ),
          _ColorField(
            label: tr('لون الإطار', 'Frame gradient start'),
            value: _frame,
            onChanged: (c) => setState(() => _frame = c),
          ),
          _sp(),
          _ColorField(
            label: tr('لون الإطار الثاني', 'Frame gradient end'),
            value: _frame2,
            onChanged: (c) => setState(() => _frame2 = c),
          ),
          _sp(),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ التصدير…', 'Exporting…')
                : tr('تصدير PNG', 'Export PNG'),
            icon: Icons.image,
            onTap: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    try {
                      final bytes = await _render();
                      if (context.mounted) {
                        await _saveOrShare(context, bytes, 'code.png');
                      }
                    } finally {
                      if (mounted) setState(() => _busy = false);
                    }
                  },
          ),
        ],
      ),
    );
  }
}

// ---------- SVG suite ----------
class SvgShape {
  final String tag;
  final Map<String, String> attrs;
  final String text;
  const SvgShape(this.tag, this.attrs, [this.text = '']);
}

(double, double, double, double) svgViewBox(String svg) {
  final m = RegExp(r'viewBox\s*=\s*"([\d.\-\s,]+)"').firstMatch(svg);
  if (m != null) {
    final p = m[1]!
        .split(RegExp(r'[\s,]+'))
        .where((s) => s.isNotEmpty)
        .map((s) => double.tryParse(s) ?? 0)
        .toList();
    if (p.length == 4 && p[2] > 0 && p[3] > 0) return (p[0], p[1], p[2], p[3]);
  }
  double dim(String n) =>
      double.tryParse(
        RegExp('$n\\s*=\\s*"([\\d.]+)').firstMatch(svg)?[1] ?? '',
      ) ??
      512;
  return (0, 0, dim('width'), dim('height'));
}

List<SvgShape> parseSvgShapes(String svg) {
  final out = <SvgShape>[];
  final re = RegExp(
    r'<(rect|circle|ellipse|line|polyline|polygon|path|text)\b([^>]*?)(/>|>(.*?)</\1>)',
    dotAll: true,
  );
  for (final m in re.allMatches(svg)) {
    final attrs = <String, String>{};
    for (final a in RegExp(r'([\w:-]+)\s*=\s*"([^"]*)"').allMatches(m[2]!)) {
      attrs[a[1]!] = a[2]!;
    }
    // style="fill:#fff;stroke:#000" support
    final style = attrs['style'];
    if (style != null) {
      for (final part in style.split(';')) {
        final i = part.indexOf(':');
        if (i > 0) {
          attrs.putIfAbsent(
            part.substring(0, i).trim(),
            () => part.substring(i + 1).trim(),
          );
        }
      }
    }
    out.add(
      SvgShape(
        m[1]!,
        attrs,
        (m[4] ?? '').replaceAll(RegExp(r'<[^>]+>'), '').trim(),
      ),
    );
  }
  return out;
}

Path _svgPath(String d) {
  final path = Path();
  final tokens = RegExp(r'[MLHVCSQTAZmlhvcsqtaz]|-?\d*\.?\d+(?:e[-+]?\d+)?')
      .allMatches(d)
      .map((m) => m[0]!)
      .toList();
  var i = 0;
  var cmd = 'M';
  var cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
  var pcx = 0.0, pcy = 0.0; // previous control point
  bool isCmd(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double next() => i < tokens.length ? double.tryParse(tokens[i++]) ?? 0 : 0;
  bool hasNum() => i < tokens.length && !isCmd(tokens[i]);
  while (i < tokens.length) {
    if (isCmd(tokens[i])) {
      cmd = tokens[i++];
      if (cmd == 'Z' || cmd == 'z') {
        path.close();
        cx = sx;
        cy = sy;
        continue;
      }
    }
    final rel = cmd == cmd.toLowerCase();
    switch (cmd.toUpperCase()) {
      case 'M':
        var x = next(), y = next();
        if (rel) {
          x += cx;
          y += cy;
        }
        path.moveTo(x, y);
        cx = sx = x;
        cy = sy = y;
        cmd = rel ? 'l' : 'L';
      case 'L':
        var x = next(), y = next();
        if (rel) {
          x += cx;
          y += cy;
        }
        path.lineTo(x, y);
        cx = x;
        cy = y;
      case 'H':
        var x = next();
        if (rel) x += cx;
        path.lineTo(x, cy);
        cx = x;
      case 'V':
        var y = next();
        if (rel) y += cy;
        path.lineTo(cx, y);
        cy = y;
      case 'C':
        var x1 = next(),
            y1 = next(),
            x2 = next(),
            y2 = next(),
            x = next(),
            y = next();
        if (rel) {
          x1 += cx;
          y1 += cy;
          x2 += cx;
          y2 += cy;
          x += cx;
          y += cy;
        }
        path.cubicTo(x1, y1, x2, y2, x, y);
        pcx = x2;
        pcy = y2;
        cx = x;
        cy = y;
      case 'S':
        var x2 = next(), y2 = next(), x = next(), y = next();
        if (rel) {
          x2 += cx;
          y2 += cy;
          x += cx;
          y += cy;
        }
        path.cubicTo(2 * cx - pcx, 2 * cy - pcy, x2, y2, x, y);
        pcx = x2;
        pcy = y2;
        cx = x;
        cy = y;
      case 'Q':
        var x1 = next(), y1 = next(), x = next(), y = next();
        if (rel) {
          x1 += cx;
          y1 += cy;
          x += cx;
          y += cy;
        }
        path.quadraticBezierTo(x1, y1, x, y);
        pcx = x1;
        pcy = y1;
        cx = x;
        cy = y;
      case 'T':
        var x = next(), y = next();
        if (rel) {
          x += cx;
          y += cy;
        }
        final qx = 2 * cx - pcx, qy = 2 * cy - pcy;
        path.quadraticBezierTo(qx, qy, x, y);
        pcx = qx;
        pcy = qy;
        cx = x;
        cy = y;
      case 'A':
        final rx = next(), ry = next();
        next(); // rotation (ignored subset)
        final large = next() != 0, sweep = next() != 0;
        var x = next(), y = next();
        if (rel) {
          x += cx;
          y += cy;
        }
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx.abs(), ry.abs()),
          largeArc: large,
          clockwise: sweep,
        );
        cx = x;
        cy = y;
      default:
        if (!hasNum()) break;
        next();
    }
    if (!hasNum() && i < tokens.length && !isCmd(tokens[i])) break;
  }
  return path;
}

void _paintSvg(Canvas canvas, String svg, Size size) {
  final (vx, vy, vw, vh) = svgViewBox(svg);
  final scale = math.min(size.width / vw, size.height / vh);
  canvas.save();
  canvas.translate(
    (size.width - vw * scale) / 2 - vx * scale,
    (size.height - vh * scale) / 2 - vy * scale,
  );
  canvas.scale(scale);
  for (final shape in parseSvgShapes(svg)) {
    final a = shape.attrs;
    double at(String n, [double d = 0]) => double.tryParse(a[n] ?? '') ?? d;
    final fillRaw = a['fill'] ?? '#000000';
    final opacity =
        double.tryParse(a['opacity'] ?? a['fill-opacity'] ?? '') ?? 1;
    final fillPaint = Paint()
      ..color = fillRaw == 'none'
          ? Colors.transparent
          : _col(DesignLogic.parseColor(fillRaw, (0, 0, 0)), opacity);
    final strokeRaw = a['stroke'];
    Paint? strokePaint;
    if (strokeRaw != null && strokeRaw != 'none') {
      strokePaint = Paint()
        ..color = _col(DesignLogic.parseColor(strokeRaw, (0, 0, 0)), opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = at('stroke-width', 1);
    }
    void drawPath(Path p) {
      if (fillRaw != 'none') canvas.drawPath(p, fillPaint);
      if (strokePaint != null) canvas.drawPath(p, strokePaint);
    }

    switch (shape.tag) {
      case 'rect':
        final r = at('rx', at('ry'));
        drawPath(
          Path()..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(at('x'), at('y'), at('width'), at('height')),
              Radius.circular(r),
            ),
          ),
        );
      case 'circle':
        drawPath(
          Path()..addOval(
            Rect.fromCircle(
              center: Offset(at('cx'), at('cy')),
              radius: at('r'),
            ),
          ),
        );
      case 'ellipse':
        drawPath(
          Path()..addOval(
            Rect.fromCenter(
              center: Offset(at('cx'), at('cy')),
              width: at('rx') * 2,
              height: at('ry') * 2,
            ),
          ),
        );
      case 'line':
        canvas.drawLine(
          Offset(at('x1'), at('y1')),
          Offset(at('x2'), at('y2')),
          strokePaint ?? fillPaint,
        );
      case 'polyline':
      case 'polygon':
        final nums = (a['points'] ?? '')
            .split(RegExp(r'[\s,]+'))
            .where((s) => s.isNotEmpty)
            .map((s) => double.tryParse(s) ?? 0)
            .toList();
        final p = Path();
        for (var i = 0; i + 1 < nums.length; i += 2) {
          if (i == 0) {
            p.moveTo(nums[i], nums[i + 1]);
          } else {
            p.lineTo(nums[i], nums[i + 1]);
          }
        }
        if (shape.tag == 'polygon') p.close();
        drawPath(p);
      case 'path':
        drawPath(_svgPath(a['d'] ?? ''));
      case 'text':
        if (shape.text.isEmpty) break;
        final tp = TextPainter(
          text: TextSpan(
            text: shape.text,
            style: TextStyle(
              fontSize: at('font-size', 16),
              fontWeight:
                  (a['font-weight'] ?? '').contains('7') ||
                      (a['font-weight'] ?? '') == 'bold'
                  ? FontWeight.w700
                  : FontWeight.w400,
              color: fillPaint.color,
              fontFamily: 'Inter',
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        var x = at('x');
        if (a['text-anchor'] == 'middle') x -= tp.width / 2;
        if (a['text-anchor'] == 'end') x -= tp.width;
        tp.paint(canvas, Offset(x, at('y') - tp.height * 0.8));
    }
  }
  canvas.restore();
}

class _SvgPainter extends CustomPainter {
  final String svg;
  const _SvgPainter(this.svg);
  @override
  void paint(Canvas canvas, Size size) => _paintSvg(canvas, svg, size);
  @override
  bool shouldRepaint(_SvgPainter old) => old.svg != svg;
}

Future<Uint8List> renderSvgPng(String svg, int width) async {
  final (_, _, vw, vh) = svgViewBox(svg);
  final height = math.max(1, (width * vh / vw).round());
  final recorder = ui.PictureRecorder();
  _paintSvg(Canvas(recorder), svg, Size(width.toDouble(), height.toDouble()));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

const _sampleSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">'
    '<circle cx="256" cy="256" r="210" fill="#0A84FF"/>'
    '<path d="M150 300 L256 170 L362 300 L300 300 L300 380 L212 380 L212 300 Z" fill="#FFFFFF"/>'
    '<text x="256" y="460" font-size="42" font-weight="700" text-anchor="middle" fill="#1C1C1E">Toolbox</text>'
    '</svg>';

class SvgViewerScreen extends StatefulWidget {
  const SvgViewerScreen({super.key});
  @override
  State<SvgViewerScreen> createState() => _SvgViewerState();
}

class _SvgViewerState extends State<SvgViewerScreen> {
  final _svg = TextEditingController(text: _sampleSvg);
  String _mode = 'view'; // view | create | trace
  String _shape = 'star';
  Rgb _fill = (255, 159, 10), _stroke = (28, 28, 30);
  double _strokeW = 10;
  final _label = TextEditingController(text: 'Hi!');
  String? _fileName;
  bool _embed = false;
  double _cells = 64;
  String _traced = '';
  double _exportW = 1024;
  Color _bg = Colors.white;
  @override
  void dispose() {
    _svg.dispose();
    _label.dispose();
    super.dispose();
  }

  String get _currentSvg => _mode == 'create'
      ? DesignLogic.buildSvgShape(_shape, _fill, _stroke, _strokeW, _label.text)
      : _mode == 'trace' && _traced.isNotEmpty
      ? _traced
      : _svg.text;

  @override
  Widget build(BuildContext context) {
    final svg = _currentSvg;
    final info = DesignLogic.inspectSvg(svg);
    return ToolScaffold(
      title: tr('عارض SVG', 'SVG Viewer'),
      child: ToolBody(
        children: [
          SegControl<String>(
            options: [
              ('view', tr('عرض', 'View')),
              ('create', tr('إنشاء', 'Create')),
              ('trace', 'PNG→SVG'),
            ],
            value: _mode,
            onChanged: (v) => setState(() => _mode = v),
          ),
          _sp(),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(10),
            child: Container(
              height: 280,
              decoration: BoxDecoration(
                color: _bg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: CustomPaint(
                size: const Size(double.infinity, 280),
                painter: _SvgPainter(svg),
              ),
            ),
          ),
          _sp(),
          Row(
            children: [
              Text(tr('الخلفية', 'Background')),
              const SizedBox(width: 10),
              for (final c in [
                Colors.white,
                const Color(0xFF1C1C1E),
                const Color(0xFFF2F2F7),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: PressScale(
                    onTap: () => setState(() => _bg = c),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black26),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          _sp(),
          if (_mode == 'view') ...[
            PickFileCard(
              label: tr('فتح ملف SVG', 'Open an SVG file'),
              fileName: _fileName,
              onPick: () async {
                final f = await pickOne(extensions: ['svg']);
                if (f == null) return;
                setState(() {
                  _fileName = f.name;
                  _svg.text = utf8.decode(f.bytes, allowMalformed: true);
                });
              },
            ),
            _sp(),
            _textField(
              _svg,
              'SVG',
              maxLines: 7,
              onChanged: (_) => setState(() {}),
            ),
          ] else if (_mode == 'create') ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in [
                  'rect',
                  'rounded-rect',
                  'circle',
                  'triangle',
                  'star',
                  'heart',
                  'blob',
                ])
                  ChoiceChip(
                    label: Text(s),
                    selected: _shape == s,
                    onSelected: (_) => setState(() => _shape = s),
                  ),
              ],
            ),
            _sp(),
            _textField(
              _label,
              tr('نص داخل الشكل', 'Text inside shape'),
              onChanged: (_) => setState(() {}),
            ),
            LabeledSlider(
              label: tr('سمك الإطار', 'Stroke width'),
              value: _strokeW,
              min: 0,
              max: 40,
              format: (v) => '${v.round()}px',
              onChanged: (v) => setState(() => _strokeW = v),
            ),
            _ColorField(
              label: tr('لون التعبئة', 'Fill'),
              value: _fill,
              onChanged: (c) => setState(() => _fill = c),
            ),
            _sp(),
            _ColorField(
              label: tr('لون الإطار/النص', 'Stroke / text'),
              value: _stroke,
              onChanged: (c) => setState(() => _stroke = c),
            ),
          ] else ...[
            PickFileCard(
              label: tr('اختر صورة PNG/JPG للتحويل', 'Pick a PNG/JPG to trace'),
              fileName: _fileName,
              onPick: () async {
                final f = await pickOne(
                  extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
                );
                if (f == null) return;
                setState(() {
                  _fileName = f.name;
                  _traced = DesignLogic.pngToSvg(
                    f.bytes,
                    cellsWide: _cells.round(),
                    embed: _embed,
                  );
                });
                if (_traced.isEmpty && context.mounted) {
                  snack(
                    context,
                    tr('تعذّرت قراءة الصورة', 'Could not read that image'),
                  );
                }
              },
            ),
            _sp(),
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr(
                      'تضمين الصورة كما هي (base64)',
                      'Embed exact image (base64)',
                    ),
                  ),
                ),
                Switch(
                  value: _embed,
                  onChanged: (v) => setState(() => _embed = v),
                ),
              ],
            ),
            if (!_embed)
              LabeledSlider(
                label: tr('دقة التتبع (خلايا)', 'Trace detail (cells wide)'),
                value: _cells,
                min: 16,
                max: 160,
                divisions: 36,
                format: (v) => '${v.round()}',
                onChanged: (v) => setState(() => _cells = v),
              ),
            _note(
              'Trace mode is a quantized rectangle-run approximation (flat colours, '
                  'logos/icons work best). Embed mode keeps the exact pixels inside SVG. '
                  'Re-pick the image after changing detail.',
              'وضع التتبع تقريب بمستطيلات مكمّاة (الألوان المسطحة والشعارات أفضل). وضع التضمين يحفظ البكسلات بدقة. أعد اختيار الصورة بعد تغيير الدقة.',
            ),
          ],
          _sp(),
          _statRow([
            ('viewBox', '${info['viewBox'] ?? '—'}'),
            (tr('عناصر', 'Elements'), '${info['elementCount']}'),
            (tr('الحجم', 'Size'), fmtBytes(info['bytes'] as int)),
          ]),
          _sp(),
          LabeledSlider(
            label: tr('عرض تصدير PNG', 'PNG export width'),
            value: _exportW,
            min: 128,
            max: 4096,
            divisions: 31,
            format: (v) => '${v.round()}px',
            onChanged: (v) => setState(() => _exportW = v),
          ),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              PrimaryButton(
                label: tr('حفظ SVG', 'Save SVG'),
                icon: Icons.save_alt,
                onTap: () => _saveOrShare(
                  context,
                  Uint8List.fromList(utf8.encode(svg)),
                  'image.svg',
                  mime: 'image/svg+xml',
                ),
              ),
              GhostButton(
                label: 'SVG → PNG',
                icon: Icons.image,
                onTap: () async {
                  final bytes = await renderSvgPng(svg, _exportW.round());
                  if (context.mounted) {
                    await _saveOrShare(context, bytes, 'image.png');
                  }
                },
              ),
              GhostButton(
                label: tr('نسخ الكود', 'Copy code'),
                icon: Icons.copy,
                onTap: () => copyText(context, svg),
              ),
            ],
          ),
          _note(
            'Renderer subset: rect, circle, ellipse, line, polyline, polygon, '
                'path (M L H V C S Q T A Z) and text with fill/stroke. Gradients, '
                'filters, masks and transforms are not rendered.',
            'المحرّك يدعم الأشكال الأساسية والمسارات والنص بالتعبئة والإطار؛ التدرجات والفلاتر والأقنعة والتحويلات لا تُرسم.',
          ),
        ],
      ),
    );
  }
}

class SvgInspectorScreen extends StatefulWidget {
  const SvgInspectorScreen({super.key});
  @override
  State<SvgInspectorScreen> createState() => _SvgInspectorState();
}

class _SvgInspectorState extends State<SvgInspectorScreen> {
  final _svg = TextEditingController(text: _sampleSvg);
  String? _fileName;
  @override
  void dispose() {
    _svg.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final info = DesignLogic.inspectSvg(_svg.text);
    final elements = info['elements'] as Map<String, int>;
    final safety = info['safety'] as List<String>;
    final colors = info['colors'] as List<String>;
    final (vx, vy, vw, vh) = svgViewBox(_svg.text);
    final report = StringBuffer()
      ..writeln('SVG: ${info['isSvg']}')
      ..writeln('Size: ${fmtBytes(info['bytes'] as int)}')
      ..writeln('viewBox: ${info['viewBox'] ?? 'missing'} ($vx $vy $vw $vh)')
      ..writeln(
        'width/height: ${info['width'] ?? '—'} / ${info['height'] ?? '—'}',
      )
      ..writeln('Elements: ${info['elementCount']}')
      ..writeln(
        elements.entries.map((e) => '  <${e.key}> × ${e.value}').join('\n'),
      )
      ..writeln('Title (a11y): ${info['hasTitle']}')
      ..writeln('Colours: ${colors.join(' ')}')
      ..writeln(
        'Safety: ${safety.isEmpty ? 'no scripts/handlers/external refs found' : safety.join('; ')}',
      );
    return ToolScaffold(
      title: tr('فاحص SVG', 'SVG Inspector'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('فتح ملف SVG', 'Open an SVG file'),
            fileName: _fileName,
            onPick: () async {
              final f = await pickOne(extensions: ['svg']);
              if (f == null) return;
              setState(() {
                _fileName = f.name;
                _svg.text = utf8.decode(f.bytes, allowMalformed: true);
              });
            },
          ),
          _sp(),
          _textField(
            _svg,
            'SVG',
            maxLines: 7,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(10),
            child: Container(
              height: 200,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
              ),
              child: CustomPaint(
                size: const Size(double.infinity, 200),
                painter: _SvgPainter(_svg.text),
              ),
            ),
          ),
          _sp(),
          if (safety.isNotEmpty)
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const Icon(Icons.warning_amber, color: Colors.orange),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${tr('تحذير أمان', 'Safety warning')}: ${safety.join('; ')}',
                    ),
                  ),
                ],
              ),
            ),
          if (safety.isNotEmpty) _sp(),
          _statRow([
            ('viewBox', '${_n(vw)}×${_n(vh)}'),
            (tr('عناصر', 'Elements'), '${info['elementCount']}'),
            (tr('الحجم', 'Size'), fmtBytes(info['bytes'] as int)),
            (tr('ألوان', 'Colours'), '${colors.length}'),
          ]),
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in elements.entries)
                Chip(label: Text('<${e.key}> ×${e.value}')),
            ],
          ),
          if (colors.isNotEmpty) ...[
            _sp(),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in colors.take(24))
                  PressScale(
                    onTap: () => copyText(context, c),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: _col(DesignLogic.parseColor(c)),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.black12),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          _sp(),
          OutputBox(text: report.toString().trim(), maxLines: 18),
          _sp(),
          Wrap(
            spacing: 10,
            children: [
              PrimaryButton(
                label: tr('نسخ التقرير', 'Copy report'),
                icon: Icons.copy,
                onTap: () => copyText(context, report.toString().trim()),
              ),
              GhostButton(
                label: tr('مشاركة', 'Share'),
                icon: Icons.share,
                onTap: () => shareText(report.toString().trim()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class SvgOptimizerScreen extends StatefulWidget {
  const SvgOptimizerScreen({super.key});
  @override
  State<SvgOptimizerScreen> createState() => _SvgOptimizerState();
}

class _SvgOptimizerState extends State<SvgOptimizerScreen> {
  final _svg = TextEditingController(
    text:
        '<?xml version="1.0" encoding="UTF-8"?>\n<!-- Created with Editor -->\n'
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" '
        'viewBox="0 0 512.000000 512.000000">\n'
        '  <metadata>junk metadata here</metadata>\n'
        '  <g>\n    <circle cx="256.123456" cy="256.654321" r="200.000000" '
        'fill="#0A84FF" />\n  </g>\n</svg>',
  );
  String? _fileName;
  bool _strip = true, _round = true;
  double _precision = 2;
  @override
  void dispose() {
    _svg.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final out = DesignLogic.optimizeSvg(
      _svg.text,
      stripMetadata: _strip,
      roundNumbers: _round,
      precision: _precision.round(),
    );
    final before = utf8.encode(_svg.text).length;
    final after = utf8.encode(out).length;
    final pct = before == 0 ? 0.0 : (1 - after / before) * 100;
    return ToolScaffold(
      title: tr('محسّن SVG', 'SVG Optimizer'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('فتح ملف SVG', 'Open an SVG file'),
            fileName: _fileName,
            onPick: () async {
              final f = await pickOne(extensions: ['svg']);
              if (f == null) return;
              setState(() {
                _fileName = f.name;
                _svg.text = utf8.decode(f.bytes, allowMalformed: true);
              });
            },
          ),
          _sp(),
          _textField(
            _svg,
            'SVG',
            maxLines: 8,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('حذف البيانات الوصفية', 'Strip metadata/comments'),
                ),
              ),
              Switch(
                value: _strip,
                onChanged: (v) => setState(() => _strip = v),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(child: Text(tr('تقريب الأرقام', 'Round numbers'))),
              Switch(
                value: _round,
                onChanged: (v) => setState(() => _round = v),
              ),
            ],
          ),
          if (_round)
            LabeledSlider(
              label: tr('الدقة العشرية', 'Decimal precision'),
              value: _precision,
              min: 0,
              max: 4,
              divisions: 4,
              format: (v) => '${v.round()}',
              onChanged: (v) => setState(() => _precision = v),
            ),
          _statRow([
            (tr('قبل', 'Before'), fmtBytes(before)),
            (tr('بعد', 'After'), fmtBytes(after)),
            (tr('التوفير', 'Saved'), '${pct.toStringAsFixed(1)}%'),
          ]),
          _sp(),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(10),
            child: Container(
              height: 180,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
              ),
              child: CustomPaint(
                size: const Size(double.infinity, 180),
                painter: _SvgPainter(out),
              ),
            ),
          ),
          _sp(),
          OutputBox(text: out, maxLines: 10),
          _sp(),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              PrimaryButton(
                label: tr('حفظ SVG المحسّن', 'Save optimized SVG'),
                icon: Icons.save_alt,
                onTap: () => _saveOrShare(
                  context,
                  Uint8List.fromList(utf8.encode(out)),
                  'optimized.svg',
                  mime: 'image/svg+xml',
                ),
              ),
              GhostButton(
                label: tr('نسخ', 'Copy'),
                icon: Icons.copy,
                onTap: () => copyText(context, out),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------- social image templates ----------
const _gradientPresets = <(String, Rgb, Rgb)>[
  ('Ocean', (10, 84, 255), (48, 209, 88)),
  ('Sunset', (255, 69, 58), (255, 159, 10)),
  ('Grape', (191, 90, 242), (255, 55, 95)),
  ('Midnight', (11, 18, 38), (16, 42, 86)),
  ('Forest', (10, 80, 50), (48, 209, 88)),
  ('Mono', (28, 28, 30), (72, 72, 74)),
  ('Sky', (100, 210, 255), (10, 132, 255)),
  ('Peach', (255, 183, 140), (255, 105, 180)),
];

/// Render a social template at EXACT pixel size via canvas.
Future<Uint8List> renderSocialPng({
  required int width,
  required int height,
  required String title,
  required String subtitle,
  required Rgb colorA,
  required Rgb colorB,
  required Rgb textColor,
  Uint8List? bgImageBytes,
  double titleScale = 1,
  bool alignLeft = false,
  double darken = 0.25,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final rect = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  canvas.drawRect(
    rect,
    Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(width.toDouble(), height.toDouble()),
        [_col(colorA), _col(colorB)],
      ),
  );
  if (bgImageBytes != null) {
    final codec = await ui.instantiateImageCodec(bgImageBytes);
    final frame = await codec.getNextFrame();
    final image = frame.image;
    final srcAspect = image.width / image.height;
    final dstAspect = width / height;
    Rect src;
    if (srcAspect > dstAspect) {
      final w = image.height * dstAspect;
      src = Rect.fromLTWH((image.width - w) / 2, 0, w, image.height.toDouble());
    } else {
      final h = image.width / dstAspect;
      src = Rect.fromLTWH(0, (image.height - h) / 2, image.width.toDouble(), h);
    }
    canvas.drawImageRect(
      image,
      src,
      rect,
      Paint()..filterQuality = FilterQuality.high,
    );
    canvas.drawRect(
      rect,
      Paint()..color = Colors.black.withValues(alpha: darken),
    );
  }
  final unit = math.min(width, height).toDouble();
  final pad = unit * 0.09;
  final maxTextW = width - pad * 2;
  final titleSize = unit * 0.105 * titleScale;
  final subSize = unit * 0.045 * titleScale;
  final align = alignLeft ? TextAlign.left : TextAlign.center;
  final titlePainter = TextPainter(
    text: TextSpan(
      text: title,
      style: TextStyle(
        fontSize: titleSize,
        fontWeight: FontWeight.w800,
        color: _col(textColor),
        fontFamily: 'Inter',
        height: 1.12,
      ),
    ),
    textAlign: align,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxTextW);
  final subPainter = TextPainter(
    text: TextSpan(
      text: subtitle,
      style: TextStyle(
        fontSize: subSize,
        fontWeight: FontWeight.w500,
        color: _col(textColor, 0.88),
        fontFamily: 'Inter',
        height: 1.3,
      ),
    ),
    textAlign: align,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxTextW);
  final gap = subtitle.trim().isEmpty ? 0.0 : unit * 0.035;
  final totalH =
      titlePainter.height +
      gap +
      (subtitle.trim().isEmpty ? 0 : subPainter.height);
  var y = (height - totalH) / 2;
  double xFor(TextPainter p) => alignLeft ? pad : (width - p.width) / 2;
  titlePainter.paint(canvas, Offset(xFor(titlePainter), y));
  y += titlePainter.height + gap;
  if (subtitle.trim().isNotEmpty) {
    subPainter.paint(canvas, Offset(xFor(subPainter), y));
  }
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

class SocialTemplateScreen extends StatefulWidget {
  final String titleEn;
  final String titleAr;
  final int width;
  final int height;
  final String defaultTitle;
  final String defaultSubtitle;
  final bool safeAreaGuide;
  const SocialTemplateScreen({
    super.key,
    required this.titleEn,
    required this.titleAr,
    required this.width,
    required this.height,
    this.defaultTitle = 'Your headline here',
    this.defaultSubtitle = 'A short supporting line',
    this.safeAreaGuide = false,
  });
  @override
  State<SocialTemplateScreen> createState() => _SocialTemplateState();
}

class _SocialTemplateState extends State<SocialTemplateScreen> {
  late final _title = TextEditingController(text: widget.defaultTitle);
  late final _subtitle = TextEditingController(text: widget.defaultSubtitle);
  int _preset = 0;
  Rgb _text = (255, 255, 255);
  Uint8List? _bgBytes;
  String? _bgName;
  double _scale = 1, _darken = 0.25;
  bool _alignLeft = false, _busy = false;
  @override
  void dispose() {
    _title.dispose();
    _subtitle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (_, a, b) = _gradientPresets[_preset];
    final aspect = widget.width / widget.height;
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: AspectRatio(
                  aspectRatio: aspect,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [_col(a), _col(b)],
                      ),
                      image: _bgBytes == null
                          ? null
                          : DecorationImage(
                              image: MemoryImage(_bgBytes!),
                              fit: BoxFit.cover,
                            ),
                    ),
                    child: Container(
                      color: _bgBytes == null
                          ? Colors.transparent
                          : Colors.black.withValues(alpha: _darken),
                      padding: const EdgeInsets.all(22),
                      alignment: _alignLeft
                          ? Alignment.centerLeft
                          : Alignment.center,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: _alignLeft
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          Text(
                            _title.text,
                            textAlign: _alignLeft
                                ? TextAlign.left
                                : TextAlign.center,
                            style: TextStyle(
                              color: _col(_text),
                              fontSize: (aspect < 0.8 ? 26 : 30) * _scale,
                              fontWeight: FontWeight.w800,
                              height: 1.12,
                            ),
                          ),
                          if (_subtitle.text.trim().isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              _subtitle.text,
                              textAlign: _alignLeft
                                  ? TextAlign.left
                                  : TextAlign.center,
                              style: TextStyle(
                                color: _col(_text, 0.88),
                                fontSize: 15 * _scale,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.safeAreaGuide)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(painter: _SafeAreaPainter()),
                  ),
                ),
            ],
          ),
          _sp(8),
          _statRow([
            (
              tr('حجم التصدير', 'Export size'),
              '${widget.width} × ${widget.height} PNG',
            ),
          ]),
          if (widget.safeAreaGuide)
            _note(
              'Dashed box = safe area visible on all devices (preview only, not exported).',
              'الإطار المتقطع = المنطقة الآمنة الظاهرة على كل الأجهزة (معاينة فقط ولا يُصدَّر).',
            ),
          _sp(),
          _textField(
            _title,
            tr('العنوان', 'Headline'),
            maxLines: 2,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _textField(
            _subtitle,
            tr('النص الفرعي', 'Subtitle'),
            maxLines: 2,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < _gradientPresets.length; i++)
                PressScale(
                  onTap: () => setState(() => _preset = i),
                  child: Container(
                    width: 52,
                    height: 38,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          _col(_gradientPresets[i].$2),
                          _col(_gradientPresets[i].$3),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: _preset == i ? kAccent : Colors.black12,
                        width: _preset == i ? 3 : 1,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _gradientPresets[i].$1,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          _sp(),
          PickFileCard(
            label: tr('صورة خلفية (اختياري)', 'Background photo (optional)'),
            fileName: _bgName,
            onPick: () async {
              final f = await pickOne(
                extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
              );
              if (f == null) return;
              setState(() {
                _bgBytes = f.bytes;
                _bgName = f.name;
              });
            },
          ),
          if (_bgBytes != null) ...[
            LabeledSlider(
              label: tr('تعتيم الخلفية', 'Background darken'),
              value: _darken * 100,
              min: 0,
              max: 85,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _darken = v / 100),
            ),
            GhostButton(
              label: tr('إزالة صورة الخلفية', 'Remove background photo'),
              icon: Icons.image_not_supported,
              onTap: () => setState(() {
                _bgBytes = null;
                _bgName = null;
              }),
            ),
            _sp(),
          ],
          LabeledSlider(
            label: tr('حجم النص', 'Text size'),
            value: _scale * 100,
            min: 50,
            max: 170,
            format: (v) => '${v.round()}%',
            onChanged: (v) => setState(() => _scale = v / 100),
          ),
          Row(
            children: [
              Expanded(child: Text(tr('محاذاة لليسار', 'Left align'))),
              Switch(
                value: _alignLeft,
                onChanged: (v) => setState(() => _alignLeft = v),
              ),
            ],
          ),
          _ColorField(
            label: tr('لون النص', 'Text colour'),
            value: _text,
            onChanged: (c) => setState(() => _text = c),
          ),
          _sp(),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ التصدير…', 'Exporting…')
                : tr(
                    'تصدير ${widget.width}×${widget.height} PNG',
                    'Export ${widget.width}×${widget.height} PNG',
                  ),
            icon: Icons.image,
            onTap: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    try {
                      final bytes = await renderSocialPng(
                        width: widget.width,
                        height: widget.height,
                        title: _title.text,
                        subtitle: _subtitle.text,
                        colorA: a,
                        colorB: b,
                        textColor: _text,
                        bgImageBytes: _bgBytes,
                        titleScale: _scale,
                        alignLeft: _alignLeft,
                        darken: _darken,
                      );
                      if (context.mounted) {
                        await _saveOrShare(
                          context,
                          bytes,
                          '${widget.width}x${widget.height}.png',
                        );
                      }
                    } finally {
                      if (mounted) setState(() => _busy = false);
                    }
                  },
          ),
        ],
      ),
    );
  }
}

class _SafeAreaPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    // YouTube banner safe area: 1235x338 centred in 2560x1440.
    final w = size.width * 1235 / 2560;
    final h = size.height * 338 / 1440;
    final rect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height / 2),
      width: w,
      height: h,
    );
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    const dash = 7.0;
    void dashedLine(Offset p1, Offset p2) {
      final total = (p2 - p1).distance;
      var t = 0.0;
      while (t < total) {
        final t2 = math.min(t + dash, total);
        canvas.drawLine(
          Offset.lerp(p1, p2, t / total)!,
          Offset.lerp(p1, p2, t2 / total)!,
          paint,
        );
        t += dash * 2;
      }
    }

    dashedLine(rect.topLeft, rect.topRight);
    dashedLine(rect.topRight, rect.bottomRight);
    dashedLine(rect.bottomRight, rect.bottomLeft);
    dashedLine(rect.bottomLeft, rect.topLeft);
  }

  @override
  bool shouldRepaint(_SafeAreaPainter old) => false;
}

class ProfilePictureScreen extends StatefulWidget {
  const ProfilePictureScreen({super.key});
  @override
  State<ProfilePictureScreen> createState() => _ProfilePictureState();
}

class _ProfilePictureState extends State<ProfilePictureScreen> {
  Uint8List? _bytes;
  String? _name;
  bool _round = true;
  double _zoom = 1;
  final _initials = TextEditingController(text: 'AB');
  int _preset = 0;
  @override
  void dispose() {
    _initials.dispose();
    super.dispose();
  }

  Uint8List _render() {
    const size = 1024;
    img.Image out;
    final src = _bytes == null ? null : img.decodeImage(_bytes!);
    if (src != null) {
      final baked = img.bakeOrientation(src);
      final side = (math.min(baked.width, baked.height) / _zoom).round();
      final cropped = img.copyCrop(
        baked,
        x: (baked.width - side) ~/ 2,
        y: (baked.height - side) ~/ 2,
        width: side,
        height: side,
      );
      out = img.copyResize(
        cropped,
        width: size,
        height: size,
        interpolation: img.Interpolation.cubic,
      );
      if (out.numChannels < 4) {
        out = out.convert(numChannels: 4);
      }
    } else {
      final (_, a, b) = _gradientPresets[_preset];
      out = img.Image(width: size, height: size, numChannels: 4);
      for (var y = 0; y < size; y++) {
        for (var x = 0; x < size; x++) {
          final t = (x + y) / (2 * size);
          out.setPixelRgba(
            x,
            y,
            (a.$1 + (b.$1 - a.$1) * t).round(),
            (a.$2 + (b.$2 - a.$2) * t).round(),
            (a.$3 + (b.$3 - a.$3) * t).round(),
            255,
          );
        }
      }
      // Initials drawn with the image package's bitmap font, scaled up.
      final text = _initials.text.trim().toUpperCase();
      if (text.isNotEmpty) {
        final tmp = img.Image(width: 200, height: 80, numChannels: 4);
        img.drawString(
          tmp,
          text,
          font: img.arial48,
          x: 10,
          y: 10,
          color: img.ColorRgba8(255, 255, 255, 255),
        );
        final scaled = img.copyResize(
          tmp,
          width: 640,
          height: 256,
          interpolation: img.Interpolation.cubic,
        );
        img.compositeImage(
          out,
          scaled,
          dstX: (size - 640) ~/ 2,
          dstY: (size - 256) ~/ 2,
        );
      }
    }
    if (_round) {
      final r = size / 2;
      for (var y = 0; y < size; y++) {
        for (var x = 0; x < size; x++) {
          final dx = x - r + 0.5, dy = y - r + 0.5;
          if (dx * dx + dy * dy > r * r) {
            final p = out.getPixel(x, y);
            out.setPixelRgba(x, y, p.r.toInt(), p.g.toInt(), p.b.toInt(), 0);
          }
        }
      }
    }
    return img.encodePng(out);
  }

  @override
  Widget build(BuildContext context) {
    final (_, a, b) = _gradientPresets[_preset];
    return ToolScaffold(
      title: tr('صانع الصورة الشخصية', 'Profile Picture Maker'),
      child: ToolBody(
        children: [
          Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_round ? 110 : 24),
              child: Container(
                width: 220,
                height: 220,
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [_col(a), _col(b)]),
                  image: _bytes == null
                      ? null
                      : DecorationImage(
                          image: MemoryImage(_bytes!),
                          fit: BoxFit.cover,
                          scale: 1 / _zoom,
                        ),
                ),
                alignment: Alignment.center,
                child: _bytes == null
                    ? Text(
                        _initials.text.toUpperCase(),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 72,
                          fontWeight: FontWeight.w800,
                        ),
                      )
                    : null,
              ),
            ),
          ),
          _sp(),
          PickFileCard(
            label: tr('اختر صورتك', 'Pick your photo'),
            fileName: _name,
            onPick: () async {
              final f = await pickOne(
                extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
              );
              if (f == null) return;
              setState(() {
                _bytes = f.bytes;
                _name = f.name;
              });
            },
          ),
          if (_bytes != null)
            LabeledSlider(
              label: tr('التقريب', 'Zoom'),
              value: _zoom * 100,
              min: 100,
              max: 300,
              format: (v) => '${(v / 100).toStringAsFixed(1)}×',
              onChanged: (v) => setState(() => _zoom = v / 100),
            ),
          if (_bytes == null) ...[
            _sp(),
            _textField(
              _initials,
              tr('الأحرف الأولى', 'Initials'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(),
            Wrap(
              spacing: 8,
              children: [
                for (var i = 0; i < _gradientPresets.length; i++)
                  PressScale(
                    onTap: () => setState(() => _preset = i),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            _col(_gradientPresets[i].$2),
                            _col(_gradientPresets[i].$3),
                          ],
                        ),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _preset == i ? kAccent : Colors.black12,
                          width: _preset == i ? 3 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          _sp(),
          SegControl<bool>(
            options: [
              (true, tr('دائري', 'Round')),
              (false, tr('مربع', 'Square')),
            ],
            value: _round,
            onChanged: (v) => setState(() => _round = v),
          ),
          _sp(),
          _statRow([(tr('حجم التصدير', 'Export size'), '1024 × 1024 PNG')]),
          _sp(),
          PrimaryButton(
            label: tr('تصدير PNG', 'Export PNG'),
            icon: Icons.image,
            onTap: () async {
              final bytes = _render();
              if (context.mounted) {
                await _saveOrShare(context, bytes, 'profile.png');
              }
            },
          ),
          _note(
            'Round export has transparent corners.',
            'التصدير الدائري بزوايا شفافة.',
          ),
        ],
      ),
    );
  }
}

const _socialSizes = <(String, int, int)>[
  ('Instagram post 1080×1080', 1080, 1080),
  ('Instagram portrait 1080×1350', 1080, 1350),
  ('Instagram story 1080×1920', 1080, 1920),
  ('X post 1600×900', 1600, 900),
  ('X header 1500×500', 1500, 500),
  ('Facebook post 1200×630', 1200, 630),
  ('LinkedIn post 1200×627', 1200, 627),
  ('LinkedIn banner 1584×396', 1584, 396),
  ('YouTube thumbnail 1280×720', 1280, 720),
  ('YouTube banner 2560×1440', 2560, 1440),
  ('TikTok 1080×1920', 1080, 1920),
  ('Pinterest pin 1000×1500', 1000, 1500),
];

/// Resize [bytes] to exactly [w]×[h]: fill=crop, fit=pad with [bg].
Uint8List resizeSocialImage(
  Uint8List bytes,
  int w,
  int h, {
  required bool fill,
  Rgb bg = (255, 255, 255),
}) {
  final src = img.decodeImage(bytes);
  if (src == null) return Uint8List(0);
  final baked = img.bakeOrientation(src);
  if (fill) {
    final targetAspect = w / h;
    final srcAspect = baked.width / baked.height;
    img.Image cropped;
    if (srcAspect > targetAspect) {
      final cw = (baked.height * targetAspect).round();
      cropped = img.copyCrop(
        baked,
        x: (baked.width - cw) ~/ 2,
        y: 0,
        width: cw,
        height: baked.height,
      );
    } else {
      final ch = (baked.width / targetAspect).round();
      cropped = img.copyCrop(
        baked,
        x: 0,
        y: (baked.height - ch) ~/ 2,
        width: baked.width,
        height: ch,
      );
    }
    return img.encodePng(
      img.copyResize(
        cropped,
        width: w,
        height: h,
        interpolation: img.Interpolation.cubic,
      ),
    );
  }
  final scale = math.min(w / baked.width, h / baked.height);
  final rw = math.max(1, (baked.width * scale).round());
  final rh = math.max(1, (baked.height * scale).round());
  final resized = img.copyResize(
    baked,
    width: rw,
    height: rh,
    interpolation: img.Interpolation.cubic,
  );
  final out = img.Image(width: w, height: h, numChannels: 4);
  img.fill(out, color: img.ColorRgba8(bg.$1, bg.$2, bg.$3, 255));
  img.compositeImage(out, resized, dstX: (w - rw) ~/ 2, dstY: (h - rh) ~/ 2);
  return img.encodePng(out);
}

class SocialResizerScreen extends StatefulWidget {
  const SocialResizerScreen({super.key});
  @override
  State<SocialResizerScreen> createState() => _SocialResizerState();
}

class _SocialResizerState extends State<SocialResizerScreen> {
  Uint8List? _bytes;
  String? _name;
  int _sel = 0;
  bool _fill = true;
  Rgb _bg = (255, 255, 255);
  @override
  Widget build(BuildContext context) {
    final (label, w, h) = _socialSizes[_sel];
    return ToolScaffold(
      title: tr('مغيّر حجم صور التواصل', 'Social Image Resizer'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر صورة', 'Pick an image'),
            fileName: _name,
            onPick: () async {
              final f = await pickOne(
                extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
              );
              if (f == null) return;
              setState(() {
                _bytes = f.bytes;
                _name = f.name;
              });
            },
          ),
          if (_bytes != null) ...[
            _sp(),
            Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: w / h,
                  child: Container(
                    color: _col(_bg),
                    child: Image.memory(
                      _bytes!,
                      fit: _fill ? BoxFit.cover : BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ),
          ],
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < _socialSizes.length; i++)
                ChoiceChip(
                  label: Text(_socialSizes[i].$1),
                  selected: _sel == i,
                  onSelected: (_) => setState(() => _sel = i),
                ),
            ],
          ),
          _sp(),
          SegControl<bool>(
            options: [
              (true, tr('ملء وقص', 'Fill / crop')),
              (false, tr('احتواء وحشو', 'Fit / pad')),
            ],
            value: _fill,
            onChanged: (v) => setState(() => _fill = v),
          ),
          if (!_fill) ...[
            _sp(),
            _ColorField(
              label: tr('لون الحشو', 'Pad colour'),
              value: _bg,
              onChanged: (c) => setState(() => _bg = c),
            ),
          ],
          _sp(),
          _statRow([(tr('الناتج', 'Output'), '$label PNG')]),
          _sp(),
          PrimaryButton(
            label: tr('تصدير $w×$h', 'Export $w×$h'),
            icon: Icons.image,
            onTap: _bytes == null
                ? null
                : () async {
                    final out = resizeSocialImage(
                      _bytes!,
                      w,
                      h,
                      fill: _fill,
                      bg: _bg,
                    );
                    if (out.isEmpty) {
                      if (mounted) {
                        snack(
                          context,
                          tr(
                            'تعذّرت قراءة الصورة',
                            'Could not read that image',
                          ),
                        );
                      }
                      return;
                    }
                    if (mounted) {
                      await _saveOrShare(context, out, 'social-${w}x$h.png');
                    }
                  },
          ),
        ],
      ),
    );
  }
}

// ---------- social text tools ----------
class _TextOut extends StatelessWidget {
  final String text;
  const _TextOut(this.text);
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutputBox(text: text, maxLines: 16),
        _sp(10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            PrimaryButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: text.isEmpty ? null : () => copyText(context, text),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: text.isEmpty ? null : () => shareText(text),
            ),
          ],
        ),
      ],
    );
  }
}

class CaptionScreen extends StatefulWidget {
  const CaptionScreen({super.key});
  @override
  State<CaptionScreen> createState() => _CaptionState();
}

class _CaptionState extends State<CaptionScreen> {
  String _mode = 'caption'; // caption | bio | username
  final _input = TextEditingController(
    text:
        'Golden hour at the studio #photography\n\n'
        'New series drops Friday. #goldenhour #studiolife',
  );
  bool _moveTags = true;
  final _name = TextEditingController(text: 'Alex');
  final _role = TextEditingController(text: 'Photographer');
  final _keywords = TextEditingController(text: 'portraits, travel, light');
  @override
  void dispose() {
    for (final c in [_input, _name, _role, _keywords]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final out = DesignLogic.captionFormat(_input.text, moveHashtags: _moveTags);
    return ToolScaffold(
      title: tr('منسّق التعليقات', 'Caption Formatter'),
      child: ToolBody(
        children: [
          SegControl<String>(
            options: [
              ('caption', tr('تعليق', 'Caption')),
              ('bio', tr('سيرة ذاتية', 'Bio ideas')),
              ('username', tr('اسم مستخدم', 'Usernames')),
            ],
            value: _mode,
            onChanged: (v) => setState(() => _mode = v),
          ),
          _sp(),
          if (_mode == 'caption') ...[
            _textField(
              _input,
              tr('التعليق', 'Caption'),
              maxLines: 7,
              onChanged: (_) => setState(() {}),
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr('نقل الهاشتاغات للأسفل', 'Move hashtags to the end'),
                  ),
                ),
                Switch(
                  value: _moveTags,
                  onChanged: (v) => setState(() => _moveTags = v),
                ),
              ],
            ),
            _statRow([
              (tr('أحرف', 'Characters'), '${out.length} / 2200'),
              (
                tr('هاشتاغات', 'Hashtags'),
                '${DesignLogic.extractHashtags(_input.text).length} / 30',
              ),
            ]),
            _sp(),
            _TextOut(out),
            _note(
              'Blank lines use an invisible separator so Instagram keeps them.',
              'الأسطر الفارغة تستخدم فاصلًا غير مرئي ليحتفظ بها إنستغرام.',
            ),
          ] else ...[
            _textField(
              _name,
              tr('الاسم', 'Name'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(),
            if (_mode == 'bio') ...[
              _textField(
                _role,
                tr('الدور / المهنة', 'Role'),
                onChanged: (_) => setState(() {}),
              ),
              _sp(),
            ],
            _textField(
              _keywords,
              _mode == 'bio'
                  ? tr('كلمات مفتاحية', 'Keywords (comma separated)')
                  : tr('كلمة مفتاحية', 'Keyword'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(),
            if (_mode == 'bio')
              for (final idea in DesignLogic.bioIdeas(
                _name.text,
                _role.text,
                _keywords.text,
              ))
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: PressScale(
                    onTap: () => copyText(context, idea),
                    child: Glass(
                      radius: 14,
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Expanded(child: Text(idea)),
                          const Icon(Icons.copy, size: 18),
                        ],
                      ),
                    ),
                  ),
                )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final u in DesignLogic.usernameIdeas(
                    _name.text,
                    _keywords.text.split(',').first,
                  ))
                    ActionChip(
                      label: Text('@$u'),
                      onPressed: () => copyText(context, u),
                    ),
                ],
              ),
            _note(
              'Tap any idea to copy it. Username availability is not checked (offline).',
              'اضغط أي فكرة لنسخها. توفر اسم المستخدم لا يُفحص (دون اتصال).',
            ),
          ],
        ],
      ),
    );
  }
}

class HashtagScreen extends StatefulWidget {
  const HashtagScreen({super.key});
  @override
  State<HashtagScreen> createState() => _HashtagState();
}

class _HashtagState extends State<HashtagScreen> {
  final _input = TextEditingController(
    text: 'travel photography, golden hour, #wanderlust',
  );
  bool _generate = false;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tags = _generate
        ? DesignLogic.generateHashtags(_input.text)
        : DesignLogic.formatHashtags(_input.text);
    return ToolScaffold(
      title: tr('منسّق الهاشتاغات', 'Hashtag Formatter'),
      child: ToolBody(
        children: [
          SegControl<bool>(
            options: [
              (false, tr('تنسيق', 'Format')),
              (true, tr('توليد أفكار', 'Generate ideas')),
            ],
            value: _generate,
            onChanged: (v) => setState(() => _generate = v),
          ),
          _sp(),
          _textField(
            _input,
            _generate
                ? tr('كلمات مفتاحية', 'Keywords')
                : tr('هاشتاغات / عبارات', 'Hashtags or phrases'),
            maxLines: 4,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _statRow([
            (tr('العدد', 'Count'), '${tags.length}'),
            ('Instagram', tags.length <= 30 ? '≤30 OK' : '>30 ⚠'),
          ]),
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in tags)
                ActionChip(
                  label: Text(t),
                  onPressed: () => copyText(context, t),
                ),
            ],
          ),
          _sp(),
          _TextOut(tags.join(' ')),
          _note(
            'CamelCase improves screen-reader accessibility (#GoldenHour).',
            'كتابة CamelCase تحسّن قراءة قارئات الشاشة.',
          ),
        ],
      ),
    );
  }
}

class LineBreakScreen extends StatefulWidget {
  const LineBreakScreen({super.key});
  @override
  State<LineBreakScreen> createState() => _LineBreakState();
}

class _LineBreakState extends State<LineBreakScreen> {
  final _input = TextEditingController(
    text: 'First line\n\n\nSecond paragraph\nThird line',
  );
  String _mode = 'preserve';
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final out = DesignLogic.lineBreakFormat(_input.text, _mode);
    return ToolScaffold(
      title: tr('منسّق فواصل الأسطر', 'Line Break Formatter'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('النص', 'Text'),
            maxLines: 8,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (mode, label) in [
                ('preserve', tr('حفظ الفراغات', 'Preserve blanks')),
                ('single', tr('سطر واحد', 'Single spacing')),
                ('double', tr('سطر فارغ بينها', 'Double spacing')),
                ('spaces', tr('فقرة واحدة', 'One paragraph')),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _mode == mode,
                  onSelected: (_) => setState(() => _mode = mode),
                ),
            ],
          ),
          _sp(),
          _TextOut(out),
          _note(
            'Preserve mode inserts an invisible separator on blank lines so '
                'Instagram/TikTok keep your spacing when pasting.',
            'وضع الحفظ يضيف فاصلًا غير مرئي في الأسطر الفارغة ليحتفظ إنستغرام/تيك توك بالتنسيق.',
          ),
        ],
      ),
    );
  }
}

class SocialCounterScreen extends StatefulWidget {
  const SocialCounterScreen({super.key});
  @override
  State<SocialCounterScreen> createState() => _SocialCounterState();
}

class _SocialCounterState extends State<SocialCounterScreen> {
  final _input = TextEditingController();
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = _input.text;
    final chars = text.runes.length;
    final words = text.trim().isEmpty
        ? 0
        : text.trim().split(RegExp(r'\s+')).length;
    return ToolScaffold(
      title: tr('عدّاد أحرف التواصل', 'Social Character Counter'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('اكتب أو الصق النص', 'Type or paste text'),
            maxLines: 7,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _statRow([
            (tr('أحرف', 'Characters'), '$chars'),
            (tr('كلمات', 'Words'), '$words'),
            (
              tr('أسطر', 'Lines'),
              '${text.isEmpty ? 0 : text.split('\n').length}',
            ),
            (
              tr('هاشتاغات', 'Hashtags'),
              '${DesignLogic.extractHashtags(text).length}',
            ),
            (
              tr('إشارات', 'Mentions'),
              '${DesignLogic.extractMentions(text).length}',
            ),
          ]),
          _sp(),
          for (final e in DesignLogic.socialLimits.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          e.key,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Text(
                        '$chars / ${e.value}',
                        style: TextStyle(
                          color: chars > e.value ? Colors.red : Colors.grey,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: (chars / e.value).clamp(0, 1).toDouble(),
                    color: chars > e.value ? Colors.red : kAccent,
                    backgroundColor: Colors.grey.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(6),
                    minHeight: 7,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class ThreadSplitterScreen extends StatefulWidget {
  const ThreadSplitterScreen({super.key});
  @override
  State<ThreadSplitterScreen> createState() => _ThreadState();
}

class _ThreadState extends State<ThreadSplitterScreen> {
  final _input = TextEditingController(
    text:
        'Shipping a small tool every week beats planning a big one for a year. '
        'Each release teaches you what users actually do, not what they say. '
        'Feedback compounds, scope stays honest, and motivation survives because '
        'progress is visible. Start with the smallest useful version, publish it, '
        'then iterate in public.',
  );
  int _limit = 280;
  bool _numbering = true;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final posts = DesignLogic.splitThread(
      _input.text,
      _limit,
      numbering: _numbering,
    );
    return ToolScaffold(
      title: tr('مقسّم السلاسل', 'Thread Splitter'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('النص الطويل', 'Long text'),
            maxLines: 8,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, limit) in [
                ('X 280', 280),
                ('Bluesky 300', 300),
                ('Threads 500', 500),
                ('Mastodon 500', 500),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: _limit == limit,
                  onSelected: (_) => setState(() => _limit = limit),
                ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: Text(tr('ترقيم المنشورات (1/5)', 'Number posts (1/5)')),
              ),
              Switch(
                value: _numbering,
                onChanged: (v) => setState(() => _numbering = v),
              ),
            ],
          ),
          _statRow([
            (tr('منشورات', 'Posts'), '${posts.length}'),
            (
              tr('أطول منشور', 'Longest'),
              posts.isEmpty
                  ? '0'
                  : '${posts.map((p) => p.length).reduce(math.max)} / $_limit',
            ),
          ]),
          _sp(),
          for (var i = 0; i < posts.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            posts[i],
                            style: const TextStyle(fontSize: 15),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy, size: 19),
                          onPressed: () => copyText(context, posts[i]),
                        ),
                      ],
                    ),
                    Text(
                      '${posts[i].length} / $_limit',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ),
          if (posts.isNotEmpty)
            PrimaryButton(
              label: tr('نسخ الكل', 'Copy all'),
              icon: Icons.copy_all,
              onTap: () => copyText(context, posts.join('\n\n')),
            ),
        ],
      ),
    );
  }
}

class UrlCleanerScreen extends StatefulWidget {
  const UrlCleanerScreen({super.key});
  @override
  State<UrlCleanerScreen> createState() => _UrlCleanerState();
}

class _UrlCleanerState extends State<UrlCleanerScreen> {
  final _input = TextEditingController(
    text:
        'https://example.com/post?id=42&utm_source=newsletter'
        '&utm_campaign=launch&fbclid=IwAR123&gclid=xyz',
  );
  bool _keepUtm = false;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final out = DesignLogic.cleanUrl(_input.text, keepUtm: _keepUtm);
    final removed = _input.text.length - out.length;
    return ToolScaffold(
      title: tr('منظّف الروابط', 'URL Cleaner'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            'URL',
            maxLines: 3,
            onChanged: (_) => setState(() {}),
          ),
          Row(
            children: [
              Expanded(
                child: Text(tr('إبقاء معاملات UTM', 'Keep UTM parameters')),
              ),
              Switch(
                value: _keepUtm,
                onChanged: (v) => setState(() => _keepUtm = v),
              ),
            ],
          ),
          _statRow([(tr('أحرف محذوفة', 'Characters removed'), '$removed')]),
          _sp(),
          _TextOut(out),
          _note(
            'Strips utm_*, fbclid, gclid, msclkid, igshid, mc_cid and similar '
                'tracking parameters; real parameters (id, page, q…) are kept.',
            'يحذف معاملات التتبع ويبقي المعاملات الحقيقية.',
          ),
        ],
      ),
    );
  }
}

class UtmBuilderScreen extends StatefulWidget {
  const UtmBuilderScreen({super.key});
  @override
  State<UtmBuilderScreen> createState() => _UtmState();
}

class _UtmState extends State<UtmBuilderScreen> {
  final _url = TextEditingController(text: 'https://example.com/landing');
  final _source = TextEditingController(text: 'instagram');
  final _medium = TextEditingController(text: 'social');
  final _campaign = TextEditingController(text: 'spring_launch');
  final _term = TextEditingController();
  final _content = TextEditingController();
  @override
  void dispose() {
    for (final c in [_url, _source, _medium, _campaign, _term, _content]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final out = DesignLogic.buildUtm(
      _url.text,
      source: _source.text,
      medium: _medium.text,
      campaign: _campaign.text,
      term: _term.text,
      content: _content.text,
    );
    Widget field(TextEditingController c, String label, String hint) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _textField(
        c,
        label,
        hint: hint,
        onChanged: (_) => setState(() {}),
      ),
    );
    return ToolScaffold(
      title: tr('منشئ روابط UTM', 'UTM Link Builder'),
      child: ToolBody(
        children: [
          field(
            _url,
            tr('رابط الصفحة', 'Page URL'),
            'https://example.com/page',
          ),
          field(_source, 'utm_source *', 'instagram / newsletter / google'),
          field(_medium, 'utm_medium *', 'social / email / cpc'),
          field(_campaign, 'utm_campaign *', 'spring_launch'),
          field(
            _term,
            'utm_term',
            tr('كلمة مفتاحية (اختياري)', 'paid keyword (optional)'),
          ),
          field(
            _content,
            'utm_content',
            tr('تمييز الإعلان (اختياري)', 'ad variant (optional)'),
          ),
          _TextOut(out),
          _note(
            'Values are lower-cased and spaces become underscores for clean analytics.',
            'تُحوَّل القيم لأحرف صغيرة والمسافات لشرطات سفلية.',
          ),
        ],
      ),
    );
  }
}

class UnicodeTextScreen extends StatefulWidget {
  final String styleName;
  final String titleEn;
  final String titleAr;
  const UnicodeTextScreen({
    super.key,
    required this.styleName,
    required this.titleEn,
    required this.titleAr,
  });
  @override
  State<UnicodeTextScreen> createState() => _UnicodeTextState();
}

class _UnicodeTextState extends State<UnicodeTextScreen> {
  final _input = TextEditingController(text: 'Hello World 123');
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fn = unicodeStyles[widget.styleName]!;
    final out = fn(_input.text);
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('النص', 'Your text'),
            maxLines: 3,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(20),
            child: SelectableText(
              out,
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
            ),
          ),
          _sp(),
          _TextOut(out),
          _note(
            'Works anywhere Unicode text works — bios, captions, usernames. '
                'Latin letters/digits are styled; other scripts pass through.',
            'يعمل في أي مكان يقبل نص Unicode. تُنسَّق الحروف اللاتينية والأرقام.',
          ),
        ],
      ),
    );
  }
}

class FancyTextScreen extends StatefulWidget {
  const FancyTextScreen({super.key});
  @override
  State<FancyTextScreen> createState() => _FancyState();
}

class _FancyState extends State<FancyTextScreen> {
  final _input = TextEditingController(text: 'Fancy Text');
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('مولّد النصوص المزخرفة', 'Fancy Text Generator'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('النص', 'Your text'),
            maxLines: 2,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          _statRow([(tr('الأنماط', 'Styles'), '${unicodeStyles.length}')]),
          _sp(),
          for (final e in unicodeStyles.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: PressScale(
                onTap: () => copyText(context, e.value(_input.text)),
                child: Glass(
                  radius: 14,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.value(_input.text),
                              style: const TextStyle(fontSize: 19),
                            ),
                            Text(
                              e.key,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.copy, size: 18),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class ExtractScreen extends StatefulWidget {
  final bool mentions;
  const ExtractScreen({super.key, this.mentions = false});
  @override
  State<ExtractScreen> createState() => _ExtractState();
}

class _ExtractState extends State<ExtractScreen> {
  final _input = TextEditingController(
    text:
        'Great day with @alex and @sara.dev! #travel #GoldenHour '
        '#travel — thanks @alex',
  );
  bool _onePerLine = true;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.mentions
        ? DesignLogic.extractMentions(_input.text)
        : DesignLogic.extractHashtags(_input.text);
    final out = _onePerLine ? items.join('\n') : items.join(' ');
    return ToolScaffold(
      title: widget.mentions
          ? tr('استخراج الإشارات', 'Extract Mentions')
          : tr('استخراج الهاشتاغات', 'Extract Hashtags'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('النص', 'Text'),
            maxLines: 7,
            onChanged: (_) => setState(() {}),
          ),
          Row(
            children: [
              Expanded(child: Text(tr('واحد في كل سطر', 'One per line'))),
              Switch(
                value: _onePerLine,
                onChanged: (v) => setState(() => _onePerLine = v),
              ),
            ],
          ),
          _statRow([
            (tr('وجدنا (بدون تكرار)', 'Found (unique)'), '${items.length}'),
          ]),
          _sp(),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final i in items)
                ActionChip(
                  label: Text(i),
                  onPressed: () => copyText(context, i),
                ),
            ],
          ),
          _sp(),
          _TextOut(out),
        ],
      ),
    );
  }
}

class LoremScreen extends StatefulWidget {
  const LoremScreen({super.key});
  @override
  State<LoremScreen> createState() => _LoremState();
}

class _LoremState extends State<LoremScreen> {
  double _paragraphs = 3, _sentences = 4;
  bool _arabic = false;
  int _seed = 42;
  @override
  Widget build(BuildContext context) {
    final out = DesignLogic.lorem(
      paragraphs: _paragraphs.round(),
      sentences: _sentences.round(),
      arabic: _arabic,
      seed: _seed,
    );
    return ToolScaffold(
      title: tr('مولّد لوريم إبسوم', 'Lorem Ipsum'),
      child: ToolBody(
        children: [
          SegControl<bool>(
            options: const [(false, 'Lorem (Latin)'), (true, 'عربي تجريبي')],
            value: _arabic,
            onChanged: (v) => setState(() => _arabic = v),
          ),
          _sp(),
          LabeledSlider(
            label: tr('فقرات', 'Paragraphs'),
            value: _paragraphs,
            min: 1,
            max: 12,
            divisions: 11,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _paragraphs = v),
          ),
          LabeledSlider(
            label: tr('جمل لكل فقرة', 'Sentences per paragraph'),
            value: _sentences,
            min: 1,
            max: 12,
            divisions: 11,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _sentences = v),
          ),
          GhostButton(
            label: tr('توليد جديد', 'Regenerate'),
            icon: Icons.refresh,
            onTap: () => setState(() => _seed = math.Random().nextInt(100000)),
          ),
          _sp(),
          _statRow([
            (tr('كلمات', 'Words'), '${out.split(RegExp(r'\s+')).length}'),
            (tr('أحرف', 'Characters'), '${out.length}'),
          ]),
          _sp(),
          _TextOut(out),
        ],
      ),
    );
  }
}
