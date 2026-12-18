/// Offline PDF manipulation engine (pure Dart, no Flutter / no dart:io).
///
/// The engine parses indirect objects by scanning (it does not trust xref
/// offsets), follows Catalog -> /Pages -> /Kids, and rebuilds a fresh,
/// valid PDF with renumbered objects, a correct xref table and trailer.
/// Stream bytes are preserved exactly except where an operation explicitly
/// modifies them (compress / stamp / unlock).
///
/// Known limits (honest, by design):
///  * Objects compressed inside object streams (/ObjStm) cannot be read;
///    if the page tree depends on them a [PdfException] with message
///    `object-streams-unsupported` is thrown instead of faking output.
///  * Standard security handler R5/R6 (AES-256) is not supported.
///  * Outlines / named destinations / AcroForm are not carried over a
///    rebuild (catalog /Lang, /PageMode and /Metadata are preserved,
///    except that compress strips /Metadata).
///  * Stamp text uses Helvetica (WinAnsi-ish): characters outside printable
///    ASCII are replaced with '?'.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder, ZLibEncoder;
import 'package:crypto/crypto.dart' show md5;
import 'package:pointycastle/api.dart' show KeyParameter, ParametersWithIV;
import 'package:pointycastle/block/aes.dart' show AESEngine;
import 'package:pointycastle/block/modes/cbc.dart' show CBCBlockCipher;

class PdfInfo {
  final int pageCount;
  final bool encrypted;
  final String? title;
  final String? author;
  const PdfInfo(this.pageCount, this.encrypted, this.title, this.author);
}

class PdfException implements Exception {
  final String message;
  PdfException(this.message);
  @override
  String toString() => 'PdfException: $message';
}

class PdfEngine {
  PdfEngine._();

  /// Page count, encryption flag and Info title/author (null when absent,
  /// or when encrypted — the strings cannot be read without the password).
  static PdfInfo inspect(Uint8List bytes) {
    final doc = _PdfDoc.parse(bytes);
    String? title;
    String? author;
    if (!doc.encrypted) {
      final info = doc.resolveDict(doc.infoValue);
      if (info != null) {
        title = _decodeTextString(doc.resolve(info['Title']));
        author = _decodeTextString(doc.resolve(info['Author']));
      }
    }
    return PdfInfo(doc.pages.length, doc.encrypted, title, author);
  }

  /// Combine the pages of [docs] (in order) into one PDF.
  /// Info metadata and catalog language come from the first document.
  static Uint8List merge(List<Uint8List> docs) {
    if (docs.isEmpty) throw PdfException('merge: no documents given');
    final parsed = [for (final d in docs) _parseChecked(d)];
    final sels = <_Sel>[
      for (final doc in parsed)
        for (final page in doc.pages) _Sel(doc, page),
    ];
    if (sels.isEmpty) throw PdfException('merge: no pages in input');
    return _build(sels, infoDoc: parsed.first, catalogDoc: parsed.first);
  }

  /// Keep only [pages] (0-based), in the order given. Duplicates allowed.
  static Uint8List extractPages(Uint8List bytes, List<int> pages) {
    final doc = _parseChecked(bytes);
    if (pages.isEmpty) throw PdfException('extract: no pages selected');
    final sels = [for (final i in pages) _Sel(doc, _pageAt(doc, i))];
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }

  /// Remove [pages] (0-based). Deleting every page is an error.
  static Uint8List deletePages(Uint8List bytes, Set<int> pages) {
    final doc = _parseChecked(bytes);
    for (final i in pages) {
      _pageAt(doc, i);
    }
    final sels = <_Sel>[
      for (var i = 0; i < doc.pages.length; i++)
        if (!pages.contains(i)) _Sel(doc, doc.pages[i]),
    ];
    if (sels.isEmpty) {
      throw PdfException('delete: cannot delete every page');
    }
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }

  /// Reorder pages; [order] is a list of 0-based page indices (a full
  /// permutation normally, but any non-empty selection is accepted).
  static Uint8List reorderPages(Uint8List bytes, List<int> order) {
    final doc = _parseChecked(bytes);
    if (order.isEmpty) throw PdfException('reorder: empty order');
    final sels = [for (final i in order) _Sel(doc, _pageAt(doc, i))];
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }

  /// Add [degrees] to the /Rotate of [pages] (null = all pages).
  static Uint8List rotatePages(Uint8List bytes, Set<int>? pages, int degrees) {
    final doc = _parseChecked(bytes);
    if (pages != null) {
      for (final i in pages) {
        _pageAt(doc, i);
      }
    }
    final sels = <_Sel>[];
    for (var i = 0; i < doc.pages.length; i++) {
      final page = doc.pages[i];
      if (pages == null || pages.contains(i)) {
        final dict = Map<String, Object?>.of(page.dict);
        final current = _asInt(doc.resolve(dict['Rotate'])) ?? 0;
        dict['Rotate'] = ((current + degrees) % 360 + 360) % 360;
        sels.add(_Sel(doc, page, dict));
      } else {
        sels.add(_Sel(doc, page));
      }
    }
    if (sels.isEmpty) throw PdfException('rotate: document has no pages');
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }

  /// Insert a blank page (same size as the first page, else US Letter)
  /// at the end, or at the beginning when [atEnd] is false.
  static Uint8List addBlankPage(Uint8List bytes, {bool atEnd = true}) {
    final doc = _parseChecked(bytes);
    Object? mediaBox = <Object?>[0, 0, 612, 792];
    if (doc.pages.isNotEmpty && doc.pages.first.dict['MediaBox'] != null) {
      mediaBox = doc.pages.first.dict['MediaBox'];
    }
    final blank = _Page(null, <String, Object?>{
      'Type': const _Name('Page'),
      'MediaBox': mediaBox,
      'Resources': <String, Object?>{},
    });
    final sels = <_Sel>[
      if (!atEnd) _Sel(doc, blank),
      for (final page in doc.pages) _Sel(doc, page),
      if (atEnd) _Sel(doc, blank),
    ];
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }

  /// Set Info /Title and/or /Author. A null argument leaves the existing
  /// value untouched (there is no way to clear a field through this API).
  static Uint8List setMetadata(Uint8List bytes,
      {String? title, String? author}) {
    final doc = _parseChecked(bytes);
    if (doc.pages.isEmpty) throw PdfException('metadata: no pages');
    final sels = [for (final page in doc.pages) _Sel(doc, page)];
    return _build(
      sels,
      infoDoc: doc,
      catalogDoc: doc,
      createInfoIfMissing: title != null || author != null,
      mutateInfo: (info) {
        if (title != null) info['Title'] = _Str(_encodeTextString(title));
        if (author != null) info['Author'] = _Str(_encodeTextString(author));
      },
    );
  }

  /// Draw [text] diagonally across the selected [pages] (null = all) in
  /// gray Helvetica with [opacity]. Characters outside printable ASCII
  /// are replaced with '?' (Helvetica has no glyphs for them here).
  static Uint8List addTextStamp(
    Uint8List bytes,
    String text, {
    Set<int>? pages,
    double fontSize = 28,
    double opacity = 0.35,
  }) {
    final doc = _parseChecked(bytes);
    if (pages != null) {
      for (final i in pages) {
        _pageAt(doc, i);
      }
    }
    if (doc.pages.isEmpty) throw PdfException('stamp: document has no pages');

    final safeText = String.fromCharCodes(
      text.codeUnits.map((c) => (c >= 32 && c <= 126) ? c : 63), // '?'
    );
    final escaped =
        safeText.replaceAll('\\', '\\\\').replaceAll('(', '\\(').replaceAll(')', '\\)');
    final alpha = opacity.clamp(0.0, 1.0).toDouble();

    // Synthetic objects living in the source document's number space; the
    // copier renumbers them like any other reachable object.
    final fontRef = doc.addFake(<String, Object?>{
      'Type': const _Name('Font'),
      'Subtype': const _Name('Type1'),
      'BaseFont': const _Name('Helvetica'),
      'Encoding': const _Name('WinAnsiEncoding'),
    });
    final gsRef = doc.addFake(<String, Object?>{
      'Type': const _Name('ExtGState'),
      'ca': alpha,
      'CA': alpha,
    });

    final sels = <_Sel>[];
    for (var i = 0; i < doc.pages.length; i++) {
      final page = doc.pages[i];
      if (pages != null && !pages.contains(i)) {
        sels.add(_Sel(doc, page));
        continue;
      }
      final dict = Map<String, Object?>.of(page.dict);

      // Clone Resources / Font / ExtGState along the path so shared
      // resource dictionaries of unstamped pages are not mutated.
      final resources = Map<String, Object?>.of(
          doc.resolveDict(dict['Resources']) ?? const {});
      final fonts = Map<String, Object?>.of(
          doc.resolveDict(resources['Font']) ?? const {});
      final gstates = Map<String, Object?>.of(
          doc.resolveDict(resources['ExtGState']) ?? const {});
      var fontName = 'FStamp';
      var n = 1;
      while (fonts.containsKey(fontName)) {
        fontName = 'FStamp${n++}';
      }
      var gsName = 'GSStamp';
      n = 1;
      while (gstates.containsKey(gsName)) {
        gsName = 'GSStamp${n++}';
      }
      fonts[fontName] = fontRef;
      gstates[gsName] = gsRef;
      resources['Font'] = fonts;
      resources['ExtGState'] = gstates;
      dict['Resources'] = resources;

      // Page geometry for centering.
      var x0 = 0.0, y0 = 0.0, x1 = 612.0, y1 = 792.0;
      final box = doc.resolve(dict['MediaBox']);
      if (box is List && box.length >= 4) {
        final nums = [for (final v in box) _asDouble(doc.resolve(v))];
        if (nums.every((v) => v != null)) {
          x0 = nums[0]!;
          y0 = nums[1]!;
          x1 = nums[2]!;
          y1 = nums[3]!;
        }
      }
      final cx = (x0 + x1) / 2;
      final cy = (y0 + y1) / 2;
      const angle = math.pi / 4;
      final cos = math.cos(angle);
      final sin = math.sin(angle);
      // Helvetica average glyph advance is roughly 0.55 em.
      final textWidth = 0.55 * fontSize * safeText.length;
      final startX = cx - (textWidth / 2) * cos + (fontSize * 0.35) * sin;
      final startY = cy - (textWidth / 2) * sin - (fontSize * 0.35) * cos;
      final content = 'q /$gsName gs 0.5 g BT /$fontName '
          '${_fmtNum(fontSize)} Tf '
          '${_fmtNum(cos)} ${_fmtNum(sin)} ${_fmtNum(-sin)} ${_fmtNum(cos)} '
          '${_fmtNum(startX)} ${_fmtNum(startY)} Tm ($escaped) Tj ET Q\n';
      final stampRef = doc.addFake(
        <String, Object?>{},
        stream: Uint8List.fromList(content.codeUnits),
      );
      final existing = dict['Contents'];
      if (existing == null) {
        dict['Contents'] = stampRef;
      } else if (existing is List) {
        dict['Contents'] = <Object?>[...existing, stampRef];
      } else {
        dict['Contents'] = <Object?>[existing, stampRef];
      }
      sels.add(_Sel(doc, page, dict));
    }
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }

  /// Drop unreferenced objects, strip /Metadata, and recompress streams
  /// with zlib level 9 when that is smaller (FlateDecode streams are
  /// decoded first; other filters are left untouched). Returns the new
  /// bytes and the saved fraction (0..1). If nothing is saved, the
  /// original bytes and 0 are returned.
  static (Uint8List, double) compress(Uint8List bytes) {
    final doc = _parseChecked(bytes);
    if (doc.pages.isEmpty) throw PdfException('compress: no pages');
    final sels = [for (final page in doc.pages) _Sel(doc, page)];
    final out = _build(
      sels,
      infoDoc: doc,
      catalogDoc: doc,
      compressStreams: true,
      stripMetadata: true,
    );
    if (out.length >= bytes.length) return (bytes, 0.0);
    return (out, 1.0 - out.length / bytes.length);
  }

  /// Decrypt a Standard-security PDF (V1/V2/V4, R2/R3/R4; RC4 and
  /// AESV2-CBC) with the user or owner [password] and return an
  /// unencrypted PDF. An already-unencrypted input is rebuilt as-is.
  /// Wrong password: PdfException('wrong-password').
  /// R5/R6: PdfException with an 'unsupported-encryption' message.
  static Uint8List unlock(Uint8List bytes, String password) {
    final doc = _PdfDoc.parse(bytes);
    if (doc.pages.isEmpty && !doc.encrypted) {
      throw PdfException('unlock: document has no pages');
    }
    if (doc.encrypted) {
      _decryptDocument(doc, password);
    }
    if (doc.pages.isEmpty) throw PdfException('unlock: document has no pages');
    final sels = [for (final page in doc.pages) _Sel(doc, page)];
    return _build(sels, infoDoc: doc, catalogDoc: doc);
  }
}

// ---------------------------------------------------------------------------
// Small value model
// ---------------------------------------------------------------------------

class _Name {
  final String name;
  const _Name(this.name);
  @override
  String toString() => '/$name';
}

class _Ref {
  final int num;
  final int gen;
  const _Ref(this.num, this.gen);
  String get key => '$num $gen';
  @override
  String toString() => '$num $gen R';
}

/// A PDF string (literal or hex) kept as raw bytes.
class _Str {
  final Uint8List bytes;
  _Str(this.bytes);
}

class _Obj {
  final int num;
  final int gen;
  Object? value;
  Uint8List? stream;
  _Obj(this.num, this.gen, this.value, this.stream);
}

class _Page {
  final _Ref? ref;
  final Map<String, Object?> dict; // inherited entries already merged in
  _Page(this.ref, this.dict);
}

/// One selected page occurrence for a rebuild.
class _Sel {
  final _PdfDoc doc;
  final _Page page;
  final Map<String, Object?> dict;
  _Sel(this.doc, this.page, [Map<String, Object?>? dict])
      : dict = dict ?? page.dict;
}

_PdfDoc _parseChecked(Uint8List bytes) {
  final doc = _PdfDoc.parse(bytes);
  if (doc.encrypted) throw PdfException('encrypted');
  return doc;
}

_Page _pageAt(_PdfDoc doc, int index) {
  if (index < 0 || index >= doc.pages.length) {
    throw PdfException(
        'page-out-of-range: $index (document has ${doc.pages.length} pages)');
  }
  return doc.pages[index];
}

int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is double) return v.round();
  return null;
}

double? _asDouble(Object? v) {
  if (v is num) return v.toDouble();
  return null;
}

// ---------------------------------------------------------------------------
// Parser: scan indirect objects + trailers, ignore xref offsets entirely.
// ---------------------------------------------------------------------------

class _PdfDoc {
  final Uint8List bytes;

  /// latin1 view of [bytes]: char code == byte value, so offsets match.
  final String text;
  final Map<String, _Obj> objects = {};
  final Map<String, Object?> trailer = {};
  bool hasObjStm = false;

  Map<String, Object?> catalog = {};
  List<_Page> pages = [];
  Object? infoValue;
  Object? encryptValue;
  String? encryptRefKey;
  Uint8List? idFirst;
  int _nextFake = 1;

  _PdfDoc(this.bytes) : text = String.fromCharCodes(bytes);

  bool get encrypted => encryptValue != null;

  static _PdfDoc parse(Uint8List bytes) {
    final doc = _PdfDoc(bytes);
    doc._scan();
    doc._loadCatalogAndPages();
    var maxNum = 0;
    for (final o in doc.objects.values) {
      if (o.num > maxNum) maxNum = o.num;
    }
    doc._nextFake = maxNum + 1;
    return doc;
  }

  /// Add a synthetic object (stamp font/content) in source number space.
  _Ref addFake(Map<String, Object?> dict, {Uint8List? stream}) {
    final num = _nextFake++;
    objects['$num 0'] = _Obj(num, 0, dict, stream);
    return _Ref(num, 0);
  }

  Object? resolve(Object? v) {
    var cur = v;
    for (var depth = 0; depth < 32; depth++) {
      if (cur is _Ref) {
        cur = objects[cur.key]?.value;
      } else {
        return cur;
      }
    }
    return null;
  }

  Map<String, Object?>? resolveDict(Object? v) {
    final r = resolve(v);
    return r is Map<String, Object?> ? r : null;
  }

  static final _objRe =
      RegExp(r'(\d+)[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+obj(?=[\x00\t\n\f\r /<>\[\](){}%])');
  static final _trailerRe = RegExp(r'trailer(?=[\x00\t\n\f\r <])');

  void _scan() {
    final head = text.length > 1024 ? text.substring(0, 1024) : text;
    if (!head.contains('%PDF-')) {
      throw PdfException('invalid-pdf: missing %PDF header');
    }
    var pos = 0;
    while (pos < text.length) {
      final objMatch = _findObj(pos);
      final trailerMatch = _trailerRe.firstMatch(text.substring(pos));
      final trailerAt = trailerMatch == null ? -1 : pos + trailerMatch.start;
      if (trailerAt >= 0 && (objMatch == null || trailerAt < objMatch.start)) {
        // trailer << ... >>
        final parser = _ValueParser(text, trailerAt + 'trailer'.length);
        try {
          final value = parser.parseValue();
          if (value is Map<String, Object?>) {
            trailer.addAll(value); // later trailers win, key by key
          }
          pos = parser.pos;
        } catch (_) {
          pos = trailerAt + 'trailer'.length;
        }
        continue;
      }
      if (objMatch == null) break;
      pos = _parseObject(objMatch);
    }
  }

  RegExpMatch? _findObj(int from) {
    var searchFrom = from;
    while (searchFrom < text.length) {
      final m = _objRe.firstMatch(text.substring(searchFrom));
      if (m == null) return null;
      final start = searchFrom + m.start;
      // The header must not be glued to a preceding word/number.
      if (start == 0 || _isWs(text.codeUnitAt(start - 1)) ||
          text[start - 1] == '>') {
        // Re-match against the full text so group offsets are absolute.
        return _objRe.matchAsPrefix(text, start) as RegExpMatch?;
      }
      searchFrom = start + 1;
    }
    return null;
  }

  static bool _isWs(int c) =>
      c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;

  /// Parse one indirect object starting at [match]; return the offset just
  /// past its `endobj` (or best effort past the object).
  int _parseObject(RegExpMatch match) {
    final num = int.parse(match.group(1)!);
    final gen = int.parse(match.group(2)!);
    final parser = _ValueParser(text, match.end);
    Object? value;
    try {
      value = parser.parseValue();
    } catch (_) {
      final end = text.indexOf('endobj', match.end);
      return end < 0 ? text.length : end + 'endobj'.length;
    }
    var pos = parser.pos;
    Uint8List? stream;

    // Skip whitespace/comments, then look for the `stream` keyword.
    pos = _skipWsComments(pos);
    if (value is Map<String, Object?> &&
        text.startsWith('stream', pos) &&
        !text.startsWith('endstream', pos)) {
      var dataStart = pos + 'stream'.length;
      // stream keyword is followed by CRLF or LF (a lone CR is tolerated).
      if (dataStart < text.length && text.codeUnitAt(dataStart) == 13) {
        dataStart++;
        if (dataStart < text.length && text.codeUnitAt(dataStart) == 10) {
          dataStart++;
        }
      } else if (dataStart < text.length && text.codeUnitAt(dataStart) == 10) {
        dataStart++;
      }
      final length = _streamLength(value);
      var dataEnd = -1;
      var afterStream = -1;
      if (length != null && length >= 0 && dataStart + length <= text.length) {
        // Trust /Length only if `endstream` really follows the data.
        var probe = dataStart + length;
        if (probe < text.length && text.codeUnitAt(probe) == 13) probe++;
        if (probe < text.length && text.codeUnitAt(probe) == 10) probe++;
        if (text.startsWith('endstream', probe)) {
          dataEnd = dataStart + length;
          afterStream = probe + 'endstream'.length;
        } else if (text.startsWith('endstream', dataStart + length)) {
          dataEnd = dataStart + length;
          afterStream = dataEnd + 'endstream'.length;
        }
      }
      if (dataEnd < 0) {
        final idx = text.indexOf('endstream', dataStart);
        if (idx < 0) {
          dataEnd = text.length;
          afterStream = text.length;
        } else {
          dataEnd = idx;
          // One EOL before endstream belongs to the framing, not the data.
          if (dataEnd > dataStart && text.codeUnitAt(dataEnd - 1) == 10) {
            dataEnd--;
            if (dataEnd > dataStart && text.codeUnitAt(dataEnd - 1) == 13) {
              dataEnd--;
            }
          } else if (dataEnd > dataStart &&
              text.codeUnitAt(dataEnd - 1) == 13) {
            dataEnd--;
          }
          afterStream = idx + 'endstream'.length;
        }
      }
      stream = Uint8List.fromList(bytes.sublist(dataStart, dataEnd));
      pos = afterStream;
    }

    final endObj = text.indexOf('endobj', pos);
    final nextPos = endObj < 0 ? pos : endObj + 'endobj'.length;

    objects['$num $gen'] = _Obj(num, gen, value, stream);
    if (value is Map<String, Object?>) {
      final type = value['Type'];
      if (type is _Name && type.name == 'ObjStm') hasObjStm = true;
      if (type is _Name && type.name == 'XRef') {
        // An xref stream's dictionary doubles as the trailer.
        for (final k in ['Root', 'Info', 'Encrypt', 'ID', 'Size', 'Prev']) {
          if (value.containsKey(k)) trailer[k] = value[k];
        }
      }
    }
    return nextPos > match.end ? nextPos : match.end;
  }

  int? _streamLength(Map<String, Object?> dict) {
    final v = dict['Length'];
    if (v is int) return v;
    if (v is _Ref) {
      // The length object may already have been scanned.
      final target = objects[v.key]?.value;
      if (target is int) return target;
    }
    return null;
  }

  int _skipWsComments(int pos) {
    var p = pos;
    while (p < text.length) {
      final c = text.codeUnitAt(p);
      if (_isWs(c)) {
        p++;
      } else if (c == 37) {
        // '%' comment to end of line
        while (p < text.length &&
            text.codeUnitAt(p) != 10 &&
            text.codeUnitAt(p) != 13) {
          p++;
        }
      } else {
        break;
      }
    }
    return p;
  }

  void _loadCatalogAndPages() {
    infoValue = trailer['Info'];
    encryptValue = trailer['Encrypt'];
    encryptRefKey = encryptValue is _Ref ? (encryptValue as _Ref).key : null;
    final id = trailer['ID'];
    if (id is List && id.isNotEmpty && id.first is _Str) {
      idFirst = (id.first as _Str).bytes;
    }

    var cat = resolveDict(trailer['Root']);
    if (cat == null) {
      // Fallback: any object declaring /Type /Catalog.
      for (final o in objects.values) {
        final v = o.value;
        if (v is Map<String, Object?>) {
          final t = v['Type'];
          if (t is _Name && t.name == 'Catalog') cat = v;
        }
      }
    }
    if (cat == null) {
      if (hasObjStm) throw PdfException('object-streams-unsupported');
      throw PdfException('invalid-pdf: catalog not found');
    }
    catalog = cat;

    final pagesRoot = cat['Pages'];
    if (pagesRoot == null) {
      if (hasObjStm) throw PdfException('object-streams-unsupported');
      throw PdfException('invalid-pdf: catalog has no /Pages');
    }
    final found = <_Page>[];
    _walkPages(pagesRoot, const {}, const {}, found);
    if (found.isEmpty && hasObjStm) {
      throw PdfException('object-streams-unsupported');
    }
    pages = found;
  }

  static const _inheritable = ['Resources', 'MediaBox', 'CropBox', 'Rotate'];

  void _walkPages(
    Object? node,
    Map<String, Object?> inherited,
    Set<String> path,
    List<_Page> out,
  ) {
    _Ref? ref;
    var cur = node;
    if (cur is _Ref) {
      ref = cur;
      if (path.contains(cur.key)) {
        throw PdfException('invalid-pdf: cycle in page tree');
      }
      cur = objects[cur.key]?.value;
    }
    if (cur is! Map<String, Object?>) {
      if (hasObjStm) throw PdfException('object-streams-unsupported');
      throw PdfException('invalid-pdf: page tree node not found');
    }
    final type = cur['Type'];
    final typeName = type is _Name ? type.name : null;
    final kidsValue = cur['Kids'];
    if (typeName == 'Page' || kidsValue == null) {
      // Ancestor values first, the page's own entries override them.
      out.add(_Page(ref, <String, Object?>{...inherited, ...cur}));
      return;
    }
    final nextInherited = Map<String, Object?>.of(inherited);
    for (final k in _inheritable) {
      if (cur.containsKey(k)) nextInherited[k] = cur[k];
    }
    final kids = resolve(kidsValue);
    if (kids is! List) {
      if (hasObjStm) throw PdfException('object-streams-unsupported');
      throw PdfException('invalid-pdf: /Kids is not an array');
    }
    final nextPath = {...path, if (ref != null) ref.key};
    for (final kid in kids) {
      _walkPages(kid, nextInherited, nextPath, out);
    }
  }
}

/// Recursive-descent parser for one PDF value inside the latin1 text view.
class _ValueParser {
  final String text;
  int pos;
  _ValueParser(this.text, this.pos);

  static bool _isWs(int c) =>
      c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
  static bool _isDelimiter(int c) =>
      _isWs(c) || '/<>()[]{}{}%'.contains(String.fromCharCode(c));

  void skipWs() {
    while (pos < text.length) {
      final c = text.codeUnitAt(pos);
      if (_isWs(c)) {
        pos++;
      } else if (c == 37) {
        while (pos < text.length &&
            text.codeUnitAt(pos) != 10 &&
            text.codeUnitAt(pos) != 13) {
          pos++;
        }
      } else {
        break;
      }
    }
  }

  Object? parseValue() {
    skipWs();
    if (pos >= text.length) throw const FormatException('unexpected EOF');
    final c = text[pos];
    if (c == '<') {
      if (pos + 1 < text.length && text[pos + 1] == '<') return _parseDict();
      return _parseHexString();
    }
    if (c == '[') return _parseArray();
    if (c == '/') return _parseName();
    if (c == '(') return _parseLiteralString();
    if (_isDigit(c) || c == '+' || c == '-' || c == '.') {
      return _parseNumberOrRef();
    }
    // Keyword: true / false / null (anything else is kept as a name-like
    // token so odd files still parse; it serializes back as a name).
    final start = pos;
    while (pos < text.length && !_isDelimiter(text.codeUnitAt(pos))) {
      pos++;
    }
    final word = text.substring(start, pos);
    if (word == 'true') return true;
    if (word == 'false') return false;
    if (word == 'null' || word.isEmpty) return null;
    return _Name(word);
  }

  static bool _isDigit(String c) {
    final u = c.codeUnitAt(0);
    return u >= 48 && u <= 57;
  }

  Map<String, Object?> _parseDict() {
    pos += 2; // <<
    final dict = <String, Object?>{};
    while (true) {
      skipWs();
      if (pos >= text.length) throw const FormatException('unterminated dict');
      if (text.startsWith('>>', pos)) {
        pos += 2;
        return dict;
      }
      if (text[pos] != '/') {
        throw FormatException('dict key must be a name at $pos');
      }
      final key = _parseName().name;
      dict[key] = parseValue();
    }
  }

  List<Object?> _parseArray() {
    pos++; // [
    final list = <Object?>[];
    while (true) {
      skipWs();
      if (pos >= text.length) throw const FormatException('unterminated array');
      if (text[pos] == ']') {
        pos++;
        return list;
      }
      list.add(parseValue());
    }
  }

  _Name _parseName() {
    pos++; // /
    final buf = StringBuffer();
    while (pos < text.length && !_isDelimiter(text.codeUnitAt(pos))) {
      final c = text[pos];
      if (c == '#' && pos + 2 < text.length) {
        final hex = text.substring(pos + 1, pos + 3);
        final v = int.tryParse(hex, radix: 16);
        if (v != null) {
          buf.writeCharCode(v);
          pos += 3;
          continue;
        }
      }
      buf.write(c);
      pos++;
    }
    return _Name(buf.toString());
  }

  _Str _parseHexString() {
    pos++; // <
    final digits = StringBuffer();
    while (pos < text.length && text[pos] != '>') {
      final c = text[pos];
      if (!_isWs(c.codeUnitAt(0))) digits.write(c);
      pos++;
    }
    if (pos < text.length) pos++; // >
    var hex = digits.toString();
    if (hex.length.isOdd) hex = '${hex}0';
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16) ?? 0;
    }
    return _Str(out);
  }

  _Str _parseLiteralString() {
    pos++; // (
    final out = <int>[];
    var depth = 1;
    while (pos < text.length) {
      final c = text.codeUnitAt(pos);
      pos++;
      if (c == 92) {
        // backslash escape
        if (pos >= text.length) break;
        final e = text.codeUnitAt(pos);
        pos++;
        switch (e) {
          case 110:
            out.add(10); // \n
          case 114:
            out.add(13); // \r
          case 116:
            out.add(9); // \t
          case 98:
            out.add(8); // \b
          case 102:
            out.add(12); // \f
          case 40:
          case 41:
          case 92:
            out.add(e);
          case 10:
            break; // line continuation
          case 13:
            if (pos < text.length && text.codeUnitAt(pos) == 10) pos++;
          default:
            if (e >= 48 && e <= 55) {
              // up to 3 octal digits
              var v = e - 48;
              for (var i = 0; i < 2; i++) {
                if (pos < text.length) {
                  final d = text.codeUnitAt(pos);
                  if (d >= 48 && d <= 55) {
                    v = v * 8 + (d - 48);
                    pos++;
                    continue;
                  }
                }
                break;
              }
              out.add(v & 0xFF);
            } else {
              out.add(e);
            }
        }
      } else if (c == 40) {
        depth++;
        out.add(c);
      } else if (c == 41) {
        depth--;
        if (depth == 0) return _Str(Uint8List.fromList(out));
        out.add(c);
      } else if (c == 13) {
        // CR or CRLF inside a literal string normalizes to LF.
        if (pos < text.length && text.codeUnitAt(pos) == 10) pos++;
        out.add(10);
      } else {
        out.add(c);
      }
    }
    throw const FormatException('unterminated string');
  }

  static final _refRe = RegExp(r'(\d+)[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+R(?=[\x00\t\n\f\r /<>\[\](){}%]|$)');
  static final _numRe = RegExp(r'[+-]?(?:\d+\.?\d*|\.\d+)');

  Object? _parseNumberOrRef() {
    final refMatch = _refRe.matchAsPrefix(text, pos);
    if (refMatch != null) {
      pos = refMatch.end;
      return _Ref(int.parse(refMatch.group(1)!), int.parse(refMatch.group(2)!));
    }
    final numMatch = _numRe.matchAsPrefix(text, pos);
    if (numMatch == null) throw FormatException('bad number at $pos');
    final token = numMatch.group(0)!;
    pos = numMatch.end;
    if (token.contains('.')) return double.parse(token);
    return int.parse(token);
  }
}

// ---------------------------------------------------------------------------
// Rebuild: copy reachable objects with renumbering, fresh Catalog/Pages,
// correct xref table + trailer.
// ---------------------------------------------------------------------------

class _OutObj {
  Object? value;
  Uint8List? stream;
  _OutObj(this.value, this.stream);
}

class _Out {
  final Map<int, _OutObj> objects = {};
  int _next = 1;
  int alloc() => _next++;
}

Uint8List _build(
  List<_Sel> sels, {
  _PdfDoc? infoDoc,
  _PdfDoc? catalogDoc,
  bool createInfoIfMissing = false,
  void Function(Map<String, Object?> info)? mutateInfo,
  bool compressStreams = false,
  bool stripMetadata = false,
}) {
  final out = _Out();
  final catalogNum = out.alloc(); // 1
  final pagesNum = out.alloc(); // 2
  final mappers = <_PdfDoc, Map<String, int>>{};
  Map<String, int> mapperFor(_PdfDoc doc) =>
      mappers.putIfAbsent(doc, () => <String, int>{});

  Object? copyValue(_PdfDoc doc, Object? v) {
    if (v is _Ref) {
      final mapper = mapperFor(doc);
      final existing = mapper[v.key];
      if (existing != null) return _Ref(existing, 0);
      final src = doc.objects[v.key];
      if (src == null) {
        if (doc.hasObjStm) throw PdfException('object-streams-unsupported');
        return null; // dangling reference in a broken file
      }
      final srcDict =
          src.value is Map<String, Object?> ? src.value as Map<String, Object?> : null;
      final srcType = srcDict?['Type'];
      if (srcType is _Name && srcType.name == 'Catalog') {
        mapper[v.key] = catalogNum;
        return _Ref(catalogNum, 0);
      }
      if (srcType is _Name && srcType.name == 'Pages') {
        mapper[v.key] = pagesNum;
        return _Ref(pagesNum, 0);
      }
      final newNum = out.alloc();
      mapper[v.key] = newNum;
      out.objects[newNum] = _OutObj(null, null); // placeholder for cycles
      var copied = copyValue(doc, src.value);
      var stream = src.stream;
      if (stream != null && copied is Map<String, Object?>) {
        if (compressStreams) {
          final result = _maybeCompressStream(doc, copied, stream);
          copied = result.$1;
          stream = result.$2;
        }
      }
      out.objects[newNum] = _OutObj(copied, stream);
      return _Ref(newNum, 0);
    }
    if (v is Map<String, Object?>) {
      final type = v['Type'];
      final isPage = type is _Name && type.name == 'Page';
      final copy = <String, Object?>{};
      for (final entry in v.entries) {
        if (stripMetadata && entry.key == 'Metadata') continue;
        if (isPage && entry.key == 'Parent') continue;
        copy[entry.key] = copyValue(doc, entry.value);
      }
      return copy;
    }
    if (v is List) {
      return <Object?>[for (final e in v) copyValue(doc, e)];
    }
    if (v is _Str) return _Str(Uint8List.fromList(v.bytes));
    return v; // num / bool / null / _Name are immutable
  }

  // Allocate page numbers first so cross-page references resolve, then copy
  // each occurrence (duplicates get their own page object, shared content).
  final pageNums = [for (final _ in sels) out.alloc()];
  for (var i = 0; i < sels.length; i++) {
    final ref = sels[i].page.ref;
    if (ref != null) {
      mapperFor(sels[i].doc).putIfAbsent(ref.key, () => pageNums[i]);
    }
  }
  for (var i = 0; i < sels.length; i++) {
    final sel = sels[i];
    final ref = sel.page.ref;
    if (ref != null) mapperFor(sel.doc)[ref.key] = pageNums[i];
    final dict = copyValue(sel.doc, sel.dict) as Map<String, Object?>;
    dict['Type'] = const _Name('Page');
    dict['Parent'] = _Ref(pagesNum, 0);
    out.objects[pageNums[i]] = _OutObj(dict, null);
  }

  // Info dictionary (optional).
  int? infoNum;
  if (infoDoc != null && infoDoc.infoValue != null) {
    final infoVal = infoDoc.infoValue;
    // A missing Info object (e.g. inside an object stream) is not fatal.
    final missing = infoVal is _Ref && !infoDoc.objects.containsKey(infoVal.key);
    if (!missing) {
      final copied = copyValue(infoDoc, infoVal);
      if (copied is _Ref) {
        infoNum = copied.num;
        final obj = out.objects[infoNum];
        if (obj != null && obj.value is Map<String, Object?>) {
          mutateInfo?.call(obj.value as Map<String, Object?>);
        }
      } else if (copied is Map<String, Object?>) {
        infoNum = out.alloc();
        mutateInfo?.call(copied);
        out.objects[infoNum] = _OutObj(copied, null);
      }
    }
  }
  if (infoNum == null && createInfoIfMissing) {
    final info = <String, Object?>{};
    mutateInfo?.call(info);
    infoNum = out.alloc();
    out.objects[infoNum] = _OutObj(info, null);
  }

  // Catalog + Pages.
  final catalog = <String, Object?>{
    'Type': const _Name('Catalog'),
    'Pages': _Ref(pagesNum, 0),
  };
  if (catalogDoc != null) {
    for (final key in ['Lang', 'PageMode']) {
      final v = catalogDoc.catalog[key];
      if (v is _Name || v is _Str) catalog[key] = copyValue(catalogDoc, v);
    }
    if (!stripMetadata) {
      final metadata = catalogDoc.catalog['Metadata'];
      final missing =
          metadata is _Ref && !catalogDoc.objects.containsKey(metadata.key);
      if (metadata != null && !missing) {
        catalog['Metadata'] = copyValue(catalogDoc, metadata);
      }
    }
  }
  out.objects[catalogNum] = _OutObj(catalog, null);
  out.objects[pagesNum] = _OutObj(<String, Object?>{
    'Type': const _Name('Pages'),
    'Kids': <Object?>[for (final n in pageNums) _Ref(n, 0)],
    'Count': pageNums.length,
  }, null);

  return _serialize(out, catalogNum, infoNum);
}

/// Recompress one stream with zlib level 9 when smaller. FlateDecode
/// streams are decoded first; unfiltered streams are compressed directly;
/// any other filter chain is left byte-for-byte untouched.
(Map<String, Object?>, Uint8List) _maybeCompressStream(
  _PdfDoc doc,
  Map<String, Object?> dict,
  Uint8List stream,
) {
  final filters = _filterNames(doc, dict['Filter']);
  Uint8List? raw;
  if (filters.isEmpty) {
    raw = stream;
  } else if (filters.length == 1 &&
      (filters.first == 'FlateDecode' || filters.first == 'Fl')) {
    try {
      raw = const ZLibDecoder().decodeBytes(stream);
    } catch (_) {
      return (dict, stream); // undecodable: keep original bytes
    }
  } else {
    return (dict, stream);
  }
  if (raw.isEmpty) return (dict, stream);
  final compressed = const ZLibEncoder().encodeBytes(raw, level: 9);
  if (compressed.length >= stream.length) return (dict, stream);
  final newDict = Map<String, Object?>.of(dict);
  newDict['Filter'] = const _Name('FlateDecode');
  // /DecodeParms stays: for predictor-encoded data the decoded bytes we
  // recompressed are still predictor-encoded, so the parms remain valid.
  // (Unfiltered streams have no parms to keep.)
  if (filters.isEmpty) {
    newDict.remove('DecodeParms');
    newDict.remove('DP');
  }
  return (newDict, Uint8List.fromList(compressed));
}

List<String> _filterNames(_PdfDoc doc, Object? filterValue) {
  final v = doc.resolve(filterValue);
  if (v is _Name) return [v.name];
  if (v is List) {
    return [
      for (final e in v)
        if (doc.resolve(e) is _Name) (doc.resolve(e) as _Name).name,
    ];
  }
  return const [];
}

// ---------------------------------------------------------------------------
// Serializer
// ---------------------------------------------------------------------------

Uint8List _serialize(_Out out, int catalogNum, int? infoNum) {
  final builder = BytesBuilder();
  void writeAscii(String s) => builder.add(s.codeUnits);

  writeAscii('%PDF-1.7\n');
  builder.add(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]); // binary marker

  final nums = out.objects.keys.toList()..sort();
  final offsets = <int, int>{};
  for (final num in nums) {
    final obj = out.objects[num]!;
    offsets[num] = builder.length;
    writeAscii('$num 0 obj\n');
    final value = obj.value;
    if (obj.stream != null && value is Map<String, Object?>) {
      value['Length'] = obj.stream!.length;
    }
    writeAscii(_serializeValue(value));
    if (obj.stream != null) {
      writeAscii('\nstream\n');
      builder.add(obj.stream!);
      writeAscii('\nendstream');
    }
    writeAscii('\nendobj\n');
  }

  final xrefPos = builder.length;
  final size = (nums.isEmpty ? 0 : nums.last) + 1;
  writeAscii('xref\n0 $size\n');
  writeAscii('0000000000 65535 f \n');
  for (var i = 1; i < size; i++) {
    final offset = offsets[i];
    if (offset == null) {
      writeAscii('0000000000 65535 f \n');
    } else {
      writeAscii('${offset.toString().padLeft(10, '0')} 00000 n \n');
    }
  }
  final trailer = <String, Object?>{
    'Size': size,
    'Root': _Ref(catalogNum, 0),
    if (infoNum != null) 'Info': _Ref(infoNum, 0),
  };
  writeAscii('trailer\n${_serializeValue(trailer)}\n');
  writeAscii('startxref\n$xrefPos\n%%EOF\n');
  return builder.toBytes();
}

String _serializeValue(Object? v) {
  if (v == null) return 'null';
  if (v is bool) return v ? 'true' : 'false';
  if (v is int) return v.toString();
  if (v is double) return _fmtNum(v);
  if (v is _Name) return '/${_escapeName(v.name)}';
  if (v is _Ref) return '${v.num} 0 R';
  if (v is _Str) {
    final hex = StringBuffer('<');
    for (final b in v.bytes) {
      hex.write(b.toRadixString(16).padLeft(2, '0'));
    }
    hex.write('>');
    return hex.toString();
  }
  if (v is List) {
    return '[${v.map(_serializeValue).join(' ')}]';
  }
  if (v is Map<String, Object?>) {
    if (v.isEmpty) return '<< >>';
    final parts = [
      for (final e in v.entries)
        '/${_escapeName(e.key)} ${_serializeValue(e.value)}',
    ];
    return '<< ${parts.join(' ')} >>';
  }
  return 'null';
}

String _escapeName(String name) {
  final buf = StringBuffer();
  for (final c in name.codeUnits) {
    final isRegular = c > 32 &&
        c < 127 &&
        !'/<>()[]{}{}%#'.contains(String.fromCharCode(c));
    if (isRegular) {
      buf.writeCharCode(c);
    } else {
      buf.write('#${(c & 0xFF).toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return buf.toString();
}

String _fmtNum(num v) {
  if (v is int) return v.toString();
  final d = v.toDouble();
  if (d == d.roundToDouble() && d.abs() < 1e15) return d.toInt().toString();
  var s = d.toStringAsFixed(6);
  while (s.contains('.') && s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  return s;
}

// ---------------------------------------------------------------------------
// Info text strings: PDFDocEncoding-ish / UTF-16BE with BOM
// ---------------------------------------------------------------------------

Uint8List _encodeTextString(String s) {
  if (s.codeUnits.every((c) => c < 128)) {
    return Uint8List.fromList(s.codeUnits);
  }
  final out = BytesBuilder();
  out.add(const [0xFE, 0xFF]);
  for (final c in s.codeUnits) {
    out.add([(c >> 8) & 0xFF, c & 0xFF]);
  }
  return out.toBytes();
}

String? _decodeTextString(Object? v) {
  if (v is! _Str) return null;
  final b = v.bytes;
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    final units = <int>[];
    for (var i = 2; i + 1 < b.length; i += 2) {
      units.add((b[i] << 8) | b[i + 1]);
    }
    return String.fromCharCodes(units);
  }
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
    final units = <int>[];
    for (var i = 2; i + 1 < b.length; i += 2) {
      units.add(b[i] | (b[i + 1] << 8));
    }
    return String.fromCharCodes(units);
  }
  try {
    return utf8.decode(b);
  } catch (_) {
    return latin1.decode(b);
  }
}

// ---------------------------------------------------------------------------
// Standard security handler: V1/V2/V4, R2/R3/R4 (RC4 + AESV2-CBC)
// ---------------------------------------------------------------------------

enum _CryptMethod { none, rc4, aes }

const _passwordPadding = <int>[
  0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, //
  0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
  0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80,
  0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
];

Uint8List _md5(List<int> data) =>
    Uint8List.fromList(md5.convert(data).bytes);

Uint8List _rc4(List<int> key, List<int> data) {
  final s = List<int>.generate(256, (i) => i);
  var j = 0;
  for (var i = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 0xFF;
    final tmp = s[i];
    s[i] = s[j];
    s[j] = tmp;
  }
  final out = Uint8List(data.length);
  var a = 0;
  var b = 0;
  for (var n = 0; n < data.length; n++) {
    a = (a + 1) & 0xFF;
    b = (b + s[a]) & 0xFF;
    final tmp = s[a];
    s[a] = s[b];
    s[b] = tmp;
    out[n] = data[n] ^ s[(s[a] + s[b]) & 0xFF];
  }
  return out;
}

Uint8List _padPassword(List<int> password) {
  final out = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    out[i] = i < password.length
        ? password[i] & 0xFF
        : _passwordPadding[i - password.length];
  }
  return out;
}

bool _bytesEqual(List<int> a, List<int> b, [int? length]) {
  final n = length ?? a.length;
  if (a.length < n || b.length < n) return false;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Algorithm 2 (encryption key) from the PDF spec. [paddedPassword] must
/// already be the 32-byte padded password.
Uint8List _computeEncryptionKey({
  required Uint8List paddedPassword,
  required List<int> ownerValue,
  required int permissions,
  required List<int> fileId,
  required int revision,
  required int keyLength,
  required bool encryptMetadata,
}) {
  final data = <int>[
    ...paddedPassword,
    ...ownerValue,
    permissions & 0xFF,
    (permissions >> 8) & 0xFF,
    (permissions >> 16) & 0xFF,
    (permissions >> 24) & 0xFF,
    ...fileId,
    if (revision >= 4 && !encryptMetadata) ...const [0xFF, 0xFF, 0xFF, 0xFF],
  ];
  var digest = _md5(data);
  if (revision >= 3) {
    for (var i = 0; i < 50; i++) {
      digest = _md5(digest.sublist(0, keyLength));
    }
  }
  return Uint8List.fromList(digest.sublist(0, keyLength));
}

/// Algorithm 6 (authenticate user password).
bool _checkUserPassword(
  Uint8List key,
  List<int> userValue,
  List<int> fileId,
  int revision,
) {
  if (revision == 2) {
    return _bytesEqual(_rc4(key, _passwordPadding), userValue, 32);
  }
  var data = _rc4(key, _md5([..._passwordPadding, ...fileId]));
  for (var i = 1; i <= 19; i++) {
    data = _rc4([for (final b in key) b ^ i], data);
  }
  return _bytesEqual(data, userValue, 16);
}

/// Algorithm 7 step (a)-(c): recover the padded user password from /O
/// using the owner password.
Uint8List _recoverUserPassword(
  Uint8List paddedOwnerPassword,
  List<int> ownerValue,
  int revision,
  int keyLength,
) {
  var digest = _md5(paddedOwnerPassword);
  if (revision >= 3) {
    for (var i = 0; i < 50; i++) {
      digest = _md5(digest);
    }
  }
  final ownerKey = digest.sublist(0, keyLength);
  if (revision == 2) {
    return _rc4(ownerKey, ownerValue);
  }
  var data = Uint8List.fromList(ownerValue);
  for (var i = 19; i >= 0; i--) {
    data = _rc4([for (final b in ownerKey) b ^ i], data);
  }
  return data;
}

Uint8List _objectKey(Uint8List fileKey, int num, int gen, bool aes) {
  final data = <int>[
    ...fileKey,
    num & 0xFF,
    (num >> 8) & 0xFF,
    (num >> 16) & 0xFF,
    gen & 0xFF,
    (gen >> 8) & 0xFF,
    if (aes) ...'sAlT'.codeUnits,
  ];
  final digest = _md5(data);
  final length = math.min(fileKey.length + 5, 16);
  return Uint8List.fromList(digest.sublist(0, length));
}

Uint8List _decryptData(
  _CryptMethod method,
  Uint8List fileKey,
  int num,
  int gen,
  Uint8List data,
) {
  if (method == _CryptMethod.none || data.isEmpty) return data;
  if (method == _CryptMethod.rc4) {
    return _rc4(_objectKey(fileKey, num, gen, false), data);
  }
  // AESV2: 16-byte IV prefix, AES-CBC, PKCS#7 padding.
  if (data.length < 32 || (data.length - 16) % 16 != 0) {
    throw PdfException(
        'decryption-failed: invalid AES data length ${data.length}');
  }
  final iv = Uint8List.fromList(data.sublist(0, 16));
  final cipherText = data.sublist(16);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(
      false,
      ParametersWithIV(
          KeyParameter(_objectKey(fileKey, num, gen, true)), iv),
    );
  final plain = Uint8List(cipherText.length);
  for (var offset = 0; offset < cipherText.length; offset += 16) {
    cipher.processBlock(cipherText, offset, plain, offset);
  }
  final pad = plain.last;
  if (pad < 1 || pad > 16 || pad > plain.length) {
    throw PdfException('decryption-failed: bad AES padding');
  }
  for (var i = plain.length - pad; i < plain.length; i++) {
    if (plain[i] != pad) {
      throw PdfException('decryption-failed: bad AES padding');
    }
  }
  return Uint8List.fromList(plain.sublist(0, plain.length - pad));
}

void _decryptDocument(_PdfDoc doc, String password) {
  final enc = doc.resolveDict(doc.encryptValue);
  if (enc == null) {
    throw PdfException('unsupported-encryption: missing /Encrypt dictionary');
  }
  final filter = doc.resolve(enc['Filter']);
  if (filter is _Name && filter.name != 'Standard') {
    throw PdfException(
        'unsupported-encryption: filter /${filter.name} is not /Standard');
  }
  if (enc['SubFilter'] != null) {
    throw PdfException('unsupported-encryption: /SubFilter present');
  }
  final v = _asInt(doc.resolve(enc['V'])) ?? 0;
  final r = _asInt(doc.resolve(enc['R'])) ?? 0;
  if (r >= 5 || v >= 5) {
    throw PdfException(
        'unsupported-encryption: R5/R6 (AES-256) passwords are not supported');
  }
  if (r < 2 || r > 4 || (v != 1 && v != 2 && v != 4)) {
    throw PdfException('unsupported-encryption: V$v R$r is not supported');
  }
  final ownerValue = doc.resolve(enc['O']);
  final userValue = doc.resolve(enc['U']);
  if (ownerValue is! _Str || userValue is! _Str) {
    throw PdfException('unsupported-encryption: missing /O or /U');
  }
  final permissions = _asInt(doc.resolve(enc['P'])) ?? 0;
  final lengthBits = _asInt(doc.resolve(enc['Length'])) ?? 40;
  var keyLength = r == 2 ? 5 : lengthBits ~/ 8;
  if (keyLength < 5) keyLength = 5;
  if (keyLength > 16) keyLength = 16;
  final encryptMetadata = doc.resolve(enc['EncryptMetadata']) != false;
  final fileId = doc.idFirst ?? Uint8List(0);

  // Crypt filter methods (V4) or plain RC4 (V1/V2).
  var strMethod = _CryptMethod.rc4;
  var stmMethod = _CryptMethod.rc4;
  if (v == 4) {
    strMethod = _cryptFilterMethod(doc, enc, 'StrF');
    stmMethod = _cryptFilterMethod(doc, enc, 'StmF');
  }

  final passwordBytes = [for (final c in password.codeUnits) c & 0xFF];
  final padded = _padPassword(passwordBytes);

  Uint8List? fileKey;
  final userKey = _computeEncryptionKey(
    paddedPassword: padded,
    ownerValue: ownerValue.bytes,
    permissions: permissions,
    fileId: fileId,
    revision: r,
    keyLength: keyLength,
    encryptMetadata: encryptMetadata,
  );
  if (_checkUserPassword(userKey, userValue.bytes, fileId, r)) {
    fileKey = userKey;
  } else {
    final recovered = _recoverUserPassword(
        padded, ownerValue.bytes, r, keyLength);
    final ownerDerivedKey = _computeEncryptionKey(
      paddedPassword: _padPassword(recovered),
      ownerValue: ownerValue.bytes,
      permissions: permissions,
      fileId: fileId,
      revision: r,
      keyLength: keyLength,
      encryptMetadata: encryptMetadata,
    );
    if (_checkUserPassword(ownerDerivedKey, userValue.bytes, fileId, r)) {
      fileKey = ownerDerivedKey;
    }
  }
  if (fileKey == null) throw PdfException('wrong-password');

  // Decrypt every string and stream in place, except the /Encrypt dict
  // itself, xref streams, and signature /Contents (never encrypted).
  for (final entry in doc.objects.entries) {
    if (entry.key == doc.encryptRefKey) continue;
    final obj = entry.value;
    final dict =
        obj.value is Map<String, Object?> ? obj.value as Map<String, Object?> : null;
    final type = dict?['Type'];
    if (type is _Name && type.name == 'XRef') continue;
    _decryptStringsInPlace(obj.value, strMethod, fileKey, obj.num, obj.gen);
    if (obj.stream != null) {
      obj.stream =
          _decryptData(stmMethod, fileKey, obj.num, obj.gen, obj.stream!);
    }
  }

  doc.encryptValue = null;
  doc.encryptRefKey = null;
  doc.trailer.remove('Encrypt');
  // Effective page dicts were merged from now-decrypted objects; rebuild.
  doc._loadCatalogAndPages();
}

_CryptMethod _cryptFilterMethod(
    _PdfDoc doc, Map<String, Object?> enc, String key) {
  final nameValue = doc.resolve(enc[key]);
  final name = nameValue is _Name ? nameValue.name : 'Identity';
  if (name == 'Identity') return _CryptMethod.none;
  final cf = doc.resolveDict(enc['CF']);
  final filterDict = cf == null ? null : doc.resolveDict(cf[name]);
  if (filterDict == null) {
    throw PdfException(
        'unsupported-encryption: crypt filter /$name not defined');
  }
  final cfm = doc.resolve(filterDict['CFM']);
  final cfmName = cfm is _Name ? cfm.name : 'None';
  switch (cfmName) {
    case 'None':
      return _CryptMethod.none;
    case 'V2':
      return _CryptMethod.rc4;
    case 'AESV2':
      return _CryptMethod.aes;
    default:
      throw PdfException(
          'unsupported-encryption: crypt filter method /$cfmName');
  }
}

void _decryptStringsInPlace(
  Object? value,
  _CryptMethod method,
  Uint8List fileKey,
  int num,
  int gen,
) {
  if (method == _CryptMethod.none) return;
  if (value is Map<String, Object?>) {
    final type = value['Type'];
    final isSig = type is _Name && type.name == 'Sig';
    for (final key in value.keys.toList()) {
      final entry = value[key];
      if (entry is _Str) {
        if (isSig && key == 'Contents') continue;
        value[key] = _Str(_decryptData(method, fileKey, num, gen, entry.bytes));
      } else {
        _decryptStringsInPlace(entry, method, fileKey, num, gen);
      }
    }
  } else if (value is List) {
    for (var i = 0; i < value.length; i++) {
      final entry = value[i];
      if (entry is _Str) {
        value[i] =
            _Str(_decryptData(method, fileKey, num, gen, entry.bytes));
      } else {
        _decryptStringsInPlace(entry, method, fileKey, num, gen);
      }
    }
  }
}
