import 'dart:convert';
import 'dart:math';

// Matches core.dart, which uses material_ui for shared widgets.
// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/export.dart' as pc;

import 'core.dart';
import 'engines.dart';

/// Result of a text transform: the copyable [output], an optional short
/// [note] (counts/stats shown above the output, never copied with it) and an
/// optional [error] message.
class TextResult {
  final String output;
  final String? note;
  final String? error;
  const TextResult(this.output, {this.note, this.error});
  const TextResult.failure(this.error) : output = '', note = null;
}

/// All pure text transforms behind the 48 text tools. Kept UI-free (labels go
/// through [tr]) so every function is unit-testable.
class TextX {
  // ---------------- word splitting / case ----------------

  static List<String> splitWords(String s) {
    var t = s.replaceAll(RegExp(r"['’ʼ]"), '');
    t = t.replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (m) => '${m[1]} ${m[2]}',
    );
    t = t.replaceAllMapped(
      RegExp(r'([A-Z]+)([A-Z][a-z])'),
      (m) => '${m[1]} ${m[2]}',
    );
    return RegExp(
      r'[\p{L}\p{N}]+',
      unicode: true,
    ).allMatches(t).map((m) => m[0]!).toList();
  }

  static String _cap(String w) {
    if (w.isEmpty) return w;
    final runes = w.runes.toList();
    final first = String.fromCharCode(runes.first).toUpperCase();
    final rest = String.fromCharCodes(runes.skip(1)).toLowerCase();
    return first + rest;
  }

  static String camelCase(String s) {
    final w = splitWords(s);
    if (w.isEmpty) return '';
    return w.first.toLowerCase() + w.skip(1).map(_cap).join();
  }

  static String pascalCase(String s) => splitWords(s).map(_cap).join();

  static String snakeCase(String s) =>
      splitWords(s).map((w) => w.toLowerCase()).join('_');

  static String constantCase(String s) =>
      splitWords(s).map((w) => w.toUpperCase()).join('_');

  static String kebabCase(String s) =>
      splitWords(s).map((w) => w.toLowerCase()).join('-');

  static String dotCase(String s) =>
      splitWords(s).map((w) => w.toLowerCase()).join('.');

  static String pathCase(String s) =>
      splitWords(s).map((w) => w.toLowerCase()).join('/');

  static String lowerCase(String s) => s.toLowerCase();
  static String upperCase(String s) => s.toUpperCase();

  static String sentenceCase(String s) {
    var r = s.toLowerCase();
    r = r.replaceAllMapped(
      RegExp(r'(^|[.!?…؟]\s+|\n\s*)([a-zà-öø-ÿ])', multiLine: true),
      (m) => '${m[1]}${m[2]!.toUpperCase()}',
    );
    r = r.replaceAll(RegExp(r'\bi\b'), 'I');
    r = r.replaceAllMapped(RegExp(r"\bi'([a-z]+)"), (m) => "I'${m[1]}");
    return r;
  }

  static const _minorWords = {
    'a',
    'an',
    'the',
    'and',
    'but',
    'or',
    'nor',
    'for',
    'so',
    'yet',
    'at',
    'by',
    'in',
    'into',
    'of',
    'off',
    'on',
    'onto',
    'per',
    'to',
    'up',
    'via',
    'with',
    'as',
    'en',
    'de',
  };

  static String titleCase(String s) {
    final wordRe = RegExp(r"[\p{L}\p{N}]+(?:'[\p{L}]+)?", unicode: true);
    final matches = wordRe.allMatches(s).toList();
    if (matches.isEmpty) return s;
    final buf = StringBuffer();
    var last = 0;
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      buf.write(s.substring(last, m.start));
      final w = m[0]!;
      final lower = w.toLowerCase();
      final isEdge = i == 0 || i == matches.length - 1;
      // A word right after a colon or dash starts a subtitle: capitalise it.
      final before = s.substring(0, m.start).trimRight();
      final afterBreak =
          before.endsWith(':') || before.endsWith('—') || before.endsWith('-');
      if (!isEdge && !afterBreak && _minorWords.contains(lower)) {
        buf.write(lower);
      } else if (w == w.toUpperCase() && w.length <= 4 && _isAcronym(w)) {
        buf.write(w); // keep NASA, API …
      } else {
        buf.write(_cap(w));
      }
      last = m.end;
    }
    buf.write(s.substring(last));
    return buf.toString();
  }

  static bool _isAcronym(String w) =>
      RegExp(r'^[A-Z]+$').hasMatch(w) && !_minorWords.contains(w.toLowerCase());

  // ---------------- slug ----------------

  static const _latinFold = <String, String>{
    'à': 'a',
    'á': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'å': 'a',
    'ā': 'a',
    'ă': 'a',
    'ą': 'a',
    'ǎ': 'a',
    'ȁ': 'a',
    'ȃ': 'a',
    'ạ': 'a',
    'ả': 'a',
    'ấ': 'a',
    'ầ': 'a',
    'ẩ': 'a',
    'ẫ': 'a',
    'ậ': 'a',
    'ắ': 'a',
    'ằ': 'a',
    'ẳ': 'a',
    'ẵ': 'a',
    'ặ': 'a',
    'æ': 'ae',
    'ç': 'c',
    'ć': 'c',
    'ĉ': 'c',
    'ċ': 'c',
    'č': 'c',
    'ď': 'd',
    'đ': 'd',
    'ð': 'd',
    'è': 'e',
    'é': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'ĕ': 'e',
    'ė': 'e',
    'ę': 'e',
    'ě': 'e',
    'ẹ': 'e',
    'ẻ': 'e',
    'ẽ': 'e',
    'ế': 'e',
    'ề': 'e',
    'ể': 'e',
    'ễ': 'e',
    'ệ': 'e',
    'ĝ': 'g',
    'ğ': 'g',
    'ġ': 'g',
    'ģ': 'g',
    'ĥ': 'h',
    'ħ': 'h',
    'ì': 'i',
    'í': 'i',
    'î': 'i',
    'ï': 'i',
    'ĩ': 'i',
    'ī': 'i',
    'ĭ': 'i',
    'į': 'i',
    'ı': 'i',
    'ị': 'i',
    'ỉ': 'i',
    'ĵ': 'j',
    'ķ': 'k',
    'ĺ': 'l',
    'ļ': 'l',
    'ľ': 'l',
    'ŀ': 'l',
    'ł': 'l',
    'ñ': 'n',
    'ń': 'n',
    'ņ': 'n',
    'ň': 'n',
    'ŋ': 'n',
    'ò': 'o',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ø': 'o',
    'ō': 'o',
    'ŏ': 'o',
    'ő': 'o',
    'ǒ': 'o',
    'ọ': 'o',
    'ỏ': 'o',
    'ố': 'o',
    'ồ': 'o',
    'ổ': 'o',
    'ỗ': 'o',
    'ộ': 'o',
    'ớ': 'o',
    'ờ': 'o',
    'ở': 'o',
    'ỡ': 'o',
    'ợ': 'o',
    'œ': 'oe',
    'ŕ': 'r',
    'ŗ': 'r',
    'ř': 'r',
    'ś': 's',
    'ŝ': 's',
    'ş': 's',
    'š': 's',
    'ș': 's',
    'ß': 'ss',
    'ţ': 't',
    'ť': 't',
    'ŧ': 't',
    'ț': 't',
    'ù': 'u',
    'ú': 'u',
    'û': 'u',
    'ü': 'u',
    'ũ': 'u',
    'ū': 'u',
    'ŭ': 'u',
    'ů': 'u',
    'ű': 'u',
    'ų': 'u',
    'ǔ': 'u',
    'ụ': 'u',
    'ủ': 'u',
    'ứ': 'u',
    'ừ': 'u',
    'ử': 'u',
    'ữ': 'u',
    'ự': 'u',
    'ý': 'y',
    'ÿ': 'y',
    'ŷ': 'y',
    'ỳ': 'y',
    'ỵ': 'y',
    'ỷ': 'y',
    'ỹ': 'y',
    'þ': 'th',
    'ź': 'z',
    'ż': 'z',
    'ž': 'z',
    'ƒ': 'f',
  };

  static const _arabicFold = <String, String>{
    'ا': 'a',
    'أ': 'a',
    'إ': 'a',
    'آ': 'a',
    'ٱ': 'a',
    'ب': 'b',
    'پ': 'p',
    'ت': 't',
    'ث': 'th',
    'ج': 'j',
    'چ': 'ch',
    'ح': 'h',
    'خ': 'kh',
    'د': 'd',
    'ذ': 'dh',
    'ر': 'r',
    'ز': 'z',
    'ژ': 'zh',
    'س': 's',
    'ش': 'sh',
    'ص': 's',
    'ض': 'd',
    'ط': 't',
    'ظ': 'z',
    'ع': '',
    'غ': 'gh',
    'ف': 'f',
    'ڤ': 'v',
    'ق': 'q',
    'ك': 'k',
    'گ': 'g',
    'ل': 'l',
    'م': 'm',
    'ن': 'n',
    'ه': 'h',
    'ة': 'a',
    'و': 'w',
    'ؤ': 'w',
    'ي': 'y',
    'ى': 'a',
    'ئ': 'y',
    'ء': '',
    'ـ': '',
  };

  /// Title -> URL slug. Latin diacritics fold to ASCII and Arabic is
  /// transliterated letter-by-letter, so Arabic titles still slugify.
  static String slugify(String s, {int maxLength = 0}) {
    final buf = StringBuffer();
    for (final ch in s.toLowerCase().split('')) {
      if (_latinFold.containsKey(ch)) {
        buf.write(_latinFold[ch]);
      } else if (_arabicFold.containsKey(ch)) {
        buf.write(_arabicFold[ch]);
      } else {
        buf.write(ch);
      }
    }
    var r = buf
        .toString()
        .replaceAll(RegExp(r'[\u064B-\u0652\u0670]'), '')
        .replaceAll('&', ' and ')
        .replaceAll(RegExp(r"['’]"), '')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (maxLength > 0 && r.length > maxLength) {
      r = r.substring(0, maxLength).replaceAll(RegExp(r'-[^-]*$'), '');
      if (r.isEmpty) r = buf.toString().substring(0, maxLength);
    }
    return r;
  }

  // ---------------- fancy Unicode text ----------------

  static String _styled(
    String s,
    int upper,
    int lower,
    int? digit, {
    Map<String, int> exceptions = const {},
  }) {
    final buf = StringBuffer();
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      if (exceptions.containsKey(ch)) {
        buf.writeCharCode(exceptions[ch]!);
      } else if (rune >= 0x41 && rune <= 0x5A) {
        buf.writeCharCode(upper + rune - 0x41);
      } else if (rune >= 0x61 && rune <= 0x7A) {
        buf.writeCharCode(lower + rune - 0x61);
      } else if (digit != null && rune >= 0x30 && rune <= 0x39) {
        buf.writeCharCode(digit + rune - 0x30);
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  static const _smallCaps = {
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

  static const _superscript = {
    '0': '⁰',
    '1': '¹',
    '2': '²',
    '3': '³',
    '4': '⁴',
    '5': '⁵',
    '6': '⁶',
    '7': '⁷',
    '8': '⁸',
    '9': '⁹',
    '+': '⁺',
    '-': '⁻',
    '=': '⁼',
    '(': '⁽',
    ')': '⁾',
    'a': 'ᵃ',
    'b': 'ᵇ',
    'c': 'ᶜ',
    'd': 'ᵈ',
    'e': 'ᵉ',
    'f': 'ᶠ',
    'g': 'ᵍ',
    'h': 'ʰ',
    'i': 'ⁱ',
    'j': 'ʲ',
    'k': 'ᵏ',
    'l': 'ˡ',
    'm': 'ᵐ',
    'n': 'ⁿ',
    'o': 'ᵒ',
    'p': 'ᵖ',
    'r': 'ʳ',
    's': 'ˢ',
    't': 'ᵗ',
    'u': 'ᵘ',
    'v': 'ᵛ',
    'w': 'ʷ',
    'x': 'ˣ',
    'y': 'ʸ',
    'z': 'ᶻ',
  };

  /// Named fancy styles, in display order. Used by the Case Converter.
  static Map<String, String> fancyStyles(String s) {
    String circled(String t) {
      final buf = StringBuffer();
      for (final rune in t.runes) {
        if (rune >= 0x41 && rune <= 0x5A) {
          buf.writeCharCode(0x24B6 + rune - 0x41);
        } else if (rune >= 0x61 && rune <= 0x7A) {
          buf.writeCharCode(0x24D0 + rune - 0x61);
        } else if (rune == 0x30) {
          buf.writeCharCode(0x24EA);
        } else if (rune >= 0x31 && rune <= 0x39) {
          buf.writeCharCode(0x2460 + rune - 0x31);
        } else {
          buf.writeCharCode(rune);
        }
      }
      return buf.toString();
    }

    String mapChars(String t, Map<String, String> m) =>
        t.split('').map((c) => m[c.toLowerCase()] ?? c).join();

    return {
      'Bold': _styled(s, 0x1D400, 0x1D41A, 0x1D7CE),
      'Italic': _styled(s, 0x1D434, 0x1D44E, null, exceptions: {'h': 0x210E}),
      'Bold Italic': _styled(s, 0x1D468, 0x1D482, null),
      'Script': _styled(
        s,
        0x1D49C,
        0x1D4B6,
        null,
        exceptions: const {
          'B': 0x212C,
          'E': 0x2130,
          'F': 0x2131,
          'H': 0x210B,
          'I': 0x2110,
          'L': 0x2112,
          'M': 0x2133,
          'R': 0x211B,
          'e': 0x212F,
          'g': 0x210A,
          'o': 0x2134,
        },
      ),
      'Fraktur': _styled(
        s,
        0x1D504,
        0x1D51E,
        null,
        exceptions: const {
          'C': 0x212D,
          'H': 0x210C,
          'I': 0x2111,
          'R': 0x211C,
          'Z': 0x2128,
        },
      ),
      'Double-struck': _styled(
        s,
        0x1D538,
        0x1D552,
        0x1D7D8,
        exceptions: const {
          'C': 0x2102,
          'H': 0x210D,
          'N': 0x2115,
          'P': 0x2119,
          'Q': 0x211A,
          'R': 0x211D,
          'Z': 0x2124,
        },
      ),
      'Monospace': _styled(s, 0x1D670, 0x1D68A, 0x1D7F6),
      'Sans': _styled(s, 0x1D5A0, 0x1D5BA, 0x1D7E2),
      'Sans Bold': _styled(s, 0x1D5D4, 0x1D5EE, 0x1D7EC),
      'Circled': circled(s),
      'Fullwidth': _styled(s, 0xFF21, 0xFF41, 0xFF10).replaceAll(' ', '　'),
      'Small caps': mapChars(s, _smallCaps),
      'Superscript': mapChars(s, _superscript),
    };
  }

  static Map<int, String>? _plainMapCache;

  static Map<int, String> _plainMap() {
    if (_plainMapCache != null) return _plainMapCache!;
    final m = <int, String>{};
    void range(int base, String chars) {
      for (var i = 0; i < chars.length; i++) {
        m[base + i] = chars[i];
      }
    }

    const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    const lower = 'abcdefghijklmnopqrstuvwxyz';
    const digits = '0123456789';
    // Mathematical alphanumeric blocks (some slots are unassigned reserved
    // code points; the real glyphs live in Letterlike Symbols, added below).
    for (final (u, l, d) in <(int, int, int?)>[
      (0x1D400, 0x1D41A, 0x1D7CE), // bold
      (0x1D434, 0x1D44E, null), // italic
      (0x1D468, 0x1D482, null), // bold italic
      (0x1D49C, 0x1D4B6, null), // script
      (0x1D4D0, 0x1D4EA, null), // bold script
      (0x1D504, 0x1D51E, null), // fraktur
      (0x1D538, 0x1D552, 0x1D7D8), // double-struck
      (0x1D56C, 0x1D586, null), // bold fraktur
      (0x1D5A0, 0x1D5BA, 0x1D7E2), // sans
      (0x1D5D4, 0x1D5EE, 0x1D7EC), // sans bold
      (0x1D608, 0x1D622, null), // sans italic
      (0x1D63C, 0x1D656, null), // sans bold italic
      (0x1D670, 0x1D68A, 0x1D7F6), // monospace
    ]) {
      range(u, upper);
      range(l, lower);
      if (d != null) range(d, digits);
    }
    range(0x24B6, upper); // circled caps
    range(0x24D0, lower); // circled small
    range(0x249C, lower); // parenthesised small
    range(0xFF21, upper); // fullwidth
    range(0xFF41, lower);
    range(0xFF10, digits);
    range(0x1F130, upper); // squared caps
    range(0x1F170, upper); // negative squared caps
    range(0x1F150, upper); // negative circled caps
    range(0x1F1E6, upper); // regional indicators
    m[0x24EA] = '0';
    for (var i = 1; i <= 9; i++) {
      m[0x2460 + i - 1] = '$i';
      m[0x2474 + i - 1] = '($i)';
      m[0x2488 + i - 1] = '$i.';
    }
    m[0x2473] = '(20)';
    const letterlike = {
      0x2102: 'C',
      0x210A: 'g',
      0x210B: 'H',
      0x210C: 'H',
      0x210D: 'H',
      0x210E: 'h',
      0x2110: 'I',
      0x2111: 'I',
      0x2112: 'L',
      0x2115: 'N',
      0x2119: 'P',
      0x211A: 'Q',
      0x211B: 'R',
      0x211C: 'R',
      0x211D: 'R',
      0x2124: 'Z',
      0x2128: 'Z',
      0x212C: 'B',
      0x212D: 'C',
      0x212F: 'e',
      0x2130: 'E',
      0x2131: 'F',
      0x2133: 'M',
      0x2134: 'o',
    };
    m.addAll(letterlike);
    _smallCaps.forEach((k, v) {
      if (v.runes.length == 1) m[v.runes.first] = k;
    });
    _superscript.forEach((k, v) {
      if (v.runes.length == 1) m[v.runes.first] = k;
    });
    const subscript = {
      '₀': '0',
      '₁': '1',
      '₂': '2',
      '₃': '3',
      '₄': '4',
      '₅': '5',
      '₆': '6',
      '₇': '7',
      '₈': '8',
      '₉': '9',
      '₊': '+',
      '₋': '-',
      '₌': '=',
      '₍': '(',
      '₎': ')',
      'ₐ': 'a',
      'ₑ': 'e',
      'ₕ': 'h',
      'ᵢ': 'i',
      'ⱼ': 'j',
      'ₖ': 'k',
      'ₗ': 'l',
      'ₘ': 'm',
      'ₙ': 'n',
      'ₒ': 'o',
      'ₚ': 'p',
      'ᵣ': 'r',
      'ₛ': 's',
      'ₜ': 't',
      'ᵤ': 'u',
      'ᵥ': 'v',
      'ₓ': 'x',
    };
    subscript.forEach((k, v) => m[k.runes.first] = v);
    _plainMapCache = m;
    return m;
  }

  /// Styled Unicode (𝐛𝐨𝐥𝐝, Ⓒⓘⓡⓒⓛⓔⓓ, ｆｕｌｌｗｉｄｔｈ, zalgo, …) back to plain text.
  static String fancyToPlain(String s) {
    final map = _plainMap();
    final buf = StringBuffer();
    for (final rune in s.runes) {
      if (map.containsKey(rune)) {
        buf.write(map[rune]);
      } else if ((rune >= 0x0300 && rune <= 0x036F) ||
          (rune >= 0x1AB0 && rune <= 0x1AFF) ||
          (rune >= 0x1DC0 && rune <= 0x1DFF) ||
          (rune >= 0x20D0 && rune <= 0x20FF) ||
          (rune >= 0xFE20 && rune <= 0xFE2F) ||
          rune == 0x200B ||
          rune == 0x200C ||
          rune == 0x200D ||
          rune == 0xFEFF ||
          rune == 0x00AD) {
        // combining mark / zero-width: drop
      } else if (rune == 0x00A0 || rune == 0x3000 || rune == 0x202F) {
        buf.write(' ');
      } else {
        final ch = String.fromCharCode(rune);
        buf.write(_latinFold[ch] ?? ch);
      }
    }
    return buf.toString();
  }

  // ---------------- counting / analysis ----------------

  static List<String> words(String s) =>
      s.trim().isEmpty ? const [] : s.trim().split(RegExp(r'\s+'));

  static List<String> lines(String s) =>
      s.isEmpty ? const [] : s.replaceAll('\r\n', '\n').split('\n');

  static List<String> sentences(String s) => s
      .split(RegExp(r'(?<=[.!?…؟])\s+|\n{2,}'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  static List<String> paragraphs(String s) => s
      .split(RegExp(r'\n\s*\n'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  /// Approximate grapheme-cluster count (combining marks, ZWJ sequences,
  /// regional-indicator pairs, emoji modifiers and variation selectors join
  /// the previous cluster).
  static int graphemes(String s) {
    var count = 0;
    var prevZwj = false;
    var riRun = 0;
    for (final rune in s.runes) {
      final isMark =
          (rune >= 0x0300 && rune <= 0x036F) ||
          (rune >= 0x1AB0 && rune <= 0x1AFF) ||
          (rune >= 0x1DC0 && rune <= 0x1DFF) ||
          (rune >= 0x20D0 && rune <= 0x20FF) ||
          (rune >= 0xFE00 && rune <= 0xFE0F) ||
          (rune >= 0xFE20 && rune <= 0xFE2F) ||
          (rune >= 0x1F3FB && rune <= 0x1F3FF) ||
          (rune >= 0x064B && rune <= 0x0652);
      final isRi = rune >= 0x1F1E6 && rune <= 0x1F1FF;
      if (rune == 0x200D) {
        prevZwj = true;
        continue;
      }
      if (isMark || prevZwj) {
        prevZwj = false;
        if (count == 0) count = 1;
        continue;
      }
      if (isRi) {
        riRun++;
        if (riRun.isOdd) count++;
        continue;
      }
      riRun = 0;
      count++;
    }
    return count;
  }

  static int syllables(String word) {
    final w = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    if (w.isEmpty) return word.trim().isEmpty ? 0 : 1;
    if (w.length <= 3) return 1;
    var count = RegExp(r'[aeiouy]+').allMatches(w).length;
    if (w.endsWith('e') && !w.endsWith('le') && count > 1) count--;
    if (w.endsWith('ed') && count > 1) count--;
    return max(1, count);
  }

  /// Flesch Reading Ease, Flesch–Kincaid grade and Gunning Fog.
  static ({double flesch, double grade, double fog, int syllableCount})
  readability(String s) {
    final w = words(s);
    final sent = max(1, sentences(s).length);
    if (w.isEmpty) return (flesch: 0, grade: 0, fog: 0, syllableCount: 0);
    var syl = 0;
    var complex = 0;
    for (final word in w) {
      final n = syllables(word);
      syl += n;
      if (n >= 3) complex++;
    }
    final wps = w.length / sent;
    final spw = syl / w.length;
    return (
      flesch: 206.835 - 1.015 * wps - 84.6 * spw,
      grade: 0.39 * wps + 11.8 * spw - 15.59,
      fog: 0.4 * (wps + 100 * complex / w.length),
      syllableCount: syl,
    );
  }

  static String _fleschLabel(double f) => f >= 90
      ? tr('سهل جدًا', 'Very easy')
      : f >= 70
      ? tr('سهل', 'Easy')
      : f >= 60
      ? tr('قياسي', 'Standard')
      : f >= 50
      ? tr('صعب نسبيًا', 'Fairly difficult')
      : f >= 30
      ? tr('صعب', 'Difficult')
      : tr('صعب جدًا / أكاديمي', 'Very difficult / academic');

  static const _stopWords = {
    'the',
    'a',
    'an',
    'and',
    'or',
    'but',
    'if',
    'then',
    'else',
    'of',
    'at',
    'by',
    'for',
    'with',
    'about',
    'into',
    'to',
    'from',
    'in',
    'on',
    'is',
    'are',
    'was',
    'were',
    'be',
    'been',
    'being',
    'it',
    'its',
    'this',
    'that',
    'these',
    'those',
    'i',
    'you',
    'he',
    'she',
    'we',
    'they',
    'my',
    'your',
    'his',
    'her',
    'our',
    'their',
    'as',
    'not',
    'no',
    'do',
    'does',
    'did',
    'have',
    'has',
    'had',
    'will',
    'would',
    'can',
    'could',
    'should',
    'so',
    'than',
    'too',
    'very',
    'just',
    'في',
    'من',
    'إلى',
    'على',
    'أن',
    'إن',
    'ما',
    'لا',
    'هو',
    'هي',
    'كان',
    'مع',
    'عن',
    'بعد',
    'قبل',
    'عند',
    'لدى',
    'بين',
    'غير',
    'أي',
    'كل',
    'هذا',
    'هذه',
    'ذلك',
    'التي',
    'الذي',
    'لم',
    'لن',
    'قد',
    'لقد',
    'أو',
    'ثم',
    'بل',
    'لكن',
    'حتى',
    'إذا',
    'لو',
    'كي',
    'ذو',
    'ذات',
  };

  static String _cleanWord(String w) =>
      w.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

  /// Word frequencies, most common first. Ties break alphabetically so the
  /// output is deterministic.
  static List<MapEntry<String, int>> wordFrequency(
    String s, {
    bool includeStopWords = false,
    int minLength = 1,
  }) {
    final freq = <String, int>{};
    for (final w in words(s)) {
      final k = _cleanWord(w);
      if (k.length < minLength) continue;
      if (!includeStopWords && _stopWords.contains(k)) continue;
      freq[k] = (freq[k] ?? 0) + 1;
    }
    final list = freq.entries.toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    return list;
  }

  static const _positive = {
    'good',
    'great',
    'excellent',
    'amazing',
    'awesome',
    'fantastic',
    'wonderful',
    'best',
    'love',
    'loved',
    'happy',
    'joy',
    'beautiful',
    'perfect',
    'brilliant',
    'superb',
    'outstanding',
    'pleasant',
    'glad',
    'delighted',
    'impressive',
    'success',
    'successful',
    'win',
    'winning',
    'benefit',
    'helpful',
    'easy',
    'fast',
    'smooth',
    'strong',
    'safe',
    'reliable',
    'recommend',
    'enjoy',
    'enjoyed',
    'favorite',
    'favourite',
    'nice',
    'cool',
    'fun',
    'exciting',
    'grateful',
    'thank',
    'thanks',
    'positive',
    'improve',
    'improved',
    'better',
    'quality',
    'free',
    'جيد',
    'ممتاز',
    'رائع',
    'جميل',
    'سعيد',
    'أحب',
    'احب',
    'مذهل',
    'مبهر',
    'ناجح',
    'نجاح',
    'مفيد',
    'سهل',
    'سريع',
    'قوي',
    'آمن',
    'موثوق',
    'أفضل',
    'افضل',
    'مثالي',
    'سعادة',
    'فرح',
    'شكرا',
    'شكراً',
    'ممتع',
    'لذيذ',
    'مريح',
    'نظيف',
    'ذكي',
    'عبقري',
    'محبوب',
    'مبهج',
    'إيجابي',
    'ايجابي',
  };

  static const _negative = {
    'bad',
    'terrible',
    'awful',
    'horrible',
    'worst',
    'hate',
    'hated',
    'sad',
    'angry',
    'ugly',
    'poor',
    'fail',
    'failed',
    'failure',
    'broken',
    'bug',
    'bugs',
    'slow',
    'difficult',
    'hard',
    'problem',
    'problems',
    'error',
    'errors',
    'wrong',
    'annoying',
    'frustrating',
    'disappointing',
    'disappointed',
    'useless',
    'waste',
    'dangerous',
    'risk',
    'expensive',
    'weak',
    'dirty',
    'boring',
    'stupid',
    'ridiculous',
    'scam',
    'fraud',
    'crash',
    'crashes',
    'lose',
    'losing',
    'loss',
    'negative',
    'worse',
    'سيء',
    'سيئ',
    'فظيع',
    'مروع',
    'أكره',
    'اكره',
    'حزين',
    'غاضب',
    'قبيح',
    'فشل',
    'فاشل',
    'بطيء',
    'صعب',
    'مشكلة',
    'خطأ',
    'مزعج',
    'محبط',
    'خطر',
    'خطير',
    'غالي',
    'ضعيف',
    'قذر',
    'ممل',
    'غبي',
    'احتيال',
    'نصب',
    'خسارة',
    'أسوأ',
    'اسوأ',
    'سلبي',
    'معطل',
    'مكسور',
    'رديء',
    'مؤلم',
    'كريه',
  };

  static const _negations = {
    'not',
    'no',
    'never',
    "n't",
    'dont',
    "don't",
    'doesnt',
    "doesn't",
    'isnt',
    "isn't",
    'cannot',
    "can't",
    'cant',
    'without',
    'hardly',
    'لا',
    'لم',
    'لن',
    'ليس',
    'ليست',
    'مش',
    'مو',
    'غير',
    'بدون',
    'أبدا',
    'أبداً',
    'ما',
  };

  static const _intensifiers = {
    'very',
    'really',
    'extremely',
    'so',
    'totally',
    'absolutely',
    'highly',
    'جدا',
    'جداً',
    'للغاية',
    'كثيرا',
    'كثيراً',
    'أوي',
    'قوي',
  };

  /// Lexicon sentiment with negation flipping and intensifier weighting.
  /// [score] is roughly -1..1; [label] is Positive/Negative/Neutral.
  static ({double score, int positive, int negative, String label}) sentiment(
    String s,
  ) {
    final tokens = words(s).map(_cleanWord).where((w) => w.isNotEmpty).toList();
    var pos = 0;
    var neg = 0;
    var weighted = 0.0;
    var totalWeight = 0.0;
    for (var i = 0; i < tokens.length; i++) {
      final t = tokens[i];
      final isPos = _positive.contains(t);
      final isNeg = _negative.contains(t);
      if (!isPos && !isNeg) continue;
      var sign = isPos ? 1.0 : -1.0;
      // Negation within the two previous tokens flips the polarity.
      for (var j = max(0, i - 2); j < i; j++) {
        if (_negations.contains(tokens[j])) sign = -sign;
      }
      var weight = 1.0;
      if (i > 0 && _intensifiers.contains(tokens[i - 1])) weight = 1.6;
      if (sign > 0) {
        pos++;
      } else {
        neg++;
      }
      weighted += sign * weight;
      totalWeight += weight;
    }
    final score = totalWeight == 0 ? 0.0 : weighted / totalWeight;
    final label = totalWeight == 0 || score.abs() < 0.15
        ? tr('محايد', 'Neutral')
        : score > 0
        ? tr('إيجابي', 'Positive')
        : tr('سلبي', 'Negative');
    return (score: score, positive: pos, negative: neg, label: label);
  }

  static String _fmtDuration(double minutes) {
    if (minutes <= 0) return '0s';
    final totalSeconds = (minutes * 60).round();
    if (totalSeconds < 60) return '${totalSeconds}s';
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final sec = totalSeconds % 60;
    if (h > 0) return '${h}h ${m}m';
    return sec == 0 ? '${m}m' : '${m}m ${sec}s';
  }

  static String characterReport(String s) {
    final runes = s.runes.toList();
    int count(bool Function(int) test) => runes.where(test).length;
    final letters = RegExp(r'\p{L}', unicode: true);
    final digits = RegExp(r'\p{N}', unicode: true);
    final punct = RegExp(r'\p{P}', unicode: true);
    bool isLetter(int r) => letters.hasMatch(String.fromCharCode(r));
    bool isDigit(int r) => digits.hasMatch(String.fromCharCode(r));
    bool isPunct(int r) => punct.hasMatch(String.fromCharCode(r));
    final unique = runes.toSet().length;
    final w = words(s);
    final longest = w.isEmpty
        ? '—'
        : w.reduce((a, b) => b.length > a.length ? b : a);
    return [
      '${tr('الأحرف (عناقيد مرئية)', 'Characters (grapheme clusters)')}: ${graphemes(s)}',
      '${tr('نقاط الترميز', 'Code points')}: ${runes.length}',
      '${tr('وحدات UTF-16', 'UTF-16 code units')}: ${s.length}',
      '${tr('بدون مسافات', 'Without spaces')}: ${s.replaceAll(RegExp(r'\s'), '').length}',
      '${tr('بايتات UTF-8', 'UTF-8 bytes')}: ${utf8.encode(s).length}',
      '${tr('حروف', 'Letters')}: ${count(isLetter)}',
      '${tr('أرقام', 'Digits')}: ${count(isDigit)}',
      '${tr('علامات ترقيم', 'Punctuation')}: ${count(isPunct)}',
      '${tr('مسافات بيضاء', 'Whitespace')}: ${count((r) => String.fromCharCode(r).trim().isEmpty)}',
      '${tr('أحرف فريدة', 'Unique characters')}: $unique',
      '${tr('كلمات', 'Words')}: ${w.length}',
      '${tr('أطول كلمة', 'Longest word')}: $longest (${longest == '—' ? 0 : longest.length})',
    ].join('\n');
  }

  static String lineReport(String s) {
    final ls = lines(s);
    final nonEmpty = ls.where((l) => l.trim().isNotEmpty).toList();
    final lengths = ls.map((l) => l.length).toList();
    final longest = ls.isEmpty
        ? ''
        : ls.reduce((a, b) => b.length > a.length ? b : a);
    final shortest = nonEmpty.isEmpty
        ? ''
        : nonEmpty.reduce((a, b) => b.length < a.length ? b : a);
    final seen = <String>{};
    var dupes = 0;
    for (final l in nonEmpty) {
      if (!seen.add(l.trim())) dupes++;
    }
    final avg = ls.isEmpty ? 0.0 : lengths.reduce((a, b) => a + b) / ls.length;
    return [
      '${tr('إجمالي الأسطر', 'Total lines')}: ${ls.length}',
      '${tr('أسطر غير فارغة', 'Non-empty lines')}: ${nonEmpty.length}',
      '${tr('أسطر فارغة', 'Empty lines')}: ${ls.length - nonEmpty.length}',
      '${tr('أسطر مكررة', 'Duplicate lines')}: $dupes',
      '${tr('متوسط طول السطر', 'Average line length')}: ${avg.toStringAsFixed(1)} ${tr('حرف', 'chars')}',
      '${tr('أطول سطر', 'Longest line')}: ${longest.length} ${tr('حرف', 'chars')}',
      if (longest.isNotEmpty) '  "$longest"',
      '${tr('أقصر سطر غير فارغ', 'Shortest non-empty line')}: ${shortest.length} ${tr('حرف', 'chars')}',
      if (shortest.isNotEmpty) '  "$shortest"',
      '${tr('كلمات', 'Words')}: ${words(s).length}',
    ].join('\n');
  }

  static String paragraphReport(String s) {
    final ps = paragraphs(s);
    if (ps.isEmpty) return tr('لا فقرات', 'No paragraphs');
    final counts = ps.map((p) => words(p).length).toList();
    final total = counts.reduce((a, b) => a + b);
    final longestIdx = counts.indexOf(counts.reduce(max));
    final shortestIdx = counts.indexOf(counts.reduce(min));
    return [
      '${tr('الفقرات', 'Paragraphs')}: ${ps.length}',
      '${tr('الكلمات', 'Words')}: $total',
      '${tr('الجمل', 'Sentences')}: ${sentences(s).length}',
      '${tr('متوسط الكلمات/فقرة', 'Average words/paragraph')}: ${(total / ps.length).toStringAsFixed(1)}',
      '${tr('أطول فقرة', 'Longest paragraph')}: #${longestIdx + 1} (${counts[longestIdx]} ${tr('كلمة', 'words')})',
      '${tr('أقصر فقرة', 'Shortest paragraph')}: #${shortestIdx + 1} (${counts[shortestIdx]} ${tr('كلمة', 'words')})',
      '',
      for (var i = 0; i < ps.length; i++)
        '${i + 1}. ${counts[i]} ${tr('كلمة', 'words')} · ${sentences(ps[i]).length} ${tr('جملة', 'sentences')} — ${ps[i].length > 60 ? '${ps[i].substring(0, 60)}…' : ps[i]}',
    ].join('\n');
  }

  static String sentenceReport(String s) {
    final ss = sentences(s);
    final w = words(s);
    final r = readability(s);
    final avg = ss.isEmpty ? 0.0 : w.length / ss.length;
    return [
      '${tr('الجمل', 'Sentences')}: ${ss.length}',
      '${tr('الكلمات', 'Words')}: ${w.length}',
      '${tr('متوسط الكلمات/جملة', 'Average words/sentence')}: ${avg.toStringAsFixed(1)}',
      '${tr('المقاطع', 'Syllables')}: ${r.syllableCount}',
      '${tr('سهولة القراءة (Flesch)', 'Flesch Reading Ease')}: ${r.flesch.toStringAsFixed(1)} (${_fleschLabel(r.flesch)})',
      '${tr('المستوى الدراسي (Flesch–Kincaid)', 'Flesch–Kincaid grade')}: ${r.grade.toStringAsFixed(1)}',
      '${tr('مؤشر الضباب (Gunning Fog)', 'Gunning Fog index')}: ${r.fog.toStringAsFixed(1)}',
      '',
      for (var i = 0; i < ss.length; i++)
        '${i + 1}. (${words(ss[i]).length} ${tr('كلمة', 'words')}) ${ss[i]}',
    ].join('\n');
  }

  static String readingTimeReport(String s, {int wpm = 200}) {
    final w = words(s).length;
    final chars = s.length;
    String row(String label, int rate) =>
        '$label ($rate ${tr('كلمة/دقيقة', 'wpm')}): ${_fmtDuration(w / rate)}';
    return [
      '${tr('الكلمات', 'Words')}: $w',
      '${tr('الأحرف', 'Characters')}: $chars',
      '',
      row(tr('قراءة سريعة', 'Fast reading'), 300),
      row(tr('قراءة متوسطة', 'Average reading'), wpm),
      row(tr('قراءة بطيئة/دراسة', 'Slow / study reading'), 150),
      row(tr('إلقاء/تحدث', 'Speaking aloud'), 130),
      row(tr('عرض تقديمي', 'Presentation pace'), 110),
    ].join('\n');
  }

  static String analyzerReport(String s) {
    final stats = WordStats.analyze(s);
    final r = readability(s);
    final sent = sentiment(s);
    final freq = wordFrequency(s);
    final uniqueWords = wordFrequency(s, includeStopWords: true).length;
    final diversity = stats.words == 0 ? 0.0 : uniqueWords / stats.words * 100;
    final charFreq = <String, int>{};
    for (final ch in s.toLowerCase().split('')) {
      if (ch.trim().isEmpty) continue;
      charFreq[ch] = (charFreq[ch] ?? 0) + 1;
    }
    final topChars = charFreq.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final hashtags = extractHashtags(s);
    final mentions = extractMentions(s);
    final avgWord = stats.words == 0
        ? 0.0
        : words(s).map((w) => w.length).reduce((a, b) => a + b) / stats.words;
    return [
      '${tr('الكلمات', 'Words')}: ${stats.words}',
      '${tr('الأحرف', 'Characters')}: ${stats.chars} (${tr('بدون مسافات', 'no spaces')}: ${stats.charsNoSpaces})',
      '${tr('الجمل', 'Sentences')}: ${stats.sentences}',
      '${tr('الفقرات', 'Paragraphs')}: ${stats.paragraphs}',
      '${tr('الأسطر', 'Lines')}: ${stats.lines}',
      '${tr('وقت القراءة', 'Reading time')}: ${_fmtDuration(stats.readingMinutes)}',
      '${tr('متوسط طول الكلمة', 'Average word length')}: ${avgWord.toStringAsFixed(1)}',
      '${tr('تنوع المفردات', 'Lexical diversity')}: ${diversity.toStringAsFixed(1)}% ($uniqueWords ${tr('كلمة فريدة', 'unique words')})',
      '',
      '${tr('سهولة القراءة (Flesch)', 'Flesch Reading Ease')}: ${r.flesch.toStringAsFixed(1)} (${_fleschLabel(r.flesch)})',
      '${tr('المستوى الدراسي', 'Grade level')}: ${r.grade.toStringAsFixed(1)}',
      '${tr('مؤشر الضباب', 'Gunning Fog')}: ${r.fog.toStringAsFixed(1)}',
      '',
      '${tr('المشاعر', 'Sentiment')}: ${sent.label} (${sent.score >= 0 ? '+' : ''}${sent.score.toStringAsFixed(2)}) · '
          '${tr('إيجابية', 'positive')} ${sent.positive} · ${tr('سلبية', 'negative')} ${sent.negative}',
      if (hashtags.isNotEmpty)
        '${tr('الوسوم', 'Hashtags')}: ${hashtags.join(' ')}',
      if (mentions.isNotEmpty)
        '${tr('الإشارات', 'Mentions')}: ${mentions.join(' ')}',
      '',
      '${tr('أكثر الكلمات تكرارًا', 'Most frequent words')}:',
      if (freq.isEmpty) '  —',
      for (final e in freq.take(15)) '  ${e.key}: ${e.value}',
      '',
      '${tr('أكثر الأحرف تكرارًا', 'Most frequent characters')}:',
      '  ${topChars.take(10).map((e) => '${e.key}×${e.value}').join('  ')}',
    ].join('\n');
  }

  // ---------------- unicode / whitespace ----------------

  static String _charCategory(int rune) {
    final ch = String.fromCharCode(rune);
    if (rune == 0x20) return 'Space';
    if (rune == 0x09) return 'Tab';
    if (rune == 0x0A || rune == 0x0D) return 'Newline';
    if (rune < 0x20 || (rune >= 0x7F && rune <= 0x9F)) return 'Control';
    if (rune == 0x200B || rune == 0x200C || rune == 0x200D || rune == 0xFEFF) {
      return 'Zero-width / format';
    }
    if ((rune >= 0x0300 && rune <= 0x036F) ||
        (rune >= 0x064B && rune <= 0x0652)) {
      return 'Combining mark';
    }
    if (RegExp(r'\p{L}', unicode: true).hasMatch(ch)) return 'Letter';
    if (RegExp(r'\p{N}', unicode: true).hasMatch(ch)) return 'Number';
    if (RegExp(r'\p{P}', unicode: true).hasMatch(ch)) return 'Punctuation';
    if (RegExp(r'\p{S}', unicode: true).hasMatch(ch)) return 'Symbol';
    if (ch.trim().isEmpty) return 'Whitespace';
    if (rune >= 0x1F000) return 'Emoji / pictograph';
    return 'Other';
  }

  static String _unicodeBlock(int rune) {
    const blocks = <(int, int, String)>[
      (0x0000, 0x007F, 'Basic Latin'),
      (0x0080, 0x00FF, 'Latin-1 Supplement'),
      (0x0100, 0x024F, 'Latin Extended'),
      (0x0250, 0x02AF, 'IPA Extensions'),
      (0x0300, 0x036F, 'Combining Diacritical Marks'),
      (0x0370, 0x03FF, 'Greek'),
      (0x0400, 0x04FF, 'Cyrillic'),
      (0x0590, 0x05FF, 'Hebrew'),
      (0x0600, 0x06FF, 'Arabic'),
      (0x0750, 0x077F, 'Arabic Supplement'),
      (0x08A0, 0x08FF, 'Arabic Extended-A'),
      (0x0900, 0x097F, 'Devanagari'),
      (0x1E00, 0x1EFF, 'Latin Extended Additional'),
      (0x2000, 0x206F, 'General Punctuation'),
      (0x20A0, 0x20BF, 'Currency Symbols'),
      (0x2100, 0x214F, 'Letterlike Symbols'),
      (0x2190, 0x21FF, 'Arrows'),
      (0x2200, 0x22FF, 'Mathematical Operators'),
      (0x2460, 0x24FF, 'Enclosed Alphanumerics'),
      (0x2500, 0x257F, 'Box Drawing'),
      (0x2600, 0x26FF, 'Miscellaneous Symbols'),
      (0x2700, 0x27BF, 'Dingbats'),
      (0x3000, 0x303F, 'CJK Symbols and Punctuation'),
      (0x3040, 0x309F, 'Hiragana'),
      (0x30A0, 0x30FF, 'Katakana'),
      (0x4E00, 0x9FFF, 'CJK Unified Ideographs'),
      (0xAC00, 0xD7AF, 'Hangul Syllables'),
      (0xFB50, 0xFDFF, 'Arabic Presentation Forms-A'),
      (0xFE70, 0xFEFF, 'Arabic Presentation Forms-B'),
      (0xFF00, 0xFFEF, 'Halfwidth and Fullwidth Forms'),
      (0x1D400, 0x1D7FF, 'Mathematical Alphanumeric Symbols'),
      (0x1F1E6, 0x1F1FF, 'Regional Indicators (flags)'),
      (0x1F300, 0x1F5FF, 'Miscellaneous Symbols and Pictographs'),
      (0x1F600, 0x1F64F, 'Emoticons'),
      (0x1F680, 0x1F6FF, 'Transport and Map Symbols'),
      (0x1F900, 0x1F9FF, 'Supplemental Symbols and Pictographs'),
    ];
    for (final (lo, hi, name) in blocks) {
      if (rune >= lo && rune <= hi) return name;
    }
    return 'Other';
  }

  static String unicodeReport(String s, {int limit = 500}) {
    final runes = s.runes.toList();
    final buf = StringBuffer()
      ..writeln(
        '${tr('نقاط الترميز', 'Code points')}: ${runes.length} · '
        '${tr('عناقيد مرئية', 'graphemes')}: ${graphemes(s)} · '
        'UTF-8: ${utf8.encode(s).length} B · UTF-16: ${s.length * 2} B',
      )
      ..writeln('');
    final shown = min(runes.length, limit);
    for (var i = 0; i < shown; i++) {
      final rune = runes[i];
      final ch = String.fromCharCode(rune);
      final display = switch (rune) {
        0x20 => '␣',
        0x09 => '⇥',
        0x0A => '⏎',
        0x0D => '␍',
        0x00A0 => '⍽',
        _ => ch.trim().isEmpty && rune != 0x20 ? '·' : ch,
      };
      final utf8Hex = utf8
          .encode(ch)
          .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(' ');
      final utf16Hex = ch.codeUnits
          .map((u) => u.toRadixString(16).padLeft(4, '0').toUpperCase())
          .join(' ');
      buf.writeln(
        '${(i + 1).toString().padLeft(3)}  $display  '
        'U+${rune.toRadixString(16).toUpperCase().padLeft(4, '0')}  '
        'dec $rune  UTF-8 [$utf8Hex]  UTF-16 [$utf16Hex]  '
        '${_charCategory(rune)} · ${_unicodeBlock(rune)}',
      );
    }
    if (runes.length > limit) {
      buf.writeln(
        '… ${tr('يُعرض أول', 'showing first')} $limit ${tr('من', 'of')} ${runes.length}',
      );
    }
    return buf.toString().trimRight();
  }

  static String whitespaceVisualize(String s) {
    final counts = <String, int>{};
    void bump(String k) => counts[k] = (counts[k] ?? 0) + 1;
    final buf = StringBuffer();
    for (final rune in s.runes) {
      switch (rune) {
        case 0x20:
          bump('space');
          buf.write('·');
        case 0x09:
          bump('tab');
          buf.write('⇥');
        case 0x0A:
          bump('newline');
          buf.write('¶\n');
        case 0x0D:
          bump('CR');
          buf.write('␍');
        case 0x00A0:
          bump('NBSP');
          buf.write('⍽');
        case 0x200B:
          bump('ZWSP');
          buf.write('⟨ZWSP⟩');
        case 0x200C:
          bump('ZWNJ');
          buf.write('⟨ZWNJ⟩');
        case 0x200D:
          bump('ZWJ');
          buf.write('⟨ZWJ⟩');
        case 0xFEFF:
          bump('BOM');
          buf.write('⟨BOM⟩');
        case 0x3000:
          bump('ideographic space');
          buf.write('□');
        default:
          if (String.fromCharCode(rune).trim().isEmpty) {
            bump('other whitespace');
            buf.write('␣');
          } else {
            buf.writeCharCode(rune);
          }
      }
    }
    final summary = counts.entries
        .map((e) => '${e.key}: ${e.value}')
        .join(' · ');
    return '${tr('الرموز', 'Legend')}: · ${tr('مسافة', 'space')}  ⇥ tab  ¶ ${tr('سطر جديد', 'newline')}  ⍽ NBSP\n'
        '${summary.isEmpty ? tr('لا مسافات بيضاء', 'No whitespace found') : summary}\n\n'
        '$buf';
  }

  // ---------------- extractors ----------------

  static List<String> _dedupe(List<String> items, bool unique) {
    if (!unique) return items;
    final seen = <String>{};
    return items.where((e) => seen.add(e.toLowerCase())).toList();
  }

  static List<String> extractEmails(String s, {bool unique = true}) {
    final found = RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}')
        .allMatches(s)
        .map((m) => m[0]!.toLowerCase())
        .toList();
    return _dedupe(found, unique);
  }

  static List<String> extractUrls(String s, {bool unique = true}) {
    final raw = RegExp(
      r'''(?:https?://|www\.)[^\s<>"'`]+''',
      caseSensitive: false,
    ).allMatches(s).map((m) => m[0]!);
    final cleaned = <String>[];
    for (var u in raw) {
      u = u.replaceAll(RegExp(r'[.,;:!?]+$'), '');
      // Drop a trailing bracket that was never opened inside the URL.
      while (u.endsWith(')') && !u.contains('(')) {
        u = u.substring(0, u.length - 1);
      }
      while (u.endsWith(']') && !u.contains('[')) {
        u = u.substring(0, u.length - 1);
      }
      if (u.isNotEmpty) cleaned.add(u);
    }
    return _dedupe(cleaned, unique);
  }

  static List<String> extractPhones(String s, {bool unique = true}) {
    final candidates = RegExp(r'\+?\(?\d[\d\s().\-]{5,}\d')
        .allMatches(s)
        .map((m) => m[0]!.trim());
    final out = <String>[];
    for (final c in candidates) {
      final digits = c.replaceAll(RegExp(r'\D'), '');
      if (digits.length < 7 || digits.length > 15) continue;
      // Skip date-like and decimal-like fragments.
      if (RegExp(r'^\d{4}[-/]\d{1,2}[-/]\d{1,2}$').hasMatch(c)) continue;
      if (!c.startsWith('+') &&
          !c.contains(' ') &&
          !c.contains('-') &&
          !c.contains('(') &&
          digits.length < 9) {
        continue; // a bare short number is probably not a phone
      }
      out.add(c.replaceAll(RegExp(r'\s+'), ' '));
    }
    return _dedupe(out, unique);
  }

  static List<String> extractNumbers(String s, {bool unique = false}) {
    final found = RegExp(
      r'-?\d{1,3}(?:,\d{3})+(?:\.\d+)?%?|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?%?',
    ).allMatches(s).map((m) => m[0]!).toList();
    return _dedupe(found, unique);
  }

  static List<String> extractHashtags(String s) => _dedupe(
    RegExp(
      r'#[\p{L}\p{N}_]+',
      unicode: true,
    ).allMatches(s).map((m) => m[0]!).toList(),
    true,
  );

  static List<String> extractMentions(String s) => _dedupe(
    RegExp(r'@[\p{L}\p{N}_.]+', unicode: true)
        .allMatches(s)
        .map((m) => m[0]!.replaceAll(RegExp(r'\.$'), ''))
        .where((m) => m.length > 1)
        .toList(),
    true,
  );

  /// Words used more than once (frequency list) plus immediate repeats
  /// ("the the"), which are the classic proofreading catch.
  static String duplicateWordsReport(String s, {int minCount = 2}) {
    final freq = wordFrequency(
      s,
      includeStopWords: true,
    ).where((e) => e.value >= minCount).toList();
    final tokens = words(s).map(_cleanWord).toList();
    final doubles = <String>[];
    for (var i = 1; i < tokens.length; i++) {
      if (tokens[i].isNotEmpty && tokens[i] == tokens[i - 1]) {
        doubles.add('${tokens[i]} ${tokens[i]}');
      }
    }
    if (freq.isEmpty && doubles.isEmpty) {
      return tr('لا كلمات مكررة', 'No duplicate words found');
    }
    return [
      if (doubles.isNotEmpty) ...[
        '${tr('تكرارات متتالية', 'Consecutive repeats')}: ${doubles.length}',
        for (final d in doubles) '  ⚠ $d',
        '',
      ],
      '${tr('كلمات مستخدمة أكثر من مرة', 'Words used more than once')} (${freq.length}):',
      for (final e in freq) '  ${e.key}: ${e.value}×',
    ].join('\n');
  }

  /// Repeated n-word phrases.
  static List<MapEntry<String, int>> repeatedPhrases(
    String s, {
    int n = 3,
    int minCount = 2,
  }) {
    final tokens = words(s).map(_cleanWord).where((w) => w.isNotEmpty).toList();
    final freq = <String, int>{};
    final firstSeen = <String, int>{};
    for (var i = 0; i + n <= tokens.length; i++) {
      final phrase = tokens.sublist(i, i + n).join(' ');
      freq[phrase] = (freq[phrase] ?? 0) + 1;
      firstSeen.putIfAbsent(phrase, () => i);
    }
    final list = freq.entries.where((e) => e.value >= minCount).toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : firstSeen[a.key]!.compareTo(firstSeen[b.key]!);
      });
    return list;
  }

  // ---------------- line tools ----------------

  static int _naturalCompare(String a, String b) {
    final ca = RegExp(r'\d+|\D+').allMatches(a).map((m) => m[0]!).toList();
    final cb = RegExp(r'\d+|\D+').allMatches(b).map((m) => m[0]!).toList();
    for (var i = 0; i < min(ca.length, cb.length); i++) {
      final x = ca[i];
      final y = cb[i];
      final xn = int.tryParse(x);
      final yn = int.tryParse(y);
      final c = (xn != null && yn != null)
          ? xn.compareTo(yn)
          : x.toLowerCase().compareTo(y.toLowerCase());
      if (c != 0) return c;
    }
    return ca.length.compareTo(cb.length);
  }

  /// mode: az | za | natural | length | numeric
  static String sortLines(
    String s, {
    String mode = 'az',
    bool caseSensitive = false,
    bool unique = false,
  }) {
    var ls = lines(s);
    String key(String l) => caseSensitive ? l : l.toLowerCase();
    switch (mode) {
      case 'za':
        ls.sort((a, b) => key(b).compareTo(key(a)));
      case 'natural':
        ls.sort(
          (a, b) => _naturalCompare(
            caseSensitive ? a : a.toLowerCase(),
            caseSensitive ? b : b.toLowerCase(),
          ),
        );
      case 'length':
        ls.sort((a, b) {
          final c = a.length.compareTo(b.length);
          return c != 0 ? c : key(a).compareTo(key(b));
        });
      case 'numeric':
        double numOf(String l) =>
            double.tryParse(
              RegExp(r'-?\d+(?:\.\d+)?').firstMatch(l)?[0] ?? '',
            ) ??
            double.infinity;
        ls.sort((a, b) {
          final c = numOf(a).compareTo(numOf(b));
          return c != 0 ? c : key(a).compareTo(key(b));
        });
      default:
        ls.sort((a, b) => key(a).compareTo(key(b)));
    }
    if (unique) ls = _dedupe(ls, true);
    return ls.join('\n');
  }

  static String removeDuplicateLines(
    String s, {
    bool caseInsensitive = false,
    bool trimCompare = true,
  }) {
    final seen = <String>{};
    final out = <String>[];
    for (final l in lines(s)) {
      var k = trimCompare ? l.trim() : l;
      if (caseInsensitive) k = k.toLowerCase();
      if (seen.add(k)) out.add(l);
    }
    return out.join('\n');
  }

  static String removeEmptyLines(String s, {bool whitespaceOnly = true}) =>
      lines(s)
          .where((l) => whitespaceOnly ? l.trim().isNotEmpty : l.isNotEmpty)
          .join('\n');

  static String removeExtraSpaces(
    String s, {
    bool trimLines = true,
    bool collapseBlankLines = true,
  }) {
    var r = s.replaceAll('\t', ' ');
    r = r
        .split('\n')
        .map((l) {
          var x = l.replaceAll(RegExp(r' {2,}'), ' ');
          if (trimLines) x = x.trim();
          return x;
        })
        .join('\n');
    if (collapseBlankLines) r = r.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return r;
  }

  /// mode: order | chars | both
  static String reverseLines(String s, {String mode = 'order'}) {
    var ls = lines(s);
    if (mode == 'chars' || mode == 'both') {
      ls = ls
          .map((l) => String.fromCharCodes(l.runes.toList().reversed))
          .toList();
    }
    if (mode == 'order' || mode == 'both') ls = ls.reversed.toList();
    return ls.join('\n');
  }

  static String shuffleLines(String s, {int? seed}) {
    final ls = lines(s);
    ls.shuffle(seed == null ? Random.secure() : Random(seed));
    return ls.join('\n');
  }

  static String addLineNumbers(
    String s, {
    int start = 1,
    String separator = '. ',
    bool skipEmpty = false,
  }) {
    final ls = lines(s);
    final width = '${start + ls.length - 1}'.length;
    var n = start;
    return ls
        .map((l) {
          if (skipEmpty && l.trim().isEmpty) return l;
          return '${(n++).toString().padLeft(width)}$separator$l';
        })
        .join('\n');
  }

  static String removeLineNumbers(String s) => lines(s)
      .map(
        (l) => l.replaceFirst(
          RegExp(r'^\s*(?:\d+\s*[.)\]:|-]\s*|\[\d+\]\s*|#\d+\s+)'),
          '',
        ),
      )
      .join('\n');

  /// mode: both | leading | trailing
  static String trimWhitespace(String s, {String mode = 'both'}) {
    final out = lines(s)
        .map(
          (l) => switch (mode) {
            'leading' => l.replaceFirst(RegExp(r'^\s+'), ''),
            'trailing' => l.replaceFirst(RegExp(r'\s+$'), ''),
            _ => l.trim(),
          },
        )
        .toList();
    if (mode == 'both') {
      while (out.isNotEmpty && out.first.isEmpty) {
        out.removeAt(0);
      }
      while (out.isNotEmpty && out.last.isEmpty) {
        out.removeLast();
      }
    }
    return out.join('\n');
  }

  static String smartToStraight(String s) => s
      .replaceAll(RegExp(r'[‘’‚‛]'), "'")
      .replaceAll(RegExp(r'[“”„]'), '"')
      .replaceAll('…', '...')
      .replaceAll('—', '--')
      .replaceAll('–', '-')
      .replaceAll('\u00A0', ' ');

  static String straightToSmart(String s) {
    var r = s;
    r = r.replaceAllMapped(RegExp(r'(^|[\s(\[{])"'), (m) => '${m[1]}“');
    r = r.replaceAll('"', '”');
    r = r.replaceAllMapped(RegExp(r"(^|[\s(\[{])'"), (m) => '${m[1]}‘');
    r = r.replaceAll("'", '’');
    r = r.replaceAll('...', '…');
    r = r.replaceAll('--', '—');
    return r;
  }

  // ---------------- find & replace / cleaner / redactor ----------------

  static TextResult findReplace(
    String s, {
    required String find,
    required String replace,
    bool regex = false,
    bool caseSensitive = true,
    bool wholeWord = false,
  }) {
    if (find.isEmpty) {
      return TextResult(s, note: tr('أدخل نص البحث', 'Enter text to find'));
    }
    try {
      var pattern = regex ? find : RegExp.escape(find);
      if (wholeWord) pattern = r'\b(?:' + pattern + r')\b';
      final re = RegExp(pattern, caseSensitive: caseSensitive);
      final count = re.allMatches(s).length;
      final out = s.replaceAllMapped(re, (m) {
        if (!regex) return replace;
        // Expand $1..$9, $& and $$ in the replacement.
        return replace.replaceAllMapped(RegExp(r'\$(\$|&|\d)'), (g) {
          final t = g[1]!;
          if (t == r'$') return r'$';
          if (t == '&') return m[0]!;
          final idx = int.parse(t);
          return idx <= m.groupCount ? (m[idx] ?? '') : g[0]!;
        });
      });
      return TextResult(
        out,
        note: '${tr('الاستبدالات', 'Replacements')}: $count',
      );
    } on FormatException catch (e) {
      return TextResult.failure(
        '${tr('تعبير نمطي غير صالح', 'Invalid regular expression')}: ${e.message}',
      );
    }
  }

  /// Mask emails, phone numbers, card-like numbers and long digit runs.
  static String redact(String s) {
    var r = s.replaceAllMapped(
      RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}'),
      (m) {
        final email = m[0]!;
        final at = email.indexOf('@');
        final local = email.substring(0, at);
        final keep = local.isEmpty ? '' : local[0];
        return '$keep***@${email.substring(at + 1)}';
      },
    );
    // Card-like: 13-19 digits possibly grouped with spaces/dashes.
    r = r.replaceAllMapped(RegExp(r'\b(?:\d[ \-]?){12,18}\d\b'), (m) {
      final digits = m[0]!.replaceAll(RegExp(r'\D'), '');
      if (digits.length < 13 || digits.length > 19) return m[0]!;
      return '•••• •••• •••• ${digits.substring(digits.length - 4)}';
    });
    r = r.replaceAllMapped(RegExp(r'\+?\d[\d\s().\-]{6,}\d'), (m) {
      final digits = m[0]!.replaceAll(RegExp(r'\D'), '');
      if (digits.length < 7 || digits.length > 15) return m[0]!;
      return '••• ••• ${digits.substring(digits.length - 3)}';
    });
    return r;
  }

  static String cleanText(
    String s, {
    bool trim = true,
    bool collapseSpaces = true,
    bool removeEmpty = false,
    bool dedupe = false,
    bool sort = false,
    bool stripHtml = false,
    bool straightQuotes = false,
    bool redactSensitive = false,
  }) {
    var r = s.replaceAll('\r\n', '\n');
    // Always drop invisible junk: zero-width chars and BOM.
    r = r.replaceAll(RegExp(r'[\u200B\uFEFF]'), '');
    if (stripHtml) r = stripHtmlTags(r);
    if (straightQuotes) r = smartToStraight(r);
    if (redactSensitive) r = redact(r);
    if (collapseSpaces) r = removeExtraSpaces(r, trimLines: trim);
    if (trim) r = trimWhitespace(r);
    if (removeEmpty) r = removeEmptyLines(r);
    if (dedupe) r = removeDuplicateLines(r);
    if (sort) r = sortLines(r);
    return r;
  }

  // ---------------- HTML entities / stripping ----------------

  static const _entities = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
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
    'euro': '€',
    'pound': '£',
    'yen': '¥',
    'cent': '¢',
    'sect': '§',
    'para': '¶',
    'middot': '·',
    'bull': '•',
    'dagger': '†',
    'permil': '‰',
    'prime': '′',
    'Prime': '″',
    'larr': '←',
    'uarr': '↑',
    'rarr': '→',
    'darr': '↓',
    'harr': '↔',
    'minus': '−',
    'infin': '∞',
    'ne': '≠',
    'le': '≤',
    'ge': '≥',
    'asymp': '≈',
    'alpha': 'α',
    'beta': 'β',
    'gamma': 'γ',
    'delta': 'δ',
    'pi': 'π',
    'omega': 'ω',
    'check': '✓',
    'cross': '✗',
    'star': '★',
    'heart': '♥',
  };

  static String decodeEntities(String s) {
    var r = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final n = int.tryParse(m[1]!);
      return n == null ? m[0]! : String.fromCharCode(n);
    });
    r = r.replaceAllMapped(RegExp(r'&#[xX]([0-9a-fA-F]+);'), (m) {
      final n = int.tryParse(m[1]!, radix: 16);
      return n == null ? m[0]! : String.fromCharCode(n);
    });
    r = r.replaceAllMapped(
      RegExp(r'&([A-Za-z]+);'),
      (m) => _entities[m[1]] ?? m[0]!,
    );
    return r;
  }

  static String escapeHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String stripHtmlTags(String html) {
    var r = html
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(
          RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<li[^>]*>', caseSensitive: false), '\n• ')
        .replaceAll(
          RegExp(
            r'</(p|div|h[1-6]|li|tr|blockquote|section|article|header|footer)>',
            caseSensitive: false,
          ),
          '\n',
        )
        .replaceAll(RegExp(r'<[^>]+>'), '');
    r = decodeEntities(r);
    r = r
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .replaceAll(RegExp(r'\n\n(?=•)'), '\n')
        .replaceAllMapped(RegExp(r'(•[^\n]*)\n\n'), (m) => '${m[1]}\n')
        .trim();
    return r;
  }

  // ---------------- diff (LCS) ----------------

  /// LCS edit script as (tag, item) pairs: tag is ' ', '-' or '+'.
  static List<(String, String)> _lcsDiff(
    List<String> a,
    List<String> b,
    String Function(String) key,
  ) {
    final n = a.length;
    final m = b.length;
    // DP table of LCS lengths; capped by callers for very large inputs.
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        dp[i][j] = key(a[i]) == key(b[j])
            ? dp[i + 1][j + 1] + 1
            : max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    final out = <(String, String)>[];
    var i = 0;
    var j = 0;
    while (i < n && j < m) {
      if (key(a[i]) == key(b[j])) {
        out.add((' ', a[i]));
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        out.add(('-', a[i]));
        i++;
      } else {
        out.add(('+', b[j]));
        j++;
      }
    }
    while (i < n) {
      out.add(('-', a[i++]));
    }
    while (j < m) {
      out.add(('+', b[j++]));
    }
    return out;
  }

  /// mode: lines | words | chars
  static TextResult diff(
    String a,
    String b, {
    String mode = 'lines',
    bool ignoreCase = false,
    bool ignoreWhitespace = false,
  }) {
    String key(String s) {
      var k = s;
      if (ignoreWhitespace) k = k.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (ignoreCase) k = k.toLowerCase();
      return k;
    }

    if (mode == 'words' || mode == 'chars') {
      List<String> tokenize(String s) => mode == 'words'
          ? RegExp(r'\s+|\S+').allMatches(s).map((m) => m[0]!).toList()
          : s.runes.map(String.fromCharCode).toList();
      final ta = tokenize(a);
      final tb = tokenize(b);
      if (ta.length * tb.length > 4000000) {
        return TextResult.failure(
          tr(
            'النص كبير جدًا لمقارنة الكلمات/الأحرف — جرّب وضع الأسطر',
            'Too large for word/character diff — try line mode',
          ),
        );
      }
      final script = _lcsDiff(ta, tb, key);
      final buf = StringBuffer();
      var added = 0;
      var removed = 0;
      for (final (tag, item) in script) {
        if (tag == ' ') {
          buf.write(item);
        } else if (tag == '-') {
          removed++;
          buf.write('[-$item-]');
        } else {
          added++;
          buf.write('{+$item+}');
        }
      }
      return TextResult(
        buf.toString(),
        note:
            '${tr('أُضيف', 'Added')}: $added · ${tr('حُذف', 'Removed')}: $removed',
      );
    }

    final la = lines(a);
    final lb = lines(b);
    if (la.length * lb.length > 9000000) {
      return TextResult.failure(
        tr(
          'النص كبير جدًا للمقارنة (أكثر من ~3000 سطر في كل جانب)',
          'Too large to diff (over ~3,000 lines per side)',
        ),
      );
    }
    final script = _lcsDiff(la, lb, key);
    final added = script.where((e) => e.$1 == '+').length;
    final removed = script.where((e) => e.$1 == '-').length;
    final unchanged = script.where((e) => e.$1 == ' ').length;
    final buf = StringBuffer()
      ..writeln('--- ${tr('الأصلي', 'Original')}')
      ..writeln('+++ ${tr('الجديد', 'Changed')}');
    for (final (tag, item) in script) {
      buf.writeln(tag == ' ' ? '  $item' : '$tag $item');
    }
    return TextResult(
      buf.toString().trimRight(),
      note:
          '+$added ${tr('سطر', 'lines')} · −$removed · = $unchanged ${tr('دون تغيير', 'unchanged')}',
    );
  }

  // ---------------- placeholder text ----------------

  static const _loremWords = [
    'lorem',
    'ipsum',
    'dolor',
    'sit',
    'amet',
    'consectetur',
    'adipiscing',
    'elit',
    'sed',
    'do',
    'eiusmod',
    'tempor',
    'incididunt',
    'ut',
    'labore',
    'et',
    'dolore',
    'magna',
    'aliqua',
    'enim',
    'ad',
    'minim',
    'veniam',
    'quis',
    'nostrud',
    'exercitation',
    'ullamco',
    'laboris',
    'nisi',
    'aliquip',
    'ex',
    'ea',
    'commodo',
    'consequat',
    'duis',
    'aute',
    'irure',
    'in',
    'reprehenderit',
    'voluptate',
    'velit',
    'esse',
    'cillum',
    'fugiat',
    'nulla',
    'pariatur',
    'excepteur',
    'sint',
    'occaecat',
    'cupidatat',
    'non',
    'proident',
    'sunt',
    'culpa',
    'qui',
    'officia',
    'deserunt',
    'mollit',
    'anim',
    'id',
    'est',
    'laborum',
  ];

  static String lorem({
    int paragraphs = 3,
    int sentencesPerParagraph = 4,
    int? seed,
  }) {
    final rnd = seed == null ? Random() : Random(seed);
    String sentence() {
      final n = 5 + rnd.nextInt(10);
      final words = List.generate(
        n,
        (_) => _loremWords[rnd.nextInt(_loremWords.length)],
      );
      words[0] = _cap(words[0]);
      return '${words.join(' ')}.';
    }

    return List.generate(
      paragraphs,
      (_) => List.generate(sentencesPerParagraph, (_) => sentence()).join(' '),
    ).join('\n\n');
  }

  // ---------------- text encryption (AES-256-GCM) ----------------

  static const _cryptoPrefix = 'TBX1:';
  static const cryptoIterations = 120000;

  static Uint8List _deriveKey(String password, Uint8List salt, int iterations) {
    final derivator = pc.PBKDF2KeyDerivator(pc.HMac(pc.SHA256Digest(), 64))
      ..init(pc.Pbkdf2Parameters(salt, iterations, 32));
    return derivator.process(Uint8List.fromList(utf8.encode(password)));
  }

  /// Encrypt with AES-256-GCM; key from PBKDF2-HMAC-SHA256 (120k rounds).
  /// Output: `TBX1:` + base64(salt ‖ iv ‖ ciphertext+tag).
  static String encryptText(
    String plain,
    String password, {
    Uint8List? salt,
    Uint8List? iv,
    int iterations = cryptoIterations,
  }) {
    final rnd = Random.secure();
    final s =
        salt ?? Uint8List.fromList(List.generate(16, (_) => rnd.nextInt(256)));
    final v =
        iv ?? Uint8List.fromList(List.generate(12, (_) => rnd.nextInt(256)));
    final key = _deriveKey(password, s, iterations);
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(
        true,
        pc.AEADParameters(pc.KeyParameter(key), 128, v, Uint8List(0)),
      );
    final ct = cipher.process(Uint8List.fromList(utf8.encode(plain)));
    return '$_cryptoPrefix${base64.encode([...s, ...v, ...ct])}';
  }

  static String decryptText(
    String encoded,
    String password, {
    int iterations = cryptoIterations,
  }) {
    final body = encoded.trim();
    if (!body.startsWith(_cryptoPrefix)) {
      throw const FormatException('Not a TBX1 encrypted text');
    }
    final raw = base64.decode(body.substring(_cryptoPrefix.length).trim());
    if (raw.length < 16 + 12 + 16) {
      throw const FormatException('Encrypted text is too short');
    }
    final salt = Uint8List.fromList(raw.sublist(0, 16));
    final iv = Uint8List.fromList(raw.sublist(16, 28));
    final ct = Uint8List.fromList(raw.sublist(28));
    final key = _deriveKey(password, salt, iterations);
    final cipher = pc.GCMBlockCipher(pc.AESEngine())
      ..init(
        false,
        pc.AEADParameters(pc.KeyParameter(key), 128, iv, Uint8List(0)),
      );
    // Throws InvalidCipherTextException on a wrong password / tampering.
    return utf8.decode(cipher.process(ct));
  }

  // ---------------- Markdown ----------------

  /// GitHub-style heading anchor.
  static String githubAnchor(String heading) {
    var h = heading
        .replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1')
        .replaceAll(RegExp(r'[*_`~]'), '')
        .trim()
        .toLowerCase();
    h = h.replaceAll(RegExp(r'[^\p{L}\p{N} _\-]', unicode: true), '');
    return h.replaceAll(' ', '-');
  }

  static List<({int level, String text, String anchor})> headings(String md) {
    final out = <({int level, String text, String anchor})>[];
    final seen = <String, int>{};
    var inFence = false;
    final ls = lines(md);
    for (var i = 0; i < ls.length; i++) {
      final line = ls[i];
      if (line.trim().startsWith('```') || line.trim().startsWith('~~~')) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;
      final atx = RegExp(r'^(#{1,6})\s+(.*?)\s*#*\s*$').firstMatch(line);
      String? text;
      var level = 0;
      if (atx != null) {
        level = atx[1]!.length;
        text = atx[2]!;
      } else if (i + 1 < ls.length &&
          line.trim().isNotEmpty &&
          RegExp(r'^(=+|-+)\s*$').hasMatch(ls[i + 1])) {
        level = ls[i + 1].trim().startsWith('=') ? 1 : 2;
        text = line.trim();
        i++;
      }
      if (text == null) continue;
      var anchor = githubAnchor(text);
      final dup = seen[anchor] ?? 0;
      seen[anchor] = dup + 1;
      if (dup > 0) anchor = '$anchor-$dup';
      out.add((level: level, text: text, anchor: anchor));
    }
    return out;
  }

  static String markdownToc(
    String md, {
    int maxDepth = 3,
    bool numbered = false,
  }) {
    final hs = headings(md).where((h) => h.level <= maxDepth).toList();
    if (hs.isEmpty) return '';
    final minLevel = hs.map((h) => h.level).reduce(min);
    final counters = <int, int>{};
    final out = <String>[];
    for (final h in hs) {
      final depth = h.level - minLevel;
      final label = h.text
          .replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1')
          .replaceAll(RegExp(r'[*_`~]'), '');
      var prefix = '- ';
      if (numbered) {
        counters[depth] = (counters[depth] ?? 0) + 1;
        counters.removeWhere((k, v) => k > depth);
        prefix =
            '${List.generate(depth + 1, (i) => counters[i] ?? 1).join('.')}. ';
      }
      out.add('${'  ' * depth}$prefix[$label](#${h.anchor})');
    }
    return out.join('\n');
  }

  static bool _safeUrl(String url) {
    final u = url.trim().toLowerCase();
    return u.startsWith('http://') ||
        u.startsWith('https://') ||
        u.startsWith('mailto:') ||
        u.startsWith('#') ||
        u.startsWith('/') ||
        u.startsWith('./') ||
        u.startsWith('../') ||
        !u.contains(':');
  }

  static String _mdInline(String s) {
    final codeSpans = <String>[];
    var r = s.replaceAllMapped(RegExp(r'`([^`]+)`'), (m) {
      codeSpans.add('<code>${escapeHtml(m[1]!)}</code>');
      return '\u0001${codeSpans.length - 1}\u0002';
    });
    r = escapeHtml(r);
    r = r.replaceAllMapped(
      RegExp(r'!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;([^&]*)&quot;)?\)'),
      (m) => _safeUrl(m[2]!)
          ? '<img src="${m[2]}" alt="${m[1]}"${m[3] != null ? ' title="${m[3]}"' : ''}>'
          : m[1]!,
    );
    r = r.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\(([^)\s]+)(?:\s+&quot;([^&]*)&quot;)?\)'),
      (m) => _safeUrl(m[2]!)
          ? '<a href="${m[2]}"${m[3] != null ? ' title="${m[3]}"' : ''}>${m[1]}</a>'
          : m[1]!,
    );
    r = r.replaceAllMapped(
      RegExp(r'&lt;(https?://[^&\s]+)&gt;'),
      (m) => '<a href="${m[1]}">${m[1]}</a>',
    );
    r = r.replaceAllMapped(
      RegExp(r'\*\*\*(.+?)\*\*\*'),
      (m) => '<strong><em>${m[1]}</em></strong>',
    );
    r = r.replaceAllMapped(
      RegExp(r'\*\*(.+?)\*\*'),
      (m) => '<strong>${m[1]}</strong>',
    );
    r = r.replaceAllMapped(
      RegExp(r'__(.+?)__'),
      (m) => '<strong>${m[1]}</strong>',
    );
    r = r.replaceAllMapped(
      RegExp(r'(?<!\*)\*([^*\n]+)\*(?!\*)'),
      (m) => '<em>${m[1]}</em>',
    );
    r = r.replaceAllMapped(
      RegExp(r'(?<!\w)_([^_\n]+)_(?!\w)'),
      (m) => '<em>${m[1]}</em>',
    );
    r = r.replaceAllMapped(RegExp(r'~~(.+?)~~'), (m) => '<del>${m[1]}</del>');
    r = r.replaceAllMapped(
      RegExp('\u0001(\\d+)\u0002'),
      (m) => codeSpans[int.parse(m[1]!)],
    );
    return r;
  }

  static List<String> _splitTableRow(String line) {
    var l = line.trim();
    if (l.startsWith('|')) l = l.substring(1);
    if (l.endsWith('|') && !l.endsWith(r'\|')) {
      l = l.substring(0, l.length - 1);
    }
    return l
        .split(RegExp(r'(?<!\\)\|'))
        .map((c) => c.trim().replaceAll(r'\|', '|'))
        .toList();
  }

  /// Markdown -> sanitized HTML. Raw HTML in the source is escaped, unsafe
  /// link schemes (javascript:, data:, …) are dropped.
  static String markdownToHtml(String md) {
    final ls = lines(md.replaceAll('\r\n', '\n'));
    final out = StringBuffer();
    final anchorSeen = <String, int>{};
    var i = 0;
    bool isTableSep(String l) =>
        RegExp(r'^\s*\|?[\s:|-]+\|?\s*$').hasMatch(l) && l.contains('-');

    while (i < ls.length) {
      final line = ls[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        i++;
        continue;
      }
      // Fenced code
      final fence =
          RegExp(r'^```(\S*)\s*$').firstMatch(trimmed) ??
          RegExp(r'^~~~(\S*)\s*$').firstMatch(trimmed);
      if (fence != null) {
        final lang = fence[1]!;
        final buf = StringBuffer();
        i++;
        while (i < ls.length &&
            !ls[i].trim().startsWith('```') &&
            !ls[i].trim().startsWith('~~~')) {
          buf.writeln(ls[i]);
          i++;
        }
        i++; // closing fence (or EOF)
        out.writeln(
          '<pre><code${lang.isEmpty ? '' : ' class="language-${escapeHtml(lang)}"'}>${escapeHtml(buf.toString().trimRight())}\n</code></pre>',
        );
        continue;
      }
      // Heading
      final h = RegExp(r'^(#{1,6})\s+(.*?)\s*#*\s*$').firstMatch(line);
      if (h != null) {
        final level = h[1]!.length;
        var anchor = githubAnchor(h[2]!);
        final dup = anchorSeen[anchor] ?? 0;
        anchorSeen[anchor] = dup + 1;
        if (dup > 0) anchor = '$anchor-$dup';
        out.writeln('<h$level id="$anchor">${_mdInline(h[2]!)}</h$level>');
        i++;
        continue;
      }
      // Horizontal rule
      if (RegExp(r'^(\*\*\*+|---+|___+)\s*$').hasMatch(trimmed)) {
        out.writeln('<hr>');
        i++;
        continue;
      }
      // Table
      if (trimmed.contains('|') && i + 1 < ls.length && isTableSep(ls[i + 1])) {
        final header = _splitTableRow(line);
        final aligns = _splitTableRow(ls[i + 1]).map((c) {
          final t = c.trim();
          if (t.startsWith(':') && t.endsWith(':')) return 'center';
          if (t.endsWith(':')) return 'right';
          if (t.startsWith(':')) return 'left';
          return '';
        }).toList();
        i += 2;
        final rows = <List<String>>[];
        while (i < ls.length && ls[i].trim().contains('|')) {
          rows.add(_splitTableRow(ls[i]));
          i++;
        }
        String cell(String tag, String content, int col) {
          final align = col < aligns.length && aligns[col].isNotEmpty
              ? ' style="text-align:${aligns[col]}"'
              : '';
          return '<$tag$align>${_mdInline(content)}</$tag>';
        }

        out.writeln('<table>');
        out.writeln('<thead><tr>');
        for (var c = 0; c < header.length; c++) {
          out.writeln(cell('th', header[c], c));
        }
        out.writeln('</tr></thead>');
        out.writeln('<tbody>');
        for (final row in rows) {
          out.writeln('<tr>');
          for (var c = 0; c < header.length; c++) {
            out.writeln(cell('td', c < row.length ? row[c] : '', c));
          }
          out.writeln('</tr>');
        }
        out.writeln('</tbody>');
        out.writeln('</table>');
        continue;
      }
      // Blockquote
      if (trimmed.startsWith('>')) {
        final buf = <String>[];
        while (i < ls.length && ls[i].trim().startsWith('>')) {
          buf.add(ls[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
          i++;
        }
        out.writeln('<blockquote>');
        out.write(markdownToHtml(buf.join('\n')));
        out.writeln('</blockquote>');
        continue;
      }
      // Lists (flat with indent-based nesting flattened to one level,
      // task items supported)
      final ulItem = RegExp(r'^(\s*)[-*+]\s+(.*)$');
      final olItem = RegExp(r'^(\s*)\d+[.)]\s+(.*)$');
      if (ulItem.hasMatch(line) || olItem.hasMatch(line)) {
        final ordered = olItem.hasMatch(line) && !ulItem.hasMatch(line);
        out.writeln(ordered ? '<ol>' : '<ul>');
        while (i < ls.length &&
            (ulItem.hasMatch(ls[i]) || olItem.hasMatch(ls[i]))) {
          final m = ulItem.firstMatch(ls[i]) ?? olItem.firstMatch(ls[i])!;
          var content = m[2]!;
          final task = RegExp(r'^\[([ xX])\]\s+(.*)$').firstMatch(content);
          if (task != null) {
            final checked = task[1]!.toLowerCase() == 'x';
            out.writeln(
              '<li><input type="checkbox" disabled${checked ? ' checked' : ''}> ${_mdInline(task[2]!)}</li>',
            );
          } else {
            out.writeln('<li>${_mdInline(content)}</li>');
          }
          i++;
        }
        out.writeln(ordered ? '</ol>' : '</ul>');
        continue;
      }
      // Paragraph: gather until blank line or block start
      final buf = <String>[trimmed];
      i++;
      while (i < ls.length && ls[i].trim().isNotEmpty) {
        final l = ls[i];
        if (RegExp(r'^(#{1,6})\s+').hasMatch(l) ||
            l.trim().startsWith('```') ||
            l.trim().startsWith('>') ||
            ulItem.hasMatch(l) ||
            olItem.hasMatch(l)) {
          break;
        }
        buf.add(l.trim());
        i++;
      }
      out.writeln('<p>${_mdInline(buf.join(' '))}</p>');
    }
    return out.toString().trimRight();
  }

  /// HTML -> Markdown with a small tag-stack parser.
  static String htmlToMarkdown(String html) {
    var src = html
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .replaceAll(
          RegExp(r'<(script|style|head)[\s\S]*?</\1>', caseSensitive: false),
          '',
        );
    final out = StringBuffer();
    final listStack = <String>[]; // 'ul' or 'ol'
    final counters = <int>[];
    var inPre = false;
    var inTable = false;
    var tableRows = <List<String>>[];
    List<String>? currentRow;
    StringBuffer? cellBuf;
    var quoteDepth = 0;
    final linkStack = <String>[];

    void blankLine() {
      final s = out.toString();
      if (s.isNotEmpty && !s.endsWith('\n\n')) {
        out.write(s.endsWith('\n') ? '\n' : '\n\n');
      }
    }

    void write(String text) {
      final cell = cellBuf;
      if (cell != null) {
        cell.write(text);
        return;
      }
      if (quoteDepth > 0 && text.trim().isNotEmpty) {
        final s = out.toString();
        if (s.isEmpty || s.endsWith('\n')) out.write('> ');
      }
      out.write(text);
    }

    final tokenRe = RegExp(
      r'<(/?)([a-zA-Z][a-zA-Z0-9]*)((?:\s[^>]*)?)/?>|([^<]+)',
    );
    for (final m in tokenRe.allMatches(src)) {
      if (m[4] != null) {
        var text = decodeEntities(m[4]!);
        if (!inPre) text = text.replaceAll(RegExp(r'\s+'), ' ');
        if (inPre || text.trim().isNotEmpty || cellBuf != null) write(text);
        continue;
      }
      final closing = m[1] == '/';
      final tag = m[2]!.toLowerCase();
      final attrs = m[3] ?? '';
      String? attr(String name) {
        final am = RegExp(
          '$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
          caseSensitive: false,
        ).firstMatch(attrs);
        return am == null ? null : (am[1] ?? am[2] ?? am[3]);
      }

      switch (tag) {
        case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
          if (!closing) {
            blankLine();
            write('${'#' * int.parse(tag[1])} ');
          } else {
            blankLine();
          }
        case 'p' || 'div' || 'section' || 'article' || 'header' || 'footer':
          blankLine();
        case 'br':
          write('  \n');
        case 'hr':
          blankLine();
          write('---');
          blankLine();
        case 'strong' || 'b':
          write('**');
        case 'em' || 'i':
          write('*');
        case 'del' || 's' || 'strike':
          write('~~');
        case 'code':
          if (!inPre) write('`');
        case 'pre':
          if (!closing) {
            blankLine();
            inPre = true;
            write('```\n');
          } else {
            inPre = false;
            write('\n```');
            blankLine();
          }
        case 'blockquote':
          if (!closing) {
            blankLine();
            quoteDepth++;
          } else {
            quoteDepth = max(0, quoteDepth - 1);
            blankLine();
          }
        case 'ul' || 'ol':
          if (!closing) {
            if (listStack.isEmpty) blankLine();
            listStack.add(tag);
            counters.add(0);
          } else {
            if (listStack.isNotEmpty) {
              listStack.removeLast();
              counters.removeLast();
            }
            if (listStack.isEmpty) blankLine();
          }
        case 'li':
          if (!closing) {
            final indent = '  ' * max(0, listStack.length - 1);
            final s = out.toString();
            if (s.isNotEmpty && !s.endsWith('\n')) out.write('\n');
            if (listStack.isNotEmpty && listStack.last == 'ol') {
              counters[counters.length - 1]++;
              write('$indent${counters.last}. ');
            } else {
              write('$indent- ');
            }
          }
        case 'a':
          if (!closing) {
            linkStack.add(attr('href') ?? '');
            write('[');
          } else {
            final href = linkStack.isEmpty ? '' : linkStack.removeLast();
            write(']($href)');
          }
        case 'img':
          if (!closing) {
            write('![${attr('alt') ?? ''}](${attr('src') ?? ''})');
          }
        case 'table':
          if (!closing) {
            blankLine();
            inTable = true;
            tableRows = [];
          } else {
            inTable = false;
            if (tableRows.isNotEmpty) {
              final cols = tableRows.map((r) => r.length).reduce(max);
              String rowLine(List<String> r) =>
                  '| ${List.generate(cols, (i) => i < r.length ? r[i].trim() : '').join(' | ')} |';
              write(rowLine(tableRows.first));
              write('\n| ${List.filled(cols, '---').join(' | ')} |');
              for (final r in tableRows.skip(1)) {
                write('\n${rowLine(r)}');
              }
              blankLine();
            }
          }
        case 'tr':
          if (inTable) {
            if (!closing) {
              currentRow = [];
            } else if (currentRow != null) {
              tableRows.add(currentRow);
              currentRow = null;
            }
          }
        case 'td' || 'th':
          if (inTable) {
            if (!closing) {
              cellBuf = StringBuffer();
            } else {
              currentRow?.add(cellBuf?.toString() ?? '');
              cellBuf = null;
            }
          }
      }
    }
    var result = out.toString();
    result = result
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'[ \t]+$'), ''))
        .join('\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    // Empty emphasis pairs from whitespace-only nodes.
    result = result.replaceAll('****', '').replaceAll('** **', ' ');
    return result;
  }

  /// Normalise Markdown style: heading spacing, '-' list markers, renumbered
  /// ordered lists, blank lines around blocks, aligned tables, one trailing
  /// newline.
  static String formatMarkdown(String md) {
    final ls = lines(md.replaceAll('\r\n', '\n'));
    final out = <String>[];
    var inFence = false;
    var olCounter = 0;

    void ensureBlank() {
      if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
    }

    for (var i = 0; i < ls.length; i++) {
      var line = ls[i].replaceAll(RegExp(r'[ \t]+$'), '');
      final trimmed = line.trim();
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        ensureBlank();
        out.add(trimmed);
        inFence = !inFence;
        if (!inFence) out.add('');
        continue;
      }
      if (inFence) {
        out.add(ls[i]); // code content untouched
        continue;
      }
      final heading = RegExp(r'^(#{1,6})\s*(.*?)\s*#*\s*$').firstMatch(line);
      if (heading != null && trimmed.startsWith('#')) {
        ensureBlank();
        out.add('${heading[1]} ${heading[2]}');
        out.add('');
        olCounter = 0;
        continue;
      }
      final ul = RegExp(r'^(\s*)[*+]\s+(.*)$').firstMatch(line);
      if (ul != null) {
        out.add('${ul[1]}- ${ul[2]}');
        continue;
      }
      final ol = RegExp(r'^(\s*)\d+[.)]\s+(.*)$').firstMatch(line);
      if (ol != null) {
        olCounter++;
        out.add('${ol[1]}$olCounter. ${ol[2]}');
        continue;
      }
      if (trimmed.isEmpty) {
        olCounter = 0;
        if (out.isNotEmpty && out.last.isNotEmpty) out.add('');
        continue;
      }
      // Table block: re-pad cells to equal column widths.
      if (trimmed.contains('|') &&
          i + 1 < ls.length &&
          RegExp(r'^\s*\|?[\s:|-]+\|?\s*$').hasMatch(ls[i + 1]) &&
          ls[i + 1].contains('-')) {
        ensureBlank();
        final header = _splitTableRow(line);
        final aligns = _splitTableRow(ls[i + 1]);
        final rows = <List<String>>[];
        i += 2;
        while (i < ls.length && ls[i].trim().contains('|')) {
          rows.add(_splitTableRow(ls[i]));
          i++;
        }
        i--;
        final cols = header.length;
        final widths = List.generate(cols, (c) {
          var w = max(3, header[c].length);
          for (final r in rows) {
            if (c < r.length) w = max(w, r[c].length);
          }
          return w;
        });
        String fmtRow(List<String> r) =>
            '| ${List.generate(cols, (c) => (c < r.length ? r[c] : '').padRight(widths[c])).join(' | ')} |';
        out.add(fmtRow(header));
        out.add(
          '| ${List.generate(cols, (c) {
            final a = c < aligns.length ? aligns[c].trim() : '---';
            final left = a.startsWith(':');
            final right = a.endsWith(':');
            final dashes = '-' * (widths[c] - (left ? 1 : 0) - (right ? 1 : 0));
            return '${left ? ':' : ''}$dashes${right ? ':' : ''}';
          }).join(' | ')} |',
        );
        for (final r in rows) {
          out.add(fmtRow(r));
        }
        out.add('');
        continue;
      }
      out.add(line);
    }
    var result = out.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    if (result.isNotEmpty) result += '\n';
    return result;
  }

  /// CSV/TSV -> Markdown table (first row is the header).
  static String csvToMarkdownTable(String csv) {
    final rows = Csv.parse(csv.replaceAll('\t', ','));
    if (rows.isEmpty) return '';
    final cols = rows.map((r) => r.length).reduce(max);
    String esc(String c) => c.replaceAll('|', r'\|').replaceAll('\n', '<br>');
    final widths = List.generate(cols, (c) {
      var w = 3;
      for (final r in rows) {
        if (c < r.length) w = max(w, esc(r[c]).length);
      }
      return w;
    });
    String fmt(List<String> r) =>
        '| ${List.generate(cols, (c) => esc(c < r.length ? r[c] : '').padRight(widths[c])).join(' | ')} |';
    return [
      fmt(rows.first),
      '| ${widths.map((w) => '-' * w).join(' | ')} |',
      for (final r in rows.skip(1)) fmt(r),
    ].join('\n');
  }

  /// Links, images, reference definitions and autolinks in Markdown.
  static List<({String type, String text, String url})> markdownLinks(
    String md,
  ) {
    final out = <({String type, String text, String url})>[];
    final refDefs = <String, String>{};
    var inFence = false;
    for (final line in lines(md)) {
      if (line.trim().startsWith('```')) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;
      final def = RegExp(r'^\s{0,3}\[([^\]]+)\]:\s*(\S+)').firstMatch(line);
      if (def != null) {
        refDefs[def[1]!.toLowerCase()] = def[2]!;
        out.add((type: 'reference', text: def[1]!, url: def[2]!));
      }
    }
    inFence = false;
    for (final line in lines(md)) {
      if (line.trim().startsWith('```')) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;
      // Strip code spans so example links inside them are ignored.
      final clean = line.replaceAll(RegExp(r'`[^`]*`'), '');
      for (final m in RegExp(
        r'(!?)\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)',
      ).allMatches(clean)) {
        out.add((
          type: m[1] == '!' ? 'image' : 'link',
          text: m[2]!,
          url: m[3]!,
        ));
      }
      for (final m in RegExp(
        r'(!?)\[([^\]]+)\]\[([^\]]*)\]',
      ).allMatches(clean)) {
        final label = (m[3]!.isEmpty ? m[2]! : m[3]!).toLowerCase();
        final url = refDefs[label];
        if (url != null) {
          out.add((
            type: m[1] == '!' ? 'image' : 'link',
            text: m[2]!,
            url: url,
          ));
        }
      }
      for (final m in RegExp(r'<(https?://[^>\s]+)>').allMatches(clean)) {
        out.add((type: 'autolink', text: m[1]!, url: m[1]!));
      }
    }
    return out;
  }

  /// Markdown -> plain text (what the preview's copy/save produces).
  static String markdownToPlain(String md) {
    var r = md.replaceAll('\r\n', '\n');
    r = r.replaceAllMapped(
      RegExp(r'^```\w*\n([\s\S]*?)^```', multiLine: true),
      (m) => m[1]!,
    );
    r = r
        .replaceAllMapped(RegExp(r'^#{1,6}\s+', multiLine: true), (_) => '')
        .replaceAll(RegExp(r'^>\s?', multiLine: true), '')
        .replaceAllMapped(
          RegExp(r'^(\s*)[-*+]\s+\[([ xX])\]\s+', multiLine: true),
          (m) => '${m[1]}${m[2]!.toLowerCase() == 'x' ? '☑' : '☐'} ',
        )
        .replaceAllMapped(
          RegExp(r'^(\s*)[-*+]\s+', multiLine: true),
          (m) => '${m[1]}• ',
        )
        .replaceAllMapped(
          RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
          (m) => m[1]!.isEmpty ? '' : '[${m[1]}]',
        )
        .replaceAllMapped(
          RegExp(r'\[([^\]]+)\]\(([^)]*)\)'),
          (m) => m[1] == m[2] ? m[1]! : '${m[1]} (${m[2]})',
        )
        .replaceAll(RegExp(r'(\*\*|__|\*|_|~~|`+)'), '')
        .replaceAll(RegExp(r'^(\*\*\*+|---+|___+)\s*$', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*\|?[\s:|-]+\|?\s*$', multiLine: true), '')
        .replaceAll('|', '  ');
    return r.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  /// Markdown diff: line diff plus a summary of heading/link changes.
  static TextResult markdownDiff(String a, String b) {
    final base = diff(a, b);
    if (base.error != null) return base;
    final headsA = headings(a).map((h) => h.text).toSet();
    final headsB = headings(b).map((h) => h.text).toSet();
    final linksA = markdownLinks(a).map((l) => l.url).toSet();
    final linksB = markdownLinks(b).map((l) => l.url).toSet();
    final summary = <String>[
      '',
      '— ${tr('ملخص', 'Summary')} —',
      '${tr('عناوين أُضيفت', 'Headings added')}: ${headsB.difference(headsA).join(', ').ifEmpty('—')}',
      '${tr('عناوين حُذفت', 'Headings removed')}: ${headsA.difference(headsB).join(', ').ifEmpty('—')}',
      '${tr('روابط أُضيفت', 'Links added')}: ${linksB.difference(linksA).length}',
      '${tr('روابط حُذفت', 'Links removed')}: ${linksA.difference(linksB).length}',
    ];
    return TextResult('${base.output}\n${summary.join('\n')}', note: base.note);
  }
}

extension _IfEmpty on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// Dispatch one tool by id. [mode]/[toggles]/[number]/[second]/[find]/
/// [replace]/[password] carry the screen's options; defaults match the UI.
TextResult runTextTool(
  String id,
  String input, {
  String second = '',
  String mode = '',
  Map<String, bool> toggles = const {},
  int number = 0,
  String find = '',
  String replace = '',
  String password = '',
  int shuffleSeed = 0,
}) {
  bool t(String key, [bool fallback = false]) => toggles[key] ?? fallback;
  TextResult listResult(List<String> items, String nounAr, String nounEn) =>
      TextResult(
        items.join('\n'),
        note: '${tr('وُجد', 'Found')}: ${items.length} ${tr(nounAr, nounEn)}',
      );

  switch (id) {
    case 'camelcase':
      return TextResult(TextX.camelCase(input));
    case 'pascalcase':
      return TextResult(TextX.pascalCase(input));
    case 'snake-case':
      return TextResult(TextX.snakeCase(input));
    case 'constant-case':
      return TextResult(TextX.constantCase(input));
    case 'kebab-case':
      return TextResult(TextX.kebabCase(input));
    case 'dot-case':
      return TextResult(TextX.dotCase(input));
    case 'path-case':
      return TextResult(TextX.pathCase(input));
    case 'lowercase':
      return TextResult(TextX.lowerCase(input));
    case 'uppercase':
      return TextResult(TextX.upperCase(input));
    case 'sentence-case':
      return TextResult(TextX.sentenceCase(input));
    case 'title-case':
      return TextResult(TextX.titleCase(input));
    case 'slug-generator':
      final slug = TextX.slugify(input, maxLength: number);
      return TextResult(
        slug,
        note: slug.isEmpty
            ? tr('لا أحرف قابلة للتحويل', 'Nothing slugifiable in the input')
            : '${slug.length} ${tr('حرف', 'characters')}',
      );
    case 'case-converter':
      final cases = <String, String>{
        'camelCase': TextX.camelCase(input),
        'PascalCase': TextX.pascalCase(input),
        'snake_case': TextX.snakeCase(input),
        'CONSTANT_CASE': TextX.constantCase(input),
        'kebab-case': TextX.kebabCase(input),
        'dot.case': TextX.dotCase(input),
        'path/case': TextX.pathCase(input),
        'Title Case': TextX.titleCase(input),
        'Sentence case': TextX.sentenceCase(input),
        'lowercase': TextX.lowerCase(input),
        'UPPERCASE': TextX.upperCase(input),
        'slug': TextX.slugify(input),
      };
      final fancy = TextX.fancyStyles(input.trim());
      String render(Map<String, String> m) =>
          m.entries.map((e) => '${e.key}: ${e.value}').join('\n');
      return TextResult(switch (mode) {
        'cases' => render(cases),
        'fancy' => render(fancy),
        _ => '${render(cases)}\n\n${render(fancy)}',
      });
    case 'fancy-text-to-plain-text':
      return TextResult(TextX.fancyToPlain(input));
    case 'unicode-character-inspector':
      return TextResult(TextX.unicodeReport(input));
    case 'whitespace-visualizer':
      return TextResult(TextX.whitespaceVisualize(input));
    case 'character-counter':
      return TextResult(TextX.characterReport(input));
    case 'line-counter':
      return TextResult(TextX.lineReport(input));
    case 'paragraph-counter':
      return TextResult(TextX.paragraphReport(input));
    case 'sentence-counter':
      return TextResult(TextX.sentenceReport(input));
    case 'reading-time':
      return TextResult(
        TextX.readingTimeReport(input, wpm: int.tryParse(mode) ?? 200),
      );
    case 'text-analyzer':
      return TextResult(TextX.analyzerReport(input));
    case 'extract-emails':
      return listResult(
        TextX.extractEmails(input, unique: t('unique', true)),
        'بريد',
        'emails',
      );
    case 'extract-urls':
      return listResult(
        TextX.extractUrls(input, unique: t('unique', true)),
        'رابط',
        'URLs',
      );
    case 'extract-phone-numbers':
      return listResult(
        TextX.extractPhones(input, unique: t('unique', true)),
        'رقم',
        'phone numbers',
      );
    case 'extract-numbers':
      final nums = TextX.extractNumbers(input, unique: t('unique'));
      final values = nums
          .map(
            (n) => double.tryParse(n.replaceAll(',', '').replaceAll('%', '')),
          )
          .whereType<double>()
          .toList();
      final stats = values.isEmpty
          ? ''
          : ' · Σ ${values.reduce((a, b) => a + b)} · '
                '${tr('المتوسط', 'avg')} ${(values.reduce((a, b) => a + b) / values.length).toStringAsFixed(2)} · '
                '${tr('الأدنى', 'min')} ${values.reduce(min)} · '
                '${tr('الأعلى', 'max')} ${values.reduce(max)}';
      return TextResult(
        nums.join('\n'),
        note: '${tr('وُجد', 'Found')}: ${nums.length}$stats',
      );
    case 'duplicate-word-finder':
      return TextResult(
        TextX.duplicateWordsReport(input, minCount: number < 2 ? 2 : number),
      );
    case 'repeated-phrase-finder':
      final phrases = TextX.repeatedPhrases(input, n: int.tryParse(mode) ?? 3);
      return TextResult(
        phrases.isEmpty
            ? tr('لا عبارات مكررة', 'No repeated phrases found')
            : phrases.map((e) => '${e.value}×  ${e.key}').join('\n'),
        note: '${tr('وُجد', 'Found')}: ${phrases.length}',
      );
    case 'find-and-replace':
      return TextX.findReplace(
        input,
        find: find,
        replace: replace,
        regex: t('regex'),
        caseSensitive: t('case', true),
        wholeWord: t('whole'),
      );
    case 'sort-lines':
      return TextResult(
        TextX.sortLines(
          input,
          mode: mode.isEmpty ? 'az' : mode,
          caseSensitive: t('case'),
          unique: t('unique'),
        ),
      );
    case 'remove-duplicate-lines':
      final out = TextX.removeDuplicateLines(
        input,
        caseInsensitive: t('ignoreCase'),
        trimCompare: t('trim', true),
      );
      return TextResult(
        out,
        note:
            '${tr('حُذف', 'Removed')}: ${TextX.lines(input).length - TextX.lines(out).length} ${tr('سطر', 'lines')}',
      );
    case 'remove-empty-lines':
      final out = TextX.removeEmptyLines(input, whitespaceOnly: t('ws', true));
      return TextResult(
        out,
        note:
            '${tr('حُذف', 'Removed')}: ${TextX.lines(input).length - TextX.lines(out).length} ${tr('سطر', 'lines')}',
      );
    case 'remove-extra-spaces':
      return TextResult(
        TextX.removeExtraSpaces(
          input,
          trimLines: t('trim', true),
          collapseBlankLines: t('blank', true),
        ),
      );
    case 'reverse-lines':
      return TextResult(
        TextX.reverseLines(input, mode: mode.isEmpty ? 'order' : mode),
      );
    case 'shuffle-lines':
      return TextResult(TextX.shuffleLines(input, seed: shuffleSeed));
    case 'line-numbers':
      return TextResult(
        mode == 'remove'
            ? TextX.removeLineNumbers(input)
            : TextX.addLineNumbers(
                input,
                start: number == 0 ? 1 : number,
                skipEmpty: t('skipEmpty'),
              ),
      );
    case 'trim-whitespace':
      return TextResult(
        TextX.trimWhitespace(input, mode: mode.isEmpty ? 'both' : mode),
      );
    case 'smart-quotes-to-straight':
      return TextResult(
        mode == 'smart'
            ? TextX.straightToSmart(input)
            : TextX.smartToStraight(input),
      );
    case 'strip-html-tags':
      return TextResult(TextX.stripHtmlTags(input));
    case 'text-cleaner':
      if (mode == 'redact') return TextResult(TextX.redact(input));
      if (mode == 'encrypt' || mode == 'decrypt') {
        if (password.isEmpty) {
          return TextResult.failure(tr('أدخل كلمة المرور', 'Enter a password'));
        }
        try {
          return TextResult(
            mode == 'encrypt'
                ? TextX.encryptText(input, password)
                : TextX.decryptText(input, password),
            note: mode == 'encrypt'
                ? tr(
                    'AES-256-GCM · احفظ كلمة المرور، لا يمكن الاسترداد بدونها',
                    'AES-256-GCM · keep the password safe, there is no recovery',
                  )
                : tr('تم فك التشفير', 'Decrypted'),
          );
        } catch (_) {
          return TextResult.failure(
            tr(
              'فشل فك التشفير — كلمة مرور خاطئة أو نص تالف',
              'Decryption failed — wrong password or corrupted text',
            ),
          );
        }
      }
      return TextResult(
        TextX.cleanText(
          input,
          trim: t('trim', true),
          collapseSpaces: t('spaces', true),
          removeEmpty: t('empty'),
          dedupe: t('dedupe'),
          sort: t('sort'),
          stripHtml: t('html'),
          straightQuotes: t('quotes'),
          redactSensitive: t('redact'),
        ),
      );
    case 'text-diff':
      return TextX.diff(
        input,
        second,
        mode: mode.isEmpty ? 'lines' : mode,
        ignoreCase: t('ignoreCase'),
        ignoreWhitespace: t('ignoreWs'),
      );
    case 'markdown-diff':
      return TextX.markdownDiff(input, second);
    case 'markdown-to-html':
      return TextResult(TextX.markdownToHtml(input));
    case 'html-to-markdown':
      return TextResult(TextX.htmlToMarkdown(input));
    case 'markdown-preview':
      return TextResult(
        TextX.markdownToPlain(input),
        note: tr(
          'المعاينة أعلاه · الناتج نص عادي للنسخ/الحفظ',
          'Rendered preview above · output is plain text for copy/save',
        ),
      );
    case 'markdown-formatter':
      return TextResult(
        mode == 'table'
            ? TextX.csvToMarkdownTable(input)
            : TextX.formatMarkdown(input),
        note: mode == 'table'
            ? tr(
                'CSV/TSV ← جدول Markdown (السطر الأول هو الترويسة)',
                'CSV/TSV → Markdown table (first row is the header)',
              )
            : null,
      );
    case 'markdown-toc-generator':
      final toc = TextX.markdownToc(
        input,
        maxDepth: int.tryParse(mode) ?? 3,
        numbered: t('numbered'),
      );
      return TextResult(
        toc,
        note: toc.isEmpty
            ? tr('لا عناوين في النص', 'No headings found')
            : '${TextX.lines(toc).length} ${tr('عنوان', 'headings')}',
      );
    case 'markdown-link-extractor':
      final links = TextX.markdownLinks(input);
      return TextResult(
        links.map((l) => '${l.type}\t${l.text}\t${l.url}').join('\n'),
        note:
            '${tr('وُجد', 'Found')}: ${links.length} · '
            '${links.where((l) => l.type == 'link').length} ${tr('روابط', 'links')} · '
            '${links.where((l) => l.type == 'image').length} ${tr('صور', 'images')}',
      );
    default:
      return TextResult.failure('Unknown tool: $id');
  }
}

// ---------------- screen ----------------

typedef _ModeOpt = (String value, String ar, String en);
typedef _ToggleOpt = (String key, String ar, String en, bool initial);

class _Cfg {
  final List<_ModeOpt> modes;
  final List<_ToggleOpt> toggles;
  const _Cfg({this.modes = const [], this.toggles = const []});
}

_Cfg _cfgFor(String id) => switch (id) {
  'case-converter' => const _Cfg(
    modes: [
      ('all', 'الكل', 'All'),
      ('cases', 'الحالات', 'Cases'),
      ('fancy', 'مزخرف', 'Fancy'),
    ],
  ),
  'sort-lines' => const _Cfg(
    modes: [
      ('az', 'أ←ي', 'A→Z'),
      ('za', 'ي←أ', 'Z→A'),
      ('natural', 'طبيعي', 'Natural'),
      ('length', 'الطول', 'Length'),
      ('numeric', 'رقمي', 'Numeric'),
    ],
    toggles: [
      ('case', 'حساسية حالة الأحرف', 'Case-sensitive', false),
      ('unique', 'إزالة المكرر', 'Remove duplicates', false),
    ],
  ),
  'reverse-lines' => const _Cfg(
    modes: [
      ('order', 'ترتيب الأسطر', 'Line order'),
      ('chars', 'أحرف كل سطر', 'Each line'),
      ('both', 'كلاهما', 'Both'),
    ],
  ),
  'line-numbers' => const _Cfg(
    modes: [('add', 'إضافة', 'Add'), ('remove', 'إزالة', 'Remove')],
    toggles: [('skipEmpty', 'تخطي الأسطر الفارغة', 'Skip empty lines', false)],
  ),
  'trim-whitespace' => const _Cfg(
    modes: [
      ('both', 'الطرفان', 'Both ends'),
      ('leading', 'البداية', 'Leading'),
      ('trailing', 'النهاية', 'Trailing'),
    ],
  ),
  'smart-quotes-to-straight' => const _Cfg(
    modes: [
      ('straight', 'إلى مستقيمة', 'To straight'),
      ('smart', 'إلى ذكية', 'To smart'),
    ],
  ),
  'reading-time' => const _Cfg(
    modes: [
      ('150', '150', '150'),
      ('200', '200', '200'),
      ('250', '250', '250'),
      ('300', '300', '300'),
    ],
  ),
  'repeated-phrase-finder' => const _Cfg(
    modes: [
      ('2', 'كلمتان', '2 words'),
      ('3', '3 كلمات', '3 words'),
      ('4', '4 كلمات', '4 words'),
      ('5', '5 كلمات', '5 words'),
    ],
  ),
  'markdown-toc-generator' => const _Cfg(
    modes: [
      ('2', 'حتى H2', 'To H2'),
      ('3', 'حتى H3', 'To H3'),
      ('4', 'حتى H4', 'To H4'),
      ('6', 'الكل', 'All'),
    ],
    toggles: [('numbered', 'ترقيم', 'Numbered', false)],
  ),
  'markdown-formatter' => const _Cfg(
    modes: [
      ('format', 'تنسيق', 'Format'),
      ('table', 'CSV ← جدول', 'CSV → Table'),
    ],
  ),
  'text-diff' => const _Cfg(
    modes: [
      ('lines', 'أسطر', 'Lines'),
      ('words', 'كلمات', 'Words'),
      ('chars', 'أحرف', 'Chars'),
    ],
    toggles: [
      ('ignoreCase', 'تجاهل حالة الأحرف', 'Ignore case', false),
      ('ignoreWs', 'تجاهل المسافات', 'Ignore whitespace', false),
    ],
  ),
  'text-cleaner' => const _Cfg(
    modes: [
      ('clean', 'تنظيف', 'Clean'),
      ('redact', 'حجب', 'Redact'),
      ('encrypt', 'تشفير', 'Encrypt'),
      ('decrypt', 'فك تشفير', 'Decrypt'),
    ],
    toggles: [
      ('trim', 'قص أطراف الأسطر', 'Trim line ends', true),
      ('spaces', 'طي المسافات الزائدة', 'Collapse extra spaces', true),
      ('empty', 'حذف الأسطر الفارغة', 'Remove empty lines', false),
      ('dedupe', 'حذف الأسطر المكررة', 'Remove duplicate lines', false),
      ('sort', 'فرز الأسطر', 'Sort lines', false),
      ('html', 'إزالة وسوم HTML', 'Strip HTML tags', false),
      ('quotes', 'علامات اقتباس مستقيمة', 'Straight quotes', false),
      (
        'redact',
        'حجب البريد/الهاتف/البطاقات',
        'Redact emails/phones/cards',
        false,
      ),
    ],
  ),
  'find-and-replace' => const _Cfg(
    toggles: [
      ('regex', 'تعبير نمطي (Regex)', 'Regular expression', false),
      ('case', 'حساسية حالة الأحرف', 'Case-sensitive', true),
      ('whole', 'كلمة كاملة فقط', 'Whole word only', false),
    ],
  ),
  'extract-emails' || 'extract-urls' || 'extract-phone-numbers' => const _Cfg(
    toggles: [('unique', 'إزالة المكرر', 'Remove duplicates', true)],
  ),
  'extract-numbers' => const _Cfg(
    toggles: [('unique', 'إزالة المكرر', 'Remove duplicates', false)],
  ),
  'remove-duplicate-lines' => const _Cfg(
    toggles: [
      ('ignoreCase', 'تجاهل حالة الأحرف', 'Ignore case', false),
      ('trim', 'تجاهل مسافات الأطراف', 'Ignore surrounding spaces', true),
    ],
  ),
  'remove-empty-lines' => const _Cfg(
    toggles: [
      (
        'ws',
        'الأسطر ذات المسافات فقط أيضًا',
        'Whitespace-only lines too',
        true,
      ),
    ],
  ),
  'remove-extra-spaces' => const _Cfg(
    toggles: [
      ('trim', 'قص أطراف الأسطر', 'Trim line ends', true),
      ('blank', 'طي الأسطر الفارغة المتتالية', 'Collapse blank lines', true),
    ],
  ),
  _ => const _Cfg(),
};

const _samples = <String, String>{
  'camelcase': 'parse XML document now',
  'pascalcase': 'user profile settings page',
  'snake-case': 'User Profile Settings',
  'constant-case': 'max retry count',
  'kebab-case': 'My Awesome Blog Post',
  'dot-case': 'app config database host',
  'path-case': 'users profile avatar image',
  'lowercase': 'HELLO World From TOOLBOX',
  'uppercase': 'hello world from toolbox',
  'sentence-case': 'hello WORLD. this IS a TEST! are YOU ready?',
  'title-case': 'the lord of the rings: the return of the king',
  'slug-generator': 'أفضل 10 أدوات نصية مجانية لعام 2026!',
  'case-converter': 'hello beautiful world 42',
  'fancy-text-to-plain-text': '𝐇𝐞𝐥𝐥𝐨 ⒲ⓞⓡⓛⓓ ｆｕｌｌｗｉｄｔｈ ①②③',
  'unicode-character-inspector': 'Aé مرحبا 😀\t!',
  'whitespace-visualizer': 'hello  world\twith spaces\nsecond  line',
  'character-counter': 'The quick brown fox jumps over the lazy dog.',
  'line-counter': 'first line\n\nsecond line is longer\nthird\nfirst line',
  'paragraph-counter': 'First paragraph has a few words in it.\n\nSecond paragraph is a bit longer and contains two sentences. Here is the second one.\n\nShort.',
  'sentence-counter': 'Reading is easy when sentences are short. Long and complicated sentences with many subordinate clauses tend to confuse readers and reduce comprehension significantly. Keep it simple!',
  'reading-time': 'Toolbox is a collection of offline tools. Every tool runs on your device, so your text never leaves your phone. That makes it fast, private, and free to use anywhere, even without an internet connection.',
  'text-analyzer': 'This is a great tool and I love it. The results are fast, reliable and easy to understand. However the first version was slow and had a few annoying bugs. #toolbox #text @veyrion_dev',
  'duplicate-word-finder':
      'the the quick brown fox and the lazy dog and the fox',
  'extract-emails': 'Contact ahmed@example.com or support@toolbox.app, cc AHMED@example.com. Invalid: not-an-email@, @nope.com',
  'extract-numbers': 'Price: 1,299.50 EGP, discount 15%, temperature -4.5°, version 2, count 42, ratio 1.5e3',
  'extract-phone-numbers':
      'Call +20 108 025 6019 or (555) 123-4567. Order 12345 shipped in 2026.',
  'extract-urls': 'See https://example.com/path?q=1, and www.toolbox.app/docs. Mirror: (https://mirror.example.org/file.zip).',
  'find-and-replace': 'The cat sat. Another cat slept. Cats everywhere!',
  'html-to-markdown': '<h1>Title</h1><p>Hello <strong>bold</strong> and <a href="https://example.com">a link</a>.</p><ul><li>One</li><li>Two</li></ul>',
  'line-numbers': 'apples\nbananas\ncherries',
  'markdown-diff': '# Guide\n\nInstall the app.\n\n## Usage\n\nOpen a tool.\n\n[Docs](https://example.com)',
  'markdown-formatter': '#Title\n\nSome   text here.   \n\n* first\n+ second\n\n3. third\n7. fourth\n\n| Name | Age |\n|---|---|\n| Ahmed | 21 |\n| Sara | 30 |',
  'markdown-link-extractor': '# Links\n\n[Toolbox](https://example.com) and ![logo](logo.png).\n\n[Ref link][r1] and <https://auto.example.com>.\n\n[r1]: https://ref.example.com',
  'markdown-preview': '# Toolbox\n\nA **fast** and *private* set of `offline` tools.\n\n- No ads\n- No tracking\n- [x] Works offline\n\n> Your text never leaves your phone.\n\n| Tool | Count |\n|---|---|\n| Text | 48 |',
  'markdown-to-html': '# Hello **World**\n\nA [link](https://example.com) and `code`.\n\n- one\n- two\n\n| A | B |\n|---|---:|\n| 1 | 2 |',
  'markdown-toc-generator': '# Guide\n\n## Getting Started\n\n### Install\n\n## Usage\n\n## Getting Started\n\n### Advanced Tips & Tricks!',
  'remove-duplicate-lines': 'apple\nbanana\napple\ncherry\nbanana\napple',
  'remove-empty-lines': 'first\n\n\nsecond\n   \nthird\n',
  'remove-extra-spaces':
      'too    many     spaces  here\n\n\n\nand   blank lines',
  'repeated-phrase-finder': 'the quick brown fox jumps. the quick brown fox runs. the quick brown fox sleeps.',
  'reverse-lines': 'first\nsecond\nthird',
  'shuffle-lines': 'apple\nbanana\ncherry\ndate\nelderberry\nfig',
  'smart-quotes-to-straight': '“Hello,” she said. ‘It’s fine…’ — really–yes.',
  'sort-lines': 'banana\nApple\ncherry10\ncherry2\napricot',
  'strip-html-tags': '<div><h1>Heading</h1><p>First &amp; foremost.</p><ul><li>One</li><li>Two</li></ul><script>alert(1)</script></div>',
  'text-cleaner': '  Hello   “world”  \n\n  Contact me at ahmed@example.com or +20 108 025 6019  \n  Hello   “world”  ',
  'text-diff': 'the quick brown fox\njumps over\nthe lazy dog',
  'trim-whitespace': '   leading spaces\ntrailing spaces   \n   both sides   ',
};

const _secondSamples = <String, String>{
  'text-diff': 'the quick red fox\njumps over\nthe very lazy dog\nextra line',
  'markdown-diff': '# Guide\n\nInstall the app quickly.\n\n## Usage\n\nOpen any tool.\n\n## FAQ\n\n[Help](https://help.example.com)',
};

/// Generic parameterized screen shared by all 48 text tools. Each tool gets
/// its own modes/toggles/extra fields from [_cfgFor] and runs live.
class TextToolScreen extends StatefulWidget {
  final String toolId;
  final String titleAr;
  final String titleEn;
  final PickedInput? input;
  const TextToolScreen({
    super.key,
    required this.toolId,
    required this.titleAr,
    required this.titleEn,
    this.input,
  });

  @override
  State<TextToolScreen> createState() => _TextToolScreenState();
}

class _TextToolScreenState extends State<TextToolScreen> {
  final _input = TextEditingController();
  final _second = TextEditingController();
  final _find = TextEditingController();
  final _replace = TextEditingController();
  final _password = TextEditingController();
  final _number = TextEditingController();
  late final _Cfg _cfg = _cfgFor(widget.toolId);
  late String _mode = _cfg.modes.isEmpty
      ? ''
      : widget.toolId == 'reading-time'
      ? '200'
      : widget.toolId == 'repeated-phrase-finder'
      ? '3'
      : widget.toolId == 'markdown-toc-generator'
      ? '3'
      : _cfg.modes.first.$1;
  late final Map<String, bool> _toggles = {
    for (final t in _cfg.toggles) t.$1: t.$4,
  };
  int _shuffleNonce = Random().nextInt(1 << 30);
  TextResult? _cryptoResult;
  String? _fileName;

  bool get _isCrypto =>
      widget.toolId == 'text-cleaner' &&
      (_mode == 'encrypt' || _mode == 'decrypt');
  bool get _needsSecond =>
      widget.toolId == 'text-diff' || widget.toolId == 'markdown-diff';

  String? get _numberLabel => switch (widget.toolId) {
    'slug-generator' => tr(
      'أقصى طول (0 = بلا حد)',
      'Max length (0 = no limit)',
    ),
    'line-numbers' => tr('رقم البداية', 'Start number'),
    'duplicate-word-finder' => tr('أدنى عدد تكرار', 'Minimum count'),
    'shuffle-lines' => tr('بذرة الخلط (اختياري)', 'Shuffle seed (optional)'),
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    final picked = widget.input;
    if (picked != null) {
      _input.text = utf8.decode(picked.bytes, allowMalformed: true);
      _fileName = picked.name;
    } else {
      _input.text = _samples[widget.toolId] ?? '';
    }
    _second.text = _secondSamples[widget.toolId] ?? '';
    if (widget.toolId == 'find-and-replace') {
      _find.text = 'cat';
      _replace.text = 'dog';
    }
    for (final c in [_input, _second, _find, _replace, _number]) {
      c.addListener(_refresh);
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in [_input, _second, _find, _replace, _password, _number]) {
      c.dispose();
    }
    super.dispose();
  }

  TextResult get _result {
    if (_isCrypto) {
      return _cryptoResult ??
          TextResult(
            '',
            note: tr(
              'أدخل كلمة المرور ثم اضغط تشغيل',
              'Enter a password, then press Run',
            ),
          );
    }
    final seedText = _number.text.trim();
    return runTextTool(
      widget.toolId,
      _input.text,
      second: _second.text,
      mode: _mode,
      toggles: _toggles,
      number: int.tryParse(seedText) ?? 0,
      find: _find.text,
      replace: _replace.text,
      shuffleSeed: (int.tryParse(seedText) ?? 0) + _shuffleNonce,
    );
  }

  String get _saveName => switch (widget.toolId) {
    'markdown-to-html' => 'output.html',
    'html-to-markdown' ||
    'markdown-formatter' ||
    'markdown-toc-generator' => 'output.md',
    _ => '${widget.toolId}.txt',
  };

  String get _saveMime => switch (widget.toolId) {
    'markdown-to-html' => 'text/html',
    'html-to-markdown' ||
    'markdown-formatter' ||
    'markdown-toc-generator' => 'text/markdown',
    _ => 'text/plain',
  };

  Future<void> _openFile() async {
    final picked = await pickOne(
      extensions: const [
        'txt',
        'md',
        'markdown',
        'html',
        'htm',
        'csv',
        'tsv',
        'json',
        'xml',
        'log',
      ],
    );
    if (picked == null || !mounted) return;
    setState(() {
      _input.text = utf8.decode(picked.bytes, allowMalformed: true);
      _fileName = picked.name;
      _cryptoResult = null;
    });
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    if (data?.text == null || data!.text!.isEmpty) {
      snack(context, tr('الحافظة فارغة', 'Clipboard is empty'));
      return;
    }
    setState(() {
      _input.text = data.text!;
      _cryptoResult = null;
    });
  }

  Widget _sp([double h = 14]) => SizedBox(height: h);

  Widget _toggleRow(_ToggleOpt opt) => Glass(
    radius: 14,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(tr(opt.$2, opt.$3), style: const TextStyle(fontSize: 15)),
        ),
        Switch(
          value: _toggles[opt.$1] ?? opt.$4,
          onChanged: (v) => setState(() => _toggles[opt.$1] = v),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final showToggles = widget.toolId != 'text-cleaner' || _mode == 'clean';
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          if (_cfg.modes.isNotEmpty) ...[
            SegControl<String>(
              options: [for (final m in _cfg.modes) (m.$1, tr(m.$2, m.$3))],
              value: _mode,
              onChanged: (v) => setState(() {
                _mode = v;
                _cryptoResult = null;
              }),
            ),
            _sp(),
          ],
          TextField(
            controller: _input,
            maxLines: 8,
            minLines: 3,
            decoration: fieldDeco(
              _needsSecond
                  ? tr('النص الأصلي', 'Original text')
                  : tr('النص', 'Text'),
              hint: _fileName,
            ),
          ),
          if (_needsSecond) ...[
            _sp(10),
            TextField(
              controller: _second,
              maxLines: 8,
              minLines: 3,
              decoration: fieldDeco(tr('النص الجديد', 'Changed text')),
            ),
          ],
          if (widget.toolId == 'find-and-replace') ...[
            _sp(10),
            TextField(
              controller: _find,
              decoration: fieldDeco(tr('بحث عن', 'Find')),
            ),
            _sp(10),
            TextField(
              controller: _replace,
              decoration: fieldDeco(
                tr('استبدال بـ', 'Replace with'),
                hint: tr(
                  r'في Regex: $1 للمجموعات',
                  r'Regex mode: $1 for groups',
                ),
              ),
            ),
          ],
          if (_numberLabel != null &&
              !(widget.toolId == 'line-numbers' && _mode == 'remove')) ...[
            _sp(10),
            TextField(
              controller: _number,
              keyboardType: TextInputType.number,
              decoration: fieldDeco(_numberLabel!),
            ),
          ],
          if (_isCrypto) ...[
            _sp(10),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: fieldDeco(tr('كلمة المرور', 'Password')),
            ),
            _sp(10),
            PrimaryButton(
              label: _mode == 'encrypt'
                  ? tr('تشفير', 'Encrypt')
                  : tr('فك التشفير', 'Decrypt'),
              icon: _mode == 'encrypt' ? Icons.lock : Icons.lock_open,
              onTap: () => setState(() {
                _cryptoResult = runTextTool(
                  widget.toolId,
                  _input.text,
                  mode: _mode,
                  password: _password.text,
                );
              }),
            ),
          ],
          if (widget.toolId == 'shuffle-lines') ...[
            _sp(10),
            PrimaryButton(
              label: tr('خلط من جديد', 'Shuffle again'),
              icon: Icons.shuffle,
              onTap: () =>
                  setState(() => _shuffleNonce = Random().nextInt(1 << 30)),
            ),
          ],
          _sp(10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              GhostButton(
                label: tr('لصق', 'Paste'),
                icon: Icons.content_paste,
                onTap: _paste,
              ),
              GhostButton(
                label: tr('فتح ملف', 'Open file'),
                icon: Icons.folder_open,
                onTap: _openFile,
              ),
              GhostButton(
                label: tr('مثال', 'Sample'),
                icon: Icons.text_snippet,
                onTap: () => setState(() {
                  _input.text = _samples[widget.toolId] ?? '';
                  _second.text = _secondSamples[widget.toolId] ?? '';
                  _cryptoResult = null;
                }),
              ),
              if (widget.toolId == 'text-analyzer' ||
                  widget.toolId == 'reading-time')
                GhostButton(
                  label: 'Lorem ipsum',
                  icon: Icons.auto_awesome,
                  onTap: () => setState(() {
                    _input.text = TextX.lorem(paragraphs: 4);
                  }),
                ),
              GhostButton(
                label: tr('مسح', 'Clear'),
                icon: Icons.clear,
                onTap: () => setState(() {
                  _input.clear();
                  _cryptoResult = null;
                }),
              ),
            ],
          ),
          if (showToggles && _cfg.toggles.isNotEmpty) ...[
            _sp(),
            for (final opt in _cfg.toggles) ...[_toggleRow(opt), _sp(8)],
          ],
          if (widget.toolId == 'markdown-preview') ...[
            _sp(),
            Text(
              tr('المعاينة', 'Preview'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            _sp(8),
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(16),
              child: _MarkdownPreview(markdown: _input.text),
            ),
          ],
          _sp(),
          Text(
            tr('الناتج', 'Output'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          if (result.note != null) ...[
            _sp(4),
            Text(
              result.note!,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).textTheme.bodyMedium?.color
                    ?.withValues(alpha: 0.7),
              ),
            ),
          ],
          _sp(8),
          if (result.error != null)
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, color: Colors.red),
                  const SizedBox(width: 10),
                  Expanded(child: Text(result.error!)),
                ],
              ),
            )
          else
            OutputBox(text: result.output, maxLines: 60),
          _sp(12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              PrimaryButton(
                label: tr('نسخ', 'Copy'),
                icon: Icons.copy,
                onTap: result.output.isEmpty
                    ? null
                    : () => copyText(context, result.output),
              ),
              GhostButton(
                label: tr('مشاركة', 'Share'),
                icon: Icons.share,
                onTap: result.output.isEmpty
                    ? null
                    : () => shareText(result.output),
              ),
              GhostButton(
                label: tr('حفظ ملف', 'Save file'),
                icon: Icons.save_alt,
                onTap: result.output.isEmpty
                    ? null
                    : () => saveBytes(
                        context,
                        Uint8List.fromList(utf8.encode(result.output)),
                        _saveName,
                        mimeType: _saveMime,
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Minimal rendered Markdown preview (headings, emphasis, code, links,
/// lists, task items, quotes, tables, rules).
class _MarkdownPreview extends StatelessWidget {
  final String markdown;
  const _MarkdownPreview({required this.markdown});

  List<TextSpan> _spans(String s, TextStyle base) {
    final spans = <TextSpan>[];
    final re = RegExp(
      r'(\*\*[^*]+\*\*|__[^_]+__|\*[^*\n]+\*|_[^_\n]+_|~~[^~]+~~|`[^`]+`|\[[^\]]+\]\([^)]*\))',
    );
    var last = 0;
    for (final m in re.allMatches(s)) {
      if (m.start > last) {
        spans.add(TextSpan(text: s.substring(last, m.start), style: base));
      }
      final token = m[0]!;
      if (token.startsWith('**') || token.startsWith('__')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: base.copyWith(fontWeight: FontWeight.w700),
          ),
        );
      } else if (token.startsWith('~~')) {
        spans.add(
          TextSpan(
            text: token.substring(2, token.length - 2),
            style: base.copyWith(decoration: TextDecoration.lineThrough),
          ),
        );
      } else if (token.startsWith('`')) {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: base.copyWith(
              fontFamily: 'monospace',
              backgroundColor: kAccent.withValues(alpha: 0.15),
            ),
          ),
        );
      } else if (token.startsWith('[')) {
        final label = RegExp(r'\[([^\]]+)\]').firstMatch(token)![1]!;
        spans.add(
          TextSpan(
            text: label,
            style: base.copyWith(
              color: kAccent,
              decoration: TextDecoration.underline,
            ),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: token.substring(1, token.length - 1),
            style: base.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      }
      last = m.end;
    }
    if (last < s.length) {
      spans.add(TextSpan(text: s.substring(last), style: base));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final base =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle(fontSize: 15);
    final children = <Widget>[];
    final ls = TextX.lines(markdown);
    var i = 0;
    var inFence = false;
    final fenceBuf = <String>[];

    Widget rich(String s, TextStyle style) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: RichText(text: TextSpan(children: _spans(s, style))),
    );

    while (i < ls.length) {
      final line = ls[i];
      final trimmed = line.trim();
      if (trimmed.startsWith('```')) {
        if (inFence) {
          children.add(
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(
                fenceBuf.join('\n'),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
          );
          fenceBuf.clear();
        }
        inFence = !inFence;
        i++;
        continue;
      }
      if (inFence) {
        fenceBuf.add(line);
        i++;
        continue;
      }
      if (trimmed.isEmpty) {
        i++;
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line);
      if (h != null) {
        final size = switch (h[1]!.length) {
          1 => 26.0,
          2 => 22.0,
          3 => 19.0,
          _ => 16.0,
        };
        children.add(
          rich(
            h[2]!,
            base.copyWith(fontSize: size, fontWeight: FontWeight.w800),
          ),
        );
        i++;
        continue;
      }
      if (RegExp(r'^(\*\*\*+|---+|___+)$').hasMatch(trimmed)) {
        children.add(const Divider(height: 20));
        i++;
        continue;
      }
      final task = RegExp(r'^\s*[-*+]\s+\[([ xX])\]\s+(.*)$').firstMatch(line);
      final li = RegExp(r'^\s*[-*+]\s+(.*)$').firstMatch(line);
      final ol = RegExp(r'^\s*(\d+)[.)]\s+(.*)$').firstMatch(line);
      if (task != null || li != null || ol != null) {
        final marker = task != null
            ? (task[1]!.toLowerCase() == 'x' ? '☑' : '☐')
            : ol != null
            ? '${ol[1]}.'
            : '•';
        final content = task?[2] ?? li?[1] ?? ol![2]!;
        children.add(
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$marker  ', style: base),
                Expanded(
                  child: RichText(
                    text: TextSpan(children: _spans(content, base)),
                  ),
                ),
              ],
            ),
          ),
        );
        i++;
        continue;
      }
      if (trimmed.startsWith('>')) {
        children.add(
          Container(
            padding: const EdgeInsets.only(left: 12),
            margin: const EdgeInsets.only(bottom: 8),
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: kAccent, width: 3)),
            ),
            child: RichText(
              text: TextSpan(
                children: _spans(
                  trimmed.replaceFirst(RegExp(r'^>\s?'), ''),
                  base.copyWith(fontStyle: FontStyle.italic),
                ),
              ),
            ),
          ),
        );
        i++;
        continue;
      }
      if (trimmed.startsWith('|')) {
        // Table rows rendered monospaced; separator row skipped.
        if (!RegExp(r'^\|?[\s:|-]+\|?$').hasMatch(trimmed)) {
          children.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: SelectableText(
                trimmed,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
          );
        }
        i++;
        continue;
      }
      children.add(rich(trimmed, base));
      i++;
    }
    if (children.isEmpty) {
      return Text(tr('لا شيء لمعاينته', 'Nothing to preview'));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
