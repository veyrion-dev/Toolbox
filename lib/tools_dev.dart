// Developer tools (batch 7): 64 tools from build-specs/dev.md.
// Pure logic lives in [DevLogic] (unit-tested); screens below are thin UI.
// Everything runs offline except the HTTP Client, which sends a request
// only when the user explicitly taps Send.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core.dart';

// ===========================================================================
// Pure logic
// ===========================================================================
class DevLogic {
  DevLogic._();

  // ---- Base32 (RFC 4648) ----
  static const _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  static String base32Encode(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(_b32[(buffer >> bits) & 31]);
      }
    }
    if (bits > 0) out.write(_b32[(buffer << (5 - bits)) & 31]);
    while (out.length % 8 != 0) {
      out.write('=');
    }
    return out.toString();
  }

  static List<int> base32Decode(String input) {
    final s = input.toUpperCase().replaceAll(RegExp(r'[\s=]'), '');
    final out = <int>[];
    var buffer = 0, bits = 0;
    for (final ch in s.split('')) {
      final v = _b32.indexOf(ch);
      if (v < 0) throw FormatException('Invalid Base32 character: $ch');
      buffer = (buffer << 5) | v;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.add((buffer >> bits) & 0xFF);
      }
    }
    return out;
  }

  // ---- Base64 ----
  static String base64EncodeText(String text, {bool urlSafe = false}) {
    var r = base64Encode(utf8.encode(text));
    if (urlSafe) r = r.replaceAll('+', '-').replaceAll('/', '_');
    return r;
  }

  static List<int> base64DecodeBytes(String input) {
    var s = input.trim().replaceAll(RegExp(r'\s'), '');
    if (s.contains(',')) s = s.split(',').last; // data URI
    s = s.replaceAll('-', '+').replaceAll('_', '/');
    while (s.length % 4 != 0) {
      s += '=';
    }
    return base64Decode(s);
  }

  static String base64DecodeText(String input) =>
      utf8.decode(base64DecodeBytes(input), allowMalformed: false);

  // ---- Hex ----
  static String hexEncode(String text, {String sep = '', bool upper = false}) {
    final parts = utf8
        .encode(text)
        .map((b) => b.toRadixString(16).padLeft(2, '0'));
    final r = parts.join(sep);
    return upper ? r.toUpperCase() : r;
  }

  static List<int> hexDecodeBytes(String input) {
    var s = input.trim().toLowerCase();
    if (s.startsWith('0x')) s = s.substring(2);
    s = s.replaceAll(RegExp(r'[\s,:;-]'), '').replaceAll('0x', '');
    if (s.isEmpty) return [];
    if (!RegExp(r'^[0-9a-f]+$').hasMatch(s)) {
      throw const FormatException('Invalid hex characters');
    }
    if (s.length.isOdd) s = '0$s';
    return [
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ];
  }

  static String hexDecode(String input) =>
      utf8.decode(hexDecodeBytes(input), allowMalformed: false);

  // ---- HTML entities ----
  static const Map<String, String> htmlEntities = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': '\u00A0',
    'copy': '©',
    'reg': '®',
    'trade': '™',
    'hellip': '…',
    'mdash': '—',
    'ndash': '–',
    'lsquo': '‘',
    'rsquo': '’',
    'ldquo': '“',
    'rdquo': '”',
    'laquo': '«',
    'raquo': '»',
    'deg': '°',
    'plusmn': '±',
    'times': '×',
    'divide': '÷',
    'frac12': '½',
    'frac14': '¼',
    'frac34': '¾',
    'sup2': '²',
    'sup3': '³',
    'micro': 'µ',
    'para': '¶',
    'sect': '§',
    'euro': '€',
    'pound': '£',
    'yen': '¥',
    'cent': '¢',
    'curren': '¤',
    'brvbar': '¦',
    'uml': '¨',
    'ordf': 'ª',
    'ordm': 'º',
    'iexcl': '¡',
    'iquest': '¿',
    'szlig': 'ß',
    'agrave': 'à',
    'aacute': 'á',
    'acirc': 'â',
    'atilde': 'ã',
    'auml': 'ä',
    'aring': 'å',
    'aelig': 'æ',
    'ccedil': 'ç',
    'egrave': 'è',
    'eacute': 'é',
    'ecirc': 'ê',
    'euml': 'ë',
    'igrave': 'ì',
    'iacute': 'í',
    'icirc': 'î',
    'iuml': 'ï',
    'ntilde': 'ñ',
    'ograve': 'ò',
    'oacute': 'ó',
    'ocirc': 'ô',
    'otilde': 'õ',
    'ouml': 'ö',
    'oslash': 'ø',
    'ugrave': 'ù',
    'uacute': 'ú',
    'ucirc': 'û',
    'uuml': 'ü',
    'yacute': 'ý',
    'yuml': 'ÿ',
    'Agrave': 'À',
    'Aacute': 'Á',
    'Acirc': 'Â',
    'Atilde': 'Ã',
    'Auml': 'Ä',
    'Aring': 'Å',
    'AElig': 'Æ',
    'Ccedil': 'Ç',
    'Egrave': 'È',
    'Eacute': 'É',
    'Ecirc': 'Ê',
    'Euml': 'Ë',
    'Igrave': 'Ì',
    'Iacute': 'Í',
    'Icirc': 'Î',
    'Iuml': 'Ï',
    'Ntilde': 'Ñ',
    'Ograve': 'Ò',
    'Oacute': 'Ó',
    'Ocirc': 'Ô',
    'Otilde': 'Õ',
    'Ouml': 'Ö',
    'Oslash': 'Ø',
    'Ugrave': 'Ù',
    'Uacute': 'Ú',
    'Ucirc': 'Û',
    'Uuml': 'Ü',
    'Yacute': 'Ý',
    'alpha': 'α',
    'beta': 'β',
    'gamma': 'γ',
    'delta': 'δ',
    'epsilon': 'ε',
    'theta': 'θ',
    'lambda': 'λ',
    'mu': 'μ',
    'pi': 'π',
    'sigma': 'σ',
    'phi': 'φ',
    'omega': 'ω',
    'Alpha': 'Α',
    'Beta': 'Β',
    'Gamma': 'Γ',
    'Delta': 'Δ',
    'Theta': 'Θ',
    'Lambda': 'Λ',
    'Pi': 'Π',
    'Sigma': 'Σ',
    'Phi': 'Φ',
    'Omega': 'Ω',
    'larr': '←',
    'uarr': '↑',
    'rarr': '→',
    'darr': '↓',
    'harr': '↔',
    'minus': '−',
    'lowast': '∗',
    'radic': '√',
    'infin': '∞',
    'ne': '≠',
    'le': '≤',
    'ge': '≥',
    'asymp': '≈',
    'equiv': '≡',
    'sum': '∑',
    'prod': '∏',
    'int': '∫',
    'part': '∂',
    'nabla': '∇',
    'isin': '∈',
    'notin': '∉',
    'and': '∧',
    'or': '∨',
    'not': '¬',
    'cap': '∩',
    'cup': '∪',
    'perp': '⊥',
    'sdot': '⋅',
    'bull': '•',
    'dagger': '†',
    'Dagger': '‡',
    'permil': '‰',
    'prime': '′',
    'Prime': '″',
    'oline': '‾',
    'frasl': '⁄',
    'spades': '♠',
    'clubs': '♣',
    'hearts': '♥',
    'diams': '♦',
    'check': '✓',
    'cross': '✗',
    'star': '★',
    'phone': '☎',
    'female': '♀',
    'male': '♂',
    'sun': '☀',
    'cloud': '☁',
    'snow': '❄',
    'music': '♪',
  };

  static String htmlEncode(String text, {bool nonAscii = false}) {
    final out = StringBuffer();
    for (final r in text.runes) {
      switch (r) {
        case 38:
          out.write('&amp;');
        case 60:
          out.write('&lt;');
        case 62:
          out.write('&gt;');
        case 34:
          out.write('&quot;');
        case 39:
          out.write('&#39;');
        default:
          if (nonAscii && r > 127) {
            out.write('&#$r;');
          } else {
            out.writeCharCode(r);
          }
      }
    }
    return out.toString();
  }

  static String htmlDecode(String text) {
    return text.replaceAllMapped(
      RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z][a-zA-Z0-9]+);?'),
      (m) {
        final body = m.group(1)!;
        if (body.startsWith('#x') || body.startsWith('#X')) {
          final v = int.tryParse(body.substring(2), radix: 16);
          return v == null ? m.group(0)! : String.fromCharCode(v);
        }
        if (body.startsWith('#')) {
          final v = int.tryParse(body.substring(1));
          return v == null ? m.group(0)! : String.fromCharCode(v);
        }
        return htmlEntities[body] ?? m.group(0)!;
      },
    );
  }

  // ---- ROT / Caesar ----
  static String rot(String text, int shift) {
    final s = ((shift % 26) + 26) % 26;
    return String.fromCharCodes(
      text.codeUnits.map((c) {
        if (c >= 65 && c <= 90) return 65 + (c - 65 + s) % 26;
        if (c >= 97 && c <= 122) return 97 + (c - 97 + s) % 26;
        return c;
      }),
    );
  }

  static String rot13(String text) {
    return String.fromCharCodes(
      text.codeUnits.map((c) {
        if (c >= 65 && c <= 90) return 65 + (c - 65 + 13) % 26;
        if (c >= 97 && c <= 122) return 97 + (c - 97 + 13) % 26;
        return c;
      }),
    );
  }

  // ---- Morse ----
  static const Map<String, String> _morse = {
    'A': '.-',
    'B': '-...',
    'C': '-.-.',
    'D': '-..',
    'E': '.',
    'F': '..-.',
    'G': '--.',
    'H': '....',
    'I': '..',
    'J': '.---',
    'K': '-.-',
    'L': '.-..',
    'M': '--',
    'N': '-.',
    'O': '---',
    'P': '.--.',
    'Q': '--.-',
    'R': '.-.',
    'S': '...',
    'T': '-',
    'U': '..-',
    'V': '...-',
    'W': '.--',
    'X': '-..-',
    'Y': '-.--',
    'Z': '--..',
    '0': '-----',
    '1': '.----',
    '2': '..---',
    '3': '...--',
    '4': '....-',
    '5': '.....',
    '6': '-....',
    '7': '--...',
    '8': '---..',
    '9': '----.',
    '.': '.-.-.-',
    ',': '--..--',
    '?': '..--..',
    "'": '.----.',
    '!': '-.-.--',
    '/': '-..-.',
    '(': '-.--.',
    ')': '-.--.-',
    '&': '.-...',
    ':': '---...',
    ';': '-.-.-.',
    '=': '-...-',
    '+': '.-.-.',
    '-': '-....-',
    '_': '..--.-',
    '"': '.-..-.',
    r'$': '...-..-',
    '@': '.--.-.',
  };
  static String textToMorse(String text) => text
      .toUpperCase()
      .split('')
      .map((c) => c == ' ' ? '/' : (_morse[c] ?? ''))
      .where((e) => e.isNotEmpty)
      .join(' ');

  static String morseToText(String morse) {
    final rev = {for (final e in _morse.entries) e.value: e.key};
    return morse
        .trim()
        .split(RegExp(r'\s*/\s*|\s{2,}'))
        .map(
          (word) => word
              .trim()
              .split(RegExp(r'\s+'))
              .map((code) => code.isEmpty ? '' : (rev[code] ?? '�'))
              .join(),
        )
        .join(' ');
  }

  // ---- ASCII / binary / octal / unicode ----
  static String textToAsciiCodes(String text, {String sep = ' '}) =>
      utf8.encode(text).join(sep);

  static String asciiCodesToText(String input) {
    final nums = RegExp(r'\d+')
        .allMatches(input)
        .map((m) => int.parse(m.group(0)!))
        .toList();
    for (final n in nums) {
      if (n > 255) throw FormatException('Byte value out of range: $n');
    }
    return utf8.decode(nums, allowMalformed: false);
  }

  static String textToBinary(String text) => utf8
      .encode(text)
      .map((b) => b.toRadixString(2).padLeft(8, '0'))
      .join(' ');

  static String binaryToText(String input) {
    final groups = RegExp(r'[01]+')
        .allMatches(input)
        .map((m) => m.group(0)!)
        .toList();
    if (groups.isEmpty) return '';
    final bytes = <int>[];
    if (groups.length == 1 && groups.first.length > 8) {
      final s = groups.first;
      for (var i = 0; i < s.length; i += 8) {
        bytes.add(
          int.parse(s.substring(i, math.min(i + 8, s.length)), radix: 2),
        );
      }
    } else {
      for (final g in groups) {
        if (g.length > 8) throw FormatException('Binary group too long: $g');
        bytes.add(int.parse(g, radix: 2));
      }
    }
    return utf8.decode(bytes, allowMalformed: false);
  }

  static String textToOctal(String text) => utf8
      .encode(text)
      .map((b) => b.toRadixString(8).padLeft(3, '0'))
      .join(' ');

  static String octalToText(String input) {
    final groups = RegExp(r'[0-7]+')
        .allMatches(input)
        .map((m) => m.group(0)!)
        .toList();
    final bytes = groups.map((g) {
      final v = int.parse(g, radix: 8);
      if (v > 255) throw FormatException('Octal byte out of range: $g');
      return v;
    }).toList();
    return utf8.decode(bytes, allowMalformed: false);
  }

  static String textToUnicodePoints(String text) => text.runes
      .map((r) => 'U+${r.toRadixString(16).toUpperCase().padLeft(4, '0')}')
      .join(' ');

  static String unicodePointsToText(String input) {
    final out = StringBuffer();
    for (final m in RegExp(
      r'(?:U\+|0x|\\u\{?)?([0-9a-fA-F]{2,6})\}?',
    ).allMatches(input)) {
      final v = int.parse(m.group(1)!, radix: 16);
      if (v > 0x10FFFF) throw FormatException('Code point out of range');
      out.writeCharCode(v);
    }
    return out.toString();
  }

  static String unicodeEscape(String text, {bool braces = false}) =>
      text.runes.map((r) {
        if (r < 128) return String.fromCharCode(r);
        final h = r.toRadixString(16).padLeft(4, '0');
        if (braces) return '\\u{$h}';
        if (r > 0xFFFF) {
          final v = r - 0x10000;
          final hi = 0xD800 + (v >> 10), lo = 0xDC00 + (v & 0x3FF);
          return '\\u${hi.toRadixString(16)}\\u${lo.toRadixString(16)}';
        }
        return '\\u$h';
      }).join();

  static String unicodeUnescape(String text) {
    var s = text.replaceAllMapped(
      RegExp(r'\\u\{([0-9a-fA-F]+)\}'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    s = s.replaceAllMapped(RegExp(r'\\u([0-9a-fA-F]{4})\\u([0-9a-fA-F]{4})'), (
      m,
    ) {
      final hi = int.parse(m.group(1)!, radix: 16);
      final lo = int.parse(m.group(2)!, radix: 16);
      if (hi >= 0xD800 && hi <= 0xDBFF && lo >= 0xDC00 && lo <= 0xDFFF) {
        return String.fromCharCode(
          0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00),
        );
      }
      return String.fromCharCodes([hi, lo]);
    });
    s = s.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    s = s.replaceAllMapped(
      RegExp(r'\\x([0-9a-fA-F]{2})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
    return s
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\t', '\t')
        .replaceAll(r'\r', '\r');
  }

  static String asciiTable({String query = ''}) {
    const names = {
      0: 'NUL',
      1: 'SOH',
      2: 'STX',
      3: 'ETX',
      4: 'EOT',
      5: 'ENQ',
      6: 'ACK',
      7: 'BEL',
      8: 'BS',
      9: 'TAB',
      10: 'LF',
      11: 'VT',
      12: 'FF',
      13: 'CR',
      14: 'SO',
      15: 'SI',
      16: 'DLE',
      17: 'DC1',
      18: 'DC2',
      19: 'DC3',
      20: 'DC4',
      21: 'NAK',
      22: 'SYN',
      23: 'ETB',
      24: 'CAN',
      25: 'EM',
      26: 'SUB',
      27: 'ESC',
      28: 'FS',
      29: 'GS',
      30: 'RS',
      31: 'US',
      32: 'SPACE',
      127: 'DEL',
    };
    final q = query.trim().toLowerCase();
    final lines = <String>['Dec  Hex  Oct  Bin       Char'];
    for (var i = 0; i < 128; i++) {
      final ch = names[i] ?? String.fromCharCode(i);
      final line =
          '${i.toString().padLeft(3)}  ${i.toRadixString(16).toUpperCase().padLeft(2, '0')}   ${i.toRadixString(8).padLeft(3, '0')}  ${i.toRadixString(2).padLeft(8, '0')}  $ch';
      if (q.isEmpty ||
          line.toLowerCase().contains(q) ||
          ch.toLowerCase() == q) {
        lines.add(line);
      }
    }
    return lines.join('\n');
  }

  // ---- URL ----
  static String urlEncode(String text, {bool component = true}) =>
      component ? Uri.encodeComponent(text) : Uri.encodeFull(text);

  static String urlDecode(String text) {
    try {
      return Uri.decodeComponent(text.replaceAll('+', ' '));
    } catch (_) {
      return Uri.decodeFull(text);
    }
  }

  static Map<String, String> parseQueryString(String input) {
    var s = input.trim();
    if (s.contains('?')) s = s.split('?').last;
    if (s.contains('#')) s = s.split('#').first;
    final out = <String, String>{};
    if (s.isEmpty) return out;
    for (final pair in s.split('&')) {
      if (pair.isEmpty) continue;
      final i = pair.indexOf('=');
      final k = i < 0 ? pair : pair.substring(0, i);
      final v = i < 0 ? '' : pair.substring(i + 1);
      out[urlDecode(k)] = urlDecode(v);
    }
    return out;
  }

  static String buildQueryString(
    Map<String, String> params, {
    bool leadingQuestion = true,
  }) {
    final body = params.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    return leadingQuestion && body.isNotEmpty ? '?$body' : body;
  }

  static String parseUrlReport(String input) {
    var s = input.trim();
    if (!s.contains('://')) s = 'https://$s';
    final u = Uri.parse(s);
    final b = StringBuffer()
      ..writeln('Protocol : ${u.scheme}')
      ..writeln('Host     : ${u.host}')
      ..writeln('Port     : ${u.hasPort ? u.port : '(default)'}')
      ..writeln('Path     : ${u.path.isEmpty ? '/' : u.path}')
      ..writeln('Segments : ${u.pathSegments.join(' / ')}');
    if (u.userInfo.isNotEmpty) b.writeln('UserInfo : ${u.userInfo}');
    if (u.query.isNotEmpty) {
      b.writeln('Query    : ${u.query}');
      u.queryParametersAll.forEach(
        (k, v) => b.writeln('  $k = ${v.join(', ')}'),
      );
    }
    if (u.fragment.isNotEmpty) b.writeln('Fragment : ${u.fragment}');
    b.write(
      'Origin   : ${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}',
    );
    return b.toString();
  }

  static const _trackingParams = {
    'utm_source',
    'utm_medium',
    'utm_campaign',
    'utm_term',
    'utm_content',
    'utm_id',
    'fbclid',
    'gclid',
    'dclid',
    'msclkid',
    'mc_cid',
    'mc_eid',
    'igshid',
    'ref_src',
    'ref_url',
    '_ga',
    'yclid',
    'twclid',
    'li_fat_id',
  };
  static String cleanUtm(String input) {
    final u = Uri.parse(input.trim());
    final kept = <String, List<String>>{};
    u.queryParametersAll.forEach((k, v) {
      if (!_trackingParams.contains(k.toLowerCase()) &&
          !k.toLowerCase().startsWith('utm_')) {
        kept[k] = v;
      }
    });
    return u.replace(queryParameters: kept.isEmpty ? null : kept).toString();
  }

  static String parseGithubUrl(String input) {
    var s = input.trim();
    s = s.replaceFirst(RegExp(r'^git@github\.com:'), 'https://github.com/');
    if (s.endsWith('.git')) s = s.substring(0, s.length - 4);
    if (!s.contains('://')) s = 'https://$s';
    final u = Uri.parse(s);
    if (!u.host.contains('github.com') &&
        !u.host.contains('githubusercontent')) {
      throw const FormatException('Not a GitHub URL');
    }
    final seg = u.pathSegments.where((e) => e.isNotEmpty).toList();
    if (seg.length < 2) throw const FormatException('Expected owner/repo');
    final owner = seg[0], repo = seg[1];
    final b = StringBuffer()
      ..writeln('Owner : $owner')
      ..writeln('Repo  : $repo');
    String? branch, path;
    if (seg.length >= 4 &&
        (seg[2] == 'blob' || seg[2] == 'tree' || seg[2] == 'raw')) {
      branch = seg[3];
      path = seg.skip(4).join('/');
      b.writeln('Type  : ${seg[2]}');
      b.writeln('Branch: $branch');
      if (path.isNotEmpty) b.writeln('Path  : $path');
    } else if (seg.length >= 3) {
      b.writeln('Section: ${seg.skip(2).join('/')}');
    }
    b
      ..writeln('HTTPS : https://github.com/$owner/$repo.git')
      ..writeln('SSH   : git@github.com:$owner/$repo.git')
      ..writeln('Clone : git clone https://github.com/$owner/$repo.git');
    if (branch != null && path != null && path.isNotEmpty) {
      b.write(
        'Raw   : https://raw.githubusercontent.com/$owner/$repo/$branch/$path',
      );
    } else {
      b.write('Issues: https://github.com/$owner/$repo/issues');
    }
    return b.toString();
  }

  // ---- Regex helpers ----
  static String regexEscape(String text) => text.replaceAllMapped(
    RegExp(r'[.*+?^${}()|[\]\\]'),
    (m) => '\\${m.group(0)}',
  );

  static RegExp buildRegExp(String pattern, String flags) {
    return RegExp(
      pattern,
      caseSensitive: !flags.contains('i'),
      multiLine: flags.contains('m'),
      dotAll: flags.contains('s'),
      unicode: flags.contains('u'),
    );
  }

  static String regexExtract(String pattern, String flags, String text) {
    final re = buildRegExp(pattern, flags);
    final matches = re.allMatches(text).toList();
    if (matches.isEmpty) return 'No matches.';
    final b = StringBuffer('${matches.length} match(es)\n');
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      b.writeln('[${i + 1}] "${m.group(0)}"  @${m.start}..${m.end}');
      for (var g = 1; g <= m.groupCount; g++) {
        b.writeln('    group $g: ${m.group(g) ?? '(null)'}');
      }
      for (final name in m.groupNames) {
        b.writeln('    <$name>: ${m.namedGroup(name)}');
      }
    }
    return b.toString().trimRight();
  }

  static String regexSplit(String pattern, String flags, String text) {
    final parts = text.split(buildRegExp(pattern, flags));
    final lines = [for (var i = 0; i < parts.length; i++) '[$i] ${parts[i]}'];
    return '${parts.length} part(s)\n${lines.join('\n')}';
  }

  // ---- Nano ID ----
  static const _nanoAlphabet =
      '_-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static String nanoId({int length = 21, math.Random? random}) {
    final r = random ?? math.Random.secure();
    return List.generate(
      length,
      (_) => _nanoAlphabet[r.nextInt(_nanoAlphabet.length)],
    ).join();
  }

  // ---- chmod ----
  static String chmodReport(String input, {String umask = '022'}) {
    final s = input.trim();
    int mode;
    if (RegExp(r'^[0-7]{3,4}$').hasMatch(s)) {
      mode = int.parse(s, radix: 8);
    } else if (RegExp(r'^[rwxstST-]{9}$').hasMatch(s)) {
      mode = 0;
      const bits = [256, 128, 64, 32, 16, 8, 4, 2, 1];
      for (var i = 0; i < 9; i++) {
        final c = s[i];
        if (c != '-') mode |= bits[i];
        if ((c == 's' || c == 'S') && i == 2) mode |= 0x800;
        if ((c == 's' || c == 'S') && i == 5) mode |= 0x400;
        if ((c == 't' || c == 'T') && i == 8) mode |= 0x200;
      }
    } else {
      throw const FormatException('Enter octal (755) or symbolic (rwxr-xr-x)');
    }
    String sym(int m) {
      const chars = 'rwxrwxrwx';
      final out = StringBuffer();
      for (var i = 0; i < 9; i++) {
        final bit = 1 << (8 - i);
        var c = (m & bit) != 0 ? chars[i] : '-';
        if (i == 2 && (m & 0x800) != 0) c = c == 'x' ? 's' : 'S';
        if (i == 5 && (m & 0x400) != 0) c = c == 'x' ? 's' : 'S';
        if (i == 8 && (m & 0x200) != 0) c = c == 'x' ? 't' : 'T';
        out.write(c);
      }
      return out.toString();
    }

    String who(int shift) {
      final v = (mode >> shift) & 7;
      return '${(v & 4) != 0 ? 'r' : '-'}${(v & 2) != 0 ? 'w' : '-'}${(v & 1) != 0 ? 'x' : '-'} ($v)';
    }

    final um = int.tryParse(umask.trim(), radix: 8) ?? 0x12;
    final fileDefault = 0x1B6 & ~um; // 666 & ~umask
    final dirDefault = 0x1FF & ~um; // 777 & ~umask
    return 'Octal    : ${mode.toRadixString(8).padLeft(3, '0')}\n'
        'Symbolic : ${sym(mode)}\n'
        'Owner    : ${who(6)}\nGroup    : ${who(3)}\nOthers   : ${who(0)}\n'
        'Special  : ${[if ((mode & 0x800) != 0) 'setuid', if ((mode & 0x400) != 0) 'setgid', if ((mode & 0x200) != 0) 'sticky'].join(', ').ifEmpty('none')}\n'
        'Command  : chmod ${mode.toRadixString(8).padLeft(3, '0')} file\n'
        'umask ${um.toRadixString(8).padLeft(3, '0')} → new file ${fileDefault.toRadixString(8).padLeft(3, '0')} (${sym(fileDefault)}), new dir ${dirDefault.toRadixString(8).padLeft(3, '0')} (${sym(dirDefault)})';
  }
}

extension _StrX on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

// ===========================================================================
// Networking: IPv4 / subnet / CIDR / IPv6
// ===========================================================================
class DevNet {
  DevNet._();
  static int parseIpv4(String s) {
    final parts = s.trim().split('.');
    if (parts.length != 4) throw FormatException('Invalid IPv4: $s');
    var v = 0;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null ||
          n < 0 ||
          n > 255 ||
          (p.length > 1 && p.startsWith('0'))) {
        throw FormatException('Invalid IPv4 octet: $p');
      }
      v = (v << 8) | n;
    }
    return v;
  }

  static String ipv4(int v) =>
      [24, 16, 8, 0].map((s) => ((v >> s) & 0xFF).toString()).join('.');

  static String ipConvert(String input) {
    final s = input.trim();
    int v;
    if (s.contains('.')) {
      v = parseIpv4(s);
    } else if (s.toLowerCase().startsWith('0x')) {
      v = int.parse(s.substring(2), radix: 16);
    } else if (RegExp(r'^[01]{32}$').hasMatch(s)) {
      v = int.parse(s, radix: 2);
    } else {
      v = int.parse(s);
    }
    if (v < 0 || v > 0xFFFFFFFF) {
      throw const FormatException('Out of IPv4 range');
    }
    final octets = [24, 16, 8, 0].map((sh) => (v >> sh) & 0xFF).toList();
    final cls = octets[0] < 128
        ? 'A'
        : octets[0] < 192
        ? 'B'
        : octets[0] < 224
        ? 'C'
        : octets[0] < 240
        ? 'D (multicast)'
        : 'E (reserved)';
    final priv =
        octets[0] == 10 ||
        (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
        (octets[0] == 192 && octets[1] == 168) ||
        octets[0] == 127;
    return 'IPv4      : ${ipv4(v)}\n'
        'Integer   : $v\n'
        'Hex       : 0x${v.toRadixString(16).toUpperCase().padLeft(8, '0')}\n'
        'Binary    : ${octets.map((o) => o.toRadixString(2).padLeft(8, '0')).join('.')}\n'
        'Reverse   : ${octets.reversed.join('.')}.in-addr.arpa\n'
        'IPv6 map  : ::ffff:${ipv4(v)}\n'
        'IPv6 hex  : ::ffff:${octets[0].toRadixString(16).padLeft(2, '0')}${octets[1].toRadixString(16).padLeft(2, '0')}:${octets[2].toRadixString(16).padLeft(2, '0')}${octets[3].toRadixString(16).padLeft(2, '0')}\n'
        'Class     : $cls\nScope     : ${priv ? 'Private / loopback' : 'Public'}';
  }

  static (int, int) parseCidr(String input) {
    final parts = input.trim().split('/');
    if (parts.length != 2) throw const FormatException('Use a.b.c.d/prefix');
    final ip = parseIpv4(parts[0]);
    int prefix;
    if (parts[1].contains('.')) {
      final mask = parseIpv4(parts[1]);
      prefix = 0;
      var m = mask;
      while (m != 0) {
        prefix += m & 1;
        m >>= 1;
      }
      // validate contiguous
      final expected = prefix == 0
          ? 0
          : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;
      if (mask != expected) {
        throw const FormatException('Non-contiguous netmask');
      }
    } else {
      prefix = int.parse(parts[1]);
    }
    if (prefix < 0 || prefix > 32) throw const FormatException('Prefix 0–32');
    return (ip, prefix);
  }

  static int maskOf(int prefix) =>
      prefix == 0 ? 0 : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;

  static String subnetReport(String input) {
    final (ip, prefix) = parseCidr(input);
    final mask = maskOf(prefix);
    final network = ip & mask;
    final broadcast = network | (~mask & 0xFFFFFFFF);
    final total = 1 << (32 - prefix);
    final usable = prefix >= 31 ? total : total - 2;
    final first = prefix >= 31 ? network : network + 1;
    final last = prefix >= 31 ? broadcast : broadcast - 1;
    return 'Network   : ${ipv4(network)}/$prefix\n'
        'Netmask   : ${ipv4(mask)}\n'
        'Wildcard  : ${ipv4(~mask & 0xFFFFFFFF)}\n'
        'Broadcast : ${ipv4(broadcast)}\n'
        'First host: ${ipv4(first)}\n'
        'Last host : ${ipv4(last)}\n'
        'Total     : $total addresses\n'
        'Usable    : $usable hosts${prefix == 31 ? ' (RFC 3021 point-to-point)' : ''}${prefix == 32 ? ' (host route)' : ''}\n'
        'Binary IP : ${[24, 16, 8, 0].map((s) => ((ip >> s) & 0xFF).toRadixString(2).padLeft(8, '0')).join('.')}';
  }

  static List<String> splitSubnet(String input, int newPrefix) {
    final (ip, prefix) = parseCidr(input);
    if (newPrefix < prefix || newPrefix > 32) {
      throw FormatException('New prefix must be $prefix–32');
    }
    final count = 1 << (newPrefix - prefix);
    if (count > 1024) {
      throw FormatException(
        'That is $count subnets — too many to list (max 1024)',
      );
    }
    final size = 1 << (32 - newPrefix);
    final base = ip & maskOf(prefix);
    return [
      for (var i = 0; i < count; i++)
        '${ipv4(base + i * size)}/$newPrefix  hosts ${newPrefix >= 31 ? size : size - 2}  range ${ipv4(base + i * size + (newPrefix >= 31 ? 0 : 1))} – ${ipv4(base + (i + 1) * size - 1 - (newPrefix >= 31 ? 0 : 1))}',
    ];
  }

  static List<String> rangeToCidr(String start, String end) {
    var a = parseIpv4(start), b = parseIpv4(end);
    if (a > b) throw const FormatException('Start must be ≤ end');
    final out = <String>[];
    while (a <= b) {
      var maxSize = a == 0 ? 32 : 0;
      if (a != 0) {
        var t = a;
        while ((t & 1) == 0 && maxSize < 32) {
          maxSize++;
          t >>= 1;
        }
      }
      final remaining = b - a + 1;
      var sizeBits = 0;
      while ((1 << (sizeBits + 1)) <= remaining) {
        sizeBits++;
      }
      final bits = math.min(maxSize, sizeBits);
      out.add('${ipv4(a)}/${32 - bits}');
      a += 1 << bits;
    }
    return out;
  }

  // ---- IPv6 ----
  static List<int> parseIpv6(String input) {
    var s = input.trim().toLowerCase();
    if (s.startsWith('[') && s.endsWith(']')) s = s.substring(1, s.length - 1);
    if (s.contains('.')) {
      final i = s.lastIndexOf(':');
      final v4 = parseIpv4(s.substring(i + 1));
      s = '${s.substring(0, i)}:${(v4 >> 16).toRadixString(16)}:${(v4 & 0xFFFF).toRadixString(16)}';
    }
    List<int> parsePart(String p) => p.isEmpty
        ? []
        : p.split(':').map((g) {
            if (g.isEmpty || g.length > 4) {
              throw FormatException('Bad IPv6 group: $g');
            }
            return int.parse(g, radix: 16);
          }).toList();
    final List<int> groups;
    if (s.contains('::')) {
      final halves = s.split('::');
      if (halves.length != 2) {
        throw const FormatException('Only one :: allowed');
      }
      final left = parsePart(halves[0]);
      final right = parsePart(halves[1]);
      if (left.length + right.length > 7) {
        throw const FormatException('Too many groups');
      }
      groups = [
        ...left,
        ...List.filled(8 - left.length - right.length, 0),
        ...right,
      ];
    } else {
      groups = parsePart(s);
      if (groups.length != 8) {
        throw const FormatException('IPv6 needs 8 groups or ::');
      }
    }
    return groups;
  }

  static String compressIpv6(List<int> g) {
    var bestStart = -1, bestLen = 0, curStart = -1, curLen = 0;
    for (var i = 0; i < 8; i++) {
      if (g[i] == 0) {
        if (curStart < 0) curStart = i;
        curLen++;
        if (curLen > bestLen) {
          bestLen = curLen;
          bestStart = curStart;
        }
      } else {
        curStart = -1;
        curLen = 0;
      }
    }
    if (bestLen < 2) {
      return g.map((e) => e.toRadixString(16)).join(':');
    }
    final left = g
        .sublist(0, bestStart)
        .map((e) => e.toRadixString(16))
        .join(':');
    final right = g
        .sublist(bestStart + bestLen)
        .map((e) => e.toRadixString(16))
        .join(':');
    return '$left::$right';
  }

  static String ipv6Report(String input) {
    var s = input.trim();
    int? prefix;
    if (s.contains('/')) {
      final p = s.split('/');
      s = p[0];
      prefix = int.parse(p[1]);
      if (prefix < 0 || prefix > 128) {
        throw const FormatException('Prefix 0–128');
      }
    }
    final g = parseIpv6(s);
    final expanded = g
        .map((e) => e.toRadixString(16).padLeft(4, '0'))
        .join(':');
    final type = g.every((e) => e == 0)
        ? 'Unspecified (::)'
        : (g.sublist(0, 7).every((e) => e == 0) && g[7] == 1)
        ? 'Loopback (::1)'
        : (g[0] & 0xFFC0) == 0xFE80
        ? 'Link-local (fe80::/10)'
        : (g[0] & 0xFE00) == 0xFC00
        ? 'Unique local (fc00::/7)'
        : (g[0] & 0xFF00) == 0xFF00
        ? 'Multicast (ff00::/8)'
        : (g[0] & 0xE000) == 0x2000
        ? 'Global unicast (2000::/3)'
        : 'Reserved / other';
    final b = StringBuffer()
      ..writeln('Compressed: ${compressIpv6(g)}')
      ..writeln('Expanded  : $expanded')
      ..writeln('Type      : $type')
      ..writeln(
        'Reverse   : ${expanded.replaceAll(':', '').split('').reversed.join('.')}.ip6.arpa',
      );
    if (g.sublist(0, 5).every((e) => e == 0) && g[5] == 0xFFFF) {
      b.writeln('IPv4-mapped: ${ipv4((g[6] << 16) | g[7])}');
    }
    if (prefix != null) {
      final net = List<int>.from(g);
      for (var i = 0; i < 8; i++) {
        final bitsHere = prefix - i * 16;
        if (bitsHere <= 0) {
          net[i] = 0;
        } else if (bitsHere < 16) {
          net[i] = g[i] & ((0xFFFF << (16 - bitsHere)) & 0xFFFF);
        }
      }
      final hostBits = 128 - prefix;
      b
        ..writeln('Network   : ${compressIpv6(net)}/$prefix')
        ..writeln(
          'Addresses : ${hostBits >= 64 ? '2^$hostBits' : (BigInt.one << hostBits).toString()}',
        );
    }
    return b.toString().trimRight();
  }
}

// ===========================================================================
// SemVer
// ===========================================================================
class SemVer implements Comparable<SemVer> {
  final int major, minor, patch;
  final List<String> pre;
  final String build;
  const SemVer(
    this.major,
    this.minor,
    this.patch, [
    this.pre = const [],
    this.build = '',
  ]);
  static SemVer parse(String input) {
    var s = input.trim();
    if (s.startsWith('v') || s.startsWith('=')) s = s.substring(1).trim();
    var build = '';
    if (s.contains('+')) {
      final i = s.indexOf('+');
      build = s.substring(i + 1);
      s = s.substring(0, i);
    }
    var pre = <String>[];
    if (s.contains('-')) {
      final i = s.indexOf('-');
      pre = s.substring(i + 1).split('.');
      s = s.substring(0, i);
    }
    final parts = s.split('.');
    if (parts.length > 3 || parts.any((p) => !RegExp(r'^\d+$').hasMatch(p))) {
      throw FormatException('Invalid version: $input');
    }
    final n = [...parts.map(int.parse), 0, 0];
    return SemVer(n[0], n[1], n[2], pre, build);
  }

  @override
  int compareTo(SemVer o) {
    for (final (a, b) in [
      (major, o.major),
      (minor, o.minor),
      (patch, o.patch),
    ]) {
      if (a != b) return a.compareTo(b);
    }
    if (pre.isEmpty && o.pre.isEmpty) return 0;
    if (pre.isEmpty) return 1;
    if (o.pre.isEmpty) return -1;
    for (var i = 0; i < math.max(pre.length, o.pre.length); i++) {
      if (i >= pre.length) return -1;
      if (i >= o.pre.length) return 1;
      final an = int.tryParse(pre[i]), bn = int.tryParse(o.pre[i]);
      if (an != null && bn != null) {
        if (an != bn) return an.compareTo(bn);
      } else if (an != null) {
        return -1;
      } else if (bn != null) {
        return 1;
      } else if (pre[i] != o.pre[i]) {
        return pre[i].compareTo(o.pre[i]);
      }
    }
    return 0;
  }

  SemVer bump(String kind) => switch (kind) {
    'major' => SemVer(major + 1, 0, 0),
    'minor' => SemVer(major, minor + 1, 0),
    'patch' => SemVer(major, minor, patch + 1),
    'prerelease' =>
      pre.isEmpty
          ? SemVer(major, minor, patch + 1, const ['0'])
          : SemVer(major, minor, patch, [
              ...pre.sublist(0, pre.length - 1),
              ((int.tryParse(pre.last) ?? 0) + 1).toString(),
            ]),
    _ => throw FormatException('Unknown bump: $kind'),
  };

  @override
  String toString() =>
      '$major.$minor.$patch${pre.isEmpty ? '' : '-${pre.join('.')}'}${build.isEmpty ? '' : '+$build'}';

  /// npm-style range: ^ ~ >= <= > < = exact, x/* wildcards, ||, hyphen, AND.
  static bool satisfies(SemVer v, String range) {
    return range.split('||').any((part) {
      part = part.trim();
      if (part.isEmpty || part == '*' || part.toLowerCase() == 'x') return true;
      final hyph = RegExp(r'^(\S+)\s+-\s+(\S+)$').firstMatch(part);
      if (hyph != null) {
        return v.compareTo(SemVer.parse(hyph.group(1)!)) >= 0 &&
            v.compareTo(SemVer.parse(hyph.group(2)!)) <= 0;
      }
      return part.split(RegExp(r'\s+')).every((tok) => _satisfiesOne(v, tok));
    });
  }

  static bool _satisfiesOne(SemVer v, String tok) {
    if (tok == '*' || tok.toLowerCase() == 'x') return true;
    var op = '=';
    var rest = tok;
    for (final o in ['>=', '<=', '>', '<', '=', '^', '~']) {
      if (tok.startsWith(o)) {
        op = o;
        rest = tok.substring(o.length);
        break;
      }
    }
    // wildcards 1.2.x / 1.x
    final lower = rest.toLowerCase();
    if (lower.contains('x') || lower.contains('*')) {
      final segs = lower.split('.');
      final nums = segs
          .takeWhile((s) => s != 'x' && s != '*')
          .map(int.parse)
          .toList();
      if (nums.isEmpty) return true;
      final lo = SemVer(nums[0], nums.length > 1 ? nums[1] : 0, 0);
      final hi = nums.length == 1
          ? SemVer(nums[0] + 1, 0, 0)
          : SemVer(nums[0], nums[1] + 1, 0);
      return v.compareTo(lo) >= 0 && v.compareTo(hi) < 0;
    }
    final t = SemVer.parse(rest);
    final c = v.compareTo(t);
    return switch (op) {
      '=' => c == 0,
      '>' => c > 0,
      '>=' => c >= 0,
      '<' => c < 0,
      '<=' => c <= 0,
      '~' => c >= 0 && v.compareTo(SemVer(t.major, t.minor + 1, 0)) < 0,
      '^' =>
        c >= 0 &&
            v.compareTo(
                  t.major > 0
                      ? SemVer(t.major + 1, 0, 0)
                      : t.minor > 0
                      ? SemVer(0, t.minor + 1, 0)
                      : SemVer(0, 0, t.patch + 1),
                ) <
                0,
      _ => false,
    };
  }
}

// ===========================================================================
// Cron
// ===========================================================================
class CronExpr {
  final Set<int> minute, hour, dom, month, dow;
  final bool domStar, dowStar;
  final bool hasSeconds;
  final Set<int> second;
  const CronExpr(
    this.minute,
    this.hour,
    this.dom,
    this.month,
    this.dow,
    this.domStar,
    this.dowStar, {
    this.hasSeconds = false,
    this.second = const {0},
  });

  static const _aliases = {
    '@yearly': '0 0 1 1 *',
    '@annually': '0 0 1 1 *',
    '@monthly': '0 0 1 * *',
    '@weekly': '0 0 * * 0',
    '@daily': '0 0 * * *',
    '@midnight': '0 0 * * *',
    '@hourly': '0 * * * *',
  };
  static const _months = {
    'JAN': 1,
    'FEB': 2,
    'MAR': 3,
    'APR': 4,
    'MAY': 5,
    'JUN': 6,
    'JUL': 7,
    'AUG': 8,
    'SEP': 9,
    'OCT': 10,
    'NOV': 11,
    'DEC': 12,
  };
  static const _days = {
    'SUN': 0,
    'MON': 1,
    'TUE': 2,
    'WED': 3,
    'THU': 4,
    'FRI': 5,
    'SAT': 6,
  };

  static Set<int> _field(String f, int min, int max, Map<String, int> names) {
    int val(String s) {
      final up = s.toUpperCase();
      if (names.containsKey(up)) return names[up]!;
      final n = int.tryParse(s);
      if (n == null) throw FormatException('Bad cron value: $s');
      return n;
    }

    final out = <int>{};
    for (final part in f.split(',')) {
      var base = part;
      var step = 1;
      if (part.contains('/')) {
        final p = part.split('/');
        base = p[0];
        step = int.parse(p[1]);
        if (step <= 0) throw const FormatException('Step must be > 0');
      }
      int lo, hi;
      if (base == '*') {
        lo = min;
        hi = max;
      } else if (base.contains('-')) {
        final p = base.split('-');
        lo = val(p[0]);
        hi = val(p[1]);
      } else {
        lo = hi = val(base);
        if (part.contains('/')) hi = max;
      }
      if (lo < min || hi > max || lo > hi) {
        throw FormatException('Cron value out of range ($min–$max): $part');
      }
      for (var i = lo; i <= hi; i += step) {
        out.add(i);
      }
    }
    return out;
  }

  static CronExpr parse(String input) {
    var s = input.trim().toLowerCase();
    if (_aliases.containsKey(s)) s = _aliases[s]!;
    final f = s.split(RegExp(r'\s+'));
    if (f.length != 5 && f.length != 6) {
      throw const FormatException('Cron needs 5 fields (or 6 with seconds)');
    }
    final o = f.length == 6 ? 1 : 0;
    final dowRaw = _field(f[o + 4], 0, 7, _days);
    return CronExpr(
      _field(f[o], 0, 59, const {}),
      _field(f[o + 1], 0, 23, const {}),
      _field(f[o + 2], 1, 31, const {}),
      _field(f[o + 3], 1, 12, _months),
      dowRaw.map((d) => d == 7 ? 0 : d).toSet(),
      f[o + 2] == '*',
      f[o + 4] == '*',
      hasSeconds: f.length == 6,
      second: f.length == 6 ? _field(f[0], 0, 59, const {}) : const {0},
    );
  }

  bool matches(DateTime t) {
    if (!minute.contains(t.minute) ||
        !hour.contains(t.hour) ||
        !month.contains(t.month)) {
      return false;
    }
    if (hasSeconds && !second.contains(t.second)) return false;
    final domOk = dom.contains(t.day);
    final dowOk = dow.contains(t.weekday % 7);
    if (domStar && dowStar) return true;
    if (domStar) return dowOk;
    if (dowStar) return domOk;
    return domOk || dowOk; // Vixie cron OR semantics
  }

  List<DateTime> nextRuns(DateTime from, int count) {
    final out = <DateTime>[];
    var t = hasSeconds
        ? DateTime(
            from.year,
            from.month,
            from.day,
            from.hour,
            from.minute,
            from.second,
          ).add(const Duration(seconds: 1))
        : DateTime(
            from.year,
            from.month,
            from.day,
            from.hour,
            from.minute,
          ).add(const Duration(minutes: 1));
    final limit = from.add(const Duration(days: 366 * 5));
    final step = hasSeconds
        ? const Duration(seconds: 1)
        : const Duration(minutes: 1);
    while (out.length < count && t.isBefore(limit)) {
      if (matches(t)) out.add(t);
      t = t.add(step);
    }
    return out;
  }

  String explain() {
    String fmt(Set<int> s, int total, String unit, [List<String>? names]) {
      if (s.length == total) return 'every $unit';
      final sorted = s.toList()..sort();
      final label = names == null
          ? sorted.join(', ')
          : sorted.map((i) => names[i]).join(', ');
      return 'at $unit $label';
    }

    const dayNames = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    const monNames = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final parts = <String>[
      if (hasSeconds) fmt(second, 60, 'second'),
      fmt(minute, 60, 'minute'),
      fmt(hour, 24, 'hour'),
      if (!domStar) fmt(dom, 31, 'day-of-month'),
      fmt(month, 12, 'month', monNames),
      if (!dowStar) fmt(dow, 7, 'weekday', dayNames),
    ];
    return 'Runs ${parts.join(', ')}.';
  }
}

// ===========================================================================
// Code formatters / minifiers (real tokenizers, string/comment aware)
// ===========================================================================
class DevFmt {
  DevFmt._();

  // ---- CSS ----
  static String cssMinify(String css) {
    final out = StringBuffer();
    var i = 0;
    String? pendingSpace;
    void emit(String tok) {
      if (pendingSpace != null &&
          out.isNotEmpty &&
          !'{}:;,>+~('.contains(out.toString()[out.length - 1]) &&
          !'{}:;,>+~)'.contains(tok[0])) {
        out.write(' ');
      }
      pendingSpace = null;
      out.write(tok);
    }

    while (i < css.length) {
      final c = css[i];
      if (c == '/' && i + 1 < css.length && css[i + 1] == '*') {
        final end = css.indexOf('*/', i + 2);
        i = end < 0 ? css.length : end + 2;
        pendingSpace = ' ';
      } else if (c == '"' || c == "'") {
        var j = i + 1;
        while (j < css.length && css[j] != c) {
          if (css[j] == r'\') j++;
          j++;
        }
        emit(css.substring(i, math.min(j + 1, css.length)));
        i = j + 1;
      } else if (RegExp(r'\s').hasMatch(c)) {
        pendingSpace = ' ';
        i++;
      } else if ('{}:;,>+~()'.contains(c)) {
        // keep space before '(' after media keywords like "and ("
        if (c == '(' && pendingSpace != null && out.isNotEmpty) {
          final tail = out.toString();
          if (RegExp(r'(and|or|not|only)$').hasMatch(tail)) out.write(' ');
        }
        pendingSpace = null;
        out.write(c);
        i++;
      } else {
        var j = i;
        while (j < css.length &&
            !RegExp(r'[\s{}:;,>+~()]').hasMatch(css[j]) &&
            !(css[j] == '/' && j + 1 < css.length && css[j + 1] == '*')) {
          j++;
        }
        var tok = css.substring(i, j);
        tok = tok.replaceAllMapped(
          RegExp(r'(^|[^0-9.])0(px|em|rem|%|vh|vw|s|ms|deg)\b'),
          (m) => '${m.group(1)}0',
        );
        tok = tok.replaceAllMapped(
          RegExp(r'(?<![0-9])0\.(\d)'),
          (m) => '.${m.group(1)}',
        );
        emit(tok);
        i = j;
      }
    }
    var r = out.toString().replaceAll(';}', '}').trim();
    return r;
  }

  static String cssFormat(String css) {
    final min = cssMinify(css);
    final out = StringBuffer();
    var indent = 0;
    var i = 0;
    while (i < min.length) {
      final c = min[i];
      if (c == '{') {
        out.write(' {\n');
        indent++;
        out.write('  ' * indent);
      } else if (c == '}') {
        indent = math.max(0, indent - 1);
        out.write('\n${'  ' * indent}}\n${'  ' * indent}');
      } else if (c == ';') {
        out.write(';\n${'  ' * indent}');
      } else if (c == ':' && indent > 0) {
        out.write(': ');
      } else {
        out.write(c);
      }
      i++;
    }
    return out
        .toString()
        .split('\n')
        .map((l) => l.trimRight())
        .where((l) => l.trim().isNotEmpty)
        .join('\n');
  }

  // ---- HTML ----
  static const _voidTags = {
    'area',
    'base',
    'br',
    'col',
    'embed',
    'hr',
    'img',
    'input',
    'link',
    'meta',
    'param',
    'source',
    'track',
    'wbr',
  };
  static const _rawTags = {'pre', 'textarea', 'script', 'style'};

  /// Tokenize HTML into tags / text / comments / doctype.
  static List<(String, String)> htmlTokens(String html) {
    final out = <(String, String)>[];
    var i = 0;
    while (i < html.length) {
      if (html.startsWith('<!--', i)) {
        final end = html.indexOf('-->', i);
        final j = end < 0 ? html.length : end + 3;
        out.add(('comment', html.substring(i, j)));
        i = j;
      } else if (html[i] == '<') {
        var j = i + 1;
        String? quote;
        while (j < html.length) {
          final c = html[j];
          if (quote != null) {
            if (c == quote) quote = null;
          } else if (c == '"' || c == "'") {
            quote = c;
          } else if (c == '>') {
            break;
          }
          j++;
        }
        final tag = html.substring(i, math.min(j + 1, html.length));
        out.add(('tag', tag));
        i = j + 1;
        // raw content
        final name = tagName(tag);
        if (name != null &&
            _rawTags.contains(name) &&
            !tag.startsWith('</') &&
            !tag.endsWith('/>')) {
          final close = html.toLowerCase().indexOf('</$name', i);
          if (close > i) {
            out.add(('raw', html.substring(i, close)));
            i = close;
          }
        }
      } else {
        var j = html.indexOf('<', i);
        if (j < 0) j = html.length;
        out.add(('text', html.substring(i, j)));
        i = j;
      }
    }
    return out;
  }

  static String? tagName(String tag) {
    final m = RegExp(r'^</?\s*([a-zA-Z][a-zA-Z0-9-]*)').firstMatch(tag);
    return m?.group(1)?.toLowerCase();
  }

  static String htmlMinify(String html) {
    final out = StringBuffer();
    for (final (kind, tok) in htmlTokens(html)) {
      switch (kind) {
        case 'comment':
          if (tok.startsWith('<!--[if')) out.write(tok); // keep conditional
        case 'raw':
          out.write(tok);
        case 'tag':
          out.write(tok.replaceAll(RegExp(r'\s+'), ' ').replaceAll(' >', '>'));
        case 'text':
          final t = tok.replaceAll(RegExp(r'\s+'), ' ');
          if (t.trim().isNotEmpty) out.write(t);
      }
    }
    return out.toString().trim();
  }

  static String htmlFormat(String html) {
    final lines = <String>[];
    var indent = 0;
    for (final (kind, tok) in htmlTokens(html)) {
      if (kind == 'text') {
        final t = tok.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (t.isNotEmpty) lines.add('${'  ' * indent}$t');
      } else if (kind == 'raw') {
        lines.add(tok.trimRight());
      } else if (kind == 'comment') {
        lines.add('${'  ' * indent}$tok');
      } else {
        final name = tagName(tok);
        final isClose = tok.startsWith('</');
        final selfClose =
            tok.endsWith('/>') ||
            (name != null && _voidTags.contains(name)) ||
            tok.startsWith('<!') ||
            tok.startsWith('<?');
        if (isClose) indent = math.max(0, indent - 1);
        lines.add('${'  ' * indent}${tok.replaceAll(RegExp(r'\s+'), ' ')}');
        if (!isClose && !selfClose) indent++;
      }
    }
    return lines.join('\n');
  }

  // ---- XML ----
  static String? xmlValidate(String xml) {
    final stack = <String>[];
    var i = 0, rootSeen = false, rootClosed = false;
    int lineOf(int pos) => '\n'.allMatches(xml.substring(0, pos)).length + 1;
    while (i < xml.length) {
      if (xml.startsWith('<!--', i)) {
        final end = xml.indexOf('-->', i);
        if (end < 0) return 'Unclosed comment at line ${lineOf(i)}';
        i = end + 3;
      } else if (xml.startsWith('<![CDATA[', i)) {
        final end = xml.indexOf(']]>', i);
        if (end < 0) return 'Unclosed CDATA at line ${lineOf(i)}';
        i = end + 3;
      } else if (xml.startsWith('<?', i)) {
        final end = xml.indexOf('?>', i);
        if (end < 0) {
          return 'Unclosed processing instruction at line ${lineOf(i)}';
        }
        i = end + 2;
      } else if (xml.startsWith('<!', i)) {
        final end = xml.indexOf('>', i);
        if (end < 0) return 'Unclosed declaration at line ${lineOf(i)}';
        i = end + 1;
      } else if (xml[i] == '<') {
        var j = i + 1;
        String? quote;
        while (j < xml.length) {
          final c = xml[j];
          if (quote != null) {
            if (c == quote) quote = null;
          } else if (c == '"' || c == "'") {
            quote = c;
          } else if (c == '>') {
            break;
          } else if (c == '<') {
            return 'Unexpected "<" inside tag at line ${lineOf(j)}';
          }
          j++;
        }
        if (j >= xml.length) return 'Unclosed tag at line ${lineOf(i)}';
        final tag = xml.substring(i, j + 1);
        final name = tagName(tag);
        if (name == null) return 'Invalid tag at line ${lineOf(i)}: $tag';
        // attribute sanity: name="value" pairs
        if (!tag.startsWith('</')) {
          final inner = tag
              .substring(1 + name.length, tag.length - 1)
              .replaceAll(RegExp(r'/$'), '');
          final attrRe = RegExp(
            r'''^\s*([a-zA-Z_][\w:.-]*)\s*=\s*("[^"]*"|'[^']*')''',
          );
          var rest = inner;
          while (rest.trim().isNotEmpty) {
            final m = attrRe.firstMatch(rest);
            if (m == null) {
              return 'Invalid attribute near "${rest.trim()}" at line ${lineOf(i)}';
            }
            rest = rest.substring(m.end);
          }
        }
        if (tag.startsWith('</')) {
          if (stack.isEmpty || stack.last != name) {
            return 'Mismatched closing tag </$name> at line ${lineOf(i)}'
                '${stack.isEmpty ? '' : ' (expected </${stack.last}>)'}';
          }
          stack.removeLast();
          if (stack.isEmpty) rootClosed = true;
        } else if (tag.endsWith('/>')) {
          if (stack.isEmpty) {
            if (rootClosed) {
              return 'Multiple root elements at line ${lineOf(i)}';
            }
            rootSeen = true;
            rootClosed = true;
          }
        } else {
          if (stack.isEmpty) {
            if (rootClosed) {
              return 'Multiple root elements at line ${lineOf(i)}';
            }
            rootSeen = true;
          }
          stack.add(name);
        }
        i = j + 1;
      } else {
        var j = xml.indexOf('<', i);
        if (j < 0) j = xml.length;
        final text = xml.substring(i, j);
        if (stack.isEmpty && text.trim().isNotEmpty) {
          return 'Text outside root element at line ${lineOf(i)}';
        }
        final badEntity = RegExp(
          r'&(?!(amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)',
        ).firstMatch(text);
        if (badEntity != null) {
          return 'Unescaped & or invalid entity at line ${lineOf(i + badEntity.start)}';
        }
        i = j;
      }
    }
    if (!rootSeen) return 'No root element';
    if (stack.isNotEmpty) return 'Unclosed element <${stack.last}>';
    return null;
  }

  static String xmlFormat(String xml, {bool minify = false}) {
    final err = xmlValidate(xml);
    if (err != null) throw FormatException(err);
    if (minify) {
      return xml
          .replaceAll(RegExp(r'>\s+<'), '><')
          .replaceAll(RegExp(r'\s+/>'), '/>')
          .trim();
    }
    final tokens = htmlTokens(xml);
    final lines = <String>[];
    var indent = 0;
    for (var idx = 0; idx < tokens.length; idx++) {
      final (kind, tok) = tokens[idx];
      if (kind == 'text' || kind == 'raw') {
        final t = tok.trim();
        if (t.isNotEmpty) {
          // inline text between open/close on same line handled below
          lines.add('${'  ' * indent}$t');
        }
      } else if (kind == 'comment') {
        lines.add('${'  ' * indent}$tok');
      } else {
        final isClose = tok.startsWith('</');
        final selfClose =
            tok.endsWith('/>') || tok.startsWith('<?') || tok.startsWith('<!');
        if (isClose) {
          indent = math.max(0, indent - 1);
          // merge <a>text</a>
          if (lines.length >= 2 &&
              !lines.last.trimLeft().startsWith('<') &&
              lines[lines.length - 2].trim().startsWith('<') &&
              !lines[lines.length - 2].trim().startsWith('</')) {
            final text = lines.removeLast().trim();
            lines[lines.length - 1] = '${lines.last}$text$tok';
            continue;
          }
        }
        lines.add('${'  ' * indent}$tok');
        if (!isClose && !selfClose) indent++;
      }
    }
    return lines.join('\n');
  }

  // ---- SQL ----
  static const _sqlKeywords = {
    'SELECT',
    'FROM',
    'WHERE',
    'AND',
    'OR',
    'NOT',
    'INSERT',
    'INTO',
    'VALUES',
    'UPDATE',
    'SET',
    'DELETE',
    'CREATE',
    'TABLE',
    'DROP',
    'ALTER',
    'ADD',
    'PRIMARY',
    'KEY',
    'FOREIGN',
    'REFERENCES',
    'JOIN',
    'LEFT',
    'RIGHT',
    'INNER',
    'OUTER',
    'FULL',
    'CROSS',
    'ON',
    'GROUP',
    'BY',
    'ORDER',
    'HAVING',
    'LIMIT',
    'OFFSET',
    'UNION',
    'ALL',
    'DISTINCT',
    'AS',
    'IN',
    'IS',
    'NULL',
    'LIKE',
    'BETWEEN',
    'EXISTS',
    'CASE',
    'WHEN',
    'THEN',
    'ELSE',
    'END',
    'COUNT',
    'SUM',
    'AVG',
    'MIN',
    'MAX',
    'INDEX',
    'VIEW',
    'IF',
    'REPLACE',
    'IGNORE',
    'RETURNING',
    'CONFLICT',
    'DO',
    'NOTHING',
    'ASC',
    'DESC',
    'DEFAULT',
    'UNIQUE',
    'CHECK',
    'CONSTRAINT',
    'INT',
    'INTEGER',
    'VARCHAR',
    'TEXT',
    'BOOLEAN',
    'TIMESTAMP',
    'DATE',
    'TRUE',
    'FALSE',
  };

  /// Tokenize SQL preserving strings, quoted idents and comments.
  static List<(String, String)> sqlTokens(String sql) {
    final out = <(String, String)>[];
    var i = 0;
    while (i < sql.length) {
      final c = sql[i];
      if (RegExp(r'\s').hasMatch(c)) {
        i++;
      } else if (sql.startsWith('--', i) || c == '#') {
        var j = sql.indexOf('\n', i);
        if (j < 0) j = sql.length;
        out.add(('comment', sql.substring(i, j).trim()));
        i = j;
      } else if (sql.startsWith('/*', i)) {
        final end = sql.indexOf('*/', i);
        final j = end < 0 ? sql.length : end + 2;
        out.add(('comment', sql.substring(i, j)));
        i = j;
      } else if (c == "'" || c == '"' || c == '`') {
        var j = i + 1;
        while (j < sql.length) {
          if (sql[j] == c) {
            if (j + 1 < sql.length && sql[j + 1] == c) {
              j += 2;
              continue;
            }
            break;
          }
          if (sql[j] == r'\') j++;
          j++;
        }
        out.add(('string', sql.substring(i, math.min(j + 1, sql.length))));
        i = j + 1;
      } else if (RegExp(r'[A-Za-z_]').hasMatch(c)) {
        var j = i;
        while (j < sql.length && RegExp(r'[\w$]').hasMatch(sql[j])) {
          j++;
        }
        out.add(('word', sql.substring(i, j)));
        i = j;
      } else if (RegExp(r'[0-9]').hasMatch(c)) {
        var j = i;
        while (j < sql.length && RegExp(r'[0-9.]').hasMatch(sql[j])) {
          j++;
        }
        out.add(('number', sql.substring(i, j)));
        i = j;
      } else {
        final two = i + 1 < sql.length ? sql.substring(i, i + 2) : '';
        if (['<=', '>=', '<>', '!=', '||', '::'].contains(two)) {
          out.add(('op', two));
          i += 2;
        } else {
          out.add(('op', c));
          i++;
        }
      }
    }
    return out;
  }

  static String sqlMinify(String sql, {bool stripComments = true}) {
    final toks = sqlTokens(sql)
        .where((t) => !stripComments || t.$1 != 'comment')
        .toList();
    final out = StringBuffer();
    String? prev;
    for (final (kind, tok) in toks) {
      final word = kind == 'word' && _sqlKeywords.contains(tok.toUpperCase())
          ? tok.toUpperCase()
          : tok;
      final needSpace =
          prev != null &&
          !'(),.;'.contains(tok) &&
          !'( .'.contains(prev[prev.length - 1]) &&
          !(prev == '(') &&
          tok != '.' &&
          prev != '.';
      if (needSpace) out.write(' ');
      out.write(word);
      prev = word;
    }
    return out.toString().trim();
  }

  static String sqlFormat(String sql) {
    const clauseStart = {
      'SELECT',
      'FROM',
      'WHERE',
      'GROUP',
      'ORDER',
      'HAVING',
      'LIMIT',
      'OFFSET',
      'UNION',
      'INSERT',
      'UPDATE',
      'DELETE',
      'VALUES',
      'SET',
      'JOIN',
      'LEFT',
      'RIGHT',
      'INNER',
      'OUTER',
      'FULL',
      'CROSS',
      'RETURNING',
    };
    final toks = sqlTokens(sql);
    final lines = <String>[];
    var cur = StringBuffer();
    var depth = 0;
    void flush() {
      if (cur.toString().trim().isNotEmpty) {
        lines.add(cur.toString().trimRight());
      }
      cur = StringBuffer();
    }

    for (var i = 0; i < toks.length; i++) {
      final (kind, tok) = toks[i];
      final up = tok.toUpperCase();
      final isKw = kind == 'word' && _sqlKeywords.contains(up);
      final display = isKw ? up : tok;
      if (kind == 'comment') {
        flush();
        lines.add(tok);
        continue;
      }
      if (depth == 0 && isKw && clauseStart.contains(up) && cur.isNotEmpty) {
        // avoid splitting "LEFT JOIN" / "GROUP BY"
        final prevWord = cur.toString().trim().split(' ').last;
        if (![
          'LEFT',
          'RIGHT',
          'INNER',
          'OUTER',
          'FULL',
          'CROSS',
          'GROUP',
          'ORDER',
        ].contains(prevWord)) {
          flush();
        }
      }
      if (depth == 0 && isKw && (up == 'AND' || up == 'OR') && cur.isNotEmpty) {
        flush();
        cur.write('  ');
      }
      if (tok == '(') depth++;
      if (tok == ')') depth = math.max(0, depth - 1);
      final s = cur.toString();
      if (s.isNotEmpty &&
          !s.endsWith(' ') &&
          !s.endsWith('(') &&
          !'(),.;'.contains(tok) &&
          tok != '.') {
        cur.write(' ');
      }
      cur.write(display);
      if (tok == ',' && depth == 0) {
        flush();
        cur.write('  ');
      }
      if (tok == ';') flush();
    }
    flush();
    return lines.join('\n');
  }

  static String sqlInClause(
    String input, {
    bool quote = true,
    String column = '',
    bool notIn = false,
  }) {
    final items = input
        .split(RegExp(r'[\n,;]+'))
        .map((e) => e.trim().replaceAll(RegExp(r'''^['"]|['"]$'''), ''))
        .where((e) => e.isNotEmpty)
        .toList();
    if (items.isEmpty) throw const FormatException('No values');
    final vals = items
        .map((e) {
          final numeric = RegExp(r'^-?\d+(\.\d+)?$').hasMatch(e);
          if (!quote || numeric && !quote) return e;
          if (quote) return "'${e.replaceAll("'", "''")}'";
          return e;
        })
        .join(', ');
    final col = column.trim().isEmpty ? '' : '${column.trim()} ';
    return '$col${notIn ? 'NOT IN' : 'IN'} ($vals)';
  }

  static String sqlInsert(
    String table,
    String input, {
    String dialect = 'mysql',
  }) {
    final rows = input
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (rows.isEmpty) throw const FormatException('No rows');
    // First row may be header if it contains non-numeric names and 2nd row exists
    List<String> splitRow(String r) => r
        .split(RegExp(r'\t|;|,(?=(?:[^"]*"[^"]*")*[^"]*$)'))
        .map((e) => e.trim().replaceAll(RegExp(r'^"|"$'), ''))
        .toList();
    var headers = <String>[];
    var data = rows;
    if (rows.length > 1 &&
        RegExp(r'^[A-Za-z_]').hasMatch(rows.first) &&
        rows.first
            .split(RegExp(r'[,\t;]'))
            .every((c) => RegExp(r'^[A-Za-z_][\w ]*$').hasMatch(c.trim()))) {
      headers = splitRow(rows.first);
      data = rows.sublist(1);
    }
    String val(String v) {
      if (v.isEmpty || v.toUpperCase() == 'NULL') return 'NULL';
      if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(v)) return v;
      if (v.toLowerCase() == 'true' || v.toLowerCase() == 'false') {
        return dialect == 'postgres'
            ? v.toUpperCase()
            : (v.toLowerCase() == 'true' ? '1' : '0');
      }
      return "'${v.replaceAll("'", "''")}'";
    }

    final q = dialect == 'mysql' ? '`' : '"';
    final cols = headers.isEmpty
        ? ''
        : ' (${headers.map((h) => '$q$h$q').join(', ')})';
    final tuples = data
        .map((r) => '(${splitRow(r).map(val).join(', ')})')
        .join(',\n  ');
    final verb = dialect == 'sqlite' ? 'INSERT INTO' : 'INSERT INTO';
    return '$verb $q${table.trim().isEmpty ? 'table_name' : table.trim()}$q$cols VALUES\n  $tuples;';
  }

  // ---- YAML (subset: maps, lists, scalars, flow collections) ----
  static Object? yamlParse(String input) {
    final rawLines = input.split('\n');
    final lines = <(int, String, int)>[]; // indent, content, lineNo
    for (var i = 0; i < rawLines.length; i++) {
      var line = rawLines[i];
      if (line.contains('\t')) {
        throw FormatException(
          'Tabs are not allowed for indentation (line ${i + 1})',
        );
      }
      // strip comments outside quotes
      var inS = false, inD = false;
      for (var j = 0; j < line.length; j++) {
        final c = line[j];
        if (c == "'" && !inD) inS = !inS;
        if (c == '"' && !inS) inD = !inD;
        if (c == '#' && !inS && !inD && (j == 0 || line[j - 1] == ' ')) {
          line = line.substring(0, j);
          break;
        }
      }
      if (line.trim().isEmpty || line.trim() == '---' || line.trim() == '...') {
        continue;
      }
      final indent = line.length - line.trimLeft().length;
      lines.add((indent, line.trim(), i + 1));
    }
    if (lines.isEmpty) return null;
    var pos = 0;
    Object? parseBlock(int indent) {
      if (pos >= lines.length) return null;
      if (lines[pos].$2.startsWith('- ') || lines[pos].$2 == '-') {
        final list = <Object?>[];
        while (pos < lines.length &&
            lines[pos].$1 == indent &&
            (lines[pos].$2.startsWith('- ') || lines[pos].$2 == '-')) {
          final content = lines[pos].$2 == '-'
              ? ''
              : lines[pos].$2.substring(2);
          if (content.isEmpty) {
            pos++;
            list.add(
              pos < lines.length && lines[pos].$1 > indent
                  ? parseBlock(lines[pos].$1)
                  : null,
            );
          } else if (RegExp(r'^[^:\[\]{},]+:\s').hasMatch(content) ||
              content.endsWith(':')) {
            // inline map start: rewrite as virtual line
            lines[pos] = (indent + 2, content, lines[pos].$3);
            list.add(parseBlock(indent + 2));
          } else {
            list.add(_yamlScalar(content));
            pos++;
          }
        }
        return list;
      }
      if (lines[pos].$2.contains(':')) {
        final map = <String, Object?>{};
        while (pos < lines.length &&
            lines[pos].$1 == indent &&
            !lines[pos].$2.startsWith('- ')) {
          final line = lines[pos].$2;
          final m = RegExp(r'^([^:]+):(?:\s+(.*))?$').firstMatch(line);
          if (m == null) {
            throw FormatException(
              'Invalid YAML at line ${lines[pos].$3}: $line',
            );
          }
          final key = _yamlKey(m.group(1)!.trim());
          final rest = m.group(2);
          pos++;
          if (rest != null && rest.isNotEmpty) {
            map[key] = _yamlScalar(rest);
          } else if (pos < lines.length && lines[pos].$1 > indent) {
            map[key] = parseBlock(lines[pos].$1);
          } else if (pos < lines.length &&
              lines[pos].$1 == indent &&
              lines[pos].$2.startsWith('- ')) {
            map[key] = parseBlock(indent);
          } else {
            map[key] = null;
          }
        }
        return map;
      }
      final v = _yamlScalar(lines[pos].$2);
      pos++;
      return v;
    }

    final result = parseBlock(lines.first.$1);
    if (pos < lines.length) {
      throw FormatException(
        'Inconsistent indentation at line ${lines[pos].$3}',
      );
    }
    return result;
  }

  static String _yamlKey(String k) =>
      k.replaceAll(RegExp(r'''^["']|["']$'''), '');

  static Object? _yamlScalar(String s) {
    s = s.trim();
    if (s == 'null' || s == '~' || s.isEmpty) return null;
    if (s == 'true') return true;
    if (s == 'false') return false;
    if ((s.startsWith('"') && s.endsWith('"')) ||
        (s.startsWith("'") && s.endsWith("'"))) {
      return s.substring(1, s.length - 1).replaceAll("''", "'");
    }
    if (s.startsWith('[') && s.endsWith(']')) {
      final inner = s.substring(1, s.length - 1).trim();
      if (inner.isEmpty) return <Object?>[];
      return _splitFlow(inner).map(_yamlScalar).toList();
    }
    if (s.startsWith('{') && s.endsWith('}')) {
      final inner = s.substring(1, s.length - 1).trim();
      final map = <String, Object?>{};
      if (inner.isNotEmpty) {
        for (final part in _splitFlow(inner)) {
          final i = part.indexOf(':');
          map[_yamlKey(part.substring(0, i).trim())] = _yamlScalar(
            part.substring(i + 1),
          );
        }
      }
      return map;
    }
    final n = num.tryParse(s);
    if (n != null && RegExp(r'^-?\d+(\.\d+)?([eE][+-]?\d+)?$').hasMatch(s)) {
      return n;
    }
    return s;
  }

  static List<String> _splitFlow(String s) {
    final out = <String>[];
    var depth = 0, start = 0;
    String? quote;
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '[' || c == '{') {
        depth++;
      } else if (c == ']' || c == '}') {
        depth--;
      } else if (c == ',' && depth == 0) {
        out.add(s.substring(start, i).trim());
        start = i + 1;
      }
    }
    out.add(s.substring(start).trim());
    return out;
  }

  static String yamlDump(Object? v, {int indent = 0}) {
    final pad = '  ' * indent;
    if (v is Map) {
      if (v.isEmpty) return '{}';
      return v.entries
          .map((e) {
            final val = e.value;
            if (val is Map && val.isNotEmpty) {
              return '$pad${e.key}:\n${yamlDump(val, indent: indent + 1)}';
            }
            if (val is List && val.isNotEmpty) {
              return '$pad${e.key}:\n${yamlDump(val, indent: indent + 1)}';
            }
            return '$pad${e.key}: ${_yamlOut(val)}';
          })
          .join('\n');
    }
    if (v is List) {
      if (v.isEmpty) return '[]';
      return v
          .map((e) {
            if (e is Map && e.isNotEmpty) {
              final inner = yamlDump(e, indent: indent + 1);
              return '$pad- ${inner.trimLeft().replaceAll('\n', '\n$pad  ')}';
            }
            if (e is List && e.isNotEmpty) {
              return '$pad-\n${yamlDump(e, indent: indent + 1)}';
            }
            return '$pad- ${_yamlOut(e)}';
          })
          .join('\n');
    }
    return '$pad${_yamlOut(v)}';
  }

  static String _yamlOut(Object? v) {
    if (v == null) return 'null';
    if (v is bool || v is num) return v.toString();
    final s = v.toString();
    if (s.isEmpty ||
        RegExp(r'[:#\[\]{}&*!|>@`]').hasMatch(s) ||
        s.trim() != s ||
        ['true', 'false', 'null', '~'].contains(s) ||
        num.tryParse(s) != null) {
      return '"${s.replaceAll('"', r'\"')}"';
    }
    return s;
  }

  // ---- Diff (LCS line diff) ----
  static String diffText(String a, String b, {bool ignoreWs = false}) {
    List<String> prep(String s) => s
        .split('\n')
        .map((l) => ignoreWs ? l.trim().replaceAll(RegExp(r'\s+'), ' ') : l)
        .toList();
    final la = prep(a), lb = prep(b);
    if (la.length > 2000 || lb.length > 2000) {
      throw const FormatException('Diff limited to 2000 lines per side');
    }
    final n = la.length, m = lb.length;
    final dp = List.generate(n + 1, (_) => List.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        dp[i][j] = la[i] == lb[j]
            ? dp[i + 1][j + 1] + 1
            : math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    final out = <String>[];
    var i = 0, j = 0, added = 0, removed = 0;
    while (i < n && j < m) {
      if (la[i] == lb[j]) {
        out.add('  ${la[i]}');
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        out.add('- ${la[i]}');
        removed++;
        i++;
      } else {
        out.add('+ ${lb[j]}');
        added++;
        j++;
      }
    }
    while (i < n) {
      out.add('- ${la[i++]}');
      removed++;
    }
    while (j < m) {
      out.add('+ ${lb[j++]}');
      added++;
    }
    return 'Added: $added   Removed: $removed   Unchanged: ${n - removed}\n'
        '${out.join('\n')}';
  }
}

// ===========================================================================
// Request model + code generators (cURL / fetch / Axios / HTTPie)
// ===========================================================================
class HttpReq {
  String method;
  String url;
  Map<String, String> headers;
  String body;
  HttpReq(this.method, this.url, [Map<String, String>? headers, this.body = ''])
    : headers = headers ?? {};
}

class DevGen {
  DevGen._();

  static Map<String, String> parseHeaderLines(String input) {
    final out = <String, String>{};
    for (final line in input.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final i = t.indexOf(':');
      if (i < 0) throw FormatException('Header needs "Name: value" — $t');
      out[t.substring(0, i).trim()] = t.substring(i + 1).trim();
    }
    return out;
  }

  static List<String> shellSplit(String input) {
    final out = <String>[];
    var cur = StringBuffer();
    String? quote;
    var has = false;
    for (var i = 0; i < input.length; i++) {
      final c = input[i];
      if (quote != null) {
        if (c == quote) {
          quote = null;
        } else if (c == r'\' && quote == '"' && i + 1 < input.length) {
          cur.write(input[++i]);
        } else {
          cur.write(c);
        }
      } else if (c == '"' || c == "'") {
        quote = c;
        has = true;
      } else if (c == r'\' && i + 1 < input.length) {
        if (input[i + 1] != '\n') cur.write(input[++i]);
        has = true;
      } else if (RegExp(r'\s').hasMatch(c)) {
        if (has || cur.isNotEmpty) {
          out.add(cur.toString());
          cur = StringBuffer();
          has = false;
        }
      } else {
        cur.write(c);
        has = true;
      }
    }
    if (has || cur.isNotEmpty) out.add(cur.toString());
    return out;
  }

  static HttpReq parseCurl(String input) {
    final toks = shellSplit(input.trim());
    if (toks.isEmpty || toks.first != 'curl') {
      throw const FormatException('Command must start with curl');
    }
    final req = HttpReq('GET', '');
    var explicitMethod = false;
    for (var i = 1; i < toks.length; i++) {
      final t = toks[i];
      String next() {
        if (i + 1 >= toks.length) throw FormatException('Missing value for $t');
        return toks[++i];
      }

      switch (t) {
        case '-X' || '--request':
          req.method = next().toUpperCase();
          explicitMethod = true;
        case '-H' || '--header':
          final h = next();
          final idx = h.indexOf(':');
          if (idx > 0) {
            req.headers[h.substring(0, idx).trim()] = h
                .substring(idx + 1)
                .trim();
          }
        case '-d' ||
            '--data' ||
            '--data-raw' ||
            '--data-binary' ||
            '--data-ascii':
          req.body = next();
          if (!explicitMethod) req.method = 'POST';
        case '--json':
          req.body = next();
          req.headers['Content-Type'] = 'application/json';
          req.headers['Accept'] = 'application/json';
          if (!explicitMethod) req.method = 'POST';
        case '-u' || '--user':
          final cred = next();
          req.headers['Authorization'] =
              'Basic ${base64Encode(utf8.encode(cred))}';
        case '-A' || '--user-agent':
          req.headers['User-Agent'] = next();
        case '-b' || '--cookie':
          req.headers['Cookie'] = next();
        case '-e' || '--referer':
          req.headers['Referer'] = next();
        case '--url':
          req.url = next();
        case '-F' || '--form':
          final f = next();
          req.body = req.body.isEmpty ? f : '${req.body}&$f';
          req.headers['Content-Type'] = 'multipart/form-data';
          if (!explicitMethod) req.method = 'POST';
        case '-I' || '--head':
          req.method = 'HEAD';
          explicitMethod = true;
        case '-G' || '--get':
          req.method = 'GET';
          explicitMethod = true;
        case '-k' ||
            '--insecure' ||
            '-s' ||
            '--silent' ||
            '-v' ||
            '--verbose' ||
            '-L' ||
            '--location' ||
            '--compressed' ||
            '-i' ||
            '--include':
          break; // flags with no value
        default:
          if (t.startsWith('-') && t.length > 1 && !t.startsWith('http')) {
            // unknown flag: skip its value if it looks like --flag=value form only
            if (!t.contains('=')) {
              // heuristic: leave next token; it may be URL
            }
          } else if (req.url.isEmpty) {
            req.url = t;
          }
      }
    }
    if (req.url.isEmpty) throw const FormatException('No URL found in cURL');
    if (!req.url.contains('://')) req.url = 'https://${req.url}';
    return req;
  }

  static String _shq(String s) => "'${s.replaceAll("'", r"'\''")}'";
  static String _jsq(String s) => jsonEncode(s);

  static String toCurl(HttpReq r) {
    final parts = <String>['curl'];
    if (r.method != 'GET') parts.add('-X ${r.method}');
    parts.add(_shq(r.url));
    r.headers.forEach((k, v) => parts.add('-H ${_shq('$k: $v')}'));
    if (r.body.isNotEmpty) parts.add('-d ${_shq(r.body)}');
    return parts.join(' \\\n  ');
  }

  static String toFetch(HttpReq r) {
    final b = StringBuffer('const response = await fetch(${_jsq(r.url)}, {\n');
    b.writeln('  method: ${_jsq(r.method)},');
    if (r.headers.isNotEmpty) {
      b.writeln('  headers: {');
      r.headers.forEach((k, v) => b.writeln('    ${_jsq(k)}: ${_jsq(v)},'));
      b.writeln('  },');
    }
    if (r.body.isNotEmpty) {
      final isJson = r.headers.entries.any(
        (e) =>
            e.key.toLowerCase() == 'content-type' && e.value.contains('json'),
      );
      b.writeln(
        isJson
            ? '  body: JSON.stringify(${_prettyJsonOrString(r.body)}),'
            : '  body: ${_jsq(r.body)},',
      );
    }
    b.write(
      '});\nconst data = await response.json();\nconsole.log(response.status, data);',
    );
    return b.toString();
  }

  static String _prettyJsonOrString(String body) {
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(body));
    } catch (_) {
      return _jsq(body);
    }
  }

  static String toAxios(HttpReq r) {
    final b = StringBuffer()
      ..writeln("import axios from 'axios';\n")
      ..writeln('const response = await axios({')
      ..writeln('  method: ${_jsq(r.method.toLowerCase())},')
      ..writeln('  url: ${_jsq(r.url)},');
    if (r.headers.isNotEmpty) {
      b.writeln('  headers: {');
      r.headers.forEach((k, v) => b.writeln('    ${_jsq(k)}: ${_jsq(v)},'));
      b.writeln('  },');
    }
    if (r.body.isNotEmpty) {
      b.writeln('  data: ${_prettyJsonOrString(r.body)},');
    }
    b.write('});\nconsole.log(response.status, response.data);');
    return b.toString();
  }

  static String toPython(HttpReq r) {
    final b = StringBuffer('import requests\n\n');
    if (r.headers.isNotEmpty) {
      b.writeln('headers = {');
      r.headers.forEach((k, v) => b.writeln('    ${_jsq(k)}: ${_jsq(v)},'));
      b.writeln('}');
    }
    final args = <String>[_jsq(r.method), _jsq(r.url)];
    if (r.headers.isNotEmpty) args.add('headers=headers');
    if (r.body.isNotEmpty) {
      try {
        jsonDecode(r.body);
        args.add(
          'json=${_prettyJsonOrString(r.body).replaceAll('true', 'True').replaceAll('false', 'False').replaceAll('null', 'None')}',
        );
      } catch (_) {
        args.add('data=${_jsq(r.body)}');
      }
    }
    b.write(
      'response = requests.request(${args.join(', ')})\n'
      'print(response.status_code)\nprint(response.text)',
    );
    return b.toString();
  }

  static String toGo(HttpReq r) {
    final b = StringBuffer()
      ..writeln('package main\n')
      ..writeln('import (')
      ..writeln('\t"fmt"')
      ..writeln('\t"io"')
      ..writeln('\t"net/http"');
    if (r.body.isNotEmpty) b.writeln('\t"strings"');
    b
      ..writeln(')\n')
      ..writeln('func main() {');
    if (r.body.isNotEmpty) {
      b.writeln('\tbody := strings.NewReader(${_jsq(r.body)})');
      b.writeln(
        '\treq, _ := http.NewRequest(${_jsq(r.method)}, ${_jsq(r.url)}, body)',
      );
    } else {
      b.writeln(
        '\treq, _ := http.NewRequest(${_jsq(r.method)}, ${_jsq(r.url)}, nil)',
      );
    }
    r.headers.forEach(
      (k, v) => b.writeln('\treq.Header.Set(${_jsq(k)}, ${_jsq(v)})'),
    );
    b
      ..writeln('\tresp, err := http.DefaultClient.Do(req)')
      ..writeln('\tif err != nil { panic(err) }')
      ..writeln('\tdefer resp.Body.Close()')
      ..writeln('\tout, _ := io.ReadAll(resp.Body)')
      ..writeln('\tfmt.Println(resp.Status, string(out))')
      ..write('}');
    return b.toString();
  }

  static String toPhp(HttpReq r) {
    final b = StringBuffer('<?php\n\$ch = curl_init(${_jsq(r.url)});\n');
    b.writeln('curl_setopt(\$ch, CURLOPT_RETURNTRANSFER, true);');
    b.writeln('curl_setopt(\$ch, CURLOPT_CUSTOMREQUEST, ${_jsq(r.method)});');
    if (r.headers.isNotEmpty) {
      final hs = r.headers.entries
          .map((e) => _jsq('${e.key}: ${e.value}'))
          .join(', ');
      b.writeln('curl_setopt(\$ch, CURLOPT_HTTPHEADER, [$hs]);');
    }
    if (r.body.isNotEmpty) {
      b.writeln('curl_setopt(\$ch, CURLOPT_POSTFIELDS, ${_jsq(r.body)});');
    }
    b.write(
      '\$response = curl_exec(\$ch);\n'
      'echo curl_getinfo(\$ch, CURLINFO_HTTP_CODE), "\\n", \$response;',
    );
    return b.toString();
  }

  static String toHttpie(HttpReq r) {
    final parts = <String>['http', r.method, _shq(r.url)];
    r.headers.forEach((k, v) => parts.add(_shq('$k:$v')));
    if (r.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(r.body);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is String) {
              parts.add(_shq('$k=$v'));
            } else {
              parts.add(_shq('$k:=${jsonEncode(v)}'));
            }
          });
        } else {
          parts.add('--raw=${_shq(r.body)}');
        }
      } catch (_) {
        parts.add('--raw=${_shq(r.body)}');
      }
    }
    return parts.join(' \\\n  ');
  }

  static String curlConvert(String input, String target) {
    final r = parseCurl(input);
    return switch (target) {
      'fetch' => toFetch(r),
      'axios' => toAxios(r),
      'python' => toPython(r),
      'go' => toGo(r),
      'php' => toPhp(r),
      'httpie' => toHttpie(r),
      _ => toCurl(r),
    };
  }

  // ---- Git helpers ----
  static String slugify(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');

  static String branchName(String type, String ticket, String title) {
    final parts = [
      if (type.trim().isNotEmpty) slugify(type),
      if (ticket.trim().isNotEmpty) slugify(ticket),
      slugify(title),
    ].where((e) => e.isNotEmpty);
    final name = parts.join('/');
    if (name.isEmpty) throw const FormatException('Enter a title');
    return '$name\n\ngit checkout -b $name';
  }

  static String conventionalCommit({
    required String type,
    String scope = '',
    required String description,
    String body = '',
    String footer = '',
    bool breaking = false,
  }) {
    if (description.trim().isEmpty) {
      throw const FormatException('Description is required');
    }
    final head =
        '$type${scope.trim().isEmpty ? '' : '(${scope.trim()})'}${breaking ? '!' : ''}: ${description.trim()}';
    final parts = [head];
    if (body.trim().isNotEmpty) parts.add(body.trim());
    if (breaking && !footer.toUpperCase().contains('BREAKING')) {
      parts.add('BREAKING CHANGE: ${description.trim()}');
    }
    if (footer.trim().isNotEmpty) parts.add(footer.trim());
    final msg = parts.join('\n\n');
    return '$msg\n\n---\ngit commit -m ${jsonEncode(msg)}';
  }

  static const Map<String, String> gitignoreTemplates = {
    'Flutter/Dart': '''# Flutter/Dart
.dart_tool/
.packages
build/
.flutter-plugins
.flutter-plugins-dependencies
.pub-cache/
.pub/
coverage/
*.iml
.idea/
''',
    'Node': '''# Node
node_modules/
npm-debug.log*
yarn-error.log*
.env
.env.local
dist/
coverage/
.cache/
''',
    'Python': '''# Python
__pycache__/
*.py[cod]
.venv/
venv/
.env
.pytest_cache/
*.egg-info/
dist/
build/
''',
    'Android': '''# Android
*.apk
*.aab
.gradle/
local.properties
.idea/
captures/
.externalNativeBuild/
.cxx/
''',
    'iOS/macOS': '''# iOS/macOS
.DS_Store
Pods/
DerivedData/
*.xcworkspace/xcuserdata/
xcuserdata/
*.ipa
''',
    'Java': '''# Java
*.class
target/
.gradle/
build/
*.jar
*.war
hs_err_pid*
''',
    'Go': '''# Go
*.exe
*.test
*.out
vendor/
go.work
''',
    'Rust': '''# Rust
/target/
Cargo.lock
**/*.rs.bk
''',
    'VS Code': '''# VS Code
.vscode/*
!.vscode/extensions.json
*.code-workspace
''',
    'Windows': '''# Windows
Thumbs.db
Desktop.ini
\$RECYCLE.BIN/
*.lnk
''',
    'Linux': '''# Linux
*~
.fuse_hidden*
.Trash-*
.nfs*
''',
    'Env/Secrets': '''# Secrets — never commit
.env
.env.*
!.env.example
*.pem
*.key
credentials.json
''',
  };

  static String gitignore(List<String> selected) {
    final seen = <String>{};
    final out = StringBuffer();
    for (final name in selected) {
      final tpl = gitignoreTemplates[name];
      if (tpl == null) continue;
      for (final line in tpl.split('\n')) {
        if (line.startsWith('#') || line.trim().isEmpty) {
          out.writeln(line);
        } else if (seen.add(line.trim())) {
          out.writeln(line);
        }
      }
      out.writeln();
    }
    return out.toString().trim();
  }

  // ---- Mock JSON ----
  static const _first = [
    'Ahmed',
    'Sara',
    'Omar',
    'Layla',
    'Youssef',
    'Nour',
    'Karim',
    'Mona',
    'James',
    'Emma',
    'Liam',
    'Olivia',
    'Noah',
    'Ava',
    'Lucas',
    'Mia',
    'Fatima',
    'Hassan',
    'Mariam',
    'Tariq',
  ];
  static const _last = [
    'Hassan',
    'Ibrahim',
    'Ali',
    'Mohamed',
    'Smith',
    'Johnson',
    'Brown',
    'Garcia',
    'Miller',
    'Davis',
    'Khalil',
    'Nasser',
    'Aziz',
    'Farouk',
  ];
  static const _cities = [
    'Cairo',
    'Alexandria',
    'Giza',
    'Riyadh',
    'Dubai',
    'London',
    'New York',
    'Berlin',
    'Paris',
    'Toronto',
    'Sydney',
    'Tokyo',
  ];
  static const _companies = [
    'Nile Tech',
    'Acme Corp',
    'Globex',
    'Initech',
    'Umbrella Labs',
    'Stark Industries',
    'Wayne Enterprises',
    'Cyberdyne',
    'Aperture',
  ];
  static const _words = [
    'alpha',
    'bravo',
    'delta',
    'echo',
    'falcon',
    'harbor',
    'island',
    'jungle',
    'kitten',
    'lemon',
    'marble',
    'nebula',
    'ocean',
    'pioneer',
    'quartz',
    'river',
    'solar',
    'tundra',
    'velvet',
    'willow',
  ];

  static Object? mockValue(String type, math.Random r, int index) {
    final t = type.trim().toLowerCase();
    String pick(List<String> l) => l[r.nextInt(l.length)];
    if (t.startsWith('enum(') && t.endsWith(')')) {
      final opts = t.substring(5, t.length - 1).split('|');
      return opts[r.nextInt(opts.length)].trim();
    }
    if (t.startsWith('array(') && t.endsWith(')')) {
      final inner = t.substring(6, t.length - 1);
      final parts = inner.split(',');
      final n = parts.length > 1 ? int.tryParse(parts[1].trim()) ?? 3 : 3;
      return List.generate(n, (i) => mockValue(parts[0], r, i));
    }
    if (t.startsWith('int(') && t.endsWith(')')) {
      final p = t.substring(4, t.length - 1).split('-');
      final lo = int.parse(p[0]), hi = int.parse(p[1]);
      return lo + r.nextInt(hi - lo + 1);
    }
    return switch (t) {
      'id' => index + 1,
      'uuid' => _uuid(r),
      'name' || 'fullname' => '${pick(_first)} ${pick(_last)}',
      'firstname' => pick(_first),
      'lastname' => pick(_last),
      'email' =>
        '${pick(_first).toLowerCase()}.${pick(_last).toLowerCase()}${r.nextInt(99)}@example.com',
      'username' => '${pick(_words)}_${r.nextInt(9999)}',
      'phone' => '+20 1${r.nextInt(10)}${10000000 + r.nextInt(89999999)}',
      'city' => pick(_cities),
      'company' => pick(_companies),
      'word' => pick(_words),
      'sentence' =>
        '${List.generate(6, (_) => pick(_words)).join(' ')}.'.replaceFirst(
          RegExp(r'^.'),
          (pick(_words)[0].toUpperCase()),
        ),
      'int' || 'integer' || 'number' => r.nextInt(1000),
      'float' || 'price' => (r.nextInt(100000) / 100),
      'bool' || 'boolean' => r.nextBool(),
      'date' => DateTime(
        2024 + r.nextInt(3),
        1 + r.nextInt(12),
        1 + r.nextInt(28),
      ).toIso8601String().substring(0, 10),
      'datetime' => DateTime.utc(
        2025,
        1 + r.nextInt(12),
        1 + r.nextInt(28),
        r.nextInt(24),
        r.nextInt(60),
      ).toIso8601String(),
      'url' => 'https://example.com/${pick(_words)}/${r.nextInt(999)}',
      'color' =>
        '#${r.nextInt(0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
      'ip' =>
        '${r.nextInt(256)}.${r.nextInt(256)}.${r.nextInt(256)}.${r.nextInt(256)}',
      'slug' => '${pick(_words)}-${pick(_words)}',
      _ => pick(_words),
    };
  }

  static String _uuid(math.Random r) {
    final b = List.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-${h(8)}${h(9)}-${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
  }

  /// Schema lines "field: type" (indent = nested object) OR a JSON template
  /// containing {{type}} placeholders.
  static String mockJson(String schema, {int count = 3, int seed = 42}) {
    final r = math.Random(seed);
    final s = schema.trim();
    if (s.startsWith('{') || s.startsWith('[')) {
      Object? fill(Object? v, int idx) {
        if (v is String) {
          final m = RegExp(r'^\{\{(\w+(?:\([^)]*\))?)\}\}$')
              .firstMatch(v.trim());
          if (m != null) return mockValue(m.group(1)!, r, idx);
          return v.replaceAllMapped(
            RegExp(r'\{\{(\w+)\}\}'),
            (mm) => mockValue(mm.group(1)!, r, idx).toString(),
          );
        }
        if (v is Map) {
          return {for (final e in v.entries) e.key: fill(e.value, idx)};
        }
        if (v is List) return v.map((e) => fill(e, idx)).toList();
        return v;
      }

      final template = jsonDecode(s);
      final items = List.generate(count, (i) => fill(template, i));
      return const JsonEncoder.withIndent('  ')
          .convert(count == 1 ? items.first : items);
    }
    // schema lines with indentation for nesting
    final lines = s
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .map((l) => (l.length - l.trimLeft().length, l.trim()))
        .toList();
    if (lines.isEmpty) throw const FormatException('Empty schema');
    var pos = 0;
    Map<String, Object?> buildObj(int indent, int idx) {
      final map = <String, Object?>{};
      while (pos < lines.length && lines[pos].$1 == indent) {
        final line = lines[pos].$2;
        final i = line.indexOf(':');
        if (i < 0) {
          throw FormatException('Schema line needs "field: type" — $line');
        }
        final key = line.substring(0, i).trim();
        final type = line.substring(i + 1).trim();
        pos++;
        if (type.isEmpty || type == 'object') {
          if (pos < lines.length && lines[pos].$1 > indent) {
            final save = pos;
            // nested object differs per item: rebuild by resetting pos
            map[key] = () {
              pos = save;
              return buildObj(lines[save].$1, idx);
            }();
          } else {
            map[key] = <String, Object?>{};
          }
        } else {
          map[key] = mockValue(type, r, idx);
        }
      }
      return map;
    }

    final items = <Object?>[];
    for (var i = 0; i < count; i++) {
      pos = 0;
      items.add(buildObj(lines.first.$1, i));
    }
    return const JsonEncoder.withIndent('  ')
        .convert(count == 1 ? items.first : items);
  }

  // ---- User-Agent ----
  static String parseUserAgent(String ua) {
    String find(List<(RegExp, String)> rules, String fallback) {
      for (final (re, name) in rules) {
        final m = re.firstMatch(ua);
        if (m != null) {
          return m.groupCount >= 1 && m.group(1) != null
              ? '$name ${m.group(1)}'
              : name;
        }
      }
      return fallback;
    }

    final browser = find([
      (RegExp(r'Edg(?:e|A|iOS)?/([\d.]+)'), 'Microsoft Edge'),
      (RegExp(r'OPR/([\d.]+)'), 'Opera'),
      (RegExp(r'Version/([\d.]+).*Safari/'), 'Safari'),
      (RegExp(r'Chrome/([\d.]+)'), 'Chrome'),
      (RegExp(r'Firefox/([\d.]+)'), 'Firefox'),
      (RegExp(r'curl/([\d.]+)'), 'curl'),
      (RegExp(r'PostmanRuntime/([\d.]+)'), 'Postman'),
      (RegExp(r'python-requests/([\d.]+)'), 'Python requests'),
      (RegExp(r'Dart/([\d.]+)'), 'Dart'),
    ], 'Unknown');
    final os = find([
      (RegExp(r'Windows NT ([\d.]+)'), 'Windows NT'),
      (RegExp(r'Android ([\d.]+)'), 'Android'),
      (RegExp(r'iPhone OS ([\d_]+)'), 'iOS'),
      (RegExp(r'CPU OS ([\d_]+)'), 'iPadOS'),
      (RegExp(r'Mac OS X ([\d_]+)'), 'macOS'),
      (RegExp(r'Linux'), 'Linux'),
    ], 'Unknown');
    final device = ua.contains('iPhone')
        ? 'iPhone'
        : ua.contains('iPad')
        ? 'iPad'
        : ua.contains('Mobile')
        ? 'Mobile'
        : ua.contains('Tablet')
        ? 'Tablet'
        : 'Desktop / unknown';
    final engine = find([
      (RegExp(r'AppleWebKit/([\d.]+)'), 'AppleWebKit'),
      (RegExp(r'Gecko/([\d.]+)'), 'Gecko'),
      (RegExp(r'Trident/([\d.]+)'), 'Trident'),
    ], 'Unknown');
    final model = RegExp(r'Android [\d.]+; ([^;)]+)').firstMatch(ua)?.group(1);
    return 'Browser: $browser\nOS     : ${os.replaceAll('_', '.')}\n'
        'Device : $device${model != null ? ' ($model)' : ''}\n'
        'Engine : $engine\nMobile : ${ua.contains('Mobile') ? 'yes' : 'no'}\n'
        'Bot    : ${RegExp(r'bot|crawler|spider', caseSensitive: false).hasMatch(ua) ? 'likely' : 'no'}';
  }
}

// ===========================================================================
// Mini JavaScript interpreter (offline playground; disclosed subset)
// Supports: let/const/var, functions, if/else, for/while, arrays, strings,
// template literals, Math.*, console.log, common operators & methods.
// ===========================================================================
class JsResult {
  final List<String> logs;
  final String? error;
  final Object? value;
  const JsResult(this.logs, this.error, this.value);
}

class _JsReturn implements Exception {
  final Object? value;
  _JsReturn(this.value);
}

class JsInterpreter {
  final List<String> logs = [];
  int _steps = 0;
  static const _maxSteps = 200000;

  JsResult run(String source) {
    try {
      final tokens = _tokenize(source);
      final parser = _JsParser(tokens);
      final program = parser.parseProgram();
      final env = _Env(null);
      _installBuiltins(env);
      Object? last;
      for (final stmt in program) {
        last = _exec(stmt, env);
      }
      return JsResult(logs, null, last);
    } on _JsReturn catch (e) {
      return JsResult(logs, null, e.value);
    } catch (e) {
      return JsResult(logs, e.toString().replaceFirst('Exception: ', ''), null);
    }
  }

  void _tick() {
    if (++_steps > _maxSteps) {
      throw Exception('Execution limit reached (possible infinite loop)');
    }
  }

  void _installBuiltins(_Env env) {
    env.declare('console', {
      'log': (List<Object?> args) {
        logs.add(args.map(_stringify).join(' '));
        return null;
      },
      'error': (List<Object?> args) {
        logs.add('ERROR: ${args.map(_stringify).join(' ')}');
        return null;
      },
      'warn': (List<Object?> args) {
        logs.add('WARN: ${args.map(_stringify).join(' ')}');
        return null;
      },
    });
    env.declare('Math', {
      'floor': (List<Object?> a) => (_num(a[0])).floor(),
      'ceil': (List<Object?> a) => (_num(a[0])).ceil(),
      'round': (List<Object?> a) => (_num(a[0])).round(),
      'abs': (List<Object?> a) => (_num(a[0])).abs(),
      'sqrt': (List<Object?> a) => math.sqrt(_num(a[0])),
      'pow': (List<Object?> a) => math.pow(_num(a[0]), _num(a[1])),
      'max': (List<Object?> a) => a.map(_num).reduce(math.max),
      'min': (List<Object?> a) => a.map(_num).reduce(math.min),
      'random': (List<Object?> a) => math.Random().nextDouble(),
      'PI': math.pi,
      'E': math.e,
    });
    env.declare(
      'parseInt',
      (List<Object?> a) =>
          int.tryParse(_stringify(a[0]).trim().split('.').first) ?? double.nan,
    );
    env.declare(
      'parseFloat',
      (List<Object?> a) =>
          double.tryParse(_stringify(a[0]).trim()) ?? double.nan,
    );
    env.declare(
      'String',
      (List<Object?> a) => _stringify(a.isEmpty ? '' : a[0]),
    );
    env.declare('Number', (List<Object?> a) => _num(a.isEmpty ? 0 : a[0]));
    env.declare(
      'Boolean',
      (List<Object?> a) => _truthy(a.isEmpty ? null : a[0]),
    );
    env.declare('undefined', null);
    env.declare('NaN', double.nan);
    env.declare('Infinity', double.infinity);
  }

  static String _stringify(Object? v) {
    if (v == null) return 'undefined';
    if (v is bool) return v.toString();
    if (v is num) {
      if (v.isNaN) return 'NaN';
      if (v.isInfinite) return v.isNegative ? '-Infinity' : 'Infinity';
      if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
      return v.toString();
    }
    if (v is List) return '[${v.map(_stringify).join(', ')}]';
    if (v is Map) {
      return '{${v.entries.map((e) => '${e.key}: ${_stringify(e.value)}').join(', ')}}';
    }
    if (v is _JsFunction) return '[function ${v.name}]';
    return v.toString();
  }

  static double _num(Object? v) {
    if (v is num) return v.toDouble();
    if (v is bool) return v ? 1 : 0;
    if (v == null) return 0;
    return double.tryParse(v.toString().trim()) ?? double.nan;
  }

  static bool _truthy(Object? v) {
    if (v == null) return false;
    if (v is bool) return v;
    if (v is num) return v != 0 && !v.isNaN;
    if (v is String) return v.isNotEmpty;
    return true;
  }

  Object? _exec(_Node n, _Env env) {
    _tick();
    switch (n.kind) {
      case 'block':
        final child = _Env(env);
        Object? last;
        for (final s in n.children) {
          last = _exec(s, child);
        }
        return last;
      case 'decl':
        for (final d in n.children) {
          env.declare(
            d.value as String,
            d.children.isEmpty ? null : _eval(d.children.first, env),
          );
        }
        return null;
      case 'expr':
        return _eval(n.children.first, env);
      case 'if':
        if (_truthy(_eval(n.children[0], env))) {
          return _exec(n.children[1], env);
        } else if (n.children.length > 2) {
          return _exec(n.children[2], env);
        }
        return null;
      case 'while':
        Object? last;
        while (_truthy(_eval(n.children[0], env))) {
          _tick();
          last = _exec(n.children[1], env);
        }
        return last;
      case 'for':
        final scope = _Env(env);
        if (n.children[0].kind != 'empty') _exec(n.children[0], scope);
        Object? last;
        while (n.children[1].kind == 'empty' ||
            _truthy(_eval(n.children[1], scope))) {
          _tick();
          last = _exec(n.children[3], scope);
          if (n.children[2].kind != 'empty') _eval(n.children[2], scope);
        }
        return last;
      case 'funcdecl':
        env.declare(
          n.value as String,
          _JsFunction(n.value as String, n.params, n.children.first, env),
        );
        return null;
      case 'return':
        throw _JsReturn(
          n.children.isEmpty ? null : _eval(n.children.first, env),
        );
      case 'empty':
        return null;
      default:
        return _eval(n, env);
    }
  }

  Object? _eval(_Node n, _Env env) {
    _tick();
    switch (n.kind) {
      case 'num':
      case 'str':
      case 'bool':
        return n.value;
      case 'null':
        return null;
      case 'ident':
        return env.lookup(n.value as String);
      case 'template':
        final b = StringBuffer();
        for (final part in n.children) {
          b.write(
            part.kind == 'str' ? part.value : _stringify(_eval(part, env)),
          );
        }
        return b.toString();
      case 'array':
        return n.children.map((c) => _eval(c, env)).toList();
      case 'object':
        return {
          for (final p in n.children)
            p.value as String: _eval(p.children.first, env),
        };
      case 'unary':
        final v = _eval(n.children.first, env);
        return switch (n.value) {
          '!' => !_truthy(v),
          '-' => -_num(v),
          '+' => _num(v),
          'typeof' =>
            v == null
                ? 'undefined'
                : v is num
                ? 'number'
                : v is String
                ? 'string'
                : v is bool
                ? 'boolean'
                : v is _JsFunction
                ? 'function'
                : 'object',
          _ => v,
        };
      case 'preinc' || 'postinc':
        final delta = n.value == '++' ? 1 : -1;
        final target = n.children.first;
        final old = _num(_eval(target, env));
        _assign(target, old + delta, env);
        return n.kind == 'preinc' ? old + delta : old;
      case 'binary':
        return _binary(n, env);
      case 'ternary':
        return _truthy(_eval(n.children[0], env))
            ? _eval(n.children[1], env)
            : _eval(n.children[2], env);
      case 'assign':
        final rhs = _eval(n.children[1], env);
        Object? value = rhs;
        if (n.value != '=') {
          final cur = _eval(n.children[0], env);
          value = _applyOp((n.value as String)[0], cur, rhs);
        }
        _assign(n.children[0], value, env);
        return value;
      case 'member':
        final obj = _eval(n.children.first, env);
        return _member(obj, n.value as String);
      case 'index':
        final obj = _eval(n.children[0], env);
        final idx = _eval(n.children[1], env);
        if (obj is List) return obj[_num(idx).toInt()];
        if (obj is String) return obj[_num(idx).toInt()];
        if (obj is Map) return obj[idx.toString()];
        throw Exception('Cannot index ${_stringify(obj)}');
      case 'call':
        return _call(n, env);
      case 'funcexpr':
        return _JsFunction('', n.params, n.children.first, env);
      default:
        throw Exception('Unsupported expression: ${n.kind}');
    }
  }

  Object? _member(Object? obj, String prop) {
    if (obj is Map) return obj[prop];
    if (obj is List) {
      if (prop == 'length') return obj.length;
      return (List<Object?> args) => _arrayMethod(obj, prop, args);
    }
    if (obj is String) {
      if (prop == 'length') return obj.length;
      return (List<Object?> args) => _stringMethod(obj, prop, args);
    }
    if (obj == null) throw Exception('Cannot read property $prop of undefined');
    return null;
  }

  Object? _arrayMethod(List<Object?> arr, String m, List<Object?> args) {
    switch (m) {
      case 'push':
        arr.addAll(args);
        return arr.length;
      case 'pop':
        return arr.isEmpty ? null : arr.removeLast();
      case 'join':
        return arr
            .map(_stringify)
            .join(args.isEmpty ? ',' : _stringify(args[0]));
      case 'includes':
        return arr.contains(args[0]);
      case 'indexOf':
        return arr.indexOf(args[0]);
      case 'slice':
        final start = args.isEmpty ? 0 : _num(args[0]).toInt();
        final end = args.length > 1 ? _num(args[1]).toInt() : arr.length;
        return arr.sublist(
          start.clamp(0, arr.length),
          end.clamp(0, arr.length),
        );
      case 'reverse':
        return arr.reversed.toList();
      case 'map' || 'filter' || 'forEach':
        final fn = args[0];
        final out = <Object?>[];
        for (var i = 0; i < arr.length; i++) {
          final r = _invoke(fn, [arr[i], i]);
          if (m == 'map') out.add(r);
          if (m == 'filter' && _truthy(r)) out.add(arr[i]);
        }
        return m == 'forEach' ? null : out;
      case 'reduce':
        var acc = args.length > 1 ? args[1] : arr.first;
        final start = args.length > 1 ? 0 : 1;
        for (var i = start; i < arr.length; i++) {
          acc = _invoke(args[0], [acc, arr[i], i]);
        }
        return acc;
      default:
        throw Exception('Array.$m is not supported in this playground');
    }
  }

  Object? _stringMethod(String s, String m, List<Object?> args) {
    switch (m) {
      case 'toUpperCase':
        return s.toUpperCase();
      case 'toLowerCase':
        return s.toLowerCase();
      case 'trim':
        return s.trim();
      case 'split':
        return args.isEmpty ? [s] : s.split(_stringify(args[0]));
      case 'includes':
        return s.contains(_stringify(args[0]));
      case 'indexOf':
        return s.indexOf(_stringify(args[0]));
      case 'replace':
        return s.replaceFirst(_stringify(args[0]), _stringify(args[1]));
      case 'replaceAll':
        return s.replaceAll(_stringify(args[0]), _stringify(args[1]));
      case 'slice' || 'substring':
        final start = _num(args[0]).toInt().clamp(0, s.length);
        final end = args.length > 1
            ? _num(args[1]).toInt().clamp(0, s.length)
            : s.length;
        return s.substring(start, end);
      case 'repeat':
        return s * _num(args[0]).toInt();
      case 'startsWith':
        return s.startsWith(_stringify(args[0]));
      case 'endsWith':
        return s.endsWith(_stringify(args[0]));
      default:
        throw Exception('String.$m is not supported in this playground');
    }
  }

  void _assign(_Node target, Object? value, _Env env) {
    if (target.kind == 'ident') {
      env.assign(target.value as String, value);
    } else if (target.kind == 'index') {
      final obj = _eval(target.children[0], env);
      final idx = _eval(target.children[1], env);
      if (obj is List) {
        final i = _num(idx).toInt();
        while (obj.length <= i) {
          obj.add(null);
        }
        obj[i] = value;
      } else if (obj is Map) {
        obj[idx.toString()] = value;
      }
    } else if (target.kind == 'member') {
      final obj = _eval(target.children.first, env);
      if (obj is Map) obj[target.value as String] = value;
    } else {
      throw Exception('Invalid assignment target');
    }
  }

  Object? _binary(_Node n, _Env env) {
    final op = n.value as String;
    if (op == '&&') {
      final l = _eval(n.children[0], env);
      return _truthy(l) ? _eval(n.children[1], env) : l;
    }
    if (op == '||') {
      final l = _eval(n.children[0], env);
      return _truthy(l) ? l : _eval(n.children[1], env);
    }
    final l = _eval(n.children[0], env);
    final r = _eval(n.children[1], env);
    return _applyOp(op, l, r);
  }

  Object? _applyOp(String op, Object? l, Object? r) {
    switch (op) {
      case '+':
        if (l is String || r is String) {
          return _stringify(l) + _stringify(r);
        }
        return _num(l) + _num(r);
      case '-':
        return _num(l) - _num(r);
      case '*':
        return _num(l) * _num(r);
      case '/':
        return _num(l) / _num(r);
      case '%':
        return _num(l) % _num(r);
      case '**':
        return math.pow(_num(l), _num(r));
      case '==':
        return l == r || _num(l) == _num(r) && l is num && r is String;
      case '===':
        return l == r && l.runtimeType == r.runtimeType ||
            l == r && l is num && r is num;
      case '!=':
        return !(_applyOp('==', l, r) as bool);
      case '!==':
        return !(_applyOp('===', l, r) as bool);
      case '<':
        return (l is String && r is String)
            ? l.compareTo(r) < 0
            : _num(l) < _num(r);
      case '<=':
        return _num(l) <= _num(r);
      case '>':
        return _num(l) > _num(r);
      case '>=':
        return _num(l) >= _num(r);
      default:
        throw Exception('Unsupported operator $op');
    }
  }

  Object? _call(_Node n, _Env env) {
    final callee = _eval(n.children.first, env);
    final args = n.children.skip(1).map((c) => _eval(c, env)).toList();
    return _invoke(callee, args);
  }

  Object? _invoke(Object? callee, List<Object?> args) {
    _tick();
    if (callee is _JsFunction) {
      final scope = _Env(callee.closure);
      for (var i = 0; i < callee.params.length; i++) {
        scope.declare(callee.params[i], i < args.length ? args[i] : null);
      }
      try {
        return _exec(callee.body, scope);
      } on _JsReturn catch (e) {
        return e.value;
      }
    }
    if (callee is Function) return callee(args);
    throw Exception('${_stringify(callee)} is not a function');
  }
}

class _JsFunction {
  final String name;
  final List<String> params;
  final _Node body;
  final _Env closure;
  _JsFunction(this.name, this.params, this.body, this.closure);
}

class _Env {
  final _Env? parent;
  final Map<String, Object?> vars = {};
  _Env(this.parent);
  void declare(String name, Object? v) => vars[name] = v;
  Object? lookup(String name) {
    if (vars.containsKey(name)) return vars[name];
    if (parent != null) return parent!.lookup(name);
    throw Exception('$name is not defined');
  }

  void assign(String name, Object? v) {
    if (vars.containsKey(name)) {
      vars[name] = v;
    } else if (parent != null) {
      parent!.assign(name, v);
    } else {
      vars[name] = v;
    }
  }
}

class _Node {
  final String kind;
  final Object? value;
  final List<_Node> children;
  final List<String> params;
  _Node(
    this.kind, [
    this.value,
    this.children = const [],
    this.params = const [],
  ]);
}

class _Tok {
  final String kind; // num str ident op template
  final String text;
  _Tok(this.kind, this.text);
  @override
  String toString() => '$kind:$text';
}

List<_Tok> _tokenize(String src) {
  final out = <_Tok>[];
  var i = 0;
  while (i < src.length) {
    final c = src[i];
    if (RegExp(r'\s').hasMatch(c)) {
      i++;
    } else if (src.startsWith('//', i)) {
      final j = src.indexOf('\n', i);
      i = j < 0 ? src.length : j;
    } else if (src.startsWith('/*', i)) {
      final j = src.indexOf('*/', i);
      i = j < 0 ? src.length : j + 2;
    } else if (RegExp(r'[0-9]').hasMatch(c) ||
        (c == '.' &&
            i + 1 < src.length &&
            RegExp(r'[0-9]').hasMatch(src[i + 1]))) {
      var j = i;
      while (j < src.length && RegExp(r'[0-9.]').hasMatch(src[j])) {
        j++;
      }
      out.add(_Tok('num', src.substring(i, j)));
      i = j;
    } else if (c == '"' || c == "'" || c == '`') {
      var j = i + 1;
      final b = StringBuffer();
      while (j < src.length && src[j] != c) {
        if (src[j] == r'\' && j + 1 < src.length) {
          final esc = src[j + 1];
          b.write(switch (esc) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            _ => esc,
          });
          j += 2;
        } else {
          b.write(src[j]);
          j++;
        }
      }
      out.add(_Tok(c == '`' ? 'template' : 'str', b.toString()));
      i = j + 1;
    } else if (RegExp(r'[A-Za-z_$]').hasMatch(c)) {
      var j = i;
      while (j < src.length && RegExp(r'[\w$]').hasMatch(src[j])) {
        j++;
      }
      out.add(_Tok('ident', src.substring(i, j)));
      i = j;
    } else {
      final three = i + 2 < src.length ? src.substring(i, i + 3) : '';
      final two = i + 1 < src.length ? src.substring(i, i + 2) : '';
      if (['===', '!=='].contains(three)) {
        out.add(_Tok('op', three));
        i += 3;
      } else if ([
        '==',
        '!=',
        '<=',
        '>=',
        '&&',
        '||',
        '++',
        '--',
        '+=',
        '-=',
        '*=',
        '/=',
        '=>',
        '**',
      ].contains(two)) {
        out.add(_Tok('op', two));
        i += 2;
      } else {
        out.add(_Tok('op', c));
        i++;
      }
    }
  }
  out.add(_Tok('eof', ''));
  return out;
}

class _JsParser {
  final List<_Tok> toks;
  var pos = 0;
  _JsParser(this.toks);
  _Tok get peek => toks[pos];
  _Tok next() => toks[pos++];
  bool _at(String text) =>
      peek.text == text && (peek.kind == 'op' || peek.kind == 'ident');
  bool _atAny(List<String> texts) => texts.any(_at);
  bool match(String text) {
    if (_at(text)) {
      pos++;
      return true;
    }
    return false;
  }

  void expect(String text) {
    if (!match(text)) throw Exception('Expected "$text", found "${peek.text}"');
  }

  List<_Node> parseProgram() {
    final out = <_Node>[];
    while (peek.kind != 'eof') {
      out.add(parseStatement());
    }
    return out;
  }

  _Node parseStatement() {
    if (match(';')) return _Node('empty');
    if (_at('{')) {
      next();
      final body = <_Node>[];
      while (!_at('}') && peek.kind != 'eof') {
        body.add(parseStatement());
      }
      expect('}');
      return _Node('block', null, body);
    }
    if (_atAny(['let', 'const', 'var'])) {
      next();
      final decls = <_Node>[];
      do {
        final name = next();
        if (name.kind != 'ident') throw Exception('Expected variable name');
        _Node? init;
        if (match('=')) init = parseExpr();
        decls.add(_Node('declitem', name.text, init == null ? [] : [init]));
      } while (match(','));
      match(';');
      return _Node('decl', null, decls);
    }
    if (match('if')) {
      expect('(');
      final cond = parseExpr();
      expect(')');
      final then = parseStatement();
      _Node? els;
      if (match('else')) els = parseStatement();
      return _Node('if', null, [cond, then, ?els]);
    }
    if (match('while')) {
      expect('(');
      final cond = parseExpr();
      expect(')');
      return _Node('while', null, [cond, parseStatement()]);
    }
    if (match('for')) {
      expect('(');
      _Node init;
      if (_at(';')) {
        init = _Node('empty');
      } else if (_atAny(['let', 'const', 'var'])) {
        init = parseStatementNoSemi();
      } else {
        init = _Node('expr', null, [parseExpr()]);
      }
      expect(';');
      final cond = _at(';') ? _Node('empty') : parseExpr();
      expect(';');
      final step = _at(')') ? _Node('empty') : parseExpr();
      expect(')');
      return _Node('for', null, [init, cond, step, parseStatement()]);
    }
    if (_at('function')) {
      next();
      final name = next().text;
      final params = parseParams();
      final body = parseStatement();
      return _Node('funcdecl', name, [body], params);
    }
    if (match('return')) {
      if (_at(';') || _at('}') || peek.kind == 'eof') {
        match(';');
        return _Node('return');
      }
      final v = parseExpr();
      match(';');
      return _Node('return', null, [v]);
    }
    final expr = parseExpr();
    match(';');
    return _Node('expr', null, [expr]);
  }

  _Node parseStatementNoSemi() {
    // declaration inside for(;;) without trailing semicolon consumption
    next(); // let/const/var
    final decls = <_Node>[];
    do {
      final name = next();
      _Node? init;
      if (match('=')) init = parseExpr();
      decls.add(_Node('declitem', name.text, init == null ? [] : [init]));
    } while (match(','));
    return _Node('decl', null, decls);
  }

  List<String> parseParams() {
    expect('(');
    final params = <String>[];
    if (!_at(')')) {
      do {
        params.add(next().text);
      } while (match(','));
    }
    expect(')');
    return params;
  }

  _Node parseExpr() => parseAssign();

  _Node parseAssign() {
    // arrow function: x => expr  |  (a,b) => expr/block
    if (peek.kind == 'ident' &&
        pos + 1 < toks.length &&
        toks[pos + 1].text == '=>') {
      final param = next().text;
      next();
      return _arrowBody([param]);
    }
    if (_at('(')) {
      final save = pos;
      try {
        final params = parseParams();
        if (match('=>')) return _arrowBody(params);
      } catch (_) {}
      pos = save;
    }
    final left = parseTernary();
    if (_atAny(['=', '+=', '-=', '*=', '/='])) {
      final op = next().text;
      return _Node('assign', op, [left, parseAssign()]);
    }
    return left;
  }

  _Node _arrowBody(List<String> params) {
    if (_at('{')) {
      return _Node('funcexpr', null, [parseStatement()], params);
    }
    return _Node('funcexpr', null, [
      _Node('block', null, [
        _Node('return', null, [parseAssign()]),
      ]),
    ], params);
  }

  _Node parseTernary() {
    final cond = parseBinary(0);
    if (match('?')) {
      final a = parseAssign();
      expect(':');
      final b = parseAssign();
      return _Node('ternary', null, [cond, a, b]);
    }
    return cond;
  }

  static const _precedence = [
    ['||'],
    ['&&'],
    ['==', '!=', '===', '!=='],
    ['<', '<=', '>', '>='],
    ['+', '-'],
    ['*', '/', '%'],
    ['**'],
  ];

  _Node parseBinary(int level) {
    if (level >= _precedence.length) return parseUnary();
    var left = parseBinary(level + 1);
    while (peek.kind == 'op' && _precedence[level].contains(peek.text)) {
      final op = next().text;
      final right = parseBinary(level + 1);
      left = _Node('binary', op, [left, right]);
    }
    return left;
  }

  _Node parseUnary() {
    if (_atAny(['!', '-', '+'])) {
      final op = next().text;
      return _Node('unary', op, [parseUnary()]);
    }
    if (_at('typeof')) {
      next();
      return _Node('unary', 'typeof', [parseUnary()]);
    }
    if (_atAny(['++', '--'])) {
      final op = next().text;
      return _Node('preinc', op, [parseUnary()]);
    }
    var node = parsePostfix();
    if (_atAny(['++', '--'])) {
      node = _Node('postinc', next().text, [node]);
    }
    return node;
  }

  _Node parsePostfix() {
    var node = parsePrimary();
    while (true) {
      if (match('.')) {
        node = _Node('member', next().text, [node]);
      } else if (match('[')) {
        final idx = parseExpr();
        expect(']');
        node = _Node('index', null, [node, idx]);
      } else if (_at('(')) {
        next();
        final args = <_Node>[];
        if (!_at(')')) {
          do {
            args.add(parseAssign());
          } while (match(','));
        }
        expect(')');
        node = _Node('call', null, [node, ...args]);
      } else {
        break;
      }
    }
    return node;
  }

  _Node parsePrimary() {
    final t = next();
    switch (t.kind) {
      case 'num':
        return _Node('num', double.parse(t.text));
      case 'str':
        return _Node('str', t.text);
      case 'template':
        final parts = <_Node>[];
        final re = RegExp(r'\$\{([^}]*)\}');
        var last = 0;
        for (final m in re.allMatches(t.text)) {
          if (m.start > last) {
            parts.add(_Node('str', t.text.substring(last, m.start)));
          }
          parts.add(_JsParser(_tokenize(m.group(1)!)).parseExpr());
          last = m.end;
        }
        if (last < t.text.length) {
          parts.add(_Node('str', t.text.substring(last)));
        }
        return _Node('template', null, parts);
      case 'ident':
        if (t.text == 'true') return _Node('bool', true);
        if (t.text == 'false') return _Node('bool', false);
        if (t.text == 'null') return _Node('null');
        if (t.text == 'function') {
          var name = '';
          if (peek.kind == 'ident') name = next().text;
          final params = parseParams();
          return _Node('funcexpr', name, [parseStatement()], params);
        }
        return _Node('ident', t.text);
      default:
        if (t.text == '(') {
          final e = parseExpr();
          expect(')');
          return e;
        }
        if (t.text == '[') {
          final items = <_Node>[];
          if (!_at(']')) {
            do {
              items.add(parseAssign());
            } while (match(','));
          }
          expect(']');
          return _Node('array', null, items);
        }
        if (t.text == '{') {
          final props = <_Node>[];
          if (!_at('}')) {
            do {
              final key = next();
              expect(':');
              props.add(_Node('prop', key.text, [parseAssign()]));
            } while (match(','));
          }
          expect('}');
          return _Node('object', null, props);
        }
        throw Exception('Unexpected token "${t.text}"');
    }
  }
}

// ===========================================================================
// Reference data
// ===========================================================================
class DevRef {
  DevRef._();
  static const List<(String, String)> httpStatus = [
    ('100 Continue', 'Server received headers; client should send body.'),
    ('101 Switching Protocols', 'Protocol upgrade accepted (e.g. WebSocket).'),
    ('102 Processing', 'WebDAV: request received, still processing.'),
    ('103 Early Hints', 'Preload hints sent before final response.'),
    ('200 OK', 'Request succeeded.'),
    ('201 Created', 'Resource created; Location header points to it.'),
    ('202 Accepted', 'Queued for async processing.'),
    (
      '203 Non-Authoritative Information',
      'Metadata from a transforming proxy.',
    ),
    ('204 No Content', 'Success, no body (common for DELETE).'),
    ('205 Reset Content', 'Reset the document view / form.'),
    ('206 Partial Content', 'Range request fulfilled (resumable downloads).'),
    ('207 Multi-Status', 'WebDAV: multiple status codes in body.'),
    ('208 Already Reported', 'WebDAV DAV binding already enumerated.'),
    ('226 IM Used', 'Delta encoding applied.'),
    ('300 Multiple Choices', 'Several representations available.'),
    ('301 Moved Permanently', 'Permanent redirect; update bookmarks/SEO.'),
    ('302 Found', 'Temporary redirect (method may change to GET).'),
    ('303 See Other', 'Redirect to GET another URI (after POST).'),
    ('304 Not Modified', 'Cached copy still valid (ETag/If-Modified-Since).'),
    ('307 Temporary Redirect', 'Temporary redirect, method preserved.'),
    ('308 Permanent Redirect', 'Permanent redirect, method preserved.'),
    ('400 Bad Request', 'Malformed request syntax or invalid parameters.'),
    ('401 Unauthorized', 'Authentication required or failed.'),
    ('402 Payment Required', 'Reserved; some APIs use for billing.'),
    ('403 Forbidden', 'Authenticated but not allowed; do not retry as-is.'),
    ('404 Not Found', 'Resource does not exist (or hidden).'),
    ('405 Method Not Allowed', 'Allow header lists supported methods.'),
    ('406 Not Acceptable', 'No representation matches Accept headers.'),
    ('407 Proxy Authentication Required', 'Authenticate with the proxy.'),
    ('408 Request Timeout', 'Server timed out waiting for the request.'),
    ('409 Conflict', 'State conflict (e.g. edit/version clash).'),
    ('410 Gone', 'Resource permanently removed.'),
    ('411 Length Required', 'Content-Length header required.'),
    ('412 Precondition Failed', 'If-Match / If-Unmodified-Since failed.'),
    ('413 Payload Too Large', 'Body exceeds server limit.'),
    ('414 URI Too Long', 'URL exceeds server limit.'),
    ('415 Unsupported Media Type', 'Content-Type not supported.'),
    ('416 Range Not Satisfiable', 'Requested byte range invalid.'),
    ('417 Expectation Failed', 'Expect header cannot be met.'),
    ('418 I\'m a teapot', 'April Fools RFC 2324; some APIs use as easter egg.'),
    ('421 Misdirected Request', 'Wrong server for this connection (HTTP/2).'),
    ('422 Unprocessable Content', 'Syntax OK but semantic validation failed.'),
    ('423 Locked', 'WebDAV: resource locked.'),
    ('424 Failed Dependency', 'WebDAV: dependent request failed.'),
    ('425 Too Early', 'Server unwilling to process replayable request.'),
    ('426 Upgrade Required', 'Switch to the protocol in Upgrade header.'),
    (
      '428 Precondition Required',
      'Conditional headers required (avoid lost updates).',
    ),
    ('429 Too Many Requests', 'Rate limited; honour Retry-After.'),
    ('431 Request Header Fields Too Large', 'Headers too large.'),
    ('451 Unavailable For Legal Reasons', 'Blocked for legal reasons.'),
    ('500 Internal Server Error', 'Generic server failure.'),
    ('501 Not Implemented', 'Method/feature not supported by server.'),
    ('502 Bad Gateway', 'Invalid response from upstream server.'),
    (
      '503 Service Unavailable',
      'Overloaded/maintenance; retry with Retry-After.',
    ),
    ('504 Gateway Timeout', 'Upstream did not respond in time.'),
    ('505 HTTP Version Not Supported', 'HTTP version not supported.'),
    ('507 Insufficient Storage', 'WebDAV: quota exceeded.'),
    ('511 Network Authentication Required', 'Captive portal login required.'),
  ];

  static const List<(String, String)> httpHeaders = [
    ('Accept', 'Media types the client can handle, e.g. application/json.'),
    ('Accept-Encoding', 'Compression supported: gzip, br, deflate.'),
    ('Accept-Language', 'Preferred human languages, e.g. ar-EG, en;q=0.8.'),
    (
      'Access-Control-Allow-Origin',
      'CORS: origins allowed to read the response (* or specific).',
    ),
    (
      'Authorization',
      'Credentials: Bearer <token> or Basic base64(user:pass).',
    ),
    (
      'Cache-Control',
      'Caching directives: max-age, no-store, private, immutable.',
    ),
    ('Connection', 'Hop-by-hop options, e.g. keep-alive / close.'),
    ('Content-Disposition', 'Attachment filename for downloads.'),
    ('Content-Encoding', 'Compression applied to body: gzip / br.'),
    ('Content-Length', 'Body size in bytes.'),
    (
      'Content-Security-Policy',
      'Restricts script/style/image sources (XSS defence).',
    ),
    (
      'Content-Type',
      'Body media type + charset, e.g. application/json; charset=utf-8.',
    ),
    ('Cookie', 'Cookies sent by client: name=value; name2=value2.'),
    ('ETag', 'Resource version tag for conditional requests.'),
    ('Expires', 'Legacy absolute cache expiry date.'),
    ('Host', 'Target host (required in HTTP/1.1).'),
    ('If-Match', 'Only proceed if ETag matches (optimistic locking).'),
    ('If-Modified-Since', 'Only return body if changed since date.'),
    ('If-None-Match', 'Return 304 if ETag matches cached copy.'),
    ('Location', 'Redirect / created-resource URL.'),
    ('Origin', 'Origin of CORS request.'),
    ('Pragma', 'Legacy no-cache directive.'),
    ('Referer', 'URL of the page that linked here (historical misspelling).'),
    ('Retry-After', 'Seconds/date to wait before retrying (429/503).'),
    ('Server', 'Server software banner (often hidden for security).'),
    (
      'Set-Cookie',
      'Sets a cookie: name=value; Path=/; HttpOnly; Secure; SameSite=Lax.',
    ),
    ('Strict-Transport-Security', 'HSTS: force HTTPS for max-age seconds.'),
    ('Transfer-Encoding', 'chunked streaming body framing.'),
    ('Upgrade', 'Protocol switch request (e.g. websocket).'),
    ('User-Agent', 'Client software identification string.'),
    ('Vary', 'Request headers that change the cached response.'),
    (
      'WWW-Authenticate',
      'Auth challenge sent with 401, e.g. Bearer realm="api".',
    ),
    ('X-Content-Type-Options', 'nosniff — block MIME sniffing.'),
    ('X-Frame-Options', 'DENY/SAMEORIGIN — clickjacking protection.'),
    ('X-Request-Id', 'Correlation id for tracing (de-facto standard).'),
    ('X-RateLimit-Limit', 'Request quota per window (de-facto).'),
    ('X-RateLimit-Remaining', 'Requests left in window (de-facto).'),
    (
      'Forwarded',
      'Proxy info (for=, proto=, host=) — standardised X-Forwarded-*.',
    ),
    ('X-Forwarded-For', 'Original client IP chain behind proxies.'),
    ('Range', 'Byte range request: bytes=0-1023.'),
    ('Content-Range', 'Range returned: bytes 0-1023/4096.'),
  ];

  static const List<(String, String)> gitCommands = [
    ('git status', 'Working tree state. Undo hint: nothing to undo.'),
    (
      'git add <file> / git add .',
      'Stage changes. Undo: git restore --staged <file>.',
    ),
    ('git commit -m "msg"', 'Commit staged. Amend: git commit --amend.'),
    ('git commit --amend --no-edit', 'Fold staged changes into last commit.'),
    ('git log --oneline --graph --all', 'Compact history graph.'),
    ('git diff / git diff --staged', 'Unstaged / staged changes.'),
    (
      'git branch / git switch -c <name>',
      'List / create+switch branch (modern).',
    ),
    ('git checkout -b <name>', 'Create+switch branch (classic).'),
    ('git switch <branch>', 'Switch branch.'),
    ('git merge <branch>', 'Merge into current. Abort: git merge --abort.'),
    (
      'git rebase <branch>',
      'Replay commits onto branch. Abort: git rebase --abort.',
    ),
    ('git rebase -i HEAD~3', 'Interactive rebase: squash/reword/reorder.'),
    ('git cherry-pick <sha>', 'Copy one commit here.'),
    ('git stash / git stash pop', 'Shelve / restore uncommitted work.'),
    ('git pull --rebase', 'Fetch + rebase instead of merge commit.'),
    ('git push -u origin <branch>', 'Push and set upstream.'),
    (
      'git push --force-with-lease',
      'Safer force push (fails if remote moved).',
    ),
    ('git fetch --all --prune', 'Update remotes, drop deleted branches.'),
    ('git restore <file>', 'Discard unstaged changes in file.'),
    ('git restore --staged <file>', 'Unstage, keep changes.'),
    ('git reset --soft HEAD~1', 'Undo last commit, keep changes staged.'),
    ('git reset --hard HEAD~1', 'Undo last commit AND changes (destructive).'),
    ('git revert <sha>', 'Safe undo via inverse commit (shared history).'),
    (
      'git reflog',
      'Recover lost commits/branches — find SHA, then reset/branch.',
    ),
    ('git blame <file>', 'Who changed each line, when.'),
    (
      'git bisect start / bad / good',
      'Binary-search the commit that broke things.',
    ),
    (
      'git tag -a v1.0.0 -m "release"',
      'Annotated tag. Push: git push origin v1.0.0.',
    ),
    ('git remote -v', 'List remotes. Add: git remote add origin <url>.'),
    ('git clone --depth 1 <url>', 'Shallow clone (fast, limited history).'),
    (
      'git clean -fd',
      'Delete untracked files/dirs (destructive; preview -nd).',
    ),
    (
      'git rm --cached <file>',
      'Stop tracking, keep local file (then .gitignore it).',
    ),
    ('git mv old new', 'Rename tracked file preserving history.'),
    ('git show <sha>', 'Inspect one commit diff.'),
    (
      'git config user.name / user.email',
      'Identity for commits (--global for all repos).',
    ),
    (
      'git worktree add ../dir <branch>',
      'Second working directory for a branch.',
    ),
    (
      'Undo pushed commit',
      'git revert HEAD && git push (safe) — avoid force on shared branches.',
    ),
    ('Recover deleted branch', 'git reflog → git branch <name> <sha>.'),
    (
      'Fix wrong author',
      'git commit --amend --author="Name <mail>" --no-edit.',
    ),
  ];

  static const List<(String, String, String)> regexPatterns = [
    (
      'Email',
      r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$',
      'user@example.com',
    ),
    ('URL', r'^https?:\/\/[^\s/$.?#].[^\s]*$', 'https://example.com/path?q=1'),
    (
      'IPv4',
      r'^(?:(?:25[0-5]|2[0-4]\d|[01]?\d\d?)\.){3}(?:25[0-5]|2[0-4]\d|[01]?\d\d?)$',
      '192.168.1.1',
    ),
    (
      'IPv6 (simple)',
      r'^([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}$',
      '2001:0db8:0000:0000:0000:ff00:0042:8329',
    ),
    (
      'Date YYYY-MM-DD',
      r'^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$',
      '2026-12-18',
    ),
    ('Time HH:MM(:SS)', r'^([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?$', '23:59:58'),
    (
      'Hex color',
      r'^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$',
      '#0A84FF',
    ),
    (
      'UUID',
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      '550e8400-e29b-41d4-a716-446655440000',
    ),
    ('Slug', r'^[a-z0-9]+(?:-[a-z0-9]+)*$', 'my-blog-post-2'),
    ('Username', r'^[a-zA-Z0-9_]{3,16}$', 'veyrion_dev'),
    (
      'Strong password',
      r'^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[^A-Za-z\d]).{8,}$',
      'Str0ng!pass',
    ),
    ('Phone (intl)', r'^\+?[1-9]\d{7,14}$', '+201012345678'),
    ('Egypt mobile', r'^01[0125]\d{8}$', '01012345678'),
    ('Credit card (shape)', r'^(?:\d[ -]*?){13,19}$', '4242 4242 4242 4242'),
    (
      'SemVer',
      r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$',
      '1.4.4-beta.1+build5',
    ),
    ('HTML tag', r'<\/?[a-zA-Z][^>]*>', '<div class="x">'),
    ('Hashtag', r'#[A-Za-z0-9_]+', '#flutter'),
    ('Mention', r'@[A-Za-z0-9_]+', '@veyrion_dev'),
    ('Integer', r'^-?\d+$', '-42'),
    ('Decimal', r'^-?\d+(?:\.\d+)?$', '3.14159'),
    (
      'MAC address',
      r'^(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$',
      'AA:BB:CC:DD:EE:FF',
    ),
    (
      'JWT shape',
      r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$',
      'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature',
    ),
    ('Arabic text', r'^[\u0600-\u06FF\s]+$', 'مرحبا بالعالم'),
    ('Whitespace trim', r'^\s+|\s+$', '  padded  '),
    ('Duplicate word', r'\b(\w+)\s+\1\b', 'the the'),
  ];
}

// ===========================================================================
// UI
// ===========================================================================
Widget _sp([double h = 14]) => SizedBox(height: h);

Widget _field(
  TextEditingController c,
  String label, {
  String? hint,
  int maxLines = 1,
  TextInputType? keyboard,
  ValueChanged<String>? onChanged,
}) => TextField(
  controller: c,
  onChanged: onChanged,
  maxLines: maxLines,
  keyboardType: keyboard,
  style: maxLines > 1
      ? const TextStyle(fontFamily: 'monospace', fontSize: 13.5)
      : null,
  decoration: fieldDeco(label, hint: hint),
);

Widget _note(String text) => Glass(
  radius: 14,
  padding: const EdgeInsets.all(12),
  child: Row(
    children: [
      const Icon(Icons.info_outline, size: 18, color: kAccent),
      const SizedBox(width: 8),
      Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
    ],
  ),
);

Widget _outActions(BuildContext context, String output, String fileName) =>
    Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        GhostButton(
          label: tr('نسخ', 'Copy'),
          icon: Icons.copy,
          onTap: output.isEmpty ? null : () => copyText(context, output),
        ),
        GhostButton(
          label: tr('مشاركة', 'Share'),
          icon: Icons.share,
          onTap: output.isEmpty ? null : () => shareText(output),
        ),
        GhostButton(
          label: tr('حفظ ملف', 'Save file'),
          icon: Icons.save_alt,
          onTap: output.isEmpty
              ? null
              : () => saveBytes(
                  context,
                  Uint8List.fromList(utf8.encode(output)),
                  fileName,
                ),
        ),
      ],
    );

class _TransformScreen extends StatefulWidget {
  final String title;
  final String initial;
  final String inputLabel;
  final List<(String, String)> modes; // (value, label)
  final String Function(String input, String mode) compute;
  final String fileName;
  final String? note;
  final int inputLines;
  final bool allowEmpty;
  const _TransformScreen({
    required this.title,
    required this.initial,
    required this.compute,
    this.inputLabel = 'Input',
    this.modes = const [],
    this.fileName = 'output.txt',
    this.note,
    this.inputLines = 6,
    this.allowEmpty = false,
  });
  @override
  State<_TransformScreen> createState() => _TransformScreenState();
}

class _TransformScreenState extends State<_TransformScreen> {
  late final _c = TextEditingController(text: widget.initial);
  late String _mode = widget.modes.isEmpty ? '' : widget.modes.first.$1;
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String output;
    String? error;
    try {
      output = _c.text.isEmpty && !widget.allowEmpty
          ? ''
          : widget.compute(_c.text, _mode);
    } catch (e) {
      output = '';
      error = e.toString().replaceFirst('FormatException: ', '');
    }
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          if (widget.note != null) ...[_note(widget.note!), _sp()],
          if (widget.modes.isNotEmpty) ...[
            SegControl<String>(
              options: widget.modes,
              value: _mode,
              onChanged: (v) => setState(() => _mode = v),
            ),
            _sp(),
          ],
          TextField(
            controller: _c,
            maxLines: widget.inputLines,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
            decoration: fieldDeco(widget.inputLabel),
          ),
          _sp(),
          if (error != null)
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(12),
              child: Text(
                error,
                style: const TextStyle(color: Colors.redAccent),
              ),
            )
          else
            OutputBox(text: output, maxLines: 30),
          _sp(),
          _outActions(context, output, widget.fileName),
        ],
      ),
    );
  }
}

class _FormScreen extends StatefulWidget {
  final String title;
  final List<(String, String, int)> fields; // label, initial, maxLines
  final List<(String, String)> modes;
  final String Function(List<String> values, String mode) compute;
  final String fileName;
  final String? note;
  const _FormScreen({
    required this.title,
    required this.fields,
    required this.compute,
    this.modes = const [],
    this.fileName = 'output.txt',
    this.note,
  });
  @override
  State<_FormScreen> createState() => _FormScreenState();
}

class _FormScreenState extends State<_FormScreen> {
  late final _cs = [
    for (final f in widget.fields) TextEditingController(text: f.$2),
  ];
  late String _mode = widget.modes.isEmpty ? '' : widget.modes.first.$1;
  @override
  void dispose() {
    for (final c in _cs) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String output;
    String? error;
    try {
      output = widget.compute(_cs.map((c) => c.text).toList(), _mode);
    } catch (e) {
      output = '';
      error = e.toString().replaceFirst('FormatException: ', '');
    }
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          if (widget.note != null) ...[_note(widget.note!), _sp()],
          if (widget.modes.isNotEmpty) ...[
            SegControl<String>(
              options: widget.modes,
              value: _mode,
              onChanged: (v) => setState(() => _mode = v),
            ),
            _sp(),
          ],
          for (var i = 0; i < widget.fields.length; i++) ...[
            TextField(
              controller: _cs[i],
              maxLines: widget.fields[i].$3,
              onChanged: (_) => setState(() {}),
              style: widget.fields[i].$3 > 1
                  ? const TextStyle(fontFamily: 'monospace', fontSize: 13.5)
                  : null,
              decoration: fieldDeco(widget.fields[i].$1),
            ),
            _sp(),
          ],
          if (error != null)
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(12),
              child: Text(
                error,
                style: const TextStyle(color: Colors.redAccent),
              ),
            )
          else
            OutputBox(text: output, maxLines: 30),
          _sp(),
          _outActions(context, output, widget.fileName),
        ],
      ),
    );
  }
}

class _ReferenceScreen extends StatefulWidget {
  final String title;
  final List<(String, String)> entries;
  const _ReferenceScreen({required this.title, required this.entries});
  @override
  State<_ReferenceScreen> createState() => _ReferenceScreenState();
}

class _ReferenceScreenState extends State<_ReferenceScreen> {
  final _q = TextEditingController();
  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim().toLowerCase();
    final shown = widget.entries
        .where(
          (e) =>
              q.isEmpty ||
              e.$1.toLowerCase().contains(q) ||
              e.$2.toLowerCase().contains(q),
        )
        .toList();
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          _field(_q, tr('بحث', 'Search'), onChanged: (_) => setState(() {})),
          _sp(6),
          Text(
            '${shown.length} / ${widget.entries.length} — ${tr('اضغط للنسخ', 'tap to copy')}',
            style: const TextStyle(fontSize: 12.5),
          ),
          _sp(8),
          for (final e in shown) ...[
            PressScale(
              onTap: () => copyText(context, '${e.$1} — ${e.$2}'),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.$1,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(e.$2, style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
            _sp(8),
          ],
        ],
      ),
    );
  }
}

// ---- HTTP Client (sends ONLY on explicit Send tap) ----
class _HttpClientScreen extends StatefulWidget {
  const _HttpClientScreen();
  @override
  State<_HttpClientScreen> createState() => _HttpClientScreenState();
}

class _HttpClientScreenState extends State<_HttpClientScreen> {
  String _method = 'GET';
  final _url = TextEditingController(text: 'https://example.com');
  final _headers = TextEditingController(text: 'Accept: application/json');
  final _body = TextEditingController();
  String _result = '';
  bool _loading = false;

  @override
  void dispose() {
    _url.dispose();
    _headers.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _loading = true;
      _result = '';
    });
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    final sw = Stopwatch()..start();
    try {
      var url = _url.text.trim();
      if (!url.contains('://')) url = 'https://$url';
      final uri = Uri.parse(url);
      final req = await client.openUrl(_method, uri);
      DevGen.parseHeaderLines(_headers.text)
          .forEach((k, v) => req.headers.set(k, v));
      if (_body.text.isNotEmpty && _method != 'GET' && _method != 'HEAD') {
        req.add(utf8.encode(_body.text));
      }
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      sw.stop();
      var bodyText = utf8.decode(bytes, allowMalformed: true);
      try {
        bodyText = const JsonEncoder.withIndent('  ')
            .convert(jsonDecode(bodyText));
      } catch (_) {}
      final headerLines = <String>[];
      resp.headers.forEach((k, v) => headerLines.add('$k: ${v.join(', ')}'));
      if (!mounted) return;
      setState(() {
        _result =
            'HTTP ${resp.statusCode} ${resp.reasonPhrase}\n'
            'Time: ${sw.elapsedMilliseconds} ms · Size: ${fmtBytes(bytes.length)}\n'
            'Final URL: ${resp.redirects.isEmpty ? uri : resp.redirects.last.location}\n\n'
            '— Headers —\n${headerLines.join('\n')}\n\n— Body —\n$bodyText';
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _result =
            '${tr('فشل الطلب', 'Request failed')}: $e\n${tr('تحقق من الاتصال والرابط. روابط http غير المشفرة قد يحجبها أندرويد.', 'Check connection and URL. Plain http may be blocked by Android.')}',
      );
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('عميل HTTP', 'HTTP Client'),
      child: ToolBody(
        children: [
          _note(
            tr(
              'لا يُرسل أي طلب إلا عند ضغط «إرسال». هذا هو الاستثناء الوحيد من العمل دون اتصال.',
              'Nothing is sent until you tap Send — the only online tool here.',
            ),
          ),
          _sp(),
          SegControl<String>(
            options: const [
              ('GET', 'GET'),
              ('POST', 'POST'),
              ('PUT', 'PUT'),
              ('PATCH', 'PATCH'),
              ('DELETE', 'DEL'),
            ],
            value: _method,
            onChanged: (v) => setState(() => _method = v),
          ),
          _sp(),
          _field(_url, 'URL', keyboard: TextInputType.url),
          _sp(),
          _field(
            _headers,
            tr('الترويسات (سطر لكل واحدة)', 'Headers (one per line)'),
            maxLines: 3,
          ),
          _sp(),
          _field(_body, tr('الجسم (Body)', 'Body'), maxLines: 5),
          _sp(),
          PrimaryButton(
            label: _loading
                ? tr('جارٍ الإرسال…', 'Sending…')
                : tr('إرسال', 'Send'),
            icon: Icons.send,
            onTap: _loading ? null : _send,
          ),
          _sp(),
          OutputBox(text: _result, maxLines: 40),
          _sp(),
          _outActions(context, _result, 'response.txt'),
        ],
      ),
    );
  }
}

// ---- HTML/CSS/JS playground: native subset preview (no WebView dep) ----
Map<String, Map<String, String>> _parseCss(String css) {
  final out = <String, Map<String, String>>{};
  final clean = css.replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '');
  for (final m in RegExp(r'([^{}]+)\{([^{}]*)\}').allMatches(clean)) {
    final props = <String, String>{};
    for (final decl in m.group(2)!.split(';')) {
      final i = decl.indexOf(':');
      if (i > 0) {
        props[decl.substring(0, i).trim().toLowerCase()] = decl
            .substring(i + 1)
            .trim();
      }
    }
    for (final sel in m.group(1)!.split(',')) {
      out[sel.trim()] = {...?out[sel.trim()], ...props};
    }
  }
  return out;
}

Color? _cssColor(String? v) {
  if (v == null) return null;
  const named = {
    'red': Colors.red,
    'green': Colors.green,
    'blue': Colors.blue,
    'black': Colors.black,
    'white': Colors.white,
    'gray': Colors.grey,
    'grey': Colors.grey,
    'orange': Colors.orange,
    'purple': Colors.purple,
    'pink': Colors.pink,
    'yellow': Colors.yellow,
    'teal': Colors.teal,
    'brown': Colors.brown,
    'cyan': Colors.cyan,
    'magenta': Colors.pinkAccent,
  };
  final s = v.trim().toLowerCase();
  if (named.containsKey(s)) return named[s];
  final hex = RegExp(r'^#([0-9a-f]{3}|[0-9a-f]{6})$').firstMatch(s);
  if (hex != null) {
    var h = hex.group(1)!;
    if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
    return Color(0xFF000000 | int.parse(h, radix: 16));
  }
  final rgb = RegExp(r'rgb\((\d+),\s*(\d+),\s*(\d+)\)').firstMatch(s);
  if (rgb != null) {
    return Color.fromARGB(
      255,
      int.parse(rgb.group(1)!),
      int.parse(rgb.group(2)!),
      int.parse(rgb.group(3)!),
    );
  }
  return null;
}

Widget _htmlPreview(String html, String css) {
  final styles = _parseCss(css);
  final widgets = <Widget>[];
  final tokens = DevFmt.htmlTokens(html);
  var textBuf = StringBuffer();
  String currentTag = 'p';
  Map<String, String> currentStyle = {};
  bool bold = false, italic = false;

  TextStyle styleFor(String tag, Map<String, String> s) {
    var size = switch (tag) {
      'h1' => 30.0,
      'h2' => 25.0,
      'h3' => 21.0,
      'h4' => 18.0,
      'h5' => 16.0,
      'h6' => 14.0,
      'small' => 12.0,
      _ => 15.0,
    };
    final fs = s['font-size'];
    if (fs != null) {
      size = double.tryParse(fs.replaceAll(RegExp(r'[^0-9.]'), '')) ?? size;
    }
    return TextStyle(
      fontSize: size,
      fontWeight:
          (tag.startsWith('h') ||
              bold ||
              s['font-weight'] == 'bold' ||
              (int.tryParse(s['font-weight'] ?? '') ?? 0) >= 600)
          ? FontWeight.w700
          : FontWeight.w400,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      color: _cssColor(s['color']) ?? (tag == 'a' ? kAccent : null),
      decoration: tag == 'a' ? TextDecoration.underline : null,
    );
  }

  void flush() {
    final text = DevLogic.htmlDecode(textBuf.toString())
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    textBuf = StringBuffer();
    if (text.isEmpty) return;
    final align = switch (currentStyle['text-align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.start,
    };
    final bg = _cssColor(
      currentStyle['background-color'] ?? currentStyle['background'],
    );
    final pad =
        double.tryParse(
          (currentStyle['padding'] ?? '').replaceAll(RegExp(r'[^0-9.]'), ''),
        ) ??
        0;
    Widget w = Text(
      currentTag == 'li' ? '•  $text' : text,
      style: styleFor(currentTag, currentStyle),
      textAlign: align,
    );
    if (currentTag == 'button') {
      w = Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: bg ?? kAccent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          text,
          style: styleFor(
            currentTag,
            currentStyle,
          ).copyWith(color: _cssColor(currentStyle['color']) ?? Colors.white),
        ),
      );
    } else if (bg != null || pad > 0) {
      w = Container(
        width: double.infinity,
        padding: EdgeInsets.all(pad > 0 ? pad : 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: w,
      );
    }
    widgets.add(Padding(padding: const EdgeInsets.only(bottom: 8), child: w));
  }

  const blockTags = {
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'p',
    'div',
    'li',
    'button',
    'section',
    'article',
    'header',
    'footer',
    'blockquote',
    'span',
    'a',
    'td',
    'th',
    'label',
  };
  for (final (kind, tok) in tokens) {
    if (kind == 'text') {
      textBuf.write(tok);
    } else if (kind == 'tag') {
      final name = DevFmt.tagName(tok);
      if (name == null) continue;
      final isClose = tok.startsWith('</');
      if (name == 'br') {
        textBuf.write('\n');
      } else if (name == 'hr' && !isClose) {
        flush();
        widgets.add(
          const Padding(padding: EdgeInsets.only(bottom: 8), child: Divider()),
        );
      } else if (name == 'img' && !isClose) {
        flush();
        final alt =
            RegExp(r'alt\s*=\s*"([^"]*)"').firstMatch(tok)?.group(1) ?? 'image';
        widgets.add(
          Container(
            height: 90,
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: Colors.grey.withValues(alpha: 0.25),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.image_outlined),
                  const SizedBox(width: 6),
                  Text(alt),
                ],
              ),
            ),
          ),
        );
      } else if (name == 'b' || name == 'strong') {
        bold = !isClose;
      } else if (name == 'i' || name == 'em') {
        italic = !isClose;
      } else if (blockTags.contains(name)) {
        flush();
        if (!isClose) {
          currentTag = name;
          final cls = RegExp(r'class\s*=\s*"([^"]*)"')
              .firstMatch(tok)
              ?.group(1);
          final id = RegExp(r'id\s*=\s*"([^"]*)"').firstMatch(tok)?.group(1);
          final inline = RegExp(r'style\s*=\s*"([^"]*)"')
              .firstMatch(tok)
              ?.group(1);
          currentStyle = {
            ...?styles[name],
            if (cls != null)
              for (final c in cls.split(' ')) ...?styles['.$c'],
            if (id != null) ...?styles['#$id'],
            if (inline != null)
              for (final d in inline.split(';'))
                if (d.contains(':'))
                  d.split(':')[0].trim(): d.split(':').skip(1).join(':').trim(),
          };
        }
      }
    }
  }
  flush();
  final bodyStyle = {...?styles['body']};
  final bg = _cssColor(
    bodyStyle['background-color'] ?? bodyStyle['background'],
  );
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: bg ?? Colors.white.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets.isEmpty
          ? [
              Text(
                tr('لا محتوى للمعاينة', 'Nothing to preview'),
                style: const TextStyle(color: Colors.black54),
              ),
            ]
          : widgets,
    ),
  );
}

class _PlaygroundScreen extends StatefulWidget {
  const _PlaygroundScreen();
  @override
  State<_PlaygroundScreen> createState() => _PlaygroundScreenState();
}

class _PlaygroundScreenState extends State<_PlaygroundScreen> {
  final _html = TextEditingController(
    text: '<h1 class="title">Hello</h1>\n<p>Welcome to the <b>playground</b>.</p>\n<ul><li>One</li><li>Two</li></ul>\n<button>Click me</button>',
  );
  final _css = TextEditingController(
    text: '.title { color: #0a84ff; font-size: 34px; }\np { color: #333; }\nbutton { background: #30d158; }',
  );
  final _js = TextEditingController(
    text: 'let total = 0;\nfor (let i = 1; i <= 5; i++) total += i;\nconsole.log("sum =", total);',
  );
  String _console = '';

  @override
  void dispose() {
    _html.dispose();
    _css.dispose();
    _js.dispose();
    super.dispose();
  }

  void _runJs() {
    final r = JsInterpreter().run(_js.text);
    setState(() {
      _console = [
        ...r.logs,
        if (r.error != null) 'Error: ${r.error}',
      ].join('\n');
    });
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('ملعب HTML/CSS/JS', 'HTML / CSS / JS Playground'),
      child: ToolBody(
        children: [
          _note(
            tr(
              'معاينة أصلية لمجموعة فرعية من HTML/CSS (عناوين، فقرات، قوائم، أزرار، ألوان، أحجام خط) — بدون WebView. JS يعمل بمفسّر مدمج لمجموعة فرعية.',
              'Native subset preview of HTML/CSS (headings, paragraphs, lists, buttons, colors, font sizes) — no WebView. JS runs in a built-in subset interpreter.',
            ),
          ),
          _sp(),
          Text(
            tr('المعاينة', 'Preview'),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
          _sp(8),
          _htmlPreview(_html.text, _css.text),
          _sp(),
          _field(_html, 'HTML', maxLines: 6, onChanged: (_) => setState(() {})),
          _sp(),
          _field(_css, 'CSS', maxLines: 5, onChanged: (_) => setState(() {})),
          _sp(),
          _field(_js, 'JavaScript', maxLines: 5),
          _sp(),
          PrimaryButton(
            label: tr('تشغيل JS', 'Run JS'),
            icon: Icons.play_arrow,
            onTap: _runJs,
          ),
          _sp(),
          OutputBox(text: _console),
        ],
      ),
    );
  }
}

class _JsPlaygroundScreen extends StatefulWidget {
  const _JsPlaygroundScreen();
  @override
  State<_JsPlaygroundScreen> createState() => _JsPlaygroundScreenState();
}

class _JsPlaygroundScreenState extends State<_JsPlaygroundScreen> {
  final _code = TextEditingController(
    text:
        'function fib(n) {\n  return n < 2 ? n : fib(n-1) + fib(n-2);\n}\n'
        'const nums = [1, 2, 3, 4, 5];\n'
        'console.log("fib(10) =", fib(10));\n'
        'console.log(nums.map(x => x * x));\n'
        'console.log(`sum = \${nums.reduce((a, b) => a + b, 0)}`);',
  );
  String _out = '';
  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _run() {
    final r = JsInterpreter().run(_code.text);
    setState(() {
      _out = [
        ...r.logs,
        if (r.error != null) 'Error: ${r.error}',
        if (r.error == null && r.logs.isEmpty)
          tr(
            '(لا مخرجات — استخدم console.log)',
            '(no output — use console.log)',
          ),
      ].join('\n');
    });
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('ملعب JavaScript', 'JavaScript Playground'),
      child: ToolBody(
        children: [
          _note(
            tr(
              'مفسّر JS مدمج يعمل دون اتصال: متغيرات، دوال، حلقات، مصفوفات، قوالب نصية، Math وconsole. لا DOM ولا async.',
              'Built-in offline JS interpreter: variables, functions, loops, arrays, template literals, Math, console. No DOM/async.',
            ),
          ),
          _sp(),
          _field(_code, tr('الكود', 'Code'), maxLines: 10),
          _sp(),
          PrimaryButton(
            label: tr('تشغيل', 'Run'),
            icon: Icons.play_arrow,
            onTap: _run,
          ),
          _sp(),
          OutputBox(text: _out, maxLines: 25),
          _sp(),
          _outActions(context, _out, 'console.txt'),
        ],
      ),
    );
  }
}

// ---- Keyboard inspector ----
class _KeyboardScreen extends StatefulWidget {
  const _KeyboardScreen();
  @override
  State<_KeyboardScreen> createState() => _KeyboardScreenState();
}

class _KeyboardScreenState extends State<_KeyboardScreen> {
  final _focus = FocusNode();
  final _typed = TextEditingController();
  String _info = '';
  final List<String> _history = [];

  @override
  void dispose() {
    _focus.dispose();
    _typed.dispose();
    super.dispose();
  }

  void _onKey(KeyEvent e) {
    final hw = HardwareKeyboard.instance;
    final mods = [
      if (hw.isShiftPressed) 'Shift',
      if (hw.isControlPressed) 'Ctrl',
      if (hw.isAltPressed) 'Alt',
      if (hw.isMetaPressed) 'Meta',
    ];
    final type = e is KeyDownEvent
        ? 'keydown'
        : e is KeyUpEvent
        ? 'keyup'
        : 'repeat';
    final line =
        '$type  key="${e.logicalKey.keyLabel}"  code=${e.physicalKey.usbHidUsage} '
        'physical=${e.physicalKey.debugName ?? e.physicalKey.usbHidUsage}'
        '${e.character != null ? '  char="${e.character}"' : ''}'
        '${mods.isEmpty ? '' : '  mods=${mods.join('+')}'}';
    setState(() {
      _info = line;
      if (e is KeyDownEvent) {
        _history.insert(0, line);
        if (_history.length > 12) _history.removeLast();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('فاحص لوحة المفاتيح', 'Keyboard Inspector'),
      child: ToolBody(
        children: [
          _note(
            tr(
              'اضغط أي مفتاح على لوحة مفاتيح فعلية (بلوتوث/USB) لعرض key وcode والمعدّلات. لوحة الشاشة لا ترسل أحداث مفاتيح فعلية.',
              'Press keys on a physical (Bluetooth/USB) keyboard to see key, code and modifiers. The on-screen keyboard does not send physical key events.',
            ),
          ),
          _sp(),
          KeyboardListener(
            focusNode: _focus,
            autofocus: true,
            onKeyEvent: _onKey,
            child: PressScale(
              onTap: () => _focus.requestFocus(),
              child: Glass(
                radius: 18,
                padding: const EdgeInsets.all(22),
                child: Column(
                  children: [
                    const Icon(Icons.keyboard, size: 40, color: kAccent),
                    _sp(8),
                    Text(
                      _info.isEmpty
                          ? tr(
                              'بانتظار ضغطة مفتاح… (اضغط هنا للتركيز)',
                              'Waiting for a key press… (tap here to focus)',
                            )
                          : _info,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _sp(),
          _field(
            _typed,
            tr(
              'حقل كتابة (لفتح لوحة الشاشة)',
              'Typing field (opens on-screen keyboard)',
            ),
          ),
          _sp(),
          if (_history.isNotEmpty)
            OutputBox(text: _history.join('\n'), maxLines: 14),
        ],
      ),
    );
  }
}

// ---- Browser / device info ----
class _BrowserInfoScreen extends StatelessWidget {
  const _BrowserInfoScreen();
  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final view = View.of(context);
    final rows = <(String, String)>[
      (
        tr('المنصة', 'Platform'),
        '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      ),
      (tr('اللغة', 'Locale'), Platform.localeName),
      (
        tr('حجم الشاشة (منطقي)', 'Screen (logical)'),
        '${mq.size.width.toStringAsFixed(0)} × ${mq.size.height.toStringAsFixed(0)} dp',
      ),
      (
        tr('حجم الشاشة (فعلي)', 'Screen (physical)'),
        '${view.physicalSize.width.toStringAsFixed(0)} × ${view.physicalSize.height.toStringAsFixed(0)} px',
      ),
      (
        tr('كثافة البكسل', 'Pixel ratio'),
        mq.devicePixelRatio.toStringAsFixed(2),
      ),
      (tr('اتجاه الشاشة', 'Orientation'), mq.orientation.name),
      (
        tr('الوضع الليلي', 'Dark mode'),
        mq.platformBrightness == Brightness.dark
            ? tr('نعم', 'yes')
            : tr('لا', 'no'),
      ),
      (
        tr('حجم الخط', 'Text scale'),
        mq.textScaler.scale(14).toStringAsFixed(1),
      ),
      (tr('أنوية المعالج', 'CPU cores'), '${Platform.numberOfProcessors}'),
      (tr('اسم الجهاز', 'Hostname'), Platform.localHostname),
      ('Dart', Platform.version.split(' ').first),
      (tr('اتجاه النص', 'Text direction'), Directionality.of(context).name),
      (
        tr('تقليل الحركة', 'Reduce motion'),
        mq.disableAnimations ? tr('نعم', 'yes') : tr('لا', 'no'),
      ),
      (
        tr('قارئ شاشة', 'Screen reader'),
        mq.accessibleNavigation ? tr('نعم', 'yes') : tr('لا', 'no'),
      ),
    ];
    final text = rows.map((r) => '${r.$1}: ${r.$2}').join('\n');
    return ToolScaffold(
      title: tr('معلومات المتصفح/الجهاز', 'Browser Info'),
      child: ToolBody(
        children: [
          _note(
            tr(
              'هذا تطبيق أصلي لا متصفح — تُعرض قدرات الجهاز والشاشة المكافئة.',
              'This is a native app, not a browser — showing the equivalent device/screen capabilities.',
            ),
          ),
          _sp(),
          for (final r in rows) ...[
            Glass(
              radius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      r.$1,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Flexible(child: Text(r.$2, textAlign: TextAlign.end)),
                ],
              ),
            ),
            _sp(8),
          ],
          _outActions(context, text, 'device-info.txt'),
        ],
      ),
    );
  }
}

// ---- Gitignore picker ----
class _GitignoreScreen extends StatefulWidget {
  const _GitignoreScreen();
  @override
  State<_GitignoreScreen> createState() => _GitignoreScreenState();
}

class _GitignoreScreenState extends State<_GitignoreScreen> {
  final Set<String> _selected = {'Flutter/Dart', 'Env/Secrets'};
  @override
  Widget build(BuildContext context) {
    final output = DevGen.gitignore(_selected.toList());
    return ToolScaffold(
      title: tr('مولّد gitignore', 'Gitignore Generator'),
      child: ToolBody(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final name in DevGen.gitignoreTemplates.keys)
                FilterChip(
                  label: Text(name),
                  selected: _selected.contains(name),
                  onSelected: (v) => setState(
                    () => v ? _selected.add(name) : _selected.remove(name),
                  ),
                ),
            ],
          ),
          _sp(),
          OutputBox(text: output, maxLines: 35),
          _sp(),
          _outActions(context, output, '.gitignore'),
        ],
      ),
    );
  }
}

// ---- Regex patterns with live test ----
class _RegexPatternsScreen extends StatefulWidget {
  const _RegexPatternsScreen();
  @override
  State<_RegexPatternsScreen> createState() => _RegexPatternsScreenState();
}

class _RegexPatternsScreenState extends State<_RegexPatternsScreen> {
  final _q = TextEditingController();
  final _test = TextEditingController(text: 'user@example.com');
  (String, String, String)? _selected = DevRef.regexPatterns.first;
  @override
  void dispose() {
    _q.dispose();
    _test.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.text.trim().toLowerCase();
    final shown = DevRef.regexPatterns
        .where((p) => q.isEmpty || p.$1.toLowerCase().contains(q))
        .toList();
    String result = '';
    if (_selected != null) {
      try {
        final re = RegExp(_selected!.$2);
        final matches = re.allMatches(_test.text).toList();
        result = matches.isEmpty
            ? tr('لا تطابق', 'No match')
            : '${tr('تطابق', 'Match')}: ${matches.map((m) => '"${m.group(0)}"').join(', ')}';
      } catch (e) {
        result = 'Error: $e';
      }
    }
    return ToolScaffold(
      title: tr('أنماط Regex جاهزة', 'Regex Patterns'),
      child: ToolBody(
        children: [
          _field(_q, tr('بحث', 'Search'), onChanged: (_) => setState(() {})),
          _sp(),
          for (final p in shown) ...[
            PressScale(
              onTap: () => setState(() {
                _selected = p;
                _test.text = p.$3;
              }),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.$1,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: _selected == p ? kAccent : null,
                      ),
                    ),
                    Text(
                      p.$2,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _sp(8),
          ],
          if (_selected != null) ...[
            _field(
              _test,
              tr('نص الاختبار', 'Test text'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(),
            OutputBox(text: result),
            _sp(),
            _outActions(context, _selected!.$2, 'pattern.txt'),
          ],
        ],
      ),
    );
  }
}

// ---- Base64 decode/encode with file support ----
class _Base64Screen extends StatefulWidget {
  const _Base64Screen();
  @override
  State<_Base64Screen> createState() => _Base64ScreenState();
}

class _Base64ScreenState extends State<_Base64Screen> {
  final _c = TextEditingController(text: 'SGVsbG8sIFdvcmxkIQ==');
  String _mode = 'decode';
  String? _fileName;
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String output = '';
    String? error;
    List<int>? decodedBytes;
    try {
      if (_c.text.trim().isNotEmpty) {
        if (_mode == 'decode') {
          decodedBytes = DevLogic.base64DecodeBytes(_c.text);
          try {
            output = utf8.decode(decodedBytes);
          } catch (_) {
            output =
                '${tr('بيانات ثنائية', 'Binary data')} — ${fmtBytes(decodedBytes.length)}\n'
                '${decodedBytes.take(64).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}…';
          }
        } else {
          output = DevLogic.base64EncodeText(_c.text);
        }
      }
    } catch (e) {
      error = e.toString();
    }
    return ToolScaffold(
      title: tr('فك/ترميز Base64', 'Base64 Decoder'),
      child: ToolBody(
        children: [
          SegControl<String>(
            options: [
              ('decode', tr('فك الترميز', 'Decode')),
              ('encode', tr('ترميز', 'Encode')),
            ],
            value: _mode,
            onChanged: (v) => setState(() => _mode = v),
          ),
          _sp(),
          _field(
            _c,
            _mode == 'decode' ? 'Base64' : tr('النص', 'Text'),
            maxLines: 6,
            onChanged: (_) => setState(() {}),
          ),
          _sp(),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              GhostButton(
                label: tr('اختيار ملف للترميز', 'Pick file to encode'),
                icon: Icons.folder_open,
                onTap: () async {
                  final f = await pickOne();
                  if (f == null) return;
                  setState(() {
                    _fileName = f.name;
                    _mode = 'encode-file';
                    _c.text = base64Encode(f.bytes);
                  });
                },
              ),
              if (decodedBytes != null)
                GhostButton(
                  label: tr('حفظ الملف المفكوك', 'Save decoded file'),
                  icon: Icons.save_alt,
                  onTap: () => saveBytes(
                    context,
                    Uint8List.fromList(decodedBytes!),
                    'decoded.bin',
                  ),
                ),
              if (decodedBytes != null)
                GhostButton(
                  label: tr('مشاركة الملف', 'Share file'),
                  icon: Icons.share,
                  onTap: () => shareBytes(
                    Uint8List.fromList(decodedBytes!),
                    'decoded.bin',
                  ),
                ),
            ],
          ),
          if (_fileName != null) ...[
            _sp(6),
            Text('${tr('الملف', 'File')}: $_fileName'),
          ],
          _sp(),
          if (error != null)
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(12),
              child: Text(
                error,
                style: const TextStyle(color: Colors.redAccent),
              ),
            )
          else
            OutputBox(
              text: _mode == 'encode-file' ? _c.text : output,
              maxLines: 20,
            ),
          _sp(),
          _outActions(
            context,
            _mode == 'encode-file' ? _c.text : output,
            'base64.txt',
          ),
        ],
      ),
    );
  }
}

// ---- Nano ID ----
class _NanoIdScreen extends StatefulWidget {
  const _NanoIdScreen();
  @override
  State<_NanoIdScreen> createState() => _NanoIdScreenState();
}

class _NanoIdScreenState extends State<_NanoIdScreen> {
  double _length = 21;
  double _count = 5;
  List<String> _ids = [];
  void _gen() => setState(
    () => _ids = List.generate(
      _count.round(),
      (_) => DevLogic.nanoId(length: _length.round()),
    ),
  );
  @override
  void initState() {
    super.initState();
    _gen();
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('مولّد Nano ID', 'Nano ID Generator'),
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('الطول', 'Length'),
            value: _length,
            min: 4,
            max: 64,
            divisions: 60,
            format: (v) => v.round().toString(),
            onChanged: (v) => setState(() => _length = v),
          ),
          LabeledSlider(
            label: tr('العدد', 'Count'),
            value: _count,
            min: 1,
            max: 50,
            divisions: 49,
            format: (v) => v.round().toString(),
            onChanged: (v) => setState(() => _count = v),
          ),
          _sp(),
          PrimaryButton(
            label: tr('توليد', 'Generate'),
            icon: Icons.refresh,
            onTap: _gen,
          ),
          _sp(),
          OutputBox(text: _ids.join('\n'), maxLines: 30),
          _sp(),
          _outActions(context, _ids.join('\n'), 'nano-ids.txt'),
        ],
      ),
    );
  }
}

// ===========================================================================
// Dispatch: one entry per spec tool
// ===========================================================================
const Map<String, (String, String)> devTitles = {
  'ascii-table': ('جدول ASCII', 'ASCII Table'),
  'axios-code-generator': ('مولّد كود Axios', 'Axios Code Generator'),
  'base32-encode-decode': ('ترميز/فك Base32', 'Base32 Encode / Decode'),
  'base64-decoder': ('فك ترميز Base64', 'Base64 Decoder'),
  'browser-info': ('معلومات المتصفح/الجهاز', 'Browser Info'),
  'chmod-calculator': ('حاسبة chmod', 'chmod Calculator'),
  'conventional-commit-builder': (
    'منشئ رسالة Commit',
    'Conventional Commit Builder',
  ),
  'cron-expression-helper': ('مساعد Cron', 'Cron Expression Helper'),
  'css-minifier': ('مصغّر CSS', 'CSS Minifier'),
  'curl-converter': ('محوّل cURL', 'cURL Converter'),
  'curl-generator': ('مولّد cURL', 'cURL Generator'),
  'diff-checker': ('مقارنة الفروق', 'Diff Checker'),
  'fetch-code-generator': ('مولّد كود fetch', 'fetch() Code Generator'),
  'git-branch-name-generator': (
    'مولّد اسم فرع Git',
    'Git Branch Name Generator',
  ),
  'git-command-reference': ('مرجع أوامر Git', 'Git Command Reference'),
  'github-url-parser': ('محلّل رابط GitHub', 'GitHub URL Parser'),
  'gitignore-generator': ('مولّد gitignore', 'Gitignore Generator'),
  'hex-decoder': ('فك ترميز Hex', 'Hex Decoder'),
  'hex-encoder': ('ترميز Hex', 'Hex Encoder'),
  'html-css-js-playground': ('ملعب HTML/CSS/JS', 'HTML / CSS / JS Playground'),
  'html-decoder': ('فك كيانات HTML', 'HTML Decoder'),
  'html-encoder': ('ترميز كيانات HTML', 'HTML Encoder'),
  'html-formatter': ('منسّق HTML', 'HTML Formatter'),
  'html-minifier': ('مصغّر HTML', 'HTML Minifier'),
  'http-client': ('عميل HTTP', 'HTTP Client'),
  'http-headers-reference': ('مرجع ترويسات HTTP', 'HTTP Headers Reference'),
  'http-status-codes': ('رموز حالة HTTP', 'HTTP Status Codes'),
  'httpie-command-generator': (
    'مولّد أوامر HTTPie',
    'HTTPie Command Generator',
  ),
  'ip-address-converter': ('محوّل عنوان IP', 'IP Address Converter'),
  'ip-range-to-cidr': ('نطاق IP إلى CIDR', 'IP Range to CIDR'),
  'ipv6-calculator': ('حاسبة IPv6', 'IPv6 Calculator'),
  'javascript-playground': ('ملعب JavaScript', 'JavaScript Playground'),
  'keyboard-inspector': ('فاحص لوحة المفاتيح', 'Keyboard Inspector'),
  'mock-json-generator': ('مولّد JSON تجريبي', 'Mock JSON Generator'),
  'morse-code-translator': ('مترجم مورس', 'Morse Code Translator'),
  'nano-id-generator': ('مولّد Nano ID', 'Nano ID Generator'),
  'query-string-builder': ('منشئ Query String', 'Query String Builder'),
  'query-string-parser': ('محلّل Query String', 'Query String Parser'),
  'regex-escape': ('تهريب Regex', 'Regex Escape'),
  'regex-match-extractor': ('مستخرج تطابقات Regex', 'Regex Match Extractor'),
  'regex-patterns': ('أنماط Regex جاهزة', 'Regex Patterns'),
  'regex-splitter': ('مقسّم Regex', 'Regex Splitter'),
  'rot13': ('ROT13', 'ROT13'),
  'semver-calculator': ('حاسبة SemVer', 'SemVer Calculator'),
  'semver-parser': ('محلّل SemVer', 'SemVer Parser'),
  'sql-formatter': ('منسّق SQL', 'SQL Formatter'),
  'sql-in-clause-generator': ('مولّد SQL IN', 'SQL IN Clause Generator'),
  'sql-insert-generator': ('مولّد SQL INSERT', 'SQL INSERT Generator'),
  'sql-minifier': ('مصغّر SQL', 'SQL Minifier'),
  'subnet-cidr-calculator': (
    'حاسبة الشبكة الفرعية CIDR',
    'Subnet / CIDR Calculator',
  ),
  'subnet-splitter': ('مقسّم الشبكات الفرعية', 'Subnet Splitter'),
  'text-to-ascii-codes': ('نص ⇄ أكواد ASCII', 'Text ⇄ ASCII Codes'),
  'text-to-binary': ('نص ⇄ ثنائي', 'Text ⇄ Binary'),
  'text-to-octal': ('نص ⇄ ثماني', 'Text ⇄ Octal'),
  'text-to-unicode-code-points': (
    'نص ⇄ نقاط يونيكود',
    'Text ⇄ Unicode Code Points',
  ),
  'unicode-escape-converter': (
    'محوّل هروب يونيكود',
    'Unicode Escape Converter',
  ),
  'url-decoder': ('فك ترميز URL', 'URL Decoder'),
  'url-encoder': ('ترميز URL', 'URL Encoder'),
  'url-parser': ('محلّل URL', 'URL Parser'),
  'user-agent-inspector': ('فاحص User-Agent', 'User-Agent Inspector'),
  'utm-cleaner': ('منظّف UTM', 'UTM Cleaner'),
  'xml-formatter': ('منسّق XML', 'XML Formatter'),
  'xml-validator': ('مدقّق XML', 'XML Validator'),
  'yaml-formatter': ('منسّق YAML', 'YAML Formatter'),
};

String _t(String id) {
  final pair = devTitles[id]!;
  return tr(pair.$1, pair.$2);
}

Widget devTool(String id) {
  switch (id) {
    case 'ascii-table':
      return _TransformScreen(
        title: _t(id),
        initial: '',
        inputLabel: tr(
          'بحث (حرف/رقم/اسم) — اتركه فارغًا للكل',
          'Search (char/number/name) — empty = all',
        ),
        inputLines: 1,
        allowEmpty: true,
        compute: (input, _) => DevLogic.asciiTable(query: input),
      );
    case 'base32-encode-decode':
      return _TransformScreen(
        title: _t(id),
        initial: 'Hello, World!',
        modes: [
          ('encode', tr('ترميز', 'Encode')),
          ('decode', tr('فك', 'Decode')),
        ],
        compute: (input, mode) => mode == 'encode'
            ? DevLogic.base32Encode(utf8.encode(input))
            : utf8.decode(DevLogic.base32Decode(input)),
      );
    case 'base64-decoder':
      return const _Base64Screen();
    case 'browser-info':
      return const _BrowserInfoScreen();
    case 'chmod-calculator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (
            tr(
              'الصلاحيات (755 أو rwxr-xr-x)',
              'Permissions (755 or rwxr-xr-x)',
            ),
            '755',
            1,
          ),
          ('umask', '022', 1),
        ],
        compute: (v, _) => DevLogic.chmodReport(v[0], umask: v[1]),
      );
    case 'conventional-commit-builder':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('النوع feat/fix/docs…', 'Type feat/fix/docs…'), 'feat', 1),
          (tr('النطاق (اختياري)', 'Scope (optional)'), 'api', 1),
          (tr('الوصف', 'Description'), 'add user login endpoint', 1),
          (tr('الجسم (اختياري)', 'Body (optional)'), '', 3),
          (tr('التذييل (اختياري)', 'Footer (optional)'), 'Closes #42', 1),
        ],
        modes: [
          ('normal', tr('عادي', 'Normal')),
          ('breaking', tr('كاسر!', 'Breaking!')),
        ],
        compute: (v, mode) => DevGen.conventionalCommit(
          type: v[0],
          scope: v[1],
          description: v[2],
          body: v[3],
          footer: v[4],
          breaking: mode == 'breaking',
        ),
      );
    case 'cron-expression-helper':
      return _TransformScreen(
        title: _t(id),
        initial: '*/15 9-17 * * MON-FRI',
        inputLabel: tr('تعبير Cron', 'Cron expression'),
        inputLines: 1,
        note: tr(
          'يدعم 5 حقول (أو 6 مع الثواني)، الأسماء، الخطوات، و@daily. الأوقات بالتوقيت المحلي.',
          'Supports 5 fields (or 6 with seconds), names, steps, @daily. Times are local.',
        ),
        compute: (input, _) {
          final cron = CronExpr.parse(input);
          final next = cron.nextRuns(DateTime.now(), 5);
          return '${cron.explain()}\n\n${tr('التشغيلات القادمة', 'Next runs')}:\n'
              '${next.map((d) => d.toString().substring(0, 19)).join('\n')}';
        },
      );
    case 'css-minifier':
      return _TransformScreen(
        title: _t(id),
        initial: '.card {\n  color: #ffffff;\n  margin: 0px auto;\n  padding: 16px;\n}\n/* comment */\n.card:hover { color: red; }',
        modes: [
          ('minify', tr('تصغير', 'Minify')),
          ('format', tr('تنسيق', 'Format')),
        ],
        fileName: 'style.css',
        compute: (input, mode) => mode == 'minify'
            ? DevFmt.cssMinify(input)
            : DevFmt.cssFormat(input),
      );
    case 'curl-converter':
      return _TransformScreen(
        title: _t(id),
        initial: "curl -X POST 'https://api.example.com/users' -H 'Content-Type: application/json' -H 'Authorization: Bearer TOKEN' -d '{\"name\":\"Ahmed\"}'",
        modes: const [
          ('fetch', 'fetch'),
          ('axios', 'Axios'),
          ('python', 'Python'),
          ('go', 'Go'),
          ('php', 'PHP'),
          ('httpie', 'HTTPie'),
        ],
        compute: (input, mode) => DevGen.curlConvert(input, mode),
      );
    case 'curl-generator':
    case 'fetch-code-generator':
    case 'axios-code-generator':
    case 'httpie-command-generator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('الطريقة', 'Method'), 'POST', 1),
          ('URL', 'https://api.example.com/users', 1),
          (
            tr('الترويسات (سطر لكل واحدة)', 'Headers (one per line)'),
            'Content-Type: application/json\nAuthorization: Bearer TOKEN',
            3,
          ),
          (tr('الجسم', 'Body'), '{"name": "Ahmed"}', 4),
        ],
        compute: (v, _) {
          final req = HttpReq(
            v[0].trim().toUpperCase(),
            v[1].trim(),
            DevGen.parseHeaderLines(v[2]),
            v[3],
          );
          return switch (id) {
            'curl-generator' => DevGen.toCurl(req),
            'fetch-code-generator' => DevGen.toFetch(req),
            'axios-code-generator' => DevGen.toAxios(req),
            _ => DevGen.toHttpie(req),
          };
        },
      );
    case 'diff-checker':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('النص الأصلي', 'Original'), 'line one\nline two\nline three', 6),
          (
            tr('النص الجديد', 'New'),
            'line one\nline 2\nline three\nline four',
            6,
          ),
        ],
        modes: [
          ('exact', tr('دقيق', 'Exact')),
          ('ws', tr('تجاهل المسافات', 'Ignore WS')),
        ],
        compute: (v, mode) =>
            DevFmt.diffText(v[0], v[1], ignoreWs: mode == 'ws'),
      );
    case 'git-branch-name-generator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (
            tr('النوع feature/fix/hotfix…', 'Type feature/fix/hotfix…'),
            'feature',
            1,
          ),
          (tr('رقم التذكرة (اختياري)', 'Ticket (optional)'), 'PROJ-123', 1),
          (tr('العنوان', 'Title'), 'Add user login page', 1),
        ],
        compute: (v, _) => DevGen.branchName(v[0], v[1], v[2]),
      );
    case 'git-command-reference':
      return _ReferenceScreen(title: _t(id), entries: DevRef.gitCommands);
    case 'github-url-parser':
      return _TransformScreen(
        title: _t(id),
        initial:
            'https://github.com/veyrion-dev/Toolbox/blob/main/lib/core.dart',
        inputLines: 2,
        compute: (input, _) => DevLogic.parseGithubUrl(input),
      );
    case 'gitignore-generator':
      return const _GitignoreScreen();
    case 'hex-decoder':
      return _TransformScreen(
        title: _t(id),
        initial: '48 65 6c 6c 6f',
        compute: (input, _) => DevLogic.hexDecode(input),
      );
    case 'hex-encoder':
      return _TransformScreen(
        title: _t(id),
        initial: 'Hello',
        modes: const [
          ('plain', 'plain'),
          ('space', 'spaced'),
          ('upper', 'UPPER'),
        ],
        compute: (input, mode) => DevLogic.hexEncode(
          input,
          sep: mode == 'space' ? ' ' : '',
          upper: mode == 'upper',
        ),
      );
    case 'html-css-js-playground':
      return const _PlaygroundScreen();
    case 'html-decoder':
      return _TransformScreen(
        title: _t(id),
        initial: '&lt;p&gt;Fish &amp; Chips &copy; 2026&lt;/p&gt;',
        compute: (input, _) => DevLogic.htmlDecode(input),
      );
    case 'html-encoder':
      return _TransformScreen(
        title: _t(id),
        initial: '<p class="x">Fish & Chips ©</p>',
        modes: [
          ('basic', tr('أساسي', 'Basic')),
          ('all', tr('كل غير ASCII', 'All non-ASCII')),
        ],
        compute: (input, mode) =>
            DevLogic.htmlEncode(input, nonAscii: mode == 'all'),
      );
    case 'html-formatter':
    case 'html-minifier':
      return _TransformScreen(
        title: _t(id),
        initial: '<!DOCTYPE html><html><head><title>Hi</title></head><body><div class="card"><h1>Hello</h1><p>World</p></div></body></html>',
        fileName: 'index.html',
        compute: (input, _) => id == 'html-formatter'
            ? DevFmt.htmlFormat(input)
            : DevFmt.htmlMinify(input),
      );
    case 'http-client':
      return const _HttpClientScreen();
    case 'http-headers-reference':
      return _ReferenceScreen(title: _t(id), entries: DevRef.httpHeaders);
    case 'http-status-codes':
      return _ReferenceScreen(title: _t(id), entries: DevRef.httpStatus);
    case 'ip-address-converter':
      return _TransformScreen(
        title: _t(id),
        initial: '192.168.1.1',
        inputLabel: tr('IPv4 أو عدد صحيح أو 0x…', 'IPv4, integer, or 0x…'),
        inputLines: 1,
        compute: (input, _) => DevNet.ipConvert(input),
      );
    case 'ip-range-to-cidr':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('من', 'Start IP'), '192.168.1.10', 1),
          (tr('إلى', 'End IP'), '192.168.1.50', 1),
        ],
        compute: (v, _) => DevNet.rangeToCidr(v[0], v[1]).join('\n'),
      );
    case 'ipv6-calculator':
      return _TransformScreen(
        title: _t(id),
        initial: '2001:0db8:0000:0000:0000:ff00:0042:8329/64',
        inputLines: 1,
        compute: (input, _) => DevNet.ipv6Report(input),
      );
    case 'javascript-playground':
      return const _JsPlaygroundScreen();
    case 'keyboard-inspector':
      return const _KeyboardScreen();
    case 'mock-json-generator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (
            tr(
              'المخطط: حقل: نوع (أو قالب JSON بـ{{type}})',
              'Schema: field: type (or JSON template with {{type}})',
            ),
            'id: id\nname: name\nemail: email\nage: int(18-65)\ncity: city\nactive: bool\nrole: enum(admin|user|guest)',
            8,
          ),
          (tr('العدد', 'Count'), '3', 1),
          (tr('البذرة', 'Seed'), '42', 1),
        ],
        note: tr(
          'الأنواع: name, email, uuid, int, int(1-9), float, bool, date, city, company, phone, url, color, ip, enum(a|b), array(type,n). الإزاحة = كائن متداخل.',
          'Types: name, email, uuid, int, int(1-9), float, bool, date, city, company, phone, url, color, ip, enum(a|b), array(type,n). Indent = nested object.',
        ),
        fileName: 'mock.json',
        compute: (v, _) => DevGen.mockJson(
          v[0],
          count: (int.tryParse(v[1]) ?? 3).clamp(1, 500),
          seed: int.tryParse(v[2]) ?? 42,
        ),
      );
    case 'morse-code-translator':
      return _TransformScreen(
        title: _t(id),
        initial: 'SOS HELLO',
        modes: [
          ('encode', tr('إلى مورس', 'To Morse')),
          ('decode', tr('من مورس', 'From Morse')),
        ],
        compute: (input, mode) => mode == 'encode'
            ? DevLogic.textToMorse(input)
            : DevLogic.morseToText(input),
      );
    case 'nano-id-generator':
      return const _NanoIdScreen();
    case 'query-string-builder':
      return _TransformScreen(
        title: _t(id),
        initial: 'q=hello world\npage=2\nlang=ar',
        inputLabel: tr('سطر لكل معامل key=value', 'One key=value per line'),
        compute: (input, _) {
          final params = <String, String>{};
          for (final line in input.split('\n')) {
            if (line.trim().isEmpty) continue;
            final i = line.indexOf('=');
            if (i < 0) throw FormatException('Line needs key=value: $line');
            params[line.substring(0, i).trim()] = line.substring(i + 1).trim();
          }
          return DevLogic.buildQueryString(params);
        },
      );
    case 'query-string-parser':
      return _TransformScreen(
        title: _t(id),
        initial: 'https://example.com/search?q=hello+world&page=2&lang=ar',
        compute: (input, _) =>
            DevLogic.parseQueryString(input).entries
                .map((e) => '${e.key} = ${e.value}')
                .join('\n')
                .ifEmpty(tr('لا معاملات', 'No parameters')),
      );
    case 'regex-escape':
      return _TransformScreen(
        title: _t(id),
        initial: r'Price: $5.00 (USD) [sale] *today*',
        compute: (input, _) => DevLogic.regexEscape(input),
      );
    case 'regex-match-extractor':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('النمط', 'Pattern'), r'(\w+)@(\w+\.\w+)', 1),
          (tr('الأعلام i m s u', 'Flags i m s u'), '', 1),
          (tr('النص', 'Text'), 'Contact ahmed@example.com or sara@test.org', 5),
        ],
        compute: (v, _) => DevLogic.regexExtract(v[0], v[1], v[2]),
      );
    case 'regex-patterns':
      return const _RegexPatternsScreen();
    case 'regex-splitter':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('النمط', 'Pattern'), r'\s*,\s*', 1),
          (tr('الأعلام i m s u', 'Flags i m s u'), '', 1),
          (tr('النص', 'Text'), 'apple, banana ,cherry,  date', 4),
        ],
        compute: (v, _) => DevLogic.regexSplit(v[0], v[1], v[2]),
      );
    case 'rot13':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('النص', 'Text'), 'Hello, World!', 4),
          (tr('الإزاحة (13 = ROT13)', 'Shift (13 = ROT13)'), '13', 1),
        ],
        compute: (v, _) {
          final shift = int.tryParse(v[1].trim()) ?? 13;
          return shift == 13
              ? DevLogic.rot13(v[0])
              : '${DevLogic.rot(v[0], shift)}\n\n${tr('فك التشفير (إزاحة عكسية)', 'Decode (reverse shift)')}:\n${DevLogic.rot(v[0], -shift)}';
        },
      );
    case 'semver-calculator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('الإصدار', 'Version'), '1.4.4', 1),
          (tr('المقارنة مع / النطاق', 'Compare with / range'), '^1.2.0', 1),
        ],
        modes: [
          ('bump', tr('رفع', 'Bump')),
          ('compare', tr('مقارنة', 'Compare')),
          ('range', tr('نطاق npm', 'npm range')),
        ],
        compute: (v, mode) {
          final ver = SemVer.parse(v[0]);
          return switch (mode) {
            'bump' =>
              'major      → ${ver.bump('major')}\n'
                  'minor      → ${ver.bump('minor')}\n'
                  'patch      → ${ver.bump('patch')}\n'
                  'prerelease → ${ver.bump('prerelease')}',
            'compare' => () {
              final other = SemVer.parse(v[1]);
              final c = ver.compareTo(other);
              return '$ver ${c < 0
                  ? '<'
                  : c > 0
                  ? '>'
                  : '='} $other';
            }(),
            _ =>
              SemVer.satisfies(ver, v[1])
                  ? '✓ $ver satisfies "${v[1]}"'
                  : '✗ $ver does NOT satisfy "${v[1]}"',
          };
        },
      );
    case 'semver-parser':
      return _TransformScreen(
        title: _t(id),
        initial: 'v1.4.4-beta.1+build.5',
        inputLines: 1,
        compute: (input, _) {
          final v = SemVer.parse(input);
          return 'Major     : ${v.major}\nMinor     : ${v.minor}\n'
              'Patch     : ${v.patch}\n'
              'Prerelease: ${v.pre.isEmpty ? '(none — stable)' : v.pre.join('.')}\n'
              'Build     : ${v.build.isEmpty ? '(none)' : v.build}\n'
              'Normalized: $v\n'
              'Stable    : ${v.pre.isEmpty ? 'yes' : 'no'}';
        },
      );
    case 'sql-formatter':
    case 'sql-minifier':
      return _TransformScreen(
        title: _t(id),
        initial: "select u.id, u.name, count(o.id) as orders from users u left join orders o on o.user_id = u.id where u.active = 1 and u.city = 'Cairo' group by u.id, u.name order by orders desc limit 10;",
        fileName: 'query.sql',
        compute: (input, _) => id == 'sql-formatter'
            ? DevFmt.sqlFormat(input)
            : DevFmt.sqlMinify(input),
      );
    case 'sql-in-clause-generator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (
            tr('القيم (سطر أو فاصلة)', 'Values (line or comma)'),
            'apple\nbanana\ncherry',
            5,
          ),
          (tr('العمود (اختياري)', 'Column (optional)'), 'fruit', 1),
        ],
        modes: [
          ('quote', tr('نصوص', 'Quoted')),
          ('raw', tr('أرقام/خام', 'Raw')),
          ('notin', 'NOT IN'),
        ],
        compute: (v, mode) => DevFmt.sqlInClause(
          v[0],
          quote: mode != 'raw',
          column: v[1],
          notIn: mode == 'notin',
        ),
      );
    case 'sql-insert-generator':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('الجدول', 'Table'), 'users', 1),
          (
            tr(
              'البيانات CSV (أول سطر = أعمدة)',
              'CSV data (first row = columns)',
            ),
            'name,email,age\nAhmed,ahmed@example.com,21\nSara,sara@example.com,25',
            6,
          ),
        ],
        modes: const [
          ('mysql', 'MySQL'),
          ('postgres', 'Postgres'),
          ('sqlite', 'SQLite'),
        ],
        fileName: 'insert.sql',
        compute: (v, mode) => DevFmt.sqlInsert(v[0], v[1], dialect: mode),
      );
    case 'subnet-cidr-calculator':
      return _TransformScreen(
        title: _t(id),
        initial: '192.168.1.10/24',
        inputLabel: 'IP/prefix',
        inputLines: 1,
        compute: (input, _) => DevNet.subnetReport(input),
      );
    case 'subnet-splitter':
      return _FormScreen(
        title: _t(id),
        fields: [
          (tr('الشبكة', 'Network'), '192.168.1.0/24', 1),
          (tr('البادئة الجديدة', 'New prefix'), '26', 1),
        ],
        compute: (v, _) =>
            DevNet.splitSubnet(v[0], int.parse(v[1].trim())).join('\n'),
      );
    case 'text-to-ascii-codes':
      return _TransformScreen(
        title: _t(id),
        initial: 'Hello',
        modes: [
          ('encode', tr('إلى أكواد', 'To codes')),
          ('decode', tr('من أكواد', 'From codes')),
        ],
        compute: (input, mode) => mode == 'encode'
            ? DevLogic.textToAsciiCodes(input)
            : DevLogic.asciiCodesToText(input),
      );
    case 'text-to-binary':
      return _TransformScreen(
        title: _t(id),
        initial: 'Hi',
        modes: [
          ('encode', tr('إلى ثنائي', 'To binary')),
          ('decode', tr('من ثنائي', 'From binary')),
        ],
        compute: (input, mode) => mode == 'encode'
            ? DevLogic.textToBinary(input)
            : DevLogic.binaryToText(input),
      );
    case 'text-to-octal':
      return _TransformScreen(
        title: _t(id),
        initial: 'Hi',
        modes: [
          ('encode', tr('إلى ثماني', 'To octal')),
          ('decode', tr('من ثماني', 'From octal')),
        ],
        compute: (input, mode) => mode == 'encode'
            ? DevLogic.textToOctal(input)
            : DevLogic.octalToText(input),
      );
    case 'text-to-unicode-code-points':
      return _TransformScreen(
        title: _t(id),
        initial: 'Aé😀',
        modes: [
          ('encode', tr('إلى U+', 'To U+')),
          ('decode', tr('من U+', 'From U+')),
        ],
        compute: (input, mode) => mode == 'encode'
            ? DevLogic.textToUnicodePoints(input)
            : DevLogic.unicodePointsToText(input),
      );
    case 'unicode-escape-converter':
      return _TransformScreen(
        title: _t(id),
        initial: 'مرحبا 😀',
        modes: [
          ('escape', tr('هروب \\u', 'Escape \\u')),
          ('braces', r'\u{…}'),
          ('unescape', tr('فك الهروب', 'Unescape')),
        ],
        compute: (input, mode) => switch (mode) {
          'escape' => DevLogic.unicodeEscape(input),
          'braces' => DevLogic.unicodeEscape(input, braces: true),
          _ => DevLogic.unicodeUnescape(input),
        },
      );
    case 'url-decoder':
      return _TransformScreen(
        title: _t(id),
        initial: 'https%3A%2F%2Fexample.com%2Fsearch%3Fq%3Dhello%20world',
        compute: (input, _) => DevLogic.urlDecode(input),
      );
    case 'url-encoder':
      return _TransformScreen(
        title: _t(id),
        initial: 'https://example.com/search?q=hello world&lang=ar',
        modes: [
          ('component', tr('مكوّن', 'Component')),
          ('full', tr('رابط كامل', 'Full URL')),
        ],
        compute: (input, mode) =>
            DevLogic.urlEncode(input, component: mode == 'component'),
      );
    case 'url-parser':
      return _TransformScreen(
        title: _t(id),
        initial: 'https://user@example.com:8080/path/page?q=1&lang=ar#section',
        compute: (input, _) => DevLogic.parseUrlReport(input),
      );
    case 'user-agent-inspector':
      return _TransformScreen(
        title: _t(id),
        initial: 'Mozilla/5.0 (Linux; Android 14; Infinix X6525) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
        compute: (input, _) => DevGen.parseUserAgent(input),
      );
    case 'utm-cleaner':
      return _TransformScreen(
        title: _t(id),
        initial: 'https://example.com/article?utm_source=facebook&utm_medium=cpc&id=42&fbclid=abc123',
        compute: (input, _) => DevLogic.cleanUtm(input),
      );
    case 'xml-formatter':
      return _TransformScreen(
        title: _t(id),
        initial: '<?xml version="1.0"?><catalog><book id="1"><title>Dart</title><price>10</price></book></catalog>',
        modes: [
          ('format', tr('تنسيق', 'Format')),
          ('minify', tr('تصغير', 'Minify')),
        ],
        fileName: 'data.xml',
        compute: (input, mode) =>
            DevFmt.xmlFormat(input, minify: mode == 'minify'),
      );
    case 'xml-validator':
      return _TransformScreen(
        title: _t(id),
        initial: '<root><child attr="1">text</child></root>',
        compute: (input, _) {
          final err = DevFmt.xmlValidate(input);
          return err == null
              ? '✓ ${tr('XML سليم التكوين', 'Well-formed XML')}'
              : '✗ $err';
        },
      );
    case 'yaml-formatter':
      return _TransformScreen(
        title: _t(id),
        initial: 'name: Toolbox\nversion: 1\nfeatures:\n  - offline\n  - fast\nauthor:\n  name: Ahmed\n  city: Cairo',
        modes: [
          ('format', tr('تنسيق YAML', 'Format YAML')),
          ('json', tr('إلى JSON', 'To JSON')),
        ],
        fileName: 'data.yaml',
        note: tr(
          'يدعم الخرائط والقوائم والقيم والتدفق [] {} — بدون anchors/aliases.',
          'Supports maps, lists, scalars and flow [] {} — no anchors/aliases.',
        ),
        compute: (input, mode) {
          final parsed = DevFmt.yamlParse(input);
          return mode == 'json'
              ? const JsonEncoder.withIndent('  ').convert(parsed)
              : DevFmt.yamlDump(parsed);
        },
      );
    default:
      return ToolScaffold(
        title: id,
        child: ToolBody(
          children: [_note(tr('أداة غير معروفة', 'Unknown tool'))],
        ),
      );
  }
}
