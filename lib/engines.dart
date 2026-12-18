import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

// ---------- CSV ----------
class Csv {
  static List<List<String>> parse(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    var field = StringBuffer();
    var inQuotes = false;
    var i = 0;
    final s = text.replaceAll('\r\n', '\n');
    while (i < s.length) {
      final c = s[i];
      if (inQuotes) {
        if (c == '"') {
          if (i + 1 < s.length && s[i + 1] == '"') {
            field.write('"');
            i += 2;
            continue;
          }
          inQuotes = false;
          i++;
          continue;
        }
        field.write(c);
        i++;
        continue;
      }
      if (c == '"') {
        inQuotes = true;
        i++;
      } else if (c == ',') {
        row.add(field.toString());
        field = StringBuffer();
        i++;
      } else if (c == '\n') {
        row.add(field.toString());
        field = StringBuffer();
        rows.add(row);
        row = [];
        i++;
      } else {
        field.write(c);
        i++;
      }
    }
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows
        .where((r) => r.length > 1 || r.first.trim().isNotEmpty)
        .toList();
  }

  static String encode(List<List<String>> rows) {
    String esc(String v) =>
        (v.contains(',') || v.contains('"') || v.contains('\n'))
        ? '"${v.replaceAll('"', '""')}"'
        : v;
    return rows.map((r) => r.map(esc).join(',')).join('\n');
  }

  static Map<String, double> columnStats(List<List<String>> rows, int col) {
    final nums = <double>[];
    for (var i = 1; i < rows.length; i++) {
      if (col < rows[i].length) {
        final v = double.tryParse(rows[i][col].replaceAll(',', ''));
        if (v != null) nums.add(v);
      }
    }
    if (nums.isEmpty) return {};
    nums.sort();
    final sum = nums.reduce((a, b) => a + b);
    return {
      'count': nums.length.toDouble(),
      'sum': sum,
      'avg': sum / nums.length,
      'min': nums.first,
      'max': nums.last,
      'median': nums.length.isOdd
          ? nums[nums.length ~/ 2]
          : (nums[nums.length ~/ 2 - 1] + nums[nums.length ~/ 2]) / 2,
    };
  }
}

// ---------- JSON ----------
class JsonTools {
  static String format(String text, {int indent = 2}) {
    final v = jsonDecode(text);
    return JsonEncoder.withIndent(' ' * indent).convert(v);
  }

  static String minify(String text) => jsonEncode(jsonDecode(text));

  static Map<String, int> stats(String text) {
    final v = jsonDecode(text);
    var objects = 0, arrays = 0, strings = 0, numbers = 0, bools = 0, nulls = 0;
    var maxDepth = 0;
    void walk(Object? o, int d) {
      if (d > maxDepth) maxDepth = d;
      if (o is Map) {
        objects++;
        for (final e in o.values) {
          walk(e, d + 1);
        }
      } else if (o is List) {
        arrays++;
        for (final e in o) {
          walk(e, d + 1);
        }
      } else if (o is String) {
        strings++;
      } else if (o is num) {
        numbers++;
      } else if (o is bool) {
        bools++;
      } else if (o == null) {
        nulls++;
      }
    }

    walk(v, 0);
    return {
      'objects': objects,
      'arrays': arrays,
      'strings': strings,
      'numbers': numbers,
      'booleans': bools,
      'nulls': nulls,
      'maxDepth': maxDepth,
    };
  }
}

// ---------- Units ----------
class UnitCat {
  final String id;
  final String ar;
  final String en;
  final Map<String, double> factors; // to base
  const UnitCat(this.id, this.ar, this.en, this.factors);
}

const unitCats = <UnitCat>[
  UnitCat('length', 'الطول', 'Length', {
    'mm': 0.001,
    'cm': 0.01,
    'm': 1,
    'km': 1000,
    'in': 0.0254,
    'ft': 0.3048,
    'yd': 0.9144,
    'mi': 1609.344,
  }),
  UnitCat('mass', 'الكتلة', 'Mass', {
    'mg': 0.000001,
    'g': 0.001,
    'kg': 1,
    't': 1000,
    'oz': 0.028349523125,
    'lb': 0.45359237,
  }),
  UnitCat('volume', 'الحجم', 'Volume', {
    'ml': 0.001,
    'l': 1,
    'm3': 1000,
    'cup': 0.236588,
    'gal': 3.785412,
  }),
  UnitCat('area', 'المساحة', 'Area', {
    'cm2': 0.0001,
    'm2': 1,
    'ha': 10000,
    'km2': 1000000,
    'ft2': 0.09290304,
    'acre': 4046.8564224,
  }),
  UnitCat('speed', 'السرعة', 'Speed', {
    'm/s': 1,
    'km/h': 0.2777778,
    'mph': 0.44704,
    'kn': 0.514444,
  }),
  UnitCat('data', 'البيانات', 'Data', {
    'B': 1,
    'KB': 1000,
    'MB': 1000000,
    'GB': 1000000000,
    'KiB': 1024,
    'MiB': 1048576,
    'GiB': 1073741824,
  }),
  UnitCat('time', 'الوقت', 'Time', {
    's': 1,
    'min': 60,
    'h': 3600,
    'day': 86400,
    'week': 604800,
  }),
];

double convertUnit(UnitCat cat, double value, String from, String to) =>
    value * cat.factors[from]! / cat.factors[to]!;

double convertTemp(double v, String from, String to) {
  final c = switch (from) {
    'C' => v,
    'F' => (v - 32) * 5 / 9,
    _ => v - 273.15,
  };
  return switch (to) {
    'C' => c,
    'F' => c * 9 / 5 + 32,
    _ => c + 273.15,
  };
}

// ---------- Password ----------
class PasswordGen {
  static String generate({
    int length = 16,
    bool lower = true,
    bool upper = true,
    bool digits = true,
    bool symbols = true,
    bool avoidAmbiguous = false,
  }) {
    var pool = '';
    if (lower) pool += 'abcdefghijkmnopqrstuvwxyz';
    if (upper) pool += 'ABCDEFGHJKLMNPQRSTUVWXYZ';
    if (digits) pool += '23456789';
    if (symbols) pool += '!@#\$%^&*()-_=+[]{};:,.?';
    if (!avoidAmbiguous) {
      if (lower) pool += 'l';
      if (upper) pool += 'IO';
      if (digits) pool += '01';
    }
    if (pool.isEmpty) pool = 'abcdefghijkmnopqrstuvwxyz';
    final rnd = Random.secure();
    return List.generate(length, (_) => pool[rnd.nextInt(pool.length)]).join();
  }

  static double entropyBits(String pw, int poolSize) =>
      pw.isEmpty ? 0 : pw.length * (log(poolSize) / ln2);
}

// ---------- Word stats ----------
class WordStats {
  final int words, chars, charsNoSpaces, sentences, paragraphs, lines;
  final double readingMinutes;
  final List<MapEntry<String, int>> topWords;
  const WordStats(
    this.words,
    this.chars,
    this.charsNoSpaces,
    this.sentences,
    this.paragraphs,
    this.lines,
    this.readingMinutes,
    this.topWords,
  );

  static WordStats analyze(String text) {
    final words = text.trim().isEmpty
        ? <String>[]
        : text.trim().split(RegExp(r'\s+'));
    final sentences = text
        .split(RegExp(r'[.!؟?]+'))
        .where((s) => s.trim().isNotEmpty)
        .length;
    final paragraphs = text
        .split(RegExp(r'\n\s*\n'))
        .where((s) => s.trim().isNotEmpty)
        .length;
    final freq = <String, int>{};
    for (final w in words) {
      final k = w.toLowerCase().replaceAll(RegExp(r'[^\w\u0600-\u06FF]'), '');
      if (k.length > 2) freq[k] = (freq[k] ?? 0) + 1;
    }
    final top = freq.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return WordStats(
      words.length,
      text.length,
      text.replaceAll(RegExp(r'\s'), '').length,
      sentences,
      paragraphs,
      text.isEmpty ? 0 : text.split('\n').length,
      words.length / 200,
      top.take(10).toList(),
    );
  }
}

// ---------- Markdown ----------
class Markdown {
  static String toHtml(String md) {
    String esc(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    String inline(String s) {
      var r = esc(s);
      r = r.replaceAllMapped(
        RegExp(r'\*\*(.+?)\*\*'),
        (m) => '<strong>${m[1]}</strong>',
      );
      r = r.replaceAllMapped(RegExp(r'\*(.+?)\*'), (m) => '<em>${m[1]}</em>');
      r = r.replaceAllMapped(
        RegExp(r'`([^`]+)`'),
        (m) => '<code>${m[1]}</code>',
      );
      r = r.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
        (m) => '<a href="${m[2]}">${m[1]}</a>',
      );
      return r;
    }

    final out = StringBuffer();
    var inList = false;
    var inCode = false;
    for (final line in md.split('\n')) {
      if (line.trim().startsWith('```')) {
        out.writeln(inCode ? '</code></pre>' : '<pre><code>');
        inCode = !inCode;
        continue;
      }
      if (inCode) {
        out.writeln(esc(line));
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)').firstMatch(line);
      final li = RegExp(r'^\s*[-*]\s+(.*)').firstMatch(line);
      final ol = RegExp(r'^\s*\d+\.\s+(.*)').firstMatch(line);
      if (li != null || ol != null) {
        if (!inList) {
          out.writeln(ol != null ? '<ol>' : '<ul>');
          inList = true;
        }
        out.writeln('<li>${inline((li ?? ol)![1]!)}</li>');
        continue;
      }
      if (inList) {
        out.writeln('</ul>');
        inList = false;
      }
      if (h != null) {
        out.writeln('<h${h[1]!.length}>${inline(h[2]!)}</h${h[1]!.length}>');
      } else if (line.trim().startsWith('> ')) {
        out.writeln(
          '<blockquote>${inline(line.trim().substring(2))}</blockquote>',
        );
      } else if (line.trim() == '---') {
        out.writeln('<hr>');
      } else if (line.trim().isNotEmpty) {
        out.writeln('<p>${inline(line)}</p>');
      }
    }
    if (inList) out.writeln('</ul>');
    if (inCode) out.writeln('</code></pre>');
    return out.toString();
  }
}

// ---------- ZIP ----------
class ZipTools {
  static Uint8List create(Map<String, Uint8List> files) {
    final archive = Archive();
    files.forEach((name, bytes) {
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static List<String> listEntries(Uint8List bytes) {
    final a = ZipDecoder().decodeBytes(bytes);
    return a.files.map((f) => '${f.name} (${f.size})').toList();
  }
}

// ---------- File inspector ----------
class FileInspect {
  static String magicType(Uint8List b) {
    bool starts(List<int> sig, [int off = 0]) {
      if (b.length < off + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (b[off + i] != sig[i]) return false;
      }
      return true;
    }

    if (starts([0x89, 0x50, 0x4E, 0x47])) return 'PNG image';
    if (starts([0xFF, 0xD8, 0xFF])) return 'JPEG image';
    if (starts('GIF8'.codeUnits)) return 'GIF image';
    if (starts('RIFF'.codeUnits) && starts('WEBP'.codeUnits, 8)) {
      return 'WebP image';
    }
    if (starts('%PDF'.codeUnits)) return 'PDF document';
    if (starts([0x50, 0x4B, 0x03, 0x04])) return 'ZIP archive (or OOXML/APK)';
    if (starts([0x1F, 0x8B])) return 'GZIP archive';
    if (starts('ID3'.codeUnits) || starts([0xFF, 0xFB])) return 'MP3 audio';
    if (starts('ftyp'.codeUnits, 4)) return 'MP4/MOV video';
    if (starts([0x42, 0x4D])) return 'BMP image';
    if (starts([0x7F, 0x45, 0x4C, 0x46])) return 'ELF binary';
    if (starts('MZ'.codeUnits)) return 'Windows executable';
    final sample = b.take(512).toList();
    final printable = sample
        .where((c) => c == 9 || c == 10 || c == 13 || c >= 32)
        .length;
    if (sample.isNotEmpty && printable / sample.length > 0.95) {
      return 'Text file';
    }
    return 'Unknown binary';
  }

  static String sha256Hex(Uint8List b) => sha256.convert(b).toString();
  static String md5Hex(Uint8List b) => md5.convert(b).toString();

  static String hexPreview(Uint8List b, {int maxBytes = 256}) {
    final out = StringBuffer();
    final n = min(b.length, maxBytes);
    for (var i = 0; i < n; i += 16) {
      out.write(i.toRadixString(16).padLeft(8, '0'));
      out.write('  ');
      for (var j = 0; j < 16; j++) {
        if (i + j < n) {
          out.write(b[i + j].toRadixString(16).padLeft(2, '0'));
          out.write(' ');
        } else {
          out.write('   ');
        }
      }
      out.write(' ');
      for (var j = 0; j < 16 && i + j < n; j++) {
        final c = b[i + j];
        out.write(c >= 32 && c < 127 ? String.fromCharCode(c) : '.');
      }
      out.writeln();
    }
    return out.toString();
  }
}

// ---------- Color ----------
class ColorTools {
  static String hex(int r, int g, int b) =>
      '#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}'
          .toUpperCase();

  static (int, int, int)? parseHex(String s) {
    final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(s.trim());
    if (m == null) return null;
    final v = int.parse(m[1]!, radix: 16);
    return ((v >> 16) & 255, (v >> 8) & 255, v & 255);
  }

  static List<(int, int, int)> palette(int r, int g, int b) {
    (int, int, int) scale(double f) => (
      (r * f).clamp(0, 255).round(),
      (g * f).clamp(0, 255).round(),
      (b * f).clamp(0, 255).round(),
    );
    (int, int, int) mixWhite(double f) => (
      (r + (255 - r) * f).round(),
      (g + (255 - g) * f).round(),
      (b + (255 - b) * f).round(),
    );
    return [
      scale(0.45),
      scale(0.7),
      (r, g, b),
      mixWhite(0.35),
      mixWhite(0.65),
      (255 - r, 255 - g, 255 - b),
    ];
  }
}
