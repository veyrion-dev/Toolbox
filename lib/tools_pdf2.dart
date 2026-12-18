/// PDF tools, batches 4-5 (55 tools). Offline, pure on-device.
///
/// Reuses [PdfEngine] for merge/extract/delete/reorder/rotate/stamp/unlock
/// and adds its own parser/rewriter here for page-box transforms, overlays,
/// N-up/booklet imposition (pages wrapped as Form XObjects), text/image/
/// attachment extraction, inspectors, flatten/redact/sign/annotate and
/// Standard-security (R4, AESV2-CBC) encryption via pointycastle.
///
/// Honest limits (also disclosed in each tool's UI):
///  * No PDF renderer is available offline in this app, so "PDF to image"
///    extracts embedded images or renders the extracted text layout; the
///    viewer/presentation/screenshot tools show the text layer, not a
///    pixel rendering of the page.
///  * Text extraction reads Tj/TJ show operators (FlateDecode streams);
///    fonts with custom encodings and no ToUnicode map may extract poorly.
///  * Protect/restrict use AES-128 (R4 AESV2), the strongest scheme the
///    bundled unlocker can verify; AES-256 (R5/R6) is not produced.
///  * Office -> PDF and LaTeX are layout approximations, not full
///    Word/PowerPoint/Excel/TeX rendering.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show md5, sha256;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' hide PdfException;
import 'package:pdf/widgets.dart' as pw;
import 'package:pointycastle/api.dart' show KeyParameter, ParametersWithIV;
import 'package:pointycastle/block/aes.dart' show AESEngine;
import 'package:pointycastle/block/modes/cbc.dart' show CBCBlockCipher;

import 'core.dart';
import 'pdf_engine.dart';
import 'tools_pdf.dart' show pdfErrorText, runPdf, parsePageRanges;

// ===========================================================================
// Mini PDF value model + parser (scan-based, ignores xref offsets)
// ===========================================================================

class _N {
  final String name;
  const _N(this.name);
}

class _R {
  final int num;
  const _R(this.num);
  String get key => '$num 0';
}

class _S {
  final Uint8List bytes;
  _S(this.bytes);
}

class _Obj {
  Object? value;
  Uint8List? stream;
  _Obj(this.value, this.stream);
}

class _Page {
  final _R? ref;
  final Map<String, Object?> dict;
  _Page(this.ref, this.dict);
}

class _Doc {
  final Uint8List bytes;
  final String text;
  final Map<int, _Obj> objects = {};
  final Map<String, Object?> trailer = {};
  bool hasObjStm = false;
  Map<String, Object?> catalog = {};
  List<_Page> pages = [];
  Object? infoValue;
  bool encrypted = false;
  int _nextFake = 1;

  _Doc(this.bytes) : text = String.fromCharCodes(bytes);

  static _Doc parse(Uint8List bytes, {bool allowEncrypted = false}) {
    final d = _Doc(bytes);
    d._scan();
    d._load();
    var mx = 0;
    for (final n in d.objects.keys) {
      if (n > mx) mx = n;
    }
    d._nextFake = mx + 1;
    if (d.encrypted && !allowEncrypted) throw PdfException('encrypted');
    return d;
  }

  _R addFake(Object? value, {Uint8List? stream}) {
    final n = _nextFake++;
    objects[n] = _Obj(value, stream);
    return _R(n);
  }

  Object? resolve(Object? v) {
    var cur = v;
    for (var i = 0; i < 32; i++) {
      if (cur is _R) {
        cur = objects[cur.num]?.value;
      } else {
        return cur;
      }
    }
    return null;
  }

  Map<String, Object?>? dictOf(Object? v) {
    final r = resolve(v);
    return r is Map<String, Object?> ? r : null;
  }

  static final _objRe = RegExp(
    r'(\d+)[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+obj(?=[\x00\t\n\f\r /<>\[\](){}%])',
  );

  void _scan() {
    if (!text.substring(0, math.min(1024, text.length)).contains('%PDF-')) {
      throw PdfException('invalid-pdf: missing %PDF header');
    }
    var pos = 0;
    while (pos < text.length) {
      final tIdx = text.indexOf('trailer', pos);
      RegExpMatch? m;
      var search = pos;
      while (search < text.length) {
        final cand = _objRe.firstMatch(text.substring(search));
        if (cand == null) break;
        final start = search + cand.start;
        if (start == 0 ||
            ' \t\n\r\f'.contains(text[start - 1]) ||
            text[start - 1] == '>') {
          m = _objRe.matchAsPrefix(text, start) as RegExpMatch?;
          break;
        }
        search = start + 1;
      }
      if (tIdx >= 0 && (m == null || tIdx < m.start)) {
        final p = _Parser(text, tIdx + 7);
        try {
          final v = p.value();
          if (v is Map<String, Object?>) trailer.addAll(v);
          pos = p.pos;
        } catch (_) {
          pos = tIdx + 7;
        }
        continue;
      }
      if (m == null) break;
      pos = _parseObject(m);
    }
  }

  int _parseObject(RegExpMatch m) {
    final num = int.parse(m.group(1)!);
    final p = _Parser(text, m.end);
    Object? value;
    try {
      value = p.value();
    } catch (_) {
      final e = text.indexOf('endobj', m.end);
      return e < 0 ? text.length : e + 6;
    }
    var pos = p.pos;
    Uint8List? stream;
    while (pos < text.length && ' \t\n\r\f\x00'.contains(text[pos])) {
      pos++;
    }
    if (value is Map<String, Object?> &&
        text.startsWith('stream', pos) &&
        !text.startsWith('endstream', pos)) {
      var ds = pos + 6;
      if (ds < text.length && text.codeUnitAt(ds) == 13) ds++;
      if (ds < text.length && text.codeUnitAt(ds) == 10) ds++;
      final lenV = value['Length'];
      int? len = lenV is int ? lenV : null;
      if (lenV is _R) {
        final t = objects[lenV.num]?.value;
        if (t is int) len = t;
      }
      var de = -1, after = -1;
      if (len != null && len >= 0 && ds + len <= text.length) {
        var probe = ds + len;
        if (probe < text.length && text.codeUnitAt(probe) == 13) probe++;
        if (probe < text.length && text.codeUnitAt(probe) == 10) probe++;
        if (text.startsWith('endstream', probe)) {
          de = ds + len;
          after = probe + 9;
        }
      }
      if (de < 0) {
        final idx = text.indexOf('endstream', ds);
        if (idx < 0) {
          de = text.length;
          after = text.length;
        } else {
          de = idx;
          if (de > ds && text.codeUnitAt(de - 1) == 10) de--;
          if (de > ds && text.codeUnitAt(de - 1) == 13) de--;
          after = idx + 9;
        }
      }
      stream = Uint8List.fromList(bytes.sublist(ds, de));
      pos = after;
    }
    final eo = text.indexOf('endobj', pos);
    final next = eo < 0 ? pos : eo + 6;
    objects[num] = _Obj(value, stream);
    if (value is Map<String, Object?>) {
      final t = value['Type'];
      if (t is _N && t.name == 'ObjStm') hasObjStm = true;
      if (t is _N && t.name == 'XRef') {
        for (final k in ['Root', 'Info', 'Encrypt', 'ID', 'Size']) {
          if (value.containsKey(k)) trailer[k] = value[k];
        }
      }
    }
    return next > m.end ? next : m.end;
  }

  void _load() {
    infoValue = trailer['Info'];
    encrypted = trailer['Encrypt'] != null;
    var cat = dictOf(trailer['Root']);
    if (cat == null) {
      for (final o in objects.values) {
        final v = o.value;
        if (v is Map<String, Object?> &&
            (v['Type'] as _N?)?.name == 'Catalog') {
          cat = v;
        }
      }
    }
    if (cat == null) {
      throw PdfException(
        hasObjStm ? 'object-streams-unsupported' : 'invalid-pdf: no catalog',
      );
    }
    catalog = cat;
    final root = cat['Pages'];
    if (root == null) throw PdfException('invalid-pdf: no /Pages');
    final found = <_Page>[];
    _walk(root, const {}, <int>{}, found);
    if (found.isEmpty && hasObjStm) {
      throw PdfException('object-streams-unsupported');
    }
    pages = found;
  }

  void _walk(
    Object? node,
    Map<String, Object?> inherited,
    Set<int> path,
    List<_Page> out,
  ) {
    _R? ref;
    var cur = node;
    if (cur is _R) {
      ref = cur;
      if (!path.add(cur.num)) throw PdfException('invalid-pdf: page cycle');
      cur = objects[cur.num]?.value;
    }
    if (cur is! Map<String, Object?>) {
      throw PdfException(
        hasObjStm
            ? 'object-streams-unsupported'
            : 'invalid-pdf: page node missing',
      );
    }
    final kids = cur['Kids'];
    if ((cur['Type'] as _N?)?.name == 'Page' || kids == null) {
      out.add(_Page(ref, {...inherited, ...cur}));
      return;
    }
    final inh = Map<String, Object?>.of(inherited);
    for (final k in ['Resources', 'MediaBox', 'CropBox', 'Rotate']) {
      if (cur.containsKey(k)) inh[k] = cur[k];
    }
    final list = resolve(kids);
    if (list is! List) throw PdfException('invalid-pdf: /Kids not array');
    for (final kid in list) {
      _walk(kid, inh, {...path}, out);
    }
  }
}

class _Parser {
  final String text;
  int pos;
  _Parser(this.text, this.pos);

  static bool _ws(int c) =>
      c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32;
  static bool _delim(int c) =>
      _ws(c) || '/<>()[]{}{}%'.contains(String.fromCharCode(c));

  void skip() {
    while (pos < text.length) {
      final c = text.codeUnitAt(pos);
      if (_ws(c)) {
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

  Object? value() {
    skip();
    if (pos >= text.length) throw const FormatException('eof');
    final c = text[pos];
    if (c == '<') {
      return (pos + 1 < text.length && text[pos + 1] == '<')
          ? _dict()
          : _hexStr();
    }
    if (c == '[') return _array();
    if (c == '/') return _name();
    if (c == '(') return _litStr();
    if ('0123456789+-.'.contains(c)) return _numOrRef();
    final start = pos;
    while (pos < text.length && !_delim(text.codeUnitAt(pos))) {
      pos++;
    }
    final w = text.substring(start, pos);
    if (w == 'true') return true;
    if (w == 'false') return false;
    if (w == 'null' || w.isEmpty) return null;
    return _N(w);
  }

  Map<String, Object?> _dict() {
    pos += 2;
    final d = <String, Object?>{};
    while (true) {
      skip();
      if (pos >= text.length) throw const FormatException('dict');
      if (text.startsWith('>>', pos)) {
        pos += 2;
        return d;
      }
      if (text[pos] != '/') throw const FormatException('dict key');
      d[_name().name] = value();
    }
  }

  List<Object?> _array() {
    pos++;
    final l = <Object?>[];
    while (true) {
      skip();
      if (pos >= text.length) throw const FormatException('array');
      if (text[pos] == ']') {
        pos++;
        return l;
      }
      l.add(value());
    }
  }

  _N _name() {
    pos++;
    final b = StringBuffer();
    while (pos < text.length && !_delim(text.codeUnitAt(pos))) {
      if (text[pos] == '#' && pos + 2 < text.length) {
        final v = int.tryParse(text.substring(pos + 1, pos + 3), radix: 16);
        if (v != null) {
          b.writeCharCode(v);
          pos += 3;
          continue;
        }
      }
      b.write(text[pos]);
      pos++;
    }
    return _N(b.toString());
  }

  _S _hexStr() {
    pos++;
    final b = StringBuffer();
    while (pos < text.length && text[pos] != '>') {
      if (!_ws(text.codeUnitAt(pos))) b.write(text[pos]);
      pos++;
    }
    if (pos < text.length) pos++;
    var hex = b.toString();
    if (hex.length.isOdd) hex = '${hex}0';
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16) ?? 0;
    }
    return _S(out);
  }

  _S _litStr() {
    pos++;
    final out = <int>[];
    var depth = 1;
    while (pos < text.length) {
      final c = text.codeUnitAt(pos++);
      if (c == 92) {
        if (pos >= text.length) break;
        final e = text.codeUnitAt(pos++);
        switch (e) {
          case 110:
            out.add(10);
          case 114:
            out.add(13);
          case 116:
            out.add(9);
          case 98:
            out.add(8);
          case 102:
            out.add(12);
          case 40:
          case 41:
          case 92:
            out.add(e);
          case 10:
            break;
          case 13:
            if (pos < text.length && text.codeUnitAt(pos) == 10) pos++;
          default:
            if (e >= 48 && e <= 55) {
              var v = e - 48;
              for (var i = 0; i < 2; i++) {
                if (pos < text.length) {
                  final dgt = text.codeUnitAt(pos);
                  if (dgt >= 48 && dgt <= 55) {
                    v = v * 8 + dgt - 48;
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
        if (--depth == 0) return _S(Uint8List.fromList(out));
        out.add(c);
      } else if (c == 13) {
        if (pos < text.length && text.codeUnitAt(pos) == 10) pos++;
        out.add(10);
      } else {
        out.add(c);
      }
    }
    throw const FormatException('string');
  }

  static final _refRe = RegExp(
    r'(\d+)[\x00\t\n\f\r ]+(\d+)[\x00\t\n\f\r ]+R(?=[\x00\t\n\f\r /<>\[\](){}%]|$)',
  );
  static final _numRe = RegExp(r'[+-]?(?:\d+\.?\d*|\.\d+)');

  Object? _numOrRef() {
    final rm = _refRe.matchAsPrefix(text, pos);
    if (rm != null) {
      pos = rm.end;
      return _R(int.parse(rm.group(1)!));
    }
    final nm = _numRe.matchAsPrefix(text, pos);
    if (nm == null) throw const FormatException('number');
    final tok = nm.group(0)!;
    pos = nm.end;
    return tok.contains('.') ? double.parse(tok) : int.parse(tok);
  }
}

// ===========================================================================
// Rebuilder
// ===========================================================================

class _OutPage {
  final _Doc doc;
  final Map<String, Object?> dict;
  _OutPage(this.doc, this.dict);
}

String _fmt(num v) {
  final d = v.toDouble();
  if (d == d.roundToDouble() && d.abs() < 1e15) return d.toInt().toString();
  var s = d.toStringAsFixed(4);
  while (s.contains('.') && s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  return s;
}

String _ser(Object? v) {
  if (v == null) return 'null';
  if (v is bool) return v ? 'true' : 'false';
  if (v is int) return '$v';
  if (v is double) return _fmt(v);
  if (v is _N) return '/${v.name}';
  if (v is _R) return '${v.num} 0 R';
  if (v is _S) {
    return '<${v.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}>';
  }
  if (v is List) return '[${v.map(_ser).join(' ')}]';
  if (v is Map<String, Object?>) {
    if (v.isEmpty) return '<< >>';
    return '<< ${v.entries.map((e) => '/${e.key} ${_ser(e.value)}').join(' ')} >>';
  }
  return 'null';
}

Uint8List _serialize(
  Map<int, _Obj> objects,
  int catalogNum, {
  int? infoNum,
  int? encryptNum,
  Uint8List? id,
  String version = '1.7',
}) {
  final b = BytesBuilder();
  void w(String s) => b.add(s.codeUnits);
  w('%PDF-$version\n');
  b.add(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  final nums = objects.keys.toList()..sort();
  final offsets = <int, int>{};
  for (final n in nums) {
    final o = objects[n]!;
    offsets[n] = b.length;
    w('$n 0 obj\n');
    final v = o.value;
    if (o.stream != null && v is Map<String, Object?>) {
      v['Length'] = o.stream!.length;
    }
    w(_ser(v));
    if (o.stream != null) {
      w('\nstream\n');
      b.add(o.stream!);
      w('\nendstream');
    }
    w('\nendobj\n');
  }
  final xref = b.length;
  final size = (nums.isEmpty ? 0 : nums.last) + 1;
  w('xref\n0 $size\n0000000000 65535 f \n');
  for (var i = 1; i < size; i++) {
    final off = offsets[i];
    w(
      off == null
          ? '0000000000 65535 f \n'
          : '${off.toString().padLeft(10, '0')} 00000 n \n',
    );
  }
  final trailer = <String, Object?>{
    'Size': size,
    'Root': _R(catalogNum),
    if (infoNum != null) 'Info': _R(infoNum),
    if (encryptNum != null) 'Encrypt': _R(encryptNum),
    if (id != null) 'ID': [_S(id), _S(id)],
  };
  w('trailer\n${_ser(trailer)}\nstartxref\n$xref\n%%EOF\n');
  return b.toBytes();
}

/// Rebuild a PDF from [pages] (each from its own source doc), copying only
/// reachable objects with renumbering.
Uint8List _build(
  List<_OutPage> pages, {
  _Doc? infoDoc,
  void Function(Map<String, Object?> info)? mutateInfo,
  bool stripInfo = false,
  bool stripCatalogMetadata = false,
  Map<String, Object?>? catalogExtra,
}) {
  if (pages.isEmpty) throw PdfException('no pages selected');
  final out = <int, _Obj>{};
  var next = 1;
  final catalogNum = next++;
  final pagesNum = next++;
  final mappers = <_Doc, Map<int, int>>{};

  Object? copy(_Doc doc, Object? v) {
    if (v is _R) {
      final mapper = mappers.putIfAbsent(doc, () => {});
      final existing = mapper[v.num];
      if (existing != null) return _R(existing);
      final src = doc.objects[v.num];
      if (src == null) {
        if (doc.hasObjStm) throw PdfException('object-streams-unsupported');
        return null;
      }
      final sd = src.value is Map<String, Object?>
          ? src.value as Map<String, Object?>
          : null;
      final st = (sd?['Type'] as _N?)?.name;
      if (st == 'Catalog') {
        mapper[v.num] = catalogNum;
        return _R(catalogNum);
      }
      if (st == 'Pages') {
        mapper[v.num] = pagesNum;
        return _R(pagesNum);
      }
      final n = next++;
      mapper[v.num] = n;
      out[n] = _Obj(null, null);
      out[n] = _Obj(copy(doc, src.value), src.stream);
      return _R(n);
    }
    if (v is Map<String, Object?>) {
      final isPage = (v['Type'] as _N?)?.name == 'Page';
      final c = <String, Object?>{};
      for (final e in v.entries) {
        if (isPage && e.key == 'Parent') continue;
        c[e.key] = copy(doc, e.value);
      }
      return c;
    }
    if (v is List) return [for (final e in v) copy(doc, e)];
    if (v is _S) return _S(Uint8List.fromList(v.bytes));
    return v;
  }

  final pageNums = [for (final _ in pages) next++];
  for (var i = 0; i < pages.length; i++) {
    final dict = copy(pages[i].doc, pages[i].dict) as Map<String, Object?>;
    dict['Type'] = const _N('Page');
    dict['Parent'] = _R(pagesNum);
    out[pageNums[i]] = _Obj(dict, null);
  }

  int? infoNum;
  if (!stripInfo && infoDoc != null && infoDoc.infoValue != null) {
    final iv = infoDoc.infoValue;
    final missing = iv is _R && !infoDoc.objects.containsKey(iv.num);
    if (!missing) {
      final copied = copy(infoDoc, iv);
      if (copied is _R) {
        infoNum = copied.num;
        final o = out[infoNum];
        if (o?.value is Map<String, Object?>) {
          mutateInfo?.call(o!.value as Map<String, Object?>);
        }
      } else if (copied is Map<String, Object?>) {
        mutateInfo?.call(copied);
        infoNum = next++;
        out[infoNum] = _Obj(copied, null);
      }
    }
  }
  if (!stripInfo && infoNum == null && mutateInfo != null) {
    final info = <String, Object?>{};
    mutateInfo(info);
    infoNum = next++;
    out[infoNum] = _Obj(info, null);
  }

  final catalog = <String, Object?>{
    'Type': const _N('Catalog'),
    'Pages': _R(pagesNum),
    ...?catalogExtra,
  };
  final catDoc = pages.first.doc;
  for (final k in ['Lang', 'PageMode']) {
    final v = catDoc.catalog[k];
    if (v is _N || v is _S) catalog[k] = v;
  }
  if (!stripCatalogMetadata) {
    final md = catDoc.catalog['Metadata'];
    if (md != null && !(md is _R && !catDoc.objects.containsKey(md.num))) {
      catalog['Metadata'] = copy(catDoc, md);
    }
  }
  out[catalogNum] = _Obj(catalog, null);
  out[pagesNum] = _Obj({
    'Type': const _N('Pages'),
    'Kids': [for (final n in pageNums) _R(n)],
    'Count': pageNums.length,
  }, null);
  return _serialize(out, catalogNum, infoNum: infoNum);
}

// ===========================================================================
// Page helpers
// ===========================================================================

(double, double, double, double) _box(_Doc doc, Map<String, Object?> dict) {
  final v = doc.resolve(dict['CropBox'] ?? dict['MediaBox']);
  if (v is List && v.length >= 4) {
    final n = [for (final e in v) (doc.resolve(e) as num?)?.toDouble()];
    if (n.every((e) => e != null)) return (n[0]!, n[1]!, n[2]!, n[3]!);
  }
  return (0, 0, 612, 792);
}

List<Object?> _boxList(double x0, double y0, double x1, double y1) => [
  _fmtNum(x0),
  _fmtNum(y0),
  _fmtNum(x1),
  _fmtNum(y1),
];

Object _fmtNum(double v) => v == v.roundToDouble() ? v.toInt() : v;

String _esc(String s) =>
    s.replaceAll('\\', '\\\\').replaceAll('(', '\\(').replaceAll(')', '\\)');

String _ascii(String s) =>
    String.fromCharCodes(s.codeUnits.map((c) => c >= 32 && c <= 126 ? c : 63));

/// Clone a page dict and its Resources path so mutations stay local.
Map<String, Object?> _clonePage(_Doc doc, _Page page) {
  final dict = Map<String, Object?>.of(page.dict);
  dict['Resources'] = Map<String, Object?>.of(
    doc.dictOf(dict['Resources']) ?? const {},
  );
  return dict;
}

Map<String, Object?> _resSub(_Doc doc, Map<String, Object?> dict, String key) {
  final res = dict['Resources'] as Map<String, Object?>;
  final sub = Map<String, Object?>.of(doc.dictOf(res[key]) ?? const {});
  res[key] = sub;
  return sub;
}

String _freeName(Map<String, Object?> m, String base) {
  var name = base;
  var i = 1;
  while (m.containsKey(name)) {
    name = '$base${i++}';
  }
  return name;
}

void _appendContent(_Doc doc, Map<String, Object?> dict, String content) {
  final ref = doc.addFake(
    <String, Object?>{},
    stream: Uint8List.fromList(latin1.encode(content)),
  );
  final existing = dict['Contents'];
  if (existing == null) {
    dict['Contents'] = ref;
  } else if (existing is List) {
    dict['Contents'] = [...existing, ref];
  } else {
    dict['Contents'] = [existing, ref];
  }
}

void _prependContent(_Doc doc, Map<String, Object?> dict, String content) {
  final ref = doc.addFake(
    <String, Object?>{},
    stream: Uint8List.fromList(latin1.encode(content)),
  );
  final existing = dict['Contents'];
  if (existing == null) {
    dict['Contents'] = ref;
  } else if (existing is List) {
    dict['Contents'] = [ref, ...existing];
  } else {
    dict['Contents'] = [ref, existing];
  }
}

/// Add Helvetica font + optional alpha state to a cloned page; returns names.
(String, String) _stampResources(
  _Doc doc,
  Map<String, Object?> dict,
  double opacity, {
  bool oblique = false,
}) {
  final fonts = _resSub(doc, dict, 'Font');
  final fontName = _freeName(fonts, 'FTb');
  fonts[fontName] = doc.addFake({
    'Type': const _N('Font'),
    'Subtype': const _N('Type1'),
    'BaseFont': _N(oblique ? 'Helvetica-Oblique' : 'Helvetica'),
    'Encoding': const _N('WinAnsiEncoding'),
  });
  final gss = _resSub(doc, dict, 'ExtGState');
  final gsName = _freeName(gss, 'GSTb');
  final a = opacity.clamp(0.0, 1.0).toDouble();
  gss[gsName] = doc.addFake({'Type': const _N('ExtGState'), 'ca': a, 'CA': a});
  return (fontName, gsName);
}

String _textOp(
  String font,
  String gs,
  String text,
  double x,
  double y,
  double size, {
  double angleDeg = 0,
  (double, double, double) color = (0, 0, 0),
  bool center = false,
}) {
  final safe = _ascii(text);
  final w = 0.55 * size * safe.length;
  final a = angleDeg * math.pi / 180;
  final cos = math.cos(a), sin = math.sin(a);
  var sx = x, sy = y;
  if (center) {
    sx = x - (w / 2) * cos + size * 0.35 * sin;
    sy = y - (w / 2) * sin - size * 0.35 * cos;
  }
  return 'q /$gs gs ${_fmt(color.$1)} ${_fmt(color.$2)} ${_fmt(color.$3)} rg '
      'BT /$font ${_fmt(size)} Tf ${_fmt(cos)} ${_fmt(sin)} ${_fmt(-sin)} '
      '${_fmt(cos)} ${_fmt(sx)} ${_fmt(sy)} Tm (${_esc(safe)}) Tj ET Q\n';
}

/// Decode a stream if unfiltered or FlateDecode; null otherwise.
Uint8List? _decodeStream(_Doc doc, Map<String, Object?> dict, Uint8List raw) {
  final f = doc.resolve(dict['Filter']);
  final names = <String>[
    if (f is _N) f.name,
    if (f is List)
      for (final e in f)
        if (doc.resolve(e) is _N) (doc.resolve(e) as _N).name,
  ];
  if (names.isEmpty) return raw;
  if (names.length == 1 &&
      (names.first == 'FlateDecode' || names.first == 'Fl')) {
    try {
      return const ZLibDecoder().decodeBytes(raw);
    } catch (_) {
      return null;
    }
  }
  return null;
}

List<(_R, Map<String, Object?>, Uint8List)> _contentStreams(
  _Doc doc,
  Map<String, Object?> dict,
) {
  final out = <(_R, Map<String, Object?>, Uint8List)>[];
  final c = dict['Contents'];
  final refs = <_R>[
    if (c is _R) c,
    if (c is List)
      for (final e in c)
        if (e is _R) e,
  ];
  for (final r in refs) {
    final o = doc.objects[r.num];
    if (o?.stream != null && o!.value is Map<String, Object?>) {
      out.add((r, o.value as Map<String, Object?>, o.stream!));
    }
  }
  return out;
}

String _pageContentText(_Doc doc, _Page page) {
  final b = StringBuffer();
  for (final (_, dict, raw) in _contentStreams(doc, page.dict)) {
    final dec = _decodeStream(doc, dict, raw);
    if (dec != null) b.write(latin1.decode(dec));
    b.write('\n');
  }
  return b.toString();
}

// ===========================================================================
// Text extraction
// ===========================================================================

String _decodePdfStringBytes(List<int> b) {
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    return String.fromCharCodes([
      for (var i = 2; i + 1 < b.length; i += 2) (b[i] << 8) | b[i + 1],
    ]);
  }
  // Heuristic UTF-16BE without BOM (common in hex strings).
  if (b.length >= 4 && b.length.isEven) {
    var zeros = 0;
    for (var i = 0; i < b.length; i += 2) {
      if (b[i] == 0) zeros++;
    }
    if (zeros >= b.length ~/ 4) {
      return String.fromCharCodes([
        for (var i = 0; i + 1 < b.length; i += 2) (b[i] << 8) | b[i + 1],
      ]);
    }
  }
  try {
    return utf8.decode(b);
  } catch (_) {
    return latin1.decode(b);
  }
}

List<int> _literalBytes(String s, int start) {
  // s[start] == '(' ; returns bytes, caller finds end via _literalEnd.
  final out = <int>[];
  var depth = 1;
  var i = start + 1;
  while (i < s.length) {
    final c = s.codeUnitAt(i++);
    if (c == 92 && i < s.length) {
      final e = s.codeUnitAt(i++);
      switch (e) {
        case 110:
          out.add(10);
        case 114:
          out.add(13);
        case 116:
          out.add(9);
        case 40:
        case 41:
        case 92:
          out.add(e);
        case 10:
          break;
        case 13:
          if (i < s.length && s.codeUnitAt(i) == 10) i++;
        default:
          if (e >= 48 && e <= 55) {
            var v = e - 48;
            for (var k = 0; k < 2 && i < s.length; k++) {
              final d = s.codeUnitAt(i);
              if (d < 48 || d > 55) break;
              v = v * 8 + d - 48;
              i++;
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
      if (--depth == 0) break;
      out.add(c);
    } else {
      out.add(c);
    }
  }
  return out;
}

int _literalEnd(String s, int start) {
  var depth = 0;
  var i = start;
  while (i < s.length) {
    final c = s[i];
    if (c == '\\') {
      i += 2;
      continue;
    }
    if (c == '(') depth++;
    if (c == ')') {
      depth--;
      if (depth == 0) return i + 1;
    }
    i++;
  }
  return s.length;
}

List<int> _hexBytes(String hex) {
  var h = hex.replaceAll(RegExp(r'\s'), '');
  if (h.length.isOdd) h = '${h}0';
  return [
    for (var i = 0; i + 1 < h.length; i += 2)
      int.tryParse(h.substring(i, i + 2), radix: 16) ?? 0,
  ];
}

/// Extract show-operator text from one content stream (latin1 view).
String extractContentText(String content) {
  final out = StringBuffer();
  var i = 0;
  String? pending; // last string seen, awaiting an operator
  final pendingParts = <String>[];
  void flushPending() {
    if (pendingParts.isNotEmpty) {
      out.write(pendingParts.join());
      pendingParts.clear();
    } else if (pending != null) {
      out.write(pending);
    }
    pending = null;
  }

  while (i < content.length) {
    final c = content[i];
    if (c == '(') {
      final end = _literalEnd(content, i);
      pending = _decodePdfStringBytes(_literalBytes(content, i));
      i = end;
      continue;
    }
    if (c == '<' && i + 1 < content.length && content[i + 1] != '<') {
      final end = content.indexOf('>', i);
      if (end < 0) break;
      pending = _decodePdfStringBytes(_hexBytes(content.substring(i + 1, end)));
      i = end + 1;
      continue;
    }
    if (c == '[') {
      // TJ array: collect strings; large negative kern = space.
      final end = content.indexOf(']', i);
      if (end < 0) break;
      final arr = content.substring(i, end + 1);
      final parts = <String>[];
      var j = 0;
      while (j < arr.length) {
        if (arr[j] == '(') {
          final e = _literalEnd(arr, j);
          parts.add(_decodePdfStringBytes(_literalBytes(arr, j)));
          j = e;
        } else if (arr[j] == '<' && j + 1 < arr.length && arr[j + 1] != '<') {
          final e = arr.indexOf('>', j);
          if (e < 0) break;
          parts.add(_decodePdfStringBytes(_hexBytes(arr.substring(j + 1, e))));
          j = e + 1;
        } else {
          final num = RegExp(r'-?\d+\.?\d*').matchAsPrefix(arr, j);
          if (num != null) {
            final v = double.tryParse(num.group(0)!) ?? 0;
            if (v < -180) parts.add(' ');
            j = num.end;
          } else {
            j++;
          }
        }
      }
      pendingParts
        ..clear()
        ..addAll(parts);
      pending = null;
      i = end + 1;
      continue;
    }
    // Operator / keyword token.
    final tok = RegExp("[A-Za-z'\"*]+").matchAsPrefix(content, i);
    if (tok != null) {
      final op = tok.group(0)!;
      if (op == 'Tj' || op == 'TJ' || op == "'" || op == '"') {
        if (op == "'" || op == '"') out.write('\n');
        flushPending();
      } else if (op == 'Td' || op == 'TD' || op == 'Tm' || op == 'ET') {
        if (out.isNotEmpty && !out.toString().endsWith('\n')) out.write('\n');
        pending = null;
        pendingParts.clear();
      } else if (op == 'T') {
        // T* handled below (token regex stops at *? it includes *)
      }
      i = tok.end;
      continue;
    }
    if (content.startsWith('T*', i)) {
      out.write('\n');
      i += 2;
      continue;
    }
    i++;
  }
  return out
      .toString()
      .split('\n')
      .map((l) => l.trimRight())
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

// ===========================================================================
// Public engine for batches 4-5
// ===========================================================================

class Pdf2 {
  Pdf2._();

  static int pageCount(Uint8List b) => _Doc.parse(b).pages.length;

  static List<(double, double, int)> pageSizes(Uint8List b) {
    final doc = _Doc.parse(b);
    return [
      for (final p in doc.pages)
        () {
          final (x0, y0, x1, y1) = _box(doc, p.dict);
          final rot = (doc.resolve(p.dict['Rotate']) as num?)?.toInt() ?? 0;
          return ((x1 - x0).abs(), (y1 - y0).abs(), rot);
        }(),
    ];
  }

  static List<String> extractTextPages(Uint8List b) {
    final doc = _Doc.parse(b);
    return [
      for (final p in doc.pages) extractContentText(_pageContentText(doc, p)),
    ];
  }

  static String extractText(Uint8List b) {
    final pages = extractTextPages(b);
    return [
      for (var i = 0; i < pages.length; i++)
        '--- Page ${i + 1} ---\n${pages[i]}',
    ].join('\n\n');
  }

  // ---- organize -----------------------------------------------------------

  static Uint8List interleave(
    Uint8List a,
    Uint8List b, {
    bool reverseB = true,
  }) {
    final da = _Doc.parse(a);
    final db = _Doc.parse(b);
    final bPages = reverseB ? db.pages.reversed.toList() : db.pages;
    final out = <_OutPage>[];
    final n = math.max(da.pages.length, bPages.length);
    for (var i = 0; i < n; i++) {
      if (i < da.pages.length) out.add(_OutPage(da, da.pages[i].dict));
      if (i < bPages.length) out.add(_OutPage(db, bPages[i].dict));
    }
    return _build(out, infoDoc: da);
  }

  /// Wrap a source page as a Form XObject in its own doc; returns ref+bbox.
  static (_R, double, double) _pageForm(_Doc doc, _Page page) {
    final (x0, y0, x1, y1) = _box(doc, page.dict);
    final streams = _contentStreams(doc, page.dict);
    Uint8List data;
    Map<String, Object?> extra = {};
    if (streams.length == 1) {
      final (_, sdict, raw) = streams.first;
      data = raw;
      final f = sdict['Filter'];
      if (f != null) extra['Filter'] = f;
      final dp = sdict['DecodeParms'];
      if (dp != null) extra['DecodeParms'] = dp;
    } else {
      final parts = <int>[];
      for (final (_, sdict, raw) in streams) {
        final dec = _decodeStream(doc, sdict, raw);
        if (dec == null) {
          throw PdfException(
            'unsupported-content-filter: cannot impose this page',
          );
        }
        parts.addAll(dec);
        parts.add(10);
      }
      data = Uint8List.fromList(parts);
    }
    final ref = doc.addFake({
      'Type': const _N('XObject'),
      'Subtype': const _N('Form'),
      'BBox': _boxList(x0, y0, x1, y1),
      'Resources': page.dict['Resources'] ?? <String, Object?>{},
      ...extra,
    }, stream: data);
    return (ref, (x1 - x0).abs(), (y1 - y0).abs());
  }

  /// Place [cells] (source page indices, -1 = blank) in a cols x rows grid
  /// on sheets of sheetW x sheetH points.
  static Uint8List impose(
    Uint8List bytes,
    List<List<int>> sheets,
    int cols,
    int rows,
    double sheetW,
    double sheetH, {
    double margin = 18,
    double gutter = 12,
  }) {
    final doc = _Doc.parse(bytes);
    final cellW = (sheetW - margin * 2 - gutter * (cols - 1)) / cols;
    final cellH = (sheetH - margin * 2 - gutter * (rows - 1)) / rows;
    final out = <_OutPage>[];
    for (final sheet in sheets) {
      final xobjects = <String, Object?>{};
      final content = StringBuffer();
      for (var idx = 0; idx < sheet.length && idx < cols * rows; idx++) {
        final pageIdx = sheet[idx];
        if (pageIdx < 0 || pageIdx >= doc.pages.length) continue;
        final (formRef, pw, ph) = _pageForm(doc, doc.pages[pageIdx]);
        final name = 'Fm${xobjects.length}';
        xobjects[name] = formRef;
        final col = idx % cols;
        final row = idx ~/ cols;
        final scale = math.min(cellW / pw, cellH / ph);
        final dw = pw * scale, dh = ph * scale;
        final cx = margin + col * (cellW + gutter) + (cellW - dw) / 2;
        final cyTop = margin + row * (cellH + gutter) + (cellH - dh) / 2;
        final cy = sheetH - cyTop - dh;
        final (x0, y0, _, _) = _box(doc, doc.pages[pageIdx].dict);
        content.write(
          'q ${_fmt(scale)} 0 0 ${_fmt(scale)} '
          '${_fmt(cx - x0 * scale)} ${_fmt(cy - y0 * scale)} cm /$name Do Q\n',
        );
      }
      final contentRef = doc.addFake(
        <String, Object?>{},
        stream: Uint8List.fromList(latin1.encode(content.toString())),
      );
      out.add(
        _OutPage(doc, {
          'Type': const _N('Page'),
          'MediaBox': _boxList(0, 0, sheetW, sheetH),
          'Resources': {'XObject': xobjects},
          'Contents': contentRef,
        }),
      );
    }
    return _build(out, infoDoc: doc);
  }

  static Uint8List nUp(Uint8List bytes, int perSheet, {bool landscape = true}) {
    final (cols, rows) = switch (perSheet) {
      2 => landscape ? (2, 1) : (1, 2),
      4 => (2, 2),
      6 => landscape ? (3, 2) : (2, 3),
      9 => (3, 3),
      16 => (4, 4),
      _ => (1, 1),
    };
    final n = pageCount(bytes);
    final sheets = <List<int>>[];
    for (var i = 0; i < n; i += perSheet) {
      sheets.add([for (var j = i; j < math.min(i + perSheet, n); j++) j]);
    }
    return impose(
      bytes,
      sheets,
      cols,
      rows,
      landscape ? 841.89 : 595.28,
      landscape ? 595.28 : 841.89,
    );
  }

  /// Booklet imposition: pad to multiple of 4, order for saddle-stitch
  /// duplex printing (flip on short edge), 2 pages per landscape sheet side.
  static Uint8List booklet(Uint8List bytes) {
    final n = pageCount(bytes);
    final total = ((n + 3) ~/ 4) * 4;
    int idx(int page1) => page1 <= n ? page1 - 1 : -1;
    final sheets = <List<int>>[];
    for (var i = 0; i < total ~/ 2; i += 2) {
      // front side, back side
      sheets.add([idx(total - i), idx(i + 1)]);
      sheets.add([idx(i + 2), idx(total - i - 1)]);
    }
    return impose(bytes, sheets, 2, 1, 841.89, 595.28, margin: 0, gutter: 0);
  }

  // ---- page-box transforms --------------------------------------------------

  static Uint8List _transform(
    Uint8List bytes,
    Map<String, Object?> Function(_Doc, _Page, Map<String, Object?>) fn, {
    Set<int>? pages,
  }) {
    final doc = _Doc.parse(bytes);
    final out = <_OutPage>[];
    for (var i = 0; i < doc.pages.length; i++) {
      final p = doc.pages[i];
      if (pages != null && !pages.contains(i)) {
        out.add(_OutPage(doc, p.dict));
      } else {
        out.add(_OutPage(doc, fn(doc, p, _clonePage(doc, p))));
      }
    }
    return _build(out, infoDoc: doc);
  }

  static Uint8List crop(
    Uint8List bytes, {
    double left = 0,
    double right = 0,
    double top = 0,
    double bottom = 0,
    Set<int>? pages,
  }) {
    return _transform(bytes, (doc, page, dict) {
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      final nx0 = x0 + left, ny0 = y0 + bottom;
      final nx1 = x1 - right, ny1 = y1 - top;
      if (nx1 - nx0 < 36 || ny1 - ny0 < 36) {
        throw PdfException('crop-too-large: page would vanish');
      }
      dict['MediaBox'] = _boxList(nx0, ny0, nx1, ny1);
      dict['CropBox'] = _boxList(nx0, ny0, nx1, ny1);
      return dict;
    }, pages: pages);
  }

  static Uint8List addMargins(
    Uint8List bytes, {
    double left = 36,
    double right = 36,
    double top = 36,
    double bottom = 36,
  }) {
    return _transform(bytes, (doc, page, dict) {
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      dict['MediaBox'] = _boxList(x0 - left, y0 - bottom, x1 + right, y1 + top);
      dict['CropBox'] = dict['MediaBox'];
      return dict;
    });
  }

  static Uint8List resize(
    Uint8List bytes,
    double targetW,
    double targetH, {
    bool fit = true,
  }) {
    return _transform(bytes, (doc, page, dict) {
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      final w = (x1 - x0).abs(), h = (y1 - y0).abs();
      final sx = targetW / w, sy = targetH / h;
      final s = fit ? math.min(sx, sy) : sx;
      final syUse = fit ? s : sy;
      final tx = (targetW - w * s) / 2 - x0 * s;
      final ty = (targetH - h * syUse) / 2 - y0 * syUse;
      _prependContent(
        doc,
        dict,
        'q ${_fmt(s)} 0 0 ${_fmt(syUse)} ${_fmt(tx)} ${_fmt(ty)} cm\n',
      );
      _appendContent(doc, dict, 'Q\n');
      dict['MediaBox'] = _boxList(0, 0, targetW, targetH);
      dict['CropBox'] = dict['MediaBox'];
      return dict;
    });
  }

  // ---- stamps / overlays ----------------------------------------------------

  /// Generic per-page text overlay. [textFor] returns lines to draw as
  /// (text, x, y, size, angleDeg, center) in page points, or null to skip.
  static Uint8List overlayText(
    Uint8List bytes,
    List<(String, double, double, double, double, bool)>? Function(
      int page,
      double w,
      double h,
    )
    textFor, {
    double opacity = 1,
    (double, double, double) color = (0, 0, 0),
    bool oblique = false,
  }) {
    return _transform(bytes, (doc, page, dict) {
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      final idx = doc.pages.indexOf(page);
      final lines = textFor(idx, (x1 - x0).abs(), (y1 - y0).abs());
      if (lines == null || lines.isEmpty) return dict;
      final (font, gs) = _stampResources(doc, dict, opacity, oblique: oblique);
      final content = StringBuffer();
      for (final (text, x, y, size, angle, center) in lines) {
        content.write(
          _textOp(
            font,
            gs,
            text,
            x0 + x,
            y0 + y,
            size,
            angleDeg: angle,
            color: color,
            center: center,
          ),
        );
      }
      _appendContent(doc, dict, content.toString());
      return dict;
    });
  }

  static Uint8List pageNumbers(
    Uint8List bytes, {
    String format = '{n}',
    int startAt = 1,
    String position = 'bottom-center',
    double size = 11,
    int skipFirst = 0,
  }) {
    final total = pageCount(bytes);
    return overlayText(bytes, (i, w, h) {
      if (i < skipFirst) return null;
      final text = format
          .replaceAll('{n}', '${startAt + i - skipFirst}')
          .replaceAll('{total}', '${total - skipFirst}');
      final (x, y, center) = switch (position) {
        'bottom-left' => (36.0, 28.0, false),
        'bottom-right' => (w - 36 - 0.55 * size * text.length, 28.0, false),
        'top-center' => (w / 2, h - 36, true),
        'top-right' => (w - 36 - 0.55 * size * text.length, h - 36, false),
        _ => (w / 2, 28.0, true),
      };
      return [(text, x, y, size, 0, center)];
    });
  }

  static Uint8List headerFooter(
    Uint8List bytes, {
    String header = '',
    String footer = '',
    double size = 10,
  }) {
    final total = pageCount(bytes);
    String fill(String s, int i) => s
        .replaceAll('{n}', '${i + 1}')
        .replaceAll('{total}', '$total')
        .replaceAll('{date}', _today());
    return overlayText(bytes, (i, w, h) {
      return [
        if (header.isNotEmpty) (fill(header, i), w / 2, h - 32, size, 0, true),
        if (footer.isNotEmpty) (fill(footer, i), w / 2, 26, size, 0, true),
      ];
    }, color: (0.25, 0.25, 0.25));
  }

  static String _today() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static Uint8List dateStamp(
    Uint8List bytes, {
    String prefix = '',
    String position = 'bottom-right',
    double size = 11,
  }) {
    final text = '$prefix${_today()}';
    return overlayText(bytes, (i, w, h) {
      final (x, y, center) = switch (position) {
        'top-right' => (w - 36 - 0.55 * size * text.length, h - 36, false),
        'bottom-left' => (36.0, 28.0, false),
        _ => (w - 36 - 0.55 * size * text.length, 28.0, false),
      };
      return [(text, x, y, size, 0, center)];
    }, color: (0.2, 0.2, 0.6));
  }

  static Uint8List bates(
    Uint8List bytes, {
    String prefix = '',
    int startAt = 1,
    int digits = 6,
    String position = 'bottom-right',
  }) {
    return overlayText(bytes, (i, w, h) {
      final text = '$prefix${(startAt + i).toString().padLeft(digits, '0')}';
      const size = 10.0;
      final (x, y) = switch (position) {
        'top-right' => (w - 30 - 0.55 * size * text.length, h - 30),
        'bottom-left' => (30.0, 24.0),
        _ => (w - 30 - 0.55 * size * text.length, 24.0),
      };
      return [(text, x, y, size, 0, false)];
    });
  }

  static Uint8List watermark(
    Uint8List bytes,
    String text, {
    double size = 54,
    double opacity = 0.18,
    double angle = 45,
    (double, double, double) color = (0.5, 0.5, 0.5),
    bool tiled = false,
  }) {
    return overlayText(
      bytes,
      (i, w, h) {
        if (!tiled) return [(text, w / 2, h / 2, size, angle, true)];
        return [
          for (final fy in [0.25, 0.5, 0.75])
            for (final fx in [0.28, 0.72])
              (text, w * fx, h * fy, size * 0.6, angle, true),
        ];
      },
      opacity: opacity,
      color: color,
    );
  }

  /// Draw vector strokes / rects on one page. Coordinates normalized
  /// 0..1 with origin top-left.
  static Uint8List drawOnPage(
    Uint8List bytes,
    int pageIndex, {
    List<List<(double, double)>> strokes = const [],
    List<(double, double, double, double)> rects = const [],
    (double, double, double) color = (0, 0, 0),
    double lineWidth = 2,
    bool fillRects = false,
    double opacity = 1,
  }) {
    return _transform(bytes, (doc, page, dict) {
      if (doc.pages.indexOf(page) != pageIndex) return dict;
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      final w = (x1 - x0).abs(), h = (y1 - y0).abs();
      double px(double nx) => x0 + nx * w;
      double py(double ny) => y1 - ny * h;
      final (_, gs) = _stampResources(doc, dict, opacity);
      final c = StringBuffer(
        'q /$gs gs ${_fmt(color.$1)} ${_fmt(color.$2)} ${_fmt(color.$3)} '
        'RG ${_fmt(color.$1)} ${_fmt(color.$2)} ${_fmt(color.$3)} rg '
        '${_fmt(lineWidth)} w 1 J 1 j\n',
      );
      for (final (rx, ry, rw, rh) in rects) {
        c.write(
          '${_fmt(px(rx))} ${_fmt(py(ry + rh))} ${_fmt(rw * w)} '
          '${_fmt(rh * h)} re ${fillRects ? 'f' : 'S'}\n',
        );
      }
      for (final stroke in strokes) {
        if (stroke.length < 2) continue;
        c.write('${_fmt(px(stroke.first.$1))} ${_fmt(py(stroke.first.$2))} m ');
        for (final p in stroke.skip(1)) {
          c.write('${_fmt(px(p.$1))} ${_fmt(py(p.$2))} l ');
        }
        c.write('S\n');
      }
      c.write('Q\n');
      _appendContent(doc, dict, c.toString());
      return dict;
    });
  }

  /// Stamp a raster image (RGBA) on a page. Normalized top-left rect.
  static Uint8List stampImage(
    Uint8List bytes,
    int pageIndex,
    img.Image image, {
    double nx = 0.55,
    double ny = 0.78,
    double nw = 0.35,
  }) {
    return _transform(bytes, (doc, page, dict) {
      if (doc.pages.indexOf(page) != pageIndex) return dict;
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      final w = (x1 - x0).abs(), h = (y1 - y0).abs();
      final dw = nw * w;
      final dh = dw * image.height / image.width;
      final dx = x0 + nx * w;
      final dy = y1 - ny * h - dh;
      final rgb = Uint8List(image.width * image.height * 3);
      final alpha = Uint8List(image.width * image.height);
      var ri = 0, ai = 0;
      for (var y = 0; y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          final p = image.getPixel(x, y);
          rgb[ri++] = p.r.toInt();
          rgb[ri++] = p.g.toInt();
          rgb[ri++] = p.b.toInt();
          alpha[ai++] = p.a.toInt();
        }
      }
      final smask = doc.addFake({
        'Type': const _N('XObject'),
        'Subtype': const _N('Image'),
        'Width': image.width,
        'Height': image.height,
        'ColorSpace': const _N('DeviceGray'),
        'BitsPerComponent': 8,
        'Filter': const _N('FlateDecode'),
      }, stream: Uint8List.fromList(const ZLibEncoder().encodeBytes(alpha)));
      final imageRef = doc.addFake({
        'Type': const _N('XObject'),
        'Subtype': const _N('Image'),
        'Width': image.width,
        'Height': image.height,
        'ColorSpace': const _N('DeviceRGB'),
        'BitsPerComponent': 8,
        'Filter': const _N('FlateDecode'),
        'SMask': smask,
      }, stream: Uint8List.fromList(const ZLibEncoder().encodeBytes(rgb)));
      final xobjects = _resSub(doc, dict, 'XObject');
      final name = _freeName(xobjects, 'ImTb');
      xobjects[name] = imageRef;
      _appendContent(
        doc,
        dict,
        'q ${_fmt(dw)} 0 0 ${_fmt(dh)} ${_fmt(dx)} ${_fmt(dy)} cm /$name Do Q\n',
      );
      return dict;
    });
  }

  /// Add a text (sticky-note) annotation to a page.
  static Uint8List addNote(
    Uint8List bytes,
    int pageIndex,
    String note, {
    double nx = 0.08,
    double ny = 0.08,
  }) {
    return _transform(bytes, (doc, page, dict) {
      if (doc.pages.indexOf(page) != pageIndex) return dict;
      final (x0, y0, x1, y1) = _box(doc, page.dict);
      final w = (x1 - x0).abs(), h = (y1 - y0).abs();
      final ax = x0 + nx * w, ay = y1 - ny * h;
      final annot = doc.addFake({
        'Type': const _N('Annot'),
        'Subtype': const _N('Text'),
        'Rect': _boxList(ax, ay - 20, ax + 20, ay),
        'Contents': _S(_encodeText(note)),
        'Open': true,
        'C': [1, 0.85, 0],
      });
      final existing = doc.resolve(dict['Annots']);
      dict['Annots'] = [if (existing is List) ...existing, annot];
      return dict;
    });
  }

  static Uint8List _encodeText(String s) {
    if (s.codeUnits.every((c) => c < 128)) {
      return Uint8List.fromList(s.codeUnits);
    }
    final b = BytesBuilder()..add(const [0xFE, 0xFF]);
    for (final c in s.codeUnits) {
      b.add([(c >> 8) & 0xFF, c & 0xFF]);
    }
    return b.toBytes();
  }

  // ---- flatten / redact / remove watermark ----------------------------------

  /// Bake widget/annotation appearance streams into page content and drop
  /// annotations + AcroForm. Returns (bytes, bakedCount, droppedCount).
  static (Uint8List, int, int) flatten(Uint8List bytes) {
    final doc = _Doc.parse(bytes);
    var baked = 0, dropped = 0;
    final out = <_OutPage>[];
    for (final page in doc.pages) {
      final dict = _clonePage(doc, page);
      final annots = doc.resolve(dict['Annots']);
      if (annots is List) {
        final content = StringBuffer();
        final xobjects = _resSub(doc, dict, 'XObject');
        for (final a in annots) {
          final ad = doc.dictOf(a);
          if (ad == null) continue;
          dropped++;
          final ap = doc.dictOf(ad['AP']);
          final nRef = ap?['N'];
          final rect = doc.resolve(ad['Rect']);
          if (nRef is _R && rect is List && rect.length >= 4) {
            final formObj = doc.objects[nRef.num];
            final formDict = formObj?.value;
            if (formObj?.stream != null && formDict is Map<String, Object?>) {
              final nums = [
                for (final e in rect) (doc.resolve(e) as num?)?.toDouble(),
              ];
              if (nums.every((e) => e != null)) {
                final bbox = doc.resolve(formDict['BBox']);
                var bw = nums[2]! - nums[0]!, bh = nums[3]! - nums[1]!;
                if (bbox is List && bbox.length >= 4) {
                  final bn = [
                    for (final e in bbox) (doc.resolve(e) as num?)?.toDouble(),
                  ];
                  if (bn.every((e) => e != null)) {
                    bw = (bn[2]! - bn[0]!).abs();
                    bh = (bn[3]! - bn[1]!).abs();
                  }
                }
                final sx = bw == 0 ? 1.0 : (nums[2]! - nums[0]!) / bw;
                final sy = bh == 0 ? 1.0 : (nums[3]! - nums[1]!) / bh;
                final name = _freeName(xobjects, 'ApTb');
                xobjects[name] = nRef;
                content.write(
                  'q ${_fmt(sx)} 0 0 ${_fmt(sy)} ${_fmt(nums[0]!)} '
                  '${_fmt(nums[1]!)} cm /$name Do Q\n',
                );
                baked++;
              }
            }
          }
        }
        if (content.isNotEmpty) _appendContent(doc, dict, content.toString());
      }
      dict.remove('Annots');
      out.add(_OutPage(doc, dict));
    }
    // Catalog rebuilt without /AcroForm by _build.
    return (_build(out, infoDoc: doc), baked, dropped);
  }

  /// Remove text-showing operations whose shown text contains [term]
  /// (case-insensitive) from all content streams. Returns removal count.
  static int _removeTermFromDoc(_Doc doc, String term) {
    if (term.trim().isEmpty) return 0;
    var removed = 0;
    final needle = term.toLowerCase();
    for (final page in doc.pages) {
      for (final (ref, sdict, raw) in _contentStreams(doc, page.dict)) {
        final dec = _decodeStream(doc, sdict, raw);
        if (dec == null) continue;
        final content = latin1.decode(dec);
        final (cleaned, n) = _stripShowOps(content, needle);
        if (n > 0) {
          removed += n;
          final obj = doc.objects[ref.num]!;
          final newDict = Map<String, Object?>.of(sdict)
            ..remove('Filter')
            ..remove('DecodeParms');
          obj.value = newDict;
          obj.stream = Uint8List.fromList(latin1.encode(cleaned));
        }
      }
    }
    return removed;
  }

  static (String, int) _stripShowOps(String content, String needleLower) {
    var removed = 0;
    final out = StringBuffer();
    var i = 0;
    var pendingStart = -1; // start of last string/array token in output
    while (i < content.length) {
      final c = content[i];
      if (c == '(') {
        final end = _literalEnd(content, i);
        pendingStart = out.length;
        out.write(content.substring(i, end));
        i = end;
        continue;
      }
      if (c == '[') {
        final end = content.indexOf(']', i);
        if (end >= 0) {
          pendingStart = out.length;
          out.write(content.substring(i, end + 1));
          i = end + 1;
          continue;
        }
      }
      final tok = RegExp("[A-Za-z'\"]+").matchAsPrefix(content, i);
      if (tok != null) {
        final op = tok.group(0)!;
        if ((op == 'Tj' || op == 'TJ' || op == "'" || op == '"') &&
            pendingStart >= 0) {
          final shown = extractContentText(
            '${out.toString().substring(pendingStart)} $op',
          );
          if (shown.toLowerCase().contains(needleLower)) {
            final kept = out.toString().substring(0, pendingStart);
            out
              ..clear()
              ..write(kept);
            removed++;
            pendingStart = -1;
            i = tok.end;
            continue;
          }
        }
        if (op != 'Tj' && op != 'TJ') pendingStart = -1;
        out.write(op);
        i = tok.end;
        continue;
      }
      out.write(c);
      i++;
    }
    return (out.toString(), removed);
  }

  /// Redact: black boxes on [pageIndex] + remove [term] text ops everywhere.
  static (Uint8List, int) redact(
    Uint8List bytes, {
    required int pageIndex,
    List<(double, double, double, double)> rects = const [],
    String term = '',
  }) {
    final doc = _Doc.parse(bytes);
    final removed = _removeTermFromDoc(doc, term);
    var working = _build([
      for (final p in doc.pages) _OutPage(doc, p.dict),
    ], infoDoc: doc);
    if (rects.isNotEmpty) {
      working = drawOnPage(
        working,
        pageIndex,
        rects: rects,
        color: (0, 0, 0),
        fillRects: true,
      );
    }
    return (working, removed);
  }

  /// Remove stamp annotations and (optionally) text ops containing [term].
  static (Uint8List, int, int) removeWatermark(
    Uint8List bytes, {
    String term = '',
  }) {
    final doc = _Doc.parse(bytes);
    var stamps = 0;
    final out = <_OutPage>[];
    for (final page in doc.pages) {
      final dict = Map<String, Object?>.of(page.dict);
      final annots = doc.resolve(dict['Annots']);
      if (annots is List) {
        final kept = <Object?>[];
        for (final a in annots) {
          final ad = doc.dictOf(a);
          final sub = (ad?['Subtype'] as _N?)?.name;
          if (sub == 'Stamp' || sub == 'Watermark') {
            stamps++;
          } else {
            kept.add(a);
          }
        }
        if (kept.isEmpty) {
          dict.remove('Annots');
        } else {
          dict['Annots'] = kept;
        }
      }
      out.add(_OutPage(doc, dict));
    }
    final removedText = _removeTermFromDoc(doc, term);
    return (_build(out, infoDoc: doc), stamps, removedText);
  }

  // ---- metadata -------------------------------------------------------------

  static Map<String, String> metadata(Uint8List bytes) {
    final doc = _Doc.parse(bytes, allowEncrypted: true);
    final info = doc.dictOf(doc.infoValue) ?? const {};
    String? get(String k) {
      final v = doc.resolve(info[k]);
      return v is _S ? _decodePdfStringBytes(v.bytes) : null;
    }

    return {
      for (final k in [
        'Title',
        'Author',
        'Subject',
        'Keywords',
        'Creator',
        'Producer',
        'CreationDate',
        'ModDate',
      ])
        if (get(k) != null) k: get(k)!,
    };
  }

  static Uint8List setMetadata(Uint8List bytes, Map<String, String> fields) {
    final doc = _Doc.parse(bytes);
    return _build(
      [for (final p in doc.pages) _OutPage(doc, p.dict)],
      infoDoc: doc,
      mutateInfo: (info) {
        fields.forEach((k, v) {
          if (v.trim().isEmpty) {
            info.remove(k);
          } else {
            info[k] = _S(_encodeText(v.trim()));
          }
        });
        info['ModDate'] = _S(_encodeText(_pdfDate()));
      },
    );
  }

  static String _pdfDate() {
    final d = DateTime.now().toUtc();
    String p(int v) => v.toString().padLeft(2, '0');
    return "D:${d.year}${p(d.month)}${p(d.day)}${p(d.hour)}${p(d.minute)}${p(d.second)}Z";
  }

  static Uint8List removeMetadata(Uint8List bytes) {
    final doc = _Doc.parse(bytes);
    return _build(
      [for (final p in doc.pages) _OutPage(doc, p.dict)],
      stripInfo: true,
      stripCatalogMetadata: true,
    );
  }

  // ---- inspectors -----------------------------------------------------------

  static Map<String, Object?> structure(Uint8List bytes) {
    final doc = _Doc.parse(bytes, allowEncrypted: true);
    final head = latin1.decode(bytes.sublist(0, math.min(1024, bytes.length)));
    final version = RegExp(r'%PDF-(\d+\.\d+)').firstMatch(head)?.group(1);
    var images = 0, fonts = 0, annots = 0, streams = 0, streamBytes = 0;
    final annotTypes = <String, int>{};
    for (final o in doc.objects.values) {
      if (o.stream != null) {
        streams++;
        streamBytes += o.stream!.length;
      }
      final d = o.value;
      if (d is Map<String, Object?>) {
        final type = (d['Type'] as _N?)?.name;
        final sub = (d['Subtype'] as _N?)?.name;
        if (type == 'Font' || d.containsKey('BaseFont')) fonts++;
        if (sub == 'Image') images++;
        if (type == 'Annot') {
          annots++;
          annotTypes[sub ?? '?'] = (annotTypes[sub ?? '?'] ?? 0) + 1;
        }
      }
    }
    final enc = doc.dictOf(doc.trailer['Encrypt']);
    return {
      'version': version ?? '?',
      'pages': doc.pages.length,
      'objects': doc.objects.length,
      'streams': streams,
      'streamBytes': streamBytes,
      'fileBytes': bytes.length,
      'images': images,
      'fonts': fonts,
      'annotations': annots,
      'annotationTypes': annotTypes,
      'attachments': attachments(bytes).length,
      'encrypted': doc.encrypted,
      'encryptFilter': (enc?['Filter'] as _N?)?.name,
      'encryptV': enc?['V'],
      'encryptR': enc?['R'],
      'permissions': enc?['P'],
      'tagged':
          doc.catalog.containsKey('MarkInfo') ||
          doc.catalog.containsKey('StructTreeRoot'),
      'linearized':
          head.contains('/Linearized') ||
          latin1
              .decode(bytes.sublist(0, math.min(4096, bytes.length)))
              .contains('/Linearized'),
      'hasAcroForm': doc.catalog.containsKey('AcroForm'),
      'hasOutlines': doc.catalog.containsKey('Outlines'),
      'hasMetadataStream': doc.catalog.containsKey('Metadata'),
      'objectStreams': doc.hasObjStm,
    };
  }

  static List<Map<String, Object?>> fonts(Uint8List bytes) {
    final doc = _Doc.parse(bytes);
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final o in doc.objects.values) {
      final d = o.value;
      if (d is! Map<String, Object?>) continue;
      final base = (d['BaseFont'] as _N?)?.name;
      if (base == null) continue;
      final subtype = (d['Subtype'] as _N?)?.name ?? '?';
      final descriptor = doc.dictOf(d['FontDescriptor']);
      final embedded =
          descriptor != null &&
          (descriptor.containsKey('FontFile') ||
              descriptor.containsKey('FontFile2') ||
              descriptor.containsKey('FontFile3'));
      final key = '$base|$subtype';
      if (!seen.add(key)) continue;
      out.add({
        'name': base,
        'subtype': subtype,
        'embedded': embedded,
        'subset': RegExp(r'^[A-Z]{6}\+').hasMatch(base),
        'encoding': (doc.resolve(d['Encoding']) is _N)
            ? (doc.resolve(d['Encoding']) as _N).name
            : (d.containsKey('Encoding') ? 'custom' : 'built-in'),
        'toUnicode': d.containsKey('ToUnicode'),
      });
    }
    return out;
  }

  static Map<String, int> colorSpaces(Uint8List bytes) {
    final doc = _Doc.parse(bytes);
    final counts = <String, int>{};
    void note(String s) => counts[s] = (counts[s] ?? 0) + 1;
    for (final o in doc.objects.values) {
      final d = o.value;
      if (d is! Map<String, Object?>) continue;
      final cs = doc.resolve(d['ColorSpace']);
      if (cs is _N) note(cs.name);
      if (cs is List && cs.isNotEmpty) {
        final first = doc.resolve(cs.first);
        if (first is _N) note(first.name);
      }
      final res = doc.dictOf(d['Resources']);
      final csDict = doc.dictOf(res?['ColorSpace']);
      if (csDict != null) {
        for (final v in csDict.values) {
          final rv = doc.resolve(v);
          if (rv is _N) note(rv.name);
          if (rv is List && rv.isNotEmpty) {
            final f = doc.resolve(rv.first);
            if (f is _N) note(f.name);
          }
        }
      }
    }
    // Content-stream color operators.
    final text = latin1.decode(bytes);
    for (final op in [' rg', ' RG', ' g', ' G', ' k', ' K', ' cs', ' CS']) {
      final n = op.allMatches(text).length;
      if (n > 0) counts['operator$op'] = n;
    }
    return counts;
  }

  static List<(String, Uint8List)> attachments(Uint8List bytes) {
    final doc = _Doc.parse(bytes, allowEncrypted: true);
    final names = <int, String>{};
    for (final o in doc.objects.values) {
      final d = o.value;
      if (d is! Map<String, Object?>) continue;
      if ((d['Type'] as _N?)?.name == 'Filespec') {
        final f = doc.resolve(d['UF'] ?? d['F']);
        final ef = doc.dictOf(d['EF']);
        final target = ef?['F'] ?? ef?['UF'];
        if (target is _R && f is _S) {
          names[target.num] = _decodePdfStringBytes(f.bytes);
        }
      }
    }
    final out = <(String, Uint8List)>[];
    doc.objects.forEach((objNum, o) {
      final d = o.value;
      if (d is Map<String, Object?> &&
          (d['Type'] as _N?)?.name == 'EmbeddedFile' &&
          o.stream != null) {
        final dec = _decodeStream(doc, d, o.stream!) ?? o.stream!;
        out.add((names[objNum] ?? 'attachment-$objNum.bin', dec));
      }
    });
    return out;
  }

  // ---- embedded images ------------------------------------------------------

  /// Extract embedded images. Returns (images, unsupportedCount).
  /// DCTDecode streams are returned as JPEG bytes; Flate 8-bit RGB/Gray
  /// (incl. PNG predictors) are decoded to [img.Image].
  static (List<(String, Uint8List)>, int) extractImages(
    Uint8List bytes,
    String format, // jpg|png|webp
  ) {
    final doc = _Doc.parse(bytes);
    final out = <(String, Uint8List)>[];
    var unsupported = 0;
    var index = 0;
    for (final o in doc.objects.values) {
      final d = o.value;
      if (d is! Map<String, Object?>) continue;
      if ((d['Subtype'] as _N?)?.name != 'Image' || o.stream == null) continue;
      index++;
      final w = (doc.resolve(d['Width']) as num?)?.toInt() ?? 0;
      final h = (doc.resolve(d['Height']) as num?)?.toInt() ?? 0;
      final bpc = (doc.resolve(d['BitsPerComponent']) as num?)?.toInt() ?? 8;
      final cs = doc.resolve(d['ColorSpace']);
      final csName = cs is _N
          ? cs.name
          : (cs is List && cs.isNotEmpty && doc.resolve(cs.first) is _N
                ? (doc.resolve(cs.first) as _N).name
                : '');
      final filter = doc.resolve(d['Filter']);
      final filters = <String>[
        if (filter is _N) filter.name,
        if (filter is List)
          for (final e in filter)
            if (doc.resolve(e) is _N) (doc.resolve(e) as _N).name,
      ];
      img.Image? image;
      Uint8List? jpeg;
      if (filters.contains('DCTDecode') || filters.contains('DCT')) {
        jpeg = o.stream;
        if (format != 'jpg') image = img.decodeJpg(o.stream!);
      } else if (bpc == 8 &&
          (filters.isEmpty ||
              filters.contains('FlateDecode') ||
              filters.contains('Fl'))) {
        final raw = _decodeStream(doc, d, o.stream!);
        if (raw != null && w > 0 && h > 0) {
          final comps = switch (csName) {
            'DeviceRGB' || 'CalRGB' => 3,
            'DeviceCMYK' => 4,
            _ => 1,
          };
          final samples = _unpredict(doc, d, raw, w, comps);
          if (samples != null && samples.length >= w * h * comps) {
            image = img.Image(width: w, height: h);
            var i = 0;
            for (var y = 0; y < h; y++) {
              for (var x = 0; x < w; x++) {
                if (comps == 3) {
                  image.setPixelRgb(
                    x,
                    y,
                    samples[i],
                    samples[i + 1],
                    samples[i + 2],
                  );
                } else if (comps == 4) {
                  final c = samples[i], m = samples[i + 1];
                  final yy = samples[i + 2], k = samples[i + 3];
                  image.setPixelRgb(
                    x,
                    y,
                    (255 - math.min(255, c + k)),
                    (255 - math.min(255, m + k)),
                    (255 - math.min(255, yy + k)),
                  );
                } else {
                  final g = samples[i];
                  image.setPixelRgb(x, y, g, g, g);
                }
                i += comps;
              }
            }
          }
        }
      }
      if (jpeg != null && format == 'jpg') {
        out.add(('image-$index.jpg', jpeg));
      } else if (image != null) {
        out.add((
          'image-$index.$format',
          switch (format) {
            'jpg' => img.encodeJpg(image, quality: 90),
            'webp' => img.encodeWebP(image, lossless: false, quality: 85),
            _ => img.encodePng(image),
          },
        ));
      } else {
        unsupported++;
      }
    }
    return (out, unsupported);
  }

  static Uint8List? _unpredict(
    _Doc doc,
    Map<String, Object?> dict,
    Uint8List raw,
    int width,
    int comps,
  ) {
    final parms = doc.dictOf(dict['DecodeParms'] ?? dict['DP']);
    final predictor = (doc.resolve(parms?['Predictor']) as num?)?.toInt() ?? 1;
    if (predictor <= 1) return raw;
    final columns = (doc.resolve(parms?['Columns']) as num?)?.toInt() ?? width;
    final colors = (doc.resolve(parms?['Colors']) as num?)?.toInt() ?? comps;
    final rowSize = columns * colors;
    if (predictor == 2) {
      // TIFF horizontal differencing.
      final out = Uint8List.fromList(raw);
      for (var r = 0; r * rowSize < out.length; r++) {
        for (var i = colors; i < rowSize; i++) {
          final idx = r * rowSize + i;
          if (idx >= out.length) break;
          out[idx] = (out[idx] + out[idx - colors]) & 0xFF;
        }
      }
      return out;
    }
    // PNG predictors: each row prefixed with filter byte.
    final stride = rowSize + 1;
    final rows = raw.length ~/ stride;
    if (rows == 0) return null;
    final out = Uint8List(rows * rowSize);
    for (var r = 0; r < rows; r++) {
      final filter = raw[r * stride];
      for (var i = 0; i < rowSize; i++) {
        final cur = raw[r * stride + 1 + i];
        final left = i >= colors ? out[r * rowSize + i - colors] : 0;
        final up = r > 0 ? out[(r - 1) * rowSize + i] : 0;
        final upLeft = (r > 0 && i >= colors)
            ? out[(r - 1) * rowSize + i - colors]
            : 0;
        final v = switch (filter) {
          0 => cur,
          1 => cur + left,
          2 => cur + up,
          3 => cur + ((left + up) >> 1),
          4 => cur + _paeth(left, up, upLeft),
          _ => cur,
        };
        out[r * rowSize + i] = v & 0xFF;
      }
    }
    return out;
  }

  static int _paeth(int a, int b, int c) {
    final p = a + b - c;
    final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
    if (pa <= pb && pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
  }

  /// Rasterize the extracted text of one page onto a white image
  /// (honest fallback: text layout, not a true page rendering).
  static img.Image renderTextPage(String text, {int width = 1240}) {
    final lines = <String>[];
    for (final raw in text.split('\n')) {
      var line = _ascii(raw);
      while (line.length > 92) {
        var cut = line.lastIndexOf(' ', 92);
        if (cut < 40) cut = 92;
        lines.add(line.substring(0, cut));
        line = line.substring(cut).trimLeft();
      }
      lines.add(line);
    }
    final shown = lines.take(64).toList();
    final height = math.max(420, 140 + shown.length * 30);
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    for (var i = 0; i < shown.length; i++) {
      img.drawString(
        image,
        shown[i],
        font: img.arial24,
        x: 70,
        y: 70 + i * 30,
        color: img.ColorRgb8(20, 20, 20),
      );
    }
    return image;
  }

  // ---- Standard security R4 AESV2 encryption --------------------------------

  static const _padding = <int>[
    0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, //
    0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
    0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80,
    0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
  ];

  static Uint8List _md5(List<int> d) =>
      Uint8List.fromList(md5.convert(d).bytes);

  static Uint8List _padPw(String pw) {
    final bytes = [for (final c in pw.codeUnits) c & 0xFF];
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = i < bytes.length ? bytes[i] : _padding[i - bytes.length];
    }
    return out;
  }

  static Uint8List _rc4(List<int> key, List<int> data) {
    final s = List<int>.generate(256, (i) => i);
    var j = 0;
    for (var i = 0; i < 256; i++) {
      j = (j + s[i] + key[i % key.length]) & 0xFF;
      final t = s[i];
      s[i] = s[j];
      s[j] = t;
    }
    final out = Uint8List(data.length);
    var a = 0, b = 0;
    for (var n = 0; n < data.length; n++) {
      a = (a + 1) & 0xFF;
      b = (b + s[a]) & 0xFF;
      final t = s[a];
      s[a] = s[b];
      s[b] = t;
      out[n] = data[n] ^ s[(s[a] + s[b]) & 0xFF];
    }
    return out;
  }

  /// Permission bits: print 0x4, modify 0x8, copy 0x10, annotate 0x20,
  /// fill forms 0x100, extract-accessibility 0x200, assemble 0x400,
  /// print high-res 0x800. High bits set per spec.
  static int permissionBits({
    bool print = true,
    bool modify = true,
    bool copy = true,
    bool annotate = true,
  }) {
    var p = 0xFFFFF0C0;
    if (print) p |= 0x4 | 0x800;
    if (modify) p |= 0x8 | 0x400;
    if (copy) p |= 0x10 | 0x200;
    if (annotate) p |= 0x20 | 0x100;
    return p.toSigned(32);
  }

  /// Encrypt with Standard security R4 / AESV2 (AES-128 CBC per object).
  static Uint8List protect(
    Uint8List bytes, {
    required String userPassword,
    String? ownerPassword,
    int permissions = -4,
  }) {
    // Normalize first so object numbers are ours.
    final plain = PdfEngine.extractPages(
      bytes,
      List.generate(pageCount(bytes), (i) => i),
    );
    final doc = _Doc.parse(plain);
    final owner = (ownerPassword == null || ownerPassword.isEmpty)
        ? userPassword
        : ownerPassword;
    final fileId = Uint8List.fromList(
      sha256
          .convert([...plain.take(4096), ..._padPw(userPassword)])
          .bytes
          .sublist(0, 16),
    );
    const keyLen = 16;
    // /O: RC4-encrypt padded user password with owner-derived key (R>=3).
    var ownerDigest = _md5(_padPw(owner));
    for (var i = 0; i < 50; i++) {
      ownerDigest = _md5(ownerDigest);
    }
    final ownerKey = ownerDigest.sublist(0, keyLen);
    var oValue = _rc4(ownerKey, _padPw(userPassword));
    for (var i = 1; i <= 19; i++) {
      oValue = _rc4([for (final b in ownerKey) b ^ i], oValue);
    }
    // File encryption key (Algorithm 2, R4).
    final keyData = <int>[
      ..._padPw(userPassword),
      ...oValue,
      permissions & 0xFF,
      (permissions >> 8) & 0xFF,
      (permissions >> 16) & 0xFF,
      (permissions >> 24) & 0xFF,
      ...fileId,
    ];
    var digest = _md5(keyData);
    for (var i = 0; i < 50; i++) {
      digest = _md5(digest.sublist(0, keyLen));
    }
    final fileKey = Uint8List.fromList(digest.sublist(0, keyLen));
    // /U (Algorithm 5, R>=3): RC4 over MD5(padding + fileId), 20 rounds,
    // padded to 32 bytes with arbitrary bytes.
    var uValue = _rc4(fileKey, _md5([..._padding, ...fileId]));
    for (var i = 1; i <= 19; i++) {
      uValue = _rc4([for (final b in fileKey) b ^ i], uValue);
    }
    final u32 = Uint8List(32)
      ..setRange(0, 16, uValue)
      ..setRange(16, 32, _md5(fileId));

    Uint8List objectKey(int objNum) {
      final data = <int>[
        ...fileKey,
        objNum & 0xFF,
        (objNum >> 8) & 0xFF,
        (objNum >> 16) & 0xFF,
        0,
        0,
        ...'sAlT'.codeUnits,
      ];
      return Uint8List.fromList(_md5(data).sublist(0, 16));
    }

    final rng = math.Random.secure();
    Uint8List encryptData(int objNum, Uint8List data) {
      final iv = Uint8List.fromList(List.generate(16, (_) => rng.nextInt(256)));
      final pad = 16 - (data.length % 16);
      final padded = Uint8List(data.length + pad)
        ..setRange(0, data.length, data)
        ..fillRange(data.length, data.length + pad, pad);
      final cipher = CBCBlockCipher(AESEngine())
        ..init(true, ParametersWithIV(KeyParameter(objectKey(objNum)), iv));
      final out = Uint8List(padded.length);
      for (var off = 0; off < padded.length; off += 16) {
        cipher.processBlock(padded, off, out, off);
      }
      return Uint8List.fromList([...iv, ...out]);
    }

    Object? encryptStrings(int objNum, Object? v) {
      if (v is _S) return _S(encryptData(objNum, v.bytes));
      if (v is List) return [for (final e in v) encryptStrings(objNum, e)];
      if (v is Map<String, Object?>) {
        return {
          for (final e in v.entries) e.key: encryptStrings(objNum, e.value),
        };
      }
      return v;
    }

    final objects = <int, _Obj>{};
    int? catalogNum;
    int? infoNum;
    doc.objects.forEach((objNum, o) {
      final d = o.value;
      if (d is Map<String, Object?> && (d['Type'] as _N?)?.name == 'Catalog') {
        catalogNum = objNum;
      }
      objects[objNum] = _Obj(
        encryptStrings(objNum, o.value),
        o.stream == null ? null : encryptData(objNum, o.stream!),
      );
    });
    if (doc.infoValue is _R) infoNum = (doc.infoValue as _R).num;
    final encryptNum = (objects.keys.reduce(math.max)) + 1;
    objects[encryptNum] = _Obj({
      'Filter': const _N('Standard'),
      'V': 4,
      'R': 4,
      'Length': 128,
      'P': permissions,
      'O': _S(oValue),
      'U': _S(u32),
      'CF': {
        'StdCF': {
          'CFM': const _N('AESV2'),
          'AuthEvent': const _N('DocOpen'),
          'Length': 16,
        },
      },
      'StrF': const _N('StdCF'),
      'StmF': const _N('StdCF'),
    }, null);
    return _serialize(
      objects,
      catalogNum ?? 1,
      infoNum: infoNum,
      encryptNum: encryptNum,
      id: fileId,
    );
  }
}

// ===========================================================================
// Conversions
// ===========================================================================

Uint8List zipOf(Map<String, Uint8List> files) {
  final archive = Archive();
  files.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

String _safePdfText(String s) {
  // Built-in Helvetica is WinAnsi: keep Latin-1, replace the rest.
  return String.fromCharCodes(s.codeUnits.map((c) => c <= 0xFF ? c : 0x3F));
}

Future<Uint8List> blocksToPdf(
  List<(String, String)> blocks, {
  String? title,
  bool landscape = false,
  double fontSize = 11,
}) async {
  final doc = pw.Document(title: title);
  final widgets = <pw.Widget>[];
  for (final (kind, text) in blocks) {
    final t = _safePdfText(text);
    switch (kind) {
      case 'h1':
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
            child: pw.Text(
              t,
              style: pw.TextStyle(
                fontSize: fontSize + 9,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
        );
      case 'h2':
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 12, bottom: 5),
            child: pw.Text(
              t,
              style: pw.TextStyle(
                fontSize: fontSize + 5,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
        );
      case 'h3':
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 10, bottom: 4),
            child: pw.Text(
              t,
              style: pw.TextStyle(
                fontSize: fontSize + 2,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
        );
      case 'li':
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(left: 16, bottom: 3),
            child: pw.Text('-  $t', style: pw.TextStyle(fontSize: fontSize)),
          ),
        );
      case 'code':
        widgets.add(
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(8),
            margin: const pw.EdgeInsets.only(bottom: 6),
            color: PdfColors.grey200,
            child: pw.Text(
              t,
              style: pw.TextStyle(
                fontSize: fontSize - 1.5,
                font: pw.Font.courier(),
              ),
            ),
          ),
        );
      case 'quote':
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(left: 16, bottom: 6),
            child: pw.Text(
              t,
              style: pw.TextStyle(
                fontSize: fontSize,
                fontStyle: pw.FontStyle.italic,
                color: PdfColors.grey700,
              ),
            ),
          ),
        );
      case 'table':
        final rows = t
            .split('\n')
            .where((r) => r.isNotEmpty)
            .map((r) => r.split('\t'))
            .toList();
        if (rows.isNotEmpty) {
          final cols = rows.map((r) => r.length).reduce(math.max);
          widgets.add(
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 8),
              child: pw.Table(
                border: pw.TableBorder.all(color: PdfColors.grey400),
                children: [
                  for (var ri = 0; ri < rows.length; ri++)
                    pw.TableRow(
                      decoration: ri == 0
                          ? const pw.BoxDecoration(color: PdfColors.grey200)
                          : null,
                      children: [
                        for (var ci = 0; ci < cols; ci++)
                          pw.Padding(
                            padding: const pw.EdgeInsets.all(4),
                            child: pw.Text(
                              ci < rows[ri].length ? rows[ri][ci] : '',
                              style: pw.TextStyle(
                                fontSize: fontSize - 1.5,
                                fontWeight: ri == 0
                                    ? pw.FontWeight.bold
                                    : pw.FontWeight.normal,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          );
        }
      case 'pagebreak':
        widgets.add(pw.NewPage());
      default:
        if (t.trim().isEmpty) {
          widgets.add(pw.SizedBox(height: 6));
        } else {
          widgets.add(
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 6),
              child: pw.Text(t, style: pw.TextStyle(fontSize: fontSize)),
            ),
          );
        }
    }
  }
  if (widgets.isEmpty) widgets.add(pw.Text(''));
  doc.addPage(
    pw.MultiPage(
      pageFormat: landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(42),
      build: (_) => widgets,
    ),
  );
  return doc.save();
}

List<(String, String)> markdownBlocks(String md) {
  final blocks = <(String, String)>[];
  final lines = md.split('\n');
  var i = 0;
  String stripInline(String s) => s
      .replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'\*(.+?)\*'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!);
  while (i < lines.length) {
    final line = lines[i];
    final t = line.trim();
    if (t.startsWith('```')) {
      final buf = <String>[];
      i++;
      while (i < lines.length && !lines[i].trim().startsWith('```')) {
        buf.add(lines[i++]);
      }
      i++;
      blocks.add(('code', buf.join('\n')));
      continue;
    }
    if (t.startsWith('|') && t.endsWith('|')) {
      final rows = <String>[];
      while (i < lines.length && lines[i].trim().startsWith('|')) {
        final cells = lines[i]
            .trim()
            .substring(1, lines[i].trim().length - 1)
            .split('|')
            .map((c) => stripInline(c.trim()))
            .toList();
        if (!cells.every((c) => RegExp(r'^:?-+:?$').hasMatch(c))) {
          rows.add(cells.join('\t'));
        }
        i++;
      }
      blocks.add(('table', rows.join('\n')));
      continue;
    }
    if (t.startsWith('# ')) {
      blocks.add(('h1', stripInline(t.substring(2))));
    } else if (t.startsWith('## ')) {
      blocks.add(('h2', stripInline(t.substring(3))));
    } else if (t.startsWith('###')) {
      blocks.add(('h3', stripInline(t.replaceFirst(RegExp(r'^#+\s*'), ''))));
    } else if (RegExp(r'^[-*+]\s').hasMatch(t)) {
      blocks.add(('li', stripInline(t.substring(2))));
    } else if (RegExp(r'^\d+[.)]\s').hasMatch(t)) {
      blocks.add(('li', stripInline(t)));
    } else if (t.startsWith('> ')) {
      blocks.add(('quote', stripInline(t.substring(2))));
    } else if (t == '---' || t == '***') {
      blocks.add(('p', ''));
    } else {
      blocks.add(('p', stripInline(t)));
    }
    i++;
  }
  return blocks;
}

String _decodeEntities(String s) => s
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (m) => String.fromCharCode(int.tryParse(m.group(1)!) ?? 32),
    );

List<(String, String)> htmlBlocks(String html) {
  var s = html
      .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), '')
      .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), '');
  final blocks = <(String, String)>[];
  final tokenRe = RegExp(
    r'<(h1|h2|h3|p|li|pre|blockquote|tr)[^>]*>([\s\S]*?)</\1>|<br\s*/?>',
    caseSensitive: false,
  );
  String clean(String inner) => _decodeEntities(
    inner
        .replaceAll(RegExp(r'</t[dh]>', caseSensitive: false), '\t')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'[ \t]+'), ' '),
  ).trim();
  var matched = false;
  for (final m in tokenRe.allMatches(s)) {
    matched = true;
    final tag = m.group(1)?.toLowerCase();
    if (tag == null) continue;
    final text = clean(m.group(2) ?? '');
    if (text.isEmpty) continue;
    blocks.add((
      switch (tag) {
        'h1' => 'h1',
        'h2' => 'h2',
        'h3' => 'h3',
        'li' => 'li',
        'pre' => 'code',
        'blockquote' => 'quote',
        _ => 'p',
      },
      text,
    ));
  }
  if (!matched) {
    final text = clean(s);
    for (final para in text.split(RegExp(r'\n{2,}'))) {
      if (para.trim().isNotEmpty) blocks.add(('p', para.trim()));
    }
  }
  return blocks;
}

String pdfToHtml(Uint8List bytes, String title) {
  final pages = Pdf2.extractTextPages(bytes);
  String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  final b = StringBuffer(
    '<!DOCTYPE html>\n<html lang="en">\n<head>\n<meta charset="utf-8">\n'
    '<title>${esc(title)}</title>\n'
    '<style>body{font-family:system-ui,sans-serif;max-width:760px;'
    'margin:2em auto;padding:0 1em;line-height:1.6}'
    'section{border-bottom:1px solid #ddd;padding:1em 0}'
    '.pagenum{color:#888;font-size:.85em}</style>\n</head>\n<body>\n',
  );
  for (var i = 0; i < pages.length; i++) {
    b.write('<section>\n<div class="pagenum">Page ${i + 1}</div>\n');
    for (final para in pages[i].split(RegExp(r'\n{2,}'))) {
      final t = para.trim();
      if (t.isEmpty) continue;
      b.write('<p>${esc(t).replaceAll('\n', '<br>\n')}</p>\n');
    }
    b.write('</section>\n');
  }
  b.write('</body>\n</html>\n');
  return b.toString();
}

// ---- OOXML (docx / pptx / xlsx) --------------------------------------------

Archive _unzip(Uint8List bytes) => ZipDecoder().decodeBytes(bytes);

String? _archiveText(Archive a, String name) {
  for (final f in a.files) {
    if (f.name == name) {
      return utf8.decode(f.content as List<int>, allowMalformed: true);
    }
  }
  return null;
}

String _xmlText(String xml, String tag) {
  final parts = <String>[];
  for (final m in RegExp('<$tag[^>]*>([\\s\\S]*?)</$tag>').allMatches(xml)) {
    parts.add(_decodeEntities(m.group(1)!));
  }
  return parts.join();
}

List<(String, String)> docxBlocks(Uint8List bytes) {
  final xml = _archiveText(_unzip(bytes), 'word/document.xml');
  if (xml == null) {
    throw PdfException('invalid-docx: word/document.xml missing');
  }
  final blocks = <(String, String)>[];
  // Tables first-class: walk paragraphs and tables in document order.
  final tokenRe = RegExp(r'<w:tbl>[\s\S]*?</w:tbl>|<w:p[ >][\s\S]*?</w:p>');
  for (final m in tokenRe.allMatches(xml)) {
    final chunk = m.group(0)!;
    if (chunk.startsWith('<w:tbl>')) {
      final rows = <String>[];
      for (final row in RegExp(r'<w:tr[ >][\s\S]*?</w:tr>').allMatches(chunk)) {
        final cells = <String>[];
        for (final cell in RegExp(
          r'<w:tc>[\s\S]*?</w:tc>',
        ).allMatches(row.group(0)!)) {
          cells.add(_xmlText(cell.group(0)!, 'w:t'));
        }
        rows.add(cells.join('\t'));
      }
      if (rows.isNotEmpty) blocks.add(('table', rows.join('\n')));
      continue;
    }
    final style = RegExp(r'<w:pStyle w:val="([^"]+)"')
        .firstMatch(chunk)
        ?.group(1);
    final text = _xmlText(chunk, 'w:t');
    if (text.trim().isEmpty) continue;
    final kind = switch (style) {
      'Heading1' || 'Title' => 'h1',
      'Heading2' => 'h2',
      'Heading3' => 'h3',
      'ListParagraph' => 'li',
      'Quote' => 'quote',
      _ => 'p',
    };
    blocks.add((kind, text));
  }
  return blocks;
}

List<(String, String)> pptxBlocks(Uint8List bytes) {
  final a = _unzip(bytes);
  final slides =
      a.files
          .where((f) => RegExp(r'ppt/slides/slide\d+\.xml$').hasMatch(f.name))
          .toList()
        ..sort((x, y) {
          int num(String n) => int.parse(
            RegExp(r'(\d+)').firstMatch(n.split('/').last)!.group(1)!,
          );
          return num(x.name).compareTo(num(y.name));
        });
  if (slides.isEmpty) throw PdfException('invalid-pptx: no slides found');
  final blocks = <(String, String)>[];
  for (var i = 0; i < slides.length; i++) {
    final xml = utf8.decode(
      slides[i].content as List<int>,
      allowMalformed: true,
    );
    if (i > 0) blocks.add(('pagebreak', ''));
    final paras = RegExp(r'<a:p>[\s\S]*?</a:p>').allMatches(xml).toList();
    var first = true;
    for (final p in paras) {
      final text = _xmlText(p.group(0)!, 'a:t');
      if (text.trim().isEmpty) continue;
      blocks.add((first ? 'h2' : 'li', text));
      first = false;
    }
    if (first) blocks.add(('p', '(empty slide)'));
  }
  return blocks;
}

List<(String, String)> xlsxBlocks(Uint8List bytes) {
  final a = _unzip(bytes);
  final sharedXml = _archiveText(a, 'xl/sharedStrings.xml');
  final shared = <String>[];
  if (sharedXml != null) {
    for (final si in RegExp(r'<si>[\s\S]*?</si>').allMatches(sharedXml)) {
      shared.add(_xmlText(si.group(0)!, 't'));
    }
  }
  final sheets =
      a.files
          .where(
            (f) => RegExp(r'xl/worksheets/sheet\d+\.xml$').hasMatch(f.name),
          )
          .toList()
        ..sort((x, y) => x.name.compareTo(y.name));
  if (sheets.isEmpty) throw PdfException('invalid-xlsx: no worksheets found');
  final blocks = <(String, String)>[];
  for (var si = 0; si < sheets.length; si++) {
    final xml = utf8.decode(
      sheets[si].content as List<int>,
      allowMalformed: true,
    );
    if (si > 0) blocks.add(('pagebreak', ''));
    blocks.add(('h2', 'Sheet ${si + 1}'));
    final rows = <String>[];
    for (final row in RegExp(r'<row[^>]*>[\s\S]*?</row>').allMatches(xml)) {
      final cells = <int, String>{};
      var maxCol = -1;
      for (final c in RegExp(
        r'<c r="([A-Z]+)\d+"([^>]*)>([\s\S]*?)</c>',
      ).allMatches(row.group(0)!)) {
        var col = 0;
        for (final ch in c.group(1)!.codeUnits) {
          col = col * 26 + (ch - 64);
        }
        col -= 1;
        final attrs = c.group(2)!;
        final inner = c.group(3)!;
        String value;
        if (attrs.contains('t="s"')) {
          final idx = int.tryParse(_xmlText(inner, 'v')) ?? -1;
          value = idx >= 0 && idx < shared.length ? shared[idx] : '';
        } else if (attrs.contains('t="inlineStr"')) {
          value = _xmlText(inner, 't');
        } else {
          value = _xmlText(inner, 'v');
        }
        cells[col] = value;
        if (col > maxCol) maxCol = col;
      }
      rows.add([for (var i = 0; i <= maxCol; i++) cells[i] ?? ''].join('\t'));
    }
    if (rows.isNotEmpty) blocks.add(('table', rows.join('\n')));
  }
  return blocks;
}

List<(String, String)> csvBlocks(String csv) {
  final rows = <List<String>>[];
  for (final line in csv.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    final cells = <String>[];
    var cur = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          cur.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        cells.add(cur.toString());
        cur = StringBuffer();
      } else {
        cur.write(ch);
      }
    }
    cells.add(cur.toString());
    rows.add(cells);
  }
  return [('table', rows.map((r) => r.join('\t')).join('\n'))];
}

// ---- LaTeX (lightweight preview, not a TeX engine) --------------------------

List<(String, String)> latexBlocks(String tex) {
  const symbols = {
    r'\alpha': 'α',
    r'\beta': 'β',
    r'\gamma': 'γ',
    r'\delta': 'δ',
    r'\epsilon': 'ε',
    r'\theta': 'θ',
    r'\lambda': 'λ',
    r'\mu': 'μ',
    r'\pi': 'π',
    r'\sigma': 'σ',
    r'\phi': 'φ',
    r'\omega': 'ω',
    r'\infty': '∞',
    r'\sum': 'Σ',
    r'\prod': 'Π',
    r'\int': '∫',
    r'\sqrt': '√',
    r'\times': '×',
    r'\cdot': '·',
    r'\leq': '≤',
    r'\geq': '≥',
    r'\neq': '≠',
    r'\approx': '≈',
    r'\rightarrow': '→',
    r'\leftarrow': '←',
    r'\pm': '±',
    r'\div': '÷',
    r'\partial': '∂',
    r'\nabla': '∇',
    r'\in': '∈',
    r'\subset': '⊂',
    r'\cup': '∪',
    r'\cap': '∩',
    r'\forall': '∀',
    r'\exists': '∃',
  };
  String clean(String s) {
    var out = s;
    symbols.forEach((k, v) => out = out.replaceAll(k, v));
    out = out
        .replaceAllMapped(
          RegExp(r'\\frac\{([^{}]*)\}\{([^{}]*)\}'),
          (m) => '(${m.group(1)})/(${m.group(2)})',
        )
        .replaceAllMapped(
          RegExp(r'\\(?:textbf|textit|emph|text|mathrm|mathbf)\{([^{}]*)\}'),
          (m) => m.group(1)!,
        )
        .replaceAll(RegExp(r'\\[a-zA-Z]+\*?(\[[^\]]*\])?'), '')
        .replaceAll(RegExp(r'[{}]'), '')
        .replaceAll(r'\$', r'$')
        .replaceAll(r'\%', '%')
        .replaceAll('~', ' ')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .trim();
    return out;
  }

  final blocks = <(String, String)>[];
  var body = tex;
  final beginDoc = body.indexOf(r'\begin{document}');
  if (beginDoc >= 0) body = body.substring(beginDoc + 16);
  final endDoc = body.indexOf(r'\end{document}');
  if (endDoc >= 0) body = body.substring(0, endDoc);
  final title = RegExp(r'\\title\{([^{}]*)\}').firstMatch(tex)?.group(1);
  if (title != null) blocks.add(('h1', clean(title)));
  final author = RegExp(r'\\author\{([^{}]*)\}').firstMatch(tex)?.group(1);
  if (author != null) blocks.add(('quote', clean(author)));

  final lines = body.split('\n');
  var inMath = false;
  var inItemize = false;
  final mathBuf = <String>[];
  for (final raw in lines) {
    final line = raw.trim();
    if (line.startsWith('%')) continue;
    if (line.contains(r'\begin{itemize}') ||
        line.contains(r'\begin{enumerate}')) {
      inItemize = true;
      continue;
    }
    if (line.contains(r'\end{itemize}') || line.contains(r'\end{enumerate}')) {
      inItemize = false;
      continue;
    }
    if (line.startsWith(r'\begin{equation') ||
        line.startsWith(r'\begin{align') ||
        line == r'\[' ||
        line == r'$$') {
      inMath = true;
      mathBuf.clear();
      continue;
    }
    if (line.startsWith(r'\end{equation') ||
        line.startsWith(r'\end{align') ||
        line == r'\]' ||
        line == r'$$') {
      inMath = false;
      blocks.add(('code', clean(mathBuf.join(' '))));
      continue;
    }
    if (inMath) {
      mathBuf.add(line);
      continue;
    }
    final sec = RegExp(r'\\(section|subsection|subsubsection)\*?\{([^{}]*)\}')
        .firstMatch(line);
    if (sec != null) {
      blocks.add((
        sec.group(1) == 'section' ? 'h1' : 'h2',
        clean(sec.group(2)!),
      ));
      final rest = clean(line.substring(sec.end).replaceAll(r'$', ''));
      if (rest.isNotEmpty) blocks.add(('p', rest));
      continue;
    }
    if (line.startsWith(r'\item')) {
      blocks.add(('li', clean(line.substring(5))));
      continue;
    }
    if (line.isEmpty || line.startsWith(r'\maketitle')) continue;
    final text = clean(line.replaceAll(r'$', ''));
    if (text.isEmpty) continue;
    blocks.add((inItemize ? 'li' : 'p', text));
  }
  if (blocks.isEmpty) blocks.add(('p', clean(body)));
  return blocks;
}

// ---- compare ----------------------------------------------------------------

(String, double) compareTexts(String a, String b) {
  final aLines = a
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  final bLines = b
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  // LCS on lines (bounded).
  final n = aLines.length, m = bLines.length;
  if (n * m > 400000) {
    final aSet = aLines.toSet(), bSet = bLines.toSet();
    final common = aSet.intersection(bSet).length;
    final sim = (aSet.isEmpty && bSet.isEmpty)
        ? 1.0
        : common / math.max(aSet.length, bSet.length);
    return (
      'Large documents: line-set comparison.\n'
          'Common lines: $common of ${aSet.length} / ${bSet.length}',
      sim,
    );
  }
  final dp = List.generate(n + 1, (_) => List.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      dp[i][j] = aLines[i] == bLines[j]
          ? dp[i + 1][j + 1] + 1
          : math.max(dp[i + 1][j], dp[i][j + 1]);
    }
  }
  final out = StringBuffer();
  var i = 0, j = 0, added = 0, removed = 0;
  while (i < n && j < m) {
    if (aLines[i] == bLines[j]) {
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      out.writeln('- ${aLines[i]}');
      removed++;
      i++;
    } else {
      out.writeln('+ ${bLines[j]}');
      added++;
      j++;
    }
  }
  while (i < n) {
    out.writeln('- ${aLines[i++]}');
    removed++;
  }
  while (j < m) {
    out.writeln('+ ${bLines[j++]}');
    added++;
  }
  final sim = (n == 0 && m == 0) ? 1.0 : dp[0][0] / math.max(n, m);
  final header =
      'Lines: A=$n B=$m, common=${dp[0][0]}, removed=$removed, added=$added\n'
      'Similarity: ${(sim * 100).toStringAsFixed(1)}%\n'
      '${removed + added == 0 ? 'No text differences found.' : 'Differences (- only in A, + only in B):'}\n';
  return (header + out.toString(), sim);
}

// ===========================================================================
// UI helpers
// ===========================================================================

class _Res {
  final Uint8List? bytes;
  final String name;
  final String mime;
  final String? text;
  final String? note;
  const _Res({
    this.bytes,
    this.name = 'output.pdf',
    this.mime = 'application/pdf',
    this.text,
    this.note,
  });
  factory _Res.pdf(Uint8List b, String name, {String? note}) =>
      _Res(bytes: b, name: name, note: note);
  factory _Res.text(String t, {String? note}) => _Res(text: t, note: note);
}

enum _FK { text, password, multiline, slider, seg, toggle, number }

class _Field {
  final String key;
  final String ar;
  final String en;
  final _FK kind;
  final Object? initial;
  final List<(String, String, String)>? options; // value, ar, en
  final double min;
  final double max;
  final String? hint;
  const _Field(
    this.key,
    this.ar,
    this.en, {
    this.kind = _FK.text,
    this.initial,
    this.options,
    this.min = 0,
    this.max = 100,
    this.hint,
  });
}

String _s(Map<String, Object?> v, String k) => (v[k] as String? ?? '').trim();
double _d(Map<String, Object?> v, String k) => (v[k] as num?)?.toDouble() ?? 0;
bool _b(Map<String, Object?> v, String k) => v[k] == true;
int _i(Map<String, Object?> v, String k) =>
    v[k] is num ? (v[k] as num).round() : int.tryParse('${v[k]}') ?? 0;

class _FormTool extends StatefulWidget {
  final String titleAr;
  final String titleEn;
  final String noteAr;
  final String noteEn;
  final PickedInput? input;
  final List<String>? pickExts;
  final List<String>? loadTextExts;
  final List<_Field> fields;
  final String actionAr;
  final String actionEn;
  final Future<_Res> Function(PickedInput? file, Map<String, Object?> v) run;
  const _FormTool({
    required this.titleAr,
    required this.titleEn,
    required this.noteAr,
    required this.noteEn,
    required this.input,
    required this.fields,
    required this.actionAr,
    required this.actionEn,
    required this.run,
    this.pickExts,
    this.loadTextExts,
  });
  @override
  State<_FormTool> createState() => _FormToolState();
}

class _FormToolState extends State<_FormTool> {
  PickedInput? _file;
  String? _info;
  String? _output;
  _Res? _last;
  bool _busy = false;
  final Map<String, TextEditingController> _ctrls = {};
  final Map<String, Object?> _vals = {};

  @override
  void initState() {
    super.initState();
    for (final f in widget.fields) {
      switch (f.kind) {
        case _FK.text:
        case _FK.password:
        case _FK.multiline:
        case _FK.number:
          _ctrls[f.key] = TextEditingController(
            text: f.initial?.toString() ?? '',
          );
        case _FK.slider:
          _vals[f.key] = (f.initial as num?)?.toDouble() ?? f.min;
        case _FK.seg:
          _vals[f.key] = f.initial ?? f.options!.first.$1;
        case _FK.toggle:
          _vals[f.key] = f.initial ?? false;
      }
    }
    if (widget.input != null && widget.pickExts != null) {
      _setFile(widget.input!);
    }
  }

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _setFile(PickedInput f) {
    _file = f;
    if (f.ext == 'pdf') {
      try {
        final info = PdfEngine.inspect(f.bytes);
        _info =
            '${tr('الصفحات', 'Pages')}: ${info.pageCount} · '
            '${fmtBytes(f.bytes.length)}'
            '${info.encrypted ? ' · ${tr('محمي', 'Protected')}' : ''}';
      } catch (e) {
        _info = pdfErrorText(e);
      }
    } else {
      _info = fmtBytes(f.bytes.length);
    }
  }

  Map<String, Object?> _collect() {
    final v = Map<String, Object?>.of(_vals);
    _ctrls.forEach((k, c) => v[k] = c.text);
    return v;
  }

  Future<void> _run() async {
    if (widget.pickExts != null && _file == null) {
      snack(context, tr('اختر ملفًا أولًا', 'Choose a file first'));
      return;
    }
    setState(() => _busy = true);
    try {
      final res = await widget.run(_file, _collect());
      if (!mounted) return;
      setState(() {
        _last = res;
        _output = res.text;
      });
      if (res.note != null) snack(context, res.note!);
      if (res.bytes != null) {
        await saveBytes(context, res.bytes!, res.name, mimeType: res.mime);
      }
    } catch (e) {
      if (mounted) snack(context, pdfErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          Text(tr(widget.noteAr, widget.noteEn)),
          const SizedBox(height: 12),
          if (widget.pickExts != null) ...[
            PickFileCard(
              label: tr('اختر ملفًا', 'Choose a file'),
              fileName: _file?.name,
              onPick: () async {
                final f = await pickOne(extensions: widget.pickExts);
                if (f != null && mounted) setState(() => _setFile(f));
              },
            ),
            if (_info != null) ...[
              const SizedBox(height: 8),
              Text(_info!, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 12),
          ],
          if (widget.loadTextExts != null) ...[
            GhostButton(
              label: tr('تحميل من ملف', 'Load from file'),
              icon: Icons.file_open_outlined,
              onTap: () async {
                final f = await pickOne(extensions: widget.loadTextExts);
                if (f == null || !mounted) return;
                final target = widget.fields.firstWhere(
                  (x) => x.kind == _FK.multiline,
                );
                setState(() {
                  _ctrls[target.key]!.text = utf8.decode(
                    f.bytes,
                    allowMalformed: true,
                  );
                });
              },
            ),
            const SizedBox(height: 12),
          ],
          for (final f in widget.fields) ...[
            _fieldWidget(f),
            const SizedBox(height: 12),
          ],
          PrimaryButton(
            label: _busy
                ? tr('جارٍ العمل…', 'Working…')
                : tr(widget.actionAr, widget.actionEn),
            icon: Icons.play_arrow,
            onTap: _busy ? null : _run,
          ),
          if (_last?.bytes != null) ...[
            const SizedBox(height: 10),
            GhostButton(
              label: tr('مشاركة الناتج', 'Share result'),
              icon: Icons.share_outlined,
              onTap: () =>
                  shareBytes(_last!.bytes!, _last!.name, mimeType: _last!.mime),
            ),
          ],
          if (_output != null) ...[
            const SizedBox(height: 14),
            OutputBox(text: _output!, maxLines: 30),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: GhostButton(
                    label: tr('نسخ', 'Copy'),
                    icon: Icons.copy_outlined,
                    onTap: () => copyText(context, _output!),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: GhostButton(
                    label: tr('حفظ كنص', 'Save as text'),
                    icon: Icons.save_outlined,
                    onTap: () => saveBytes(
                      context,
                      Uint8List.fromList(utf8.encode(_output!)),
                      'output.txt',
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

  Widget _fieldWidget(_Field f) {
    switch (f.kind) {
      case _FK.text:
      case _FK.password:
      case _FK.number:
        return TextField(
          controller: _ctrls[f.key],
          obscureText: f.kind == _FK.password,
          keyboardType: f.kind == _FK.number
              ? TextInputType.number
              : TextInputType.text,
          decoration: fieldDeco(tr(f.ar, f.en), hint: f.hint),
        );
      case _FK.multiline:
        return TextField(
          controller: _ctrls[f.key],
          maxLines: 10,
          minLines: 5,
          decoration: fieldDeco(tr(f.ar, f.en), hint: f.hint),
        );
      case _FK.slider:
        return LabeledSlider(
          label: tr(f.ar, f.en),
          value: _d(_vals, f.key),
          min: f.min,
          max: f.max,
          format: (v) =>
              v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1),
          onChanged: (v) => setState(() => _vals[f.key] = v),
        );
      case _FK.seg:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(f.ar, f.en),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            SegControl<String>(
              options: [for (final o in f.options!) (o.$1, tr(o.$2, o.$3))],
              value: _vals[f.key] as String,
              onChanged: (v) => setState(() => _vals[f.key] = v),
            ),
          ],
        );
      case _FK.toggle:
        return Glass(
          radius: 14,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(tr(f.ar, f.en))),
              Switch(
                value: _b(_vals, f.key),
                onChanged: (v) => setState(() => _vals[f.key] = v),
              ),
            ],
          ),
        );
    }
  }
}

_FormTool _pdfForm({
  required String titleAr,
  required String titleEn,
  required String noteAr,
  required String noteEn,
  required PickedInput? input,
  List<_Field> fields = const [],
  String actionAr = 'تنفيذ وحفظ',
  String actionEn = 'Run & save',
  List<String> exts = const ['pdf'],
  required Future<_Res> Function(PickedInput file, Map<String, Object?> v) run,
}) {
  return _FormTool(
    titleAr: titleAr,
    titleEn: titleEn,
    noteAr: noteAr,
    noteEn: noteEn,
    input: input,
    pickExts: exts,
    fields: fields,
    actionAr: actionAr,
    actionEn: actionEn,
    run: (f, v) => run(f!, v),
  );
}

String _out(PickedInput f, String suffix) => '${baseName(f.name)}-$suffix.pdf';

// ---- Page organizer / reorder ----------------------------------------------

class _OrganizerScreen extends StatefulWidget {
  final PickedInput? input;
  final bool full; // organizer (delete/duplicate) vs reorder only
  const _OrganizerScreen({required this.input, required this.full});
  @override
  State<_OrganizerScreen> createState() => _OrganizerScreenState();
}

class _OrganizerScreenState extends State<_OrganizerScreen> {
  PickedInput? _file;
  List<int> _order = [];
  final _rangeCtrl = TextEditingController();

  void _set(PickedInput f) {
    _file = f;
    try {
      _order = List.generate(Pdf2.pageCount(f.bytes), (i) => i);
    } catch (e) {
      _order = [];
      snack(context, pdfErrorText(e));
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _set(widget.input!);
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.full
          ? tr('منظّم الصفحات', 'Page Organizer')
          : tr('إعادة ترتيب الصفحات', 'Reorder Pages'),
      child: ToolBody(
        children: [
          Text(
            tr(
              'حرّك الصفحات بالأسهم${widget.full ? '، احذف أو كرّر أي صفحة' : ''}، أو اكتب الترتيب الجديد.',
              'Move pages with the arrows${widget.full ? ', delete or duplicate any page' : ''}, or type the new order.',
            ),
          ),
          const SizedBox(height: 12),
          PickFileCard(
            label: tr('اختر ملف PDF', 'Choose a PDF'),
            fileName: _file?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _set(f));
            },
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _order.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.description_outlined),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${i + 1}. ${tr('صفحة', 'Page')} ${_order[i] + 1}',
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_upward, size: 19),
                      onPressed: i == 0
                          ? null
                          : () => setState(() {
                              final v = _order.removeAt(i);
                              _order.insert(i - 1, v);
                            }),
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_downward, size: 19),
                      onPressed: i == _order.length - 1
                          ? null
                          : () => setState(() {
                              final v = _order.removeAt(i);
                              _order.insert(i + 1, v);
                            }),
                    ),
                    if (widget.full) ...[
                      IconButton(
                        icon: const Icon(Icons.copy_outlined, size: 19),
                        onPressed: () =>
                            setState(() => _order.insert(i + 1, _order[i])),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 19),
                        onPressed: _order.length <= 1
                            ? null
                            : () => setState(() => _order.removeAt(i)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          if (_file != null) ...[
            Row(
              children: [
                Expanded(
                  child: GhostButton(
                    label: tr('عكس', 'Reverse'),
                    icon: Icons.swap_vert,
                    onTap: () =>
                        setState(() => _order = _order.reversed.toList()),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: GhostButton(
                    label: tr('إعادة ضبط', 'Reset'),
                    icon: Icons.restart_alt,
                    onTap: () => setState(() => _set(_file!)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _rangeCtrl,
              decoration: fieldDeco(
                tr('ترتيب مكتوب (اختياري)', 'Typed order (optional)'),
                hint: '3,1,2',
              ),
            ),
            const SizedBox(height: 12),
            PrimaryButton(
              label: tr('حفظ بالترتيب الجديد', 'Save new order'),
              icon: Icons.save_outlined,
              onTap: () {
                var order = _order;
                if (_rangeCtrl.text.trim().isNotEmpty) {
                  final parsed = parsePageRanges(
                    _rangeCtrl.text,
                    Pdf2.pageCount(_file!.bytes),
                  );
                  if (parsed.isEmpty) {
                    snack(context, tr('ترتيب غير صحيح', 'Invalid order'));
                    return;
                  }
                  order = parsed;
                }
                runPdf(
                  context,
                  () async => PdfEngine.reorderPages(_file!.bytes, order),
                  _out(_file!, 'organized'),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

// ---- Two-PDF tools (interleave / compare) -----------------------------------

class _TwoPdfScreen extends StatefulWidget {
  final String titleAr;
  final String titleEn;
  final String noteAr;
  final String noteEn;
  final PickedInput? input;
  final Future<_Res> Function(PickedInput a, PickedInput b) run;
  const _TwoPdfScreen({
    required this.titleAr,
    required this.titleEn,
    required this.noteAr,
    required this.noteEn,
    required this.input,
    required this.run,
  });
  @override
  State<_TwoPdfScreen> createState() => _TwoPdfScreenState();
}

class _TwoPdfScreenState extends State<_TwoPdfScreen> {
  PickedInput? _a;
  PickedInput? _b;
  String? _output;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _a = widget.input;
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          Text(tr(widget.noteAr, widget.noteEn)),
          const SizedBox(height: 12),
          PickFileCard(
            label: tr('الملف الأول (A)', 'First file (A)'),
            fileName: _a?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _a = f);
            },
          ),
          const SizedBox(height: 10),
          PickFileCard(
            label: tr('الملف الثاني (B)', 'Second file (B)'),
            fileName: _b?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _b = f);
            },
          ),
          const SizedBox(height: 14),
          PrimaryButton(
            label: _busy ? tr('جارٍ العمل…', 'Working…') : tr('تنفيذ', 'Run'),
            icon: Icons.play_arrow,
            onTap: _a == null || _b == null || _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    try {
                      final res = await widget.run(_a!, _b!);
                      if (!context.mounted) return;
                      setState(() => _output = res.text);
                      if (res.note != null) snack(context, res.note!);
                      if (res.bytes != null) {
                        await saveBytes(
                          context,
                          res.bytes!,
                          res.name,
                          mimeType: res.mime,
                        );
                      }
                    } catch (e) {
                      if (context.mounted) snack(context, pdfErrorText(e));
                    } finally {
                      if (mounted) setState(() => _busy = false);
                    }
                  },
          ),
          if (_output != null) ...[
            const SizedBox(height: 14),
            OutputBox(text: _output!, maxLines: 30),
            const SizedBox(height: 10),
            GhostButton(
              label: tr('نسخ التقرير', 'Copy report'),
              icon: Icons.copy_outlined,
              onTap: () => copyText(context, _output!),
            ),
          ],
        ],
      ),
    );
  }
}

// ---- Viewer / presentation / screenshot (text-layer based) ------------------

class _ViewerScreen extends StatefulWidget {
  final PickedInput? input;
  final String mode; // viewer | presentation | screenshot
  const _ViewerScreen({required this.input, required this.mode});
  @override
  State<_ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<_ViewerScreen> {
  PickedInput? _file;
  List<String> _pages = [];
  int _page = 0;
  double _zoom = 16;
  final _searchCtrl = TextEditingController();
  final _captureKey = GlobalKey();

  void _set(PickedInput f) {
    try {
      _pages = Pdf2.extractTextPages(f.bytes);
      _page = 0;
      _file = f;
    } catch (e) {
      snack(context, pdfErrorText(e));
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _set(widget.input!);
  }

  String get _title => switch (widget.mode) {
    'presentation' => tr('وضع العرض', 'Presentation Mode'),
    'screenshot' => tr('لقطة صفحة PDF', 'PDF Screenshot'),
    _ => tr('عارض PDF', 'PDF Viewer'),
  };

  @override
  Widget build(BuildContext context) {
    final dark = widget.mode == 'presentation';
    final pageText = _pages.isEmpty
        ? ''
        : (_pages[_page].isEmpty
              ? tr(
                  '(لا نص قابل للاستخراج في هذه الصفحة)',
                  '(no extractable text on this page)',
                )
              : _pages[_page]);
    final query = _searchCtrl.text.trim().toLowerCase();
    final hits = query.isEmpty
        ? 0
        : _pages.join('\n').toLowerCase().split(query).length - 1;
    return ToolScaffold(
      title: _title,
      child: ToolBody(
        children: [
          Text(
            tr(
              'يعرض طبقة النص في الملف (لا يوجد محرك رسم صفحات دون اتصال)، فالصور والتخطيط الدقيق لا يظهران.',
              'Shows the file text layer (no offline page renderer), so images and exact layout are not shown.',
            ),
          ),
          const SizedBox(height: 12),
          PickFileCard(
            label: tr('اختر ملف PDF', 'Choose a PDF'),
            fileName: _file?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _set(f));
            },
          ),
          if (_pages.isNotEmpty) ...[
            const SizedBox(height: 12),
            if (widget.mode == 'viewer') ...[
              TextField(
                controller: _searchCtrl,
                decoration: fieldDeco(tr('بحث في النص', 'Search text')),
                onChanged: (_) => setState(() {}),
              ),
              if (query.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${tr('النتائج', 'Matches')}: $hits',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              LabeledSlider(
                label: tr('حجم الخط', 'Zoom (font size)'),
                value: _zoom,
                min: 11,
                max: 30,
                format: (v) => '${v.round()}',
                onChanged: (v) => setState(() => _zoom = v),
              ),
            ],
            GestureDetector(
              onTapUp: widget.mode == 'presentation'
                  ? (d) {
                      final w = MediaQuery.of(context).size.width;
                      setState(() {
                        if (d.localPosition.dx > w / 2) {
                          _page = math.min(_page + 1, _pages.length - 1);
                        } else {
                          _page = math.max(_page - 1, 0);
                        }
                      });
                    }
                  : null,
              child: RepaintBoundary(
                key: _captureKey,
                child: Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(minHeight: 380),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: dark ? const Color(0xFF101014) : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: SelectableText(
                    pageText,
                    style: TextStyle(
                      fontSize: dark ? 22 : _zoom,
                      height: 1.55,
                      color: dark ? Colors.white : Colors.black87,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: GhostButton(
                    label: tr('السابقة', 'Previous'),
                    icon: Icons.chevron_left,
                    onTap: _page == 0 ? null : () => setState(() => _page--),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    '${_page + 1} / ${_pages.length}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Expanded(
                  child: GhostButton(
                    label: tr('التالية', 'Next'),
                    icon: Icons.chevron_right,
                    onTap: _page >= _pages.length - 1
                        ? null
                        : () => setState(() => _page++),
                  ),
                ),
              ],
            ),
            if (widget.mode == 'screenshot') ...[
              const SizedBox(height: 12),
              PrimaryButton(
                label: tr('حفظ لقطة PNG', 'Save PNG screenshot'),
                icon: Icons.photo_camera_outlined,
                onTap: () async {
                  final png = await capturePng(_captureKey);
                  if (png != null && context.mounted) {
                    await saveBytes(
                      context,
                      png,
                      '${baseName(_file!.name)}-page${_page + 1}.png',
                      mimeType: 'image/png',
                    );
                  }
                },
              ),
            ],
          ],
        ],
      ),
    );
  }
}

// ---- Draw pad (sign / annotate / redact) ------------------------------------

class _Pad extends StatefulWidget {
  final bool rectMode;
  final void Function(
    List<List<(double, double)>> strokes,
    List<(double, double, double, double)> rects,
  )
  onChanged;
  const _Pad({required this.rectMode, required this.onChanged});
  @override
  State<_Pad> createState() => _PadState();
}

class _PadState extends State<_Pad> {
  final List<List<(double, double)>> _strokes = [];
  final List<(double, double, double, double)> _rects = [];
  (double, double)? _rectStart;
  (double, double, double, double)? _liveRect;

  void _emit() => widget.onChanged(_strokes, _rects);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final w = c.maxWidth;
            const h = 300.0;
            (double, double) norm(Offset o) =>
                ((o.dx / w).clamp(0.0, 1.0), (o.dy / h).clamp(0.0, 1.0));
            return GestureDetector(
              onPanStart: (d) {
                final p = norm(d.localPosition);
                setState(() {
                  if (widget.rectMode) {
                    _rectStart = p;
                    _liveRect = (p.$1, p.$2, 0, 0);
                  } else {
                    _strokes.add([p]);
                  }
                });
              },
              onPanUpdate: (d) {
                final p = norm(d.localPosition);
                setState(() {
                  if (widget.rectMode && _rectStart != null) {
                    final s = _rectStart!;
                    _liveRect = (
                      math.min(s.$1, p.$1),
                      math.min(s.$2, p.$2),
                      (p.$1 - s.$1).abs(),
                      (p.$2 - s.$2).abs(),
                    );
                  } else if (_strokes.isNotEmpty) {
                    _strokes.last.add(p);
                  }
                });
              },
              onPanEnd: (_) {
                setState(() {
                  if (widget.rectMode &&
                      _liveRect != null &&
                      _liveRect!.$3 > 0.01 &&
                      _liveRect!.$4 > 0.01) {
                    _rects.add(_liveRect!);
                  }
                  _liveRect = null;
                  _rectStart = null;
                });
                _emit();
              },
              child: Container(
                width: w,
                height: h,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.black26),
                ),
                child: CustomPaint(
                  painter: _PadPainter(_strokes, [
                    ..._rects,
                    ?_liveRect,
                  ], widget.rectMode),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: GhostButton(
                label: tr('تراجع', 'Undo'),
                icon: Icons.undo,
                onTap: () => setState(() {
                  if (widget.rectMode && _rects.isNotEmpty) _rects.removeLast();
                  if (!widget.rectMode && _strokes.isNotEmpty) {
                    _strokes.removeLast();
                  }
                  _emit();
                }),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: GhostButton(
                label: tr('مسح', 'Clear'),
                icon: Icons.clear,
                onTap: () => setState(() {
                  _strokes.clear();
                  _rects.clear();
                  _emit();
                }),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PadPainter extends CustomPainter {
  final List<List<(double, double)>> strokes;
  final List<(double, double, double, double)> rects;
  final bool rectMode;
  _PadPainter(this.strokes, this.rects, this.rectMode);
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = rectMode ? Colors.red : Colors.black
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final (x, y, w, h) in rects) {
      final r = Rect.fromLTWH(
        x * size.width,
        y * size.height,
        w * size.width,
        h * size.height,
      );
      canvas.drawRect(
        r,
        Paint()..color = Colors.black.withValues(alpha: rectMode ? 0.85 : 0.3),
      );
      canvas.drawRect(r, line);
    }
    for (final stroke in strokes) {
      for (var i = 1; i < stroke.length; i++) {
        canvas.drawLine(
          Offset(stroke[i - 1].$1 * size.width, stroke[i - 1].$2 * size.height),
          Offset(stroke[i].$1 * size.width, stroke[i].$2 * size.height),
          line,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_PadPainter old) => true;
}

img.Image _strokesToImage(List<List<(double, double)>> strokes) {
  const w = 720, h = 300;
  final image = img.Image(width: w, height: h, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(0, 0, 0, 0));
  for (final stroke in strokes) {
    for (var i = 1; i < stroke.length; i++) {
      img.drawLine(
        image,
        x1: (stroke[i - 1].$1 * w).round(),
        y1: (stroke[i - 1].$2 * h).round(),
        x2: (stroke[i].$1 * w).round(),
        y2: (stroke[i].$2 * h).round(),
        color: img.ColorRgba8(10, 10, 60, 255),
        thickness: 4,
      );
    }
  }
  return image;
}

class _CanvasScreen extends StatefulWidget {
  final String kind; // sign | annotate | redact
  final PickedInput? input;
  const _CanvasScreen({required this.kind, required this.input});
  @override
  State<_CanvasScreen> createState() => _CanvasScreenState();
}

class _CanvasScreenState extends State<_CanvasScreen> {
  PickedInput? _file;
  int _pageCount = 1;
  double _page = 1;
  String _mode = 'draw';
  List<List<(double, double)>> _strokes = [];
  List<(double, double, double, double)> _rects = [];
  final _textCtrl = TextEditingController();
  double _x = 55, _y = 78, _w = 35;

  void _set(PickedInput f) {
    try {
      _pageCount = Pdf2.pageCount(f.bytes);
      _file = f;
      _page = _pageCount.toDouble();
    } catch (e) {
      snack(context, pdfErrorText(e));
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _set(widget.input!);
    if (widget.kind == 'redact') _mode = 'rect';
  }

  String get _title => switch (widget.kind) {
    'sign' => tr('توقيع PDF', 'Sign PDF'),
    'redact' => tr('حجب آمن في PDF', 'Redact PDF (secure)'),
    _ => tr('التعليق على PDF', 'PDF Annotator'),
  };

  String get _note => switch (widget.kind) {
    'sign' => tr(
      'ارسم توقيعك أو اكتبه، وسيُختم كصورة على الصفحة المختارة. هذا توقيع مرئي وليس توقيعًا رقميًا بشهادة.',
      'Draw or type your signature; it is stamped as an image on the chosen page. This is a visible signature, not a certificate-based digital signature.',
    ),
    'redact' => tr(
      'اسحب مستطيلات سوداء فوق ما تريد حجبه، واكتب كلمة لحذف عمليات النص التي تحتويها من الملف نفسه. راجع الناتج دائمًا قبل المشاركة.',
      'Drag black boxes over what to hide, and enter a word to remove the text operations containing it from the file itself. Always review the result before sharing.',
    ),
    _ => tr(
      'ظلّل بمستطيلات، أو ارسم، أو أضف ملاحظة لاصقة على الصفحة المختارة.',
      'Highlight with rectangles, draw freehand, or add a sticky note on the chosen page.',
    ),
  };

  @override
  Widget build(BuildContext context) {
    final rectMode = _mode == 'rect' || _mode == 'highlight';
    return ToolScaffold(
      title: _title,
      child: ToolBody(
        children: [
          Text(_note),
          const SizedBox(height: 12),
          PickFileCard(
            label: tr('اختر ملف PDF', 'Choose a PDF'),
            fileName: _file?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _set(f));
            },
          ),
          if (_file != null) ...[
            const SizedBox(height: 12),
            LabeledSlider(
              label: tr('الصفحة', 'Page'),
              value: _page,
              min: 1,
              max: math.max(1, _pageCount).toDouble(),
              divisions: math.max(1, _pageCount - 1),
              format: (v) => '${v.round()} / $_pageCount',
              onChanged: (v) => setState(() => _page = v),
            ),
            if (widget.kind == 'annotate') ...[
              SegControl<String>(
                options: [
                  ('highlight', tr('تظليل', 'Highlight')),
                  ('draw', tr('رسم', 'Draw')),
                  ('note', tr('ملاحظة', 'Note')),
                ],
                value: _mode,
                onChanged: (v) => setState(() => _mode = v),
              ),
              const SizedBox(height: 12),
            ],
            if (widget.kind == 'sign') ...[
              SegControl<String>(
                options: [
                  ('draw', tr('رسم', 'Draw')),
                  ('type', tr('كتابة', 'Type')),
                ],
                value: _mode,
                onChanged: (v) => setState(() => _mode = v),
              ),
              const SizedBox(height: 12),
            ],
            if (_mode != 'note' && _mode != 'type')
              _Pad(
                rectMode: rectMode,
                onChanged: (s, r) {
                  _strokes = s;
                  _rects = r;
                },
              ),
            if (_mode == 'note' ||
                _mode == 'type' ||
                widget.kind == 'redact') ...[
              const SizedBox(height: 12),
              TextField(
                controller: _textCtrl,
                decoration: fieldDeco(switch (widget.kind) {
                  'redact' => tr(
                    'كلمة لحذف نصها من الملف (اختياري)',
                    'Word whose text to remove from the file (optional)',
                  ),
                  'sign' => tr('اسم التوقيع', 'Signature name'),
                  _ => tr('نص الملاحظة', 'Note text'),
                }),
              ),
            ],
            if (widget.kind == 'sign') ...[
              LabeledSlider(
                label: tr('الموضع الأفقي ٪', 'Horizontal position %'),
                value: _x,
                min: 0,
                max: 85,
                format: (v) => '${v.round()}%',
                onChanged: (v) => setState(() => _x = v),
              ),
              LabeledSlider(
                label: tr('الموضع الرأسي ٪', 'Vertical position %'),
                value: _y,
                min: 0,
                max: 92,
                format: (v) => '${v.round()}%',
                onChanged: (v) => setState(() => _y = v),
              ),
              LabeledSlider(
                label: tr('العرض ٪', 'Width %'),
                value: _w,
                min: 10,
                max: 80,
                format: (v) => '${v.round()}%',
                onChanged: (v) => setState(() => _w = v),
              ),
            ],
            const SizedBox(height: 14),
            PrimaryButton(
              label: tr('تطبيق وحفظ', 'Apply & save'),
              icon: Icons.save_outlined,
              onTap: _apply,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _apply() async {
    final file = _file!;
    final page = _page.round() - 1;
    try {
      late final Uint8List out;
      String? note;
      switch (widget.kind) {
        case 'sign':
          if (_mode == 'type') {
            if (_textCtrl.text.trim().isEmpty) {
              snack(context, tr('اكتب الاسم', 'Type the name'));
              return;
            }
            final sizes = Pdf2.pageSizes(file.bytes);
            final (w, h, _) = sizes[page];
            out = Pdf2.overlayText(
              file.bytes,
              (i, pw, ph) => i == page
                  ? [
                      (
                        _textCtrl.text.trim(),
                        pw * _x / 100,
                        ph * (1 - _y / 100),
                        26,
                        0,
                        false,
                      ),
                    ]
                  : null,
              oblique: true,
              color: (0.05, 0.05, 0.35),
            );
            assert(w > 0 && h > 0);
          } else {
            if (_strokes.isEmpty) {
              snack(
                context,
                tr('ارسم التوقيع أولًا', 'Draw the signature first'),
              );
              return;
            }
            out = Pdf2.stampImage(
              file.bytes,
              page,
              _strokesToImage(_strokes),
              nx: _x / 100,
              ny: _y / 100,
              nw: _w / 100,
            );
          }
        case 'redact':
          final (bytes, removed) = Pdf2.redact(
            file.bytes,
            pageIndex: page,
            rects: _rects,
            term: _textCtrl.text.trim(),
          );
          out = bytes;
          note = tr(
            'حُذفت $removed عملية نص تحتوي الكلمة',
            'Removed $removed text operation(s) containing the word',
          );
        default: // annotate
          if (_mode == 'note') {
            if (_textCtrl.text.trim().isEmpty) {
              snack(context, tr('اكتب الملاحظة', 'Type the note'));
              return;
            }
            out = Pdf2.addNote(file.bytes, page, _textCtrl.text.trim());
          } else if (_mode == 'highlight') {
            out = Pdf2.drawOnPage(
              file.bytes,
              page,
              rects: _rects,
              color: (1, 0.85, 0),
              fillRects: true,
              opacity: 0.4,
            );
          } else {
            out = Pdf2.drawOnPage(
              file.bytes,
              page,
              strokes: _strokes,
              color: (0.85, 0.1, 0.1),
              lineWidth: 2.5,
            );
          }
      }
      if (note != null && mounted) snack(context, note);
      if (mounted) {
        await saveBytes(
          context,
          out,
          _out(file, widget.kind),
          mimeType: 'application/pdf',
        );
      }
    } catch (e) {
      if (mounted) snack(context, pdfErrorText(e));
    }
  }
}

// ---- LaTeX editor -------------------------------------------------------------

class _LatexScreen extends StatefulWidget {
  final PickedInput? input;
  const _LatexScreen({required this.input});
  @override
  State<_LatexScreen> createState() => _LatexScreenState();
}

class _LatexScreenState extends State<_LatexScreen> {
  final _ctrl = TextEditingController(
    text: r'''\documentclass{article}
\title{My Document}
\author{Author}
\begin{document}
\maketitle
\section{Introduction}
The energy is $E = mc^2$ and $\alpha + \beta = \gamma$.
\begin{equation}
\frac{a}{b} + \sqrt{x} = \int_0^1 f(x) dx
\end{equation}
\begin{itemize}
\item First point
\item Second point
\end{itemize}
\end{document}
''',
  );
  bool _preview = false;

  @override
  Widget build(BuildContext context) {
    final blocks = latexBlocks(_ctrl.text);
    return ToolScaffold(
      title: tr('محرر LaTeX', 'LaTeX Editor'),
      child: ToolBody(
        children: [
          Text(
            tr(
              'حرّر LaTeX وعاين النص والمعادلات البسيطة وصدّر .tex أو PDF. لا يوجد مترجم TeX كامل دون اتصال، فالمعاينة وPDF تقريب نصي.',
              'Edit LaTeX, preview text and simple math, export .tex or PDF. No full TeX compiler is available offline, so preview and PDF are a text approximation.',
            ),
          ),
          const SizedBox(height: 12),
          GhostButton(
            label: tr('فتح ملف .tex', 'Open .tex file'),
            icon: Icons.file_open_outlined,
            onTap: () async {
              final f = await pickOne(extensions: ['tex', 'txt']);
              if (f != null && mounted) {
                setState(
                  () => _ctrl.text = utf8.decode(f.bytes, allowMalformed: true),
                );
              }
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            maxLines: 16,
            minLines: 10,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            decoration: fieldDeco('LaTeX'),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          SegControl<bool>(
            options: [
              (false, tr('المصدر', 'Source')),
              (true, tr('معاينة', 'Preview')),
            ],
            value: _preview,
            onChanged: (v) => setState(() => _preview = v),
          ),
          if (_preview) ...[
            const SizedBox(height: 12),
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (kind, text) in blocks)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        kind == 'li' ? '•  $text' : text,
                        style: TextStyle(
                          fontSize: switch (kind) {
                            'h1' => 22,
                            'h2' => 18,
                            'code' => 15,
                            _ => 15,
                          },
                          fontWeight: kind.startsWith('h')
                              ? FontWeight.w700
                              : null,
                          fontFamily: kind == 'code' ? 'monospace' : null,
                          fontStyle: kind == 'quote' ? FontStyle.italic : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: GhostButton(
                  label: tr('حفظ .tex', 'Save .tex'),
                  icon: Icons.save_outlined,
                  onTap: () => saveBytes(
                    context,
                    Uint8List.fromList(utf8.encode(_ctrl.text)),
                    'document.tex',
                    mimeType: 'text/x-tex',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: PrimaryButton(
                  label: tr('تصدير PDF', 'Export PDF'),
                  icon: Icons.picture_as_pdf_outlined,
                  onTap: () async {
                    try {
                      final bytes = await blocksToPdf(blocks);
                      if (context.mounted) {
                        await saveBytes(
                          context,
                          bytes,
                          'document.pdf',
                          mimeType: 'application/pdf',
                        );
                      }
                    } catch (e) {
                      if (context.mounted) snack(context, pdfErrorText(e));
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---- Metadata editor ----------------------------------------------------------

class _MetadataScreen extends StatefulWidget {
  final PickedInput? input;
  const _MetadataScreen({required this.input});
  @override
  State<_MetadataScreen> createState() => _MetadataScreenState();
}

class _MetadataScreenState extends State<_MetadataScreen> {
  PickedInput? _file;
  final Map<String, TextEditingController> _ctrls = {
    for (final k in ['Title', 'Author', 'Subject', 'Keywords', 'Creator'])
      k: TextEditingController(),
  };
  String _extra = '';

  void _set(PickedInput f) {
    try {
      final meta = Pdf2.metadata(f.bytes);
      _ctrls.forEach((k, c) => c.text = meta[k] ?? '');
      _extra = [
        if (meta['Producer'] != null) 'Producer: ${meta['Producer']}',
        if (meta['CreationDate'] != null)
          'CreationDate: ${meta['CreationDate']}',
        if (meta['ModDate'] != null) 'ModDate: ${meta['ModDate']}',
      ].join('\n');
      _file = f;
    } catch (e) {
      snack(context, pdfErrorText(e));
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _set(widget.input!);
  }

  @override
  Widget build(BuildContext context) {
    const labels = {
      'Title': ('العنوان', 'Title'),
      'Author': ('المؤلف', 'Author'),
      'Subject': ('الموضوع', 'Subject'),
      'Keywords': ('الكلمات المفتاحية', 'Keywords'),
      'Creator': ('المنشئ', 'Creator'),
    };
    return ToolScaffold(
      title: tr('بيانات PDF', 'PDF Metadata'),
      child: ToolBody(
        children: [
          Text(
            tr(
              'اعرض وعدّل عنوان الملف ومؤلفه وباقي بياناته. اترك الحقل فارغًا لحذفه.',
              'View and edit the title, author and other document info. Leave a field empty to remove it.',
            ),
          ),
          const SizedBox(height: 12),
          PickFileCard(
            label: tr('اختر ملف PDF', 'Choose a PDF'),
            fileName: _file?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _set(f));
            },
          ),
          if (_file != null) ...[
            const SizedBox(height: 12),
            for (final e in labels.entries) ...[
              TextField(
                controller: _ctrls[e.key],
                decoration: fieldDeco(tr(e.value.$1, e.value.$2)),
              ),
              const SizedBox(height: 10),
            ],
            if (_extra.isNotEmpty) ...[
              OutputBox(text: _extra),
              const SizedBox(height: 12),
            ],
            PrimaryButton(
              label: tr('حفظ البيانات', 'Save metadata'),
              icon: Icons.save_outlined,
              onTap: () => runPdf(
                context,
                () async => Pdf2.setMetadata(_file!.bytes, {
                  for (final e in _ctrls.entries) e.key: e.value.text,
                }),
                _out(_file!, 'meta'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---- Attachment extractor -----------------------------------------------------

class _AttachmentsScreen extends StatefulWidget {
  final PickedInput? input;
  const _AttachmentsScreen({required this.input});
  @override
  State<_AttachmentsScreen> createState() => _AttachmentsScreenState();
}

class _AttachmentsScreenState extends State<_AttachmentsScreen> {
  PickedInput? _file;
  List<(String, Uint8List)> _items = [];

  void _set(PickedInput f) {
    try {
      _items = Pdf2.attachments(f.bytes);
      _file = f;
    } catch (e) {
      snack(context, pdfErrorText(e));
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _set(widget.input!);
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('استخراج مرفقات PDF', 'PDF Attachment Extractor'),
      child: ToolBody(
        children: [
          Text(
            tr(
              'اعرض الملفات المدمجة داخل PDF واحفظها.',
              'List and save files embedded inside the PDF.',
            ),
          ),
          const SizedBox(height: 12),
          PickFileCard(
            label: tr('اختر ملف PDF', 'Choose a PDF'),
            fileName: _file?.name,
            onPick: () async {
              final f = await pickOne(extensions: ['pdf']);
              if (f != null && mounted) setState(() => _set(f));
            },
          ),
          const SizedBox(height: 12),
          if (_file != null && _items.isEmpty)
            Text(tr('لا مرفقات في هذا الملف.', 'No attachments in this file.')),
          for (final (name, bytes) in _items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.attach_file),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '$name · ${fmtBytes(bytes.length)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.save_outlined),
                      onPressed: () => saveBytes(context, bytes, name),
                    ),
                    IconButton(
                      icon: const Icon(Icons.share_outlined),
                      onPressed: () => shareBytes(bytes, name),
                    ),
                  ],
                ),
              ),
            ),
          if (_items.length > 1)
            PrimaryButton(
              label: tr('حفظ الكل ZIP', 'Save all as ZIP'),
              icon: Icons.folder_zip_outlined,
              onTap: () => saveBytes(
                context,
                zipOf({for (final (n, b) in _items) n: b}),
                '${baseName(_file!.name)}-attachments.zip',
                mimeType: 'application/zip',
              ),
            ),
        ],
      ),
    );
  }
}

// ===========================================================================
// Tool screens
// ===========================================================================

const _posOptions = <(String, String, String)>[
  ('bottom-center', 'أسفل وسط', 'Bottom center'),
  ('bottom-left', 'أسفل يسار', 'Bottom left'),
  ('bottom-right', 'أسفل يمين', 'Bottom right'),
  ('top-center', 'أعلى وسط', 'Top center'),
  ('top-right', 'أعلى يمين', 'Top right'),
];

Widget addDateScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إضافة تاريخ إلى PDF',
  titleEn: 'Add Date to PDF',
  noteAr: 'اختم تاريخ اليوم على كل صفحة.',
  noteEn: 'Stamp today\'s date on every page.',
  input: i,
  fields: const [
    _Field('prefix', 'نص قبل التاريخ', 'Text before date', hint: 'Date: '),
    _Field(
      'pos',
      'الموضع',
      'Position',
      kind: _FK.seg,
      initial: 'bottom-right',
      options: [
        ('bottom-right', 'أسفل يمين', 'Bottom right'),
        ('bottom-left', 'أسفل يسار', 'Bottom left'),
        ('top-right', 'أعلى يمين', 'Top right'),
      ],
    ),
    _Field(
      'size',
      'حجم الخط',
      'Font size',
      kind: _FK.slider,
      initial: 11,
      min: 7,
      max: 24,
    ),
  ],
  run: (f, v) async => _Res.pdf(
    Pdf2.dateStamp(
      f.bytes,
      prefix: _s(v, 'prefix'),
      position: _s(v, 'pos'),
      size: _d(v, 'size'),
    ),
    _out(f, 'dated'),
  ),
);

Widget addMarginsScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إضافة هوامش إلى PDF',
  titleEn: 'Add Margins to PDF',
  noteAr:
      'أضف مساحة بيضاء حول الصفحات للتجليد أو الملاحظات (بالنقاط، 72 = بوصة).',
  noteEn: 'Add white space around pages for binding or notes (points; 72 = 1 inch).',
  input: i,
  fields: const [
    _Field(
      'all',
      'هامش لكل الجهات',
      'Margin on all sides',
      kind: _FK.slider,
      initial: 36,
      min: 0,
      max: 144,
    ),
    _Field(
      'left',
      'هامش أيسر إضافي (تجليد)',
      'Extra left margin (binding)',
      kind: _FK.slider,
      initial: 0,
      min: 0,
      max: 108,
    ),
  ],
  run: (f, v) async => _Res.pdf(
    Pdf2.addMargins(
      f.bytes,
      left: _d(v, 'all') + _d(v, 'left'),
      right: _d(v, 'all'),
      top: _d(v, 'all'),
      bottom: _d(v, 'all'),
    ),
    _out(f, 'margins'),
  ),
);

Widget addPageNumbersScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إضافة أرقام صفحات',
  titleEn: 'Add Page Numbers',
  noteAr: 'أرقام منسقة: استخدم {n} للرقم و{total} للمجموع، مثل «Page {n} of {total}».',
  noteEn: 'Formatted numbers: use {n} for the number and {total} for the count, e.g. "Page {n} of {total}".',
  input: i,
  fields: const [
    _Field('format', 'الصيغة', 'Format', initial: '{n}'),
    _Field(
      'pos',
      'الموضع',
      'Position',
      kind: _FK.seg,
      initial: 'bottom-center',
      options: _posOptions,
    ),
    _Field('start', 'ابدأ من', 'Start at', kind: _FK.number, initial: '1'),
    _Field(
      'skip',
      'تخطَّ أول صفحات',
      'Skip first pages',
      kind: _FK.number,
      initial: '0',
    ),
    _Field(
      'size',
      'حجم الخط',
      'Font size',
      kind: _FK.slider,
      initial: 11,
      min: 7,
      max: 24,
    ),
  ],
  run: (f, v) async => _Res.pdf(
    Pdf2.pageNumbers(
      f.bytes,
      format: _s(v, 'format').isEmpty ? '{n}' : _s(v, 'format'),
      position: _s(v, 'pos'),
      startAt: _i(v, 'start'),
      skipFirst: _i(v, 'skip'),
      size: _d(v, 'size'),
    ),
    _out(f, 'numbered'),
  ),
);

Widget addWatermarkScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إضافة علامة مائية',
  titleEn: 'Add Watermark',
  noteAr: 'ختم نصي مائل على كل صفحة. النص اللاتيني فقط (خط Helvetica).',
  noteEn:
      'Diagonal text stamp on every page. Latin text only (Helvetica font).',
  input: i,
  fields: const [
    _Field('text', 'نص العلامة', 'Watermark text', initial: 'CONFIDENTIAL'),
    _Field(
      'size',
      'الحجم',
      'Size',
      kind: _FK.slider,
      initial: 54,
      min: 18,
      max: 110,
    ),
    _Field(
      'opacity',
      'الشفافية ٪',
      'Opacity %',
      kind: _FK.slider,
      initial: 18,
      min: 5,
      max: 80,
    ),
    _Field(
      'angle',
      'الزاوية',
      'Angle',
      kind: _FK.slider,
      initial: 45,
      min: -60,
      max: 60,
    ),
    _Field('tiled', 'مكررة على الصفحة', 'Tiled across page', kind: _FK.toggle),
  ],
  run: (f, v) async {
    if (_s(v, 'text').isEmpty) throw PdfException('Enter watermark text');
    return _Res.pdf(
      Pdf2.watermark(
        f.bytes,
        _s(v, 'text'),
        size: _d(v, 'size'),
        opacity: _d(v, 'opacity') / 100,
        angle: _d(v, 'angle'),
        tiled: _b(v, 'tiled'),
      ),
      _out(f, 'watermarked'),
    );
  },
);

Widget batesScreen(PickedInput? i) => _pdfForm(
  titleAr: 'ترقيم Bates',
  titleEn: 'Bates Numbering',
  noteAr: 'ترقيم قانوني متسلسل على كل صفحة، مثل ABC000001.',
  noteEn: 'Sequential legal numbering on every page, e.g. ABC000001.',
  input: i,
  fields: const [
    _Field('prefix', 'البادئة', 'Prefix', hint: 'ABC'),
    _Field('start', 'ابدأ من', 'Start at', kind: _FK.number, initial: '1'),
    _Field(
      'digits',
      'عدد الخانات',
      'Digits',
      kind: _FK.slider,
      initial: 6,
      min: 3,
      max: 10,
    ),
    _Field(
      'pos',
      'الموضع',
      'Position',
      kind: _FK.seg,
      initial: 'bottom-right',
      options: [
        ('bottom-right', 'أسفل يمين', 'Bottom right'),
        ('bottom-left', 'أسفل يسار', 'Bottom left'),
        ('top-right', 'أعلى يمين', 'Top right'),
      ],
    ),
  ],
  run: (f, v) async => _Res.pdf(
    Pdf2.bates(
      f.bytes,
      prefix: _s(v, 'prefix'),
      startAt: _i(v, 'start'),
      digits: _d(v, 'digits').round(),
      position: _s(v, 'pos'),
    ),
    _out(f, 'bates'),
  ),
);

Widget changePasswordScreen(PickedInput? i) => _pdfForm(
  titleAr: 'تغيير كلمة مرور PDF',
  titleEn: 'Change PDF Password',
  noteAr: 'افتح بكلمة المرور الحالية ثم احمِ بكلمة جديدة (AES-128). اترك الجديدة فارغة لإزالة الحماية.',
  noteEn: 'Unlock with the current password, then protect with a new one (AES-128). Leave the new one empty to remove protection.',
  input: i,
  fields: const [
    _Field(
      'old',
      'كلمة المرور الحالية',
      'Current password',
      kind: _FK.password,
    ),
    _Field('new', 'كلمة المرور الجديدة', 'New password', kind: _FK.password),
  ],
  run: (f, v) async {
    final unlocked = PdfEngine.unlock(f.bytes, _s(v, 'old'));
    final np = _s(v, 'new');
    return _Res.pdf(
      np.isEmpty
          ? unlocked
          : Pdf2.protect(unlocked, userPassword: np, ownerPassword: np),
      _out(f, 'password-changed'),
    );
  },
);

Widget compareScreen(PickedInput? i) => _TwoPdfScreen(
  titleAr: 'مقارنة ملفي PDF',
  titleEn: 'Compare PDFs',
  noteAr: 'قارن طبقة النص في ملفين: الأسطر المضافة والمحذوفة ونسبة التشابه.',
  noteEn: 'Compare the text layer of two PDFs: added/removed lines and similarity score.',
  input: i,
  run: (a, b) async {
    final aText = Pdf2.extractTextPages(a.bytes).join('\n');
    final bText = Pdf2.extractTextPages(b.bytes).join('\n');
    final (diff, _) = compareTexts(aText, bText);
    return _Res.text(
      'A: ${a.name} (${Pdf2.pageCount(a.bytes)} pages, ${fmtBytes(a.bytes.length)})\n'
      'B: ${b.name} (${Pdf2.pageCount(b.bytes)} pages, ${fmtBytes(b.bytes.length)})\n\n$diff',
    );
  },
);

Widget cropScreen(PickedInput? i) => _pdfForm(
  titleAr: 'قص PDF',
  titleEn: 'Crop PDF',
  noteAr: 'اقصص الهوامش من كل صفحة (بالنقاط). القص يغيّر صندوق الصفحة؛ المحتوى خارج الصندوق لا يظهر لكنه قد يبقى في الملف.',
  noteEn: 'Trim margins from every page (points). Cropping changes the page box; content outside the box is hidden but may remain in the file.',
  input: i,
  fields: const [
    _Field(
      'all',
      'قص من كل الجهات',
      'Crop all sides',
      kind: _FK.slider,
      initial: 36,
      min: 0,
      max: 200,
    ),
    _Field(
      'top',
      'قص علوي إضافي',
      'Extra top crop',
      kind: _FK.slider,
      initial: 0,
      min: 0,
      max: 200,
    ),
    _Field(
      'bottom',
      'قص سفلي إضافي',
      'Extra bottom crop',
      kind: _FK.slider,
      initial: 0,
      min: 0,
      max: 200,
    ),
    _Field(
      'pages',
      'صفحات محددة (اختياري)',
      'Specific pages (optional)',
      hint: '1-3, 5',
    ),
  ],
  run: (f, v) async {
    final pages = _s(v, 'pages').isEmpty
        ? null
        : parsePageRanges(_s(v, 'pages'), Pdf2.pageCount(f.bytes)).toSet();
    return _Res.pdf(
      Pdf2.crop(
        f.bytes,
        left: _d(v, 'all'),
        right: _d(v, 'all'),
        top: _d(v, 'all') + _d(v, 'top'),
        bottom: _d(v, 'all') + _d(v, 'bottom'),
        pages: pages,
      ),
      _out(f, 'cropped'),
    );
  },
);

Widget deletePagesScreen(PickedInput? i) => _pdfForm(
  titleAr: 'حذف صفحات',
  titleEn: 'Delete Pages',
  noteAr: 'احذف الصفحات المحددة، مثل 2, 5-7.',
  noteEn: 'Remove the selected pages, e.g. 2, 5-7.',
  input: i,
  fields: const [
    _Field('pages', 'الصفحات المراد حذفها', 'Pages to delete', hint: '2, 5-7'),
  ],
  run: (f, v) async {
    final pages = parsePageRanges(_s(v, 'pages'), Pdf2.pageCount(f.bytes));
    if (pages.isEmpty) throw PdfException('Enter pages to delete');
    return _Res.pdf(
      PdfEngine.deletePages(f.bytes, pages.toSet()),
      _out(f, 'pages-deleted'),
    );
  },
);

Widget duplicatePagesScreen(PickedInput? i) => _pdfForm(
  titleAr: 'تكرار صفحات',
  titleEn: 'Duplicate Pages',
  noteAr: 'كرّر صفحات محددة داخل المستند، كل نسخة بعد أصلها مباشرة.',
  noteEn: 'Copy selected pages inside the document, each copy right after its original.',
  input: i,
  fields: const [
    _Field(
      'pages',
      'الصفحات المراد تكرارها',
      'Pages to duplicate',
      hint: '1, 3',
    ),
    _Field(
      'times',
      'عدد النسخ الإضافية',
      'Extra copies each',
      kind: _FK.slider,
      initial: 1,
      min: 1,
      max: 10,
    ),
  ],
  run: (f, v) async {
    final total = Pdf2.pageCount(f.bytes);
    final dup = parsePageRanges(_s(v, 'pages'), total).toSet();
    if (dup.isEmpty) throw PdfException('Enter pages to duplicate');
    final order = <int>[];
    for (var p = 0; p < total; p++) {
      order.add(p);
      if (dup.contains(p)) {
        for (var t = 0; t < _d(v, 'times').round(); t++) {
          order.add(p);
        }
      }
    }
    return _Res.pdf(
      PdfEngine.reorderPages(f.bytes, order),
      _out(f, 'duplicated'),
    );
  },
);

Widget excelToPdfScreen(PickedInput? i) => _pdfForm(
  titleAr: 'Excel إلى PDF',
  titleEn: 'Excel to PDF',
  noteAr: 'حوّل XLSX أو CSV إلى PDF جدولي. القيم فقط، دون تنسيق أو صيغ محسوبة من جديد.',
  noteEn: 'Convert XLSX or CSV to a table PDF. Values only; no styling, formulas are not recalculated.',
  input: i,
  exts: const ['xlsx', 'csv'],
  run: (f, v) async {
    final blocks = f.ext == 'csv'
        ? csvBlocks(utf8.decode(f.bytes, allowMalformed: true))
        : xlsxBlocks(f.bytes);
    return _Res.pdf(
      await blocksToPdf(
        blocks,
        title: baseName(f.name),
        landscape: true,
        fontSize: 10,
      ),
      '${baseName(f.name)}.pdf',
    );
  },
);

Widget extractOddEvenScreen(PickedInput? i) => _pdfForm(
  titleAr: 'استخراج الصفحات الفردية أو الزوجية',
  titleEn: 'Extract Odd or Even Pages',
  noteAr: 'استخرج الصفحات الفردية (1، 3، 5…) أو الزوجية في ملف جديد.',
  noteEn: 'Extract odd pages (1, 3, 5…) or even pages into a new file.',
  input: i,
  fields: const [
    _Field(
      'which',
      'الصفحات',
      'Pages',
      kind: _FK.seg,
      initial: 'odd',
      options: [('odd', 'فردية', 'Odd'), ('even', 'زوجية', 'Even')],
    ),
  ],
  run: (f, v) async {
    final total = Pdf2.pageCount(f.bytes);
    final pages = [
      for (var p = 0; p < total; p++)
        if ((_s(v, 'which') == 'odd') == p.isEven) p,
    ];
    if (pages.isEmpty) throw PdfException('No such pages in this file');
    return _Res.pdf(
      PdfEngine.extractPages(f.bytes, pages),
      _out(f, _s(v, 'which')),
    );
  },
);

Widget extractPagesScreen(PickedInput? i) => _pdfForm(
  titleAr: 'استخراج صفحات',
  titleEn: 'Extract Pages',
  noteAr: 'الصفحات المختارة إلى PDF جديد، مثل 1-3, 5.',
  noteEn: 'Selected pages into a new PDF, e.g. 1-3, 5.',
  input: i,
  fields: const [
    _Field('pages', 'الصفحات', 'Pages', hint: '1-3, 5'),
    _Field(
      'separate',
      'كل صفحة ملف منفصل (ZIP)',
      'Each page separate (ZIP)',
      kind: _FK.toggle,
    ),
  ],
  run: (f, v) async {
    final pages = parsePageRanges(_s(v, 'pages'), Pdf2.pageCount(f.bytes));
    if (pages.isEmpty) throw PdfException('Enter a valid page range');
    if (_b(v, 'separate')) {
      return _Res(
        bytes: zipOf({
          for (final p in pages)
            'page-${p + 1}.pdf': PdfEngine.extractPages(f.bytes, [p]),
        }),
        name: '${baseName(f.name)}-pages.zip',
        mime: 'application/zip',
      );
    }
    return _Res.pdf(
      PdfEngine.extractPages(f.bytes, pages),
      _out(f, 'extracted'),
    );
  },
);

Widget flattenScreen(PickedInput? i) => _pdfForm(
  titleAr: 'تسطيح نموذج PDF',
  titleEn: 'Flatten PDF Form',
  noteAr: 'حوّل حقول النموذج والتعليقات إلى محتوى ثابت: تُخبز مظاهرها في الصفحة وتُحذف الحقول.',
  noteEn: 'Turn form fields and annotations into fixed content: appearances are baked into the page and fields removed.',
  input: i,
  run: (f, v) async {
    final (bytes, baked, dropped) = Pdf2.flatten(f.bytes);
    return _Res.pdf(
      bytes,
      _out(f, 'flattened'),
      note: tr(
        'خُبز $baked مظهرًا وحُذف $dropped تعليق/حقل',
        'Baked $baked appearance(s), removed $dropped annotation(s)/field(s)',
      ),
    );
  },
);

Widget htmlToPdfScreen(PickedInput? i) => _FormTool(
  titleAr: 'HTML إلى PDF',
  titleEn: 'HTML to PDF',
  noteAr: 'حوّل HTML إلى PDF نصي منسق بالعناوين والقوائم. تُحذف السكربتات والأنماط؛ التخطيط تقريبي.',
  noteEn: 'Convert HTML to a structured text PDF with headings and lists. Scripts/styles are stripped; layout is approximate.',
  input: i,
  loadTextExts: const ['html', 'htm', 'txt'],
  fields: const [
    _Field(
      'html',
      'HTML',
      'HTML',
      kind: _FK.multiline,
      initial: '<h1>Title</h1>\n<p>Hello <b>world</b>.</p>\n<ul><li>One</li><li>Two</li></ul>',
    ),
  ],
  actionAr: 'تحويل وحفظ PDF',
  actionEn: 'Convert & save PDF',
  run: (f, v) async =>
      _Res.pdf(await blocksToPdf(htmlBlocks(_s(v, 'html'))), 'html.pdf'),
);

Widget latexScreen(PickedInput? i) => _LatexScreen(input: i);

Widget markdownToPdfScreen(PickedInput? i) => _FormTool(
  titleAr: 'Markdown إلى PDF',
  titleEn: 'Markdown to PDF',
  noteAr: 'PDF منسق من Markdown: عناوين وقوائم وجداول وكود.',
  noteEn: 'Styled PDF from Markdown: headings, lists, tables and code.',
  input: i,
  loadTextExts: const ['md', 'markdown', 'txt'],
  fields: const [
    _Field(
      'md',
      'Markdown',
      'Markdown',
      kind: _FK.multiline,
      initial: '# Title\n\nHello **world**.\n\n- One\n- Two\n',
    ),
  ],
  actionAr: 'تحويل وحفظ PDF',
  actionEn: 'Convert & save PDF',
  run: (f, v) async =>
      _Res.pdf(await blocksToPdf(markdownBlocks(_s(v, 'md'))), 'markdown.pdf'),
);

Widget interleaveScreen(PickedInput? i) => _TwoPdfScreen(
  titleAr: 'دمج وجه وظهر المسح',
  titleEn: 'Merge Front & Back Scans',
  noteAr: 'شابك ملفين: وجهات من A وظهرات من B (تُعكس B تلقائيًا كما تخرج من الماسح).',
  noteEn: 'Interleave two PDFs: fronts from A, backs from B (B is reversed, as scanners output it).',
  input: i,
  run: (a, b) async =>
      _Res.pdf(Pdf2.interleave(a.bytes, b.bytes), 'front-back-merged.pdf'),
);

Widget nUpScreen(PickedInput? i) => _pdfForm(
  titleAr: 'صفحات متعددة في ورقة',
  titleEn: 'N-up PDF (Pages per Sheet)',
  noteAr: 'ضع 2 أو 4 أو 6 أو 9 أو 16 صفحة في كل ورقة A4.',
  noteEn: 'Put 2, 4, 6, 9 or 16 pages on each A4 sheet.',
  input: i,
  fields: const [
    _Field(
      'n',
      'صفحات في الورقة',
      'Pages per sheet',
      kind: _FK.seg,
      initial: '4',
      options: [
        ('2', '2', '2'),
        ('4', '4', '4'),
        ('6', '6', '6'),
        ('9', '9', '9'),
        ('16', '16', '16'),
      ],
    ),
    _Field(
      'landscape',
      'الورقة أفقية',
      'Landscape sheet',
      kind: _FK.toggle,
      initial: true,
    ),
  ],
  run: (f, v) async => _Res.pdf(
    Pdf2.nUp(f.bytes, int.parse(_s(v, 'n')), landscape: _b(v, 'landscape')),
    _out(f, 'nup'),
  ),
);

Widget pageOrganizerScreen(PickedInput? i) =>
    _OrganizerScreen(input: i, full: true);

Widget annotatorScreen(PickedInput? i) =>
    _CanvasScreen(kind: 'annotate', input: i);

Widget attachmentScreen(PickedInput? i) => _AttachmentsScreen(input: i);

Widget bookletScreen(PickedInput? i) => _pdfForm(
  titleAr: 'صانع كتيّب PDF',
  titleEn: 'PDF Booklet Maker',
  noteAr: 'رتّب الصفحات للطباعة على الوجهين ثم الطي والتدبيس (قلب على الحافة القصيرة).',
  noteEn: 'Impose pages for duplex printing, folding and stapling (flip on short edge).',
  input: i,
  run: (f, v) async => _Res.pdf(Pdf2.booklet(f.bytes), _out(f, 'booklet')),
);

String _paperName(double w, double h) {
  const papers = {
    'A5': (420.0, 595.0),
    'A4': (595.0, 842.0),
    'A3': (842.0, 1191.0),
    'Letter': (612.0, 792.0),
    'Legal': (612.0, 1008.0),
    'Tabloid': (792.0, 1224.0),
  };
  for (final e in papers.entries) {
    if ((w - e.value.$1).abs() < 4 && (h - e.value.$2).abs() < 4) return e.key;
    if ((w - e.value.$2).abs() < 4 && (h - e.value.$1).abs() < 4) {
      return '${e.key} landscape';
    }
  }
  return 'custom';
}

Widget colorInspectorScreen(PickedInput? i) => _pdfForm(
  titleAr: 'فاحص مساحات ألوان PDF',
  titleEn: 'PDF Color Space Inspector',
  noteAr: 'مساحات ألوان الصور والمحتوى وأنواع التعليقات في الملف.',
  noteEn: 'Image/content color spaces and annotation types in the file.',
  input: i,
  actionAr: 'فحص',
  actionEn: 'Inspect',
  run: (f, v) async {
    final cs = Pdf2.colorSpaces(f.bytes);
    final st = Pdf2.structure(f.bytes);
    final annot = (st['annotationTypes'] as Map).entries
        .map((e) => '${e.key}: ${e.value}')
        .join('\n');
    return _Res.text(
      'Color spaces / operators:\n'
      '${cs.isEmpty ? '(none found)' : cs.entries.map((e) => '${e.key}: ${e.value}').join('\n')}\n\n'
      'Images: ${st['images']}\nAnnotations: ${st['annotations']}\n'
      '${annot.isEmpty ? '' : '$annot\n'}',
    );
  },
);

Widget fontInspectorScreen(PickedInput? i) => _pdfForm(
  titleAr: 'فاحص خطوط PDF',
  titleEn: 'PDF Font Inspector',
  noteAr: 'الخطوط المستخدمة: مضمّنة أم مستبدلة، ومجزأة أم كاملة.',
  noteEn: 'Fonts used: embedded or substituted, subset or full.',
  input: i,
  actionAr: 'فحص',
  actionEn: 'Inspect',
  run: (f, v) async {
    final fonts = Pdf2.fonts(f.bytes);
    if (fonts.isEmpty) return _Res.text('No fonts found.');
    return _Res.text(
      [
        for (final font in fonts)
          '${font['name']}\n  type: ${font['subtype']} · '
              '${font['embedded'] == true ? 'embedded' : 'NOT embedded (substituted)'}'
              '${font['subset'] == true ? ' · subset' : ''}\n'
              '  encoding: ${font['encoding']} · ToUnicode: ${font['toUnicode']}',
      ].join('\n\n'),
    );
  },
);

Widget headerFooterScreen(PickedInput? i) => _pdfForm(
  titleAr: 'رأس وتذييل PDF',
  titleEn: 'PDF Header & Footer',
  noteAr: 'نص أعلى وأسفل كل صفحة. استخدم {n} و{total} و{date}.',
  noteEn:
      'Text at the top and bottom of every page. Use {n}, {total} and {date}.',
  input: i,
  fields: const [
    _Field('header', 'الرأس', 'Header', hint: 'My Document'),
    _Field('footer', 'التذييل', 'Footer', hint: 'Page {n} of {total}'),
    _Field(
      'size',
      'حجم الخط',
      'Font size',
      kind: _FK.slider,
      initial: 10,
      min: 7,
      max: 20,
    ),
  ],
  run: (f, v) async => _Res.pdf(
    Pdf2.headerFooter(
      f.bytes,
      header: _s(v, 'header'),
      footer: _s(v, 'footer'),
      size: _d(v, 'size'),
    ),
    _out(f, 'header-footer'),
  ),
);

Widget metadataScreen(PickedInput? i) => _MetadataScreen(input: i);

Widget pageCounterScreen(PickedInput? i) => _pdfForm(
  titleAr: 'عدّاد صفحات PDF',
  titleEn: 'PDF Page Counter',
  noteAr: 'عدد الصفحات وأحجامها واتجاهاتها.',
  noteEn: 'Page count, sizes and orientations.',
  input: i,
  actionAr: 'عدّ',
  actionEn: 'Count',
  run: (f, v) async {
    final sizes = Pdf2.pageSizes(f.bytes);
    final byPaper = <String, int>{};
    for (final (w, h, _) in sizes) {
      byPaper[_paperName(w, h)] = (byPaper[_paperName(w, h)] ?? 0) + 1;
    }
    return _Res.text(
      'Pages: ${sizes.length}\nFile size: ${fmtBytes(f.bytes.length)}\n\n'
      'By paper:\n${byPaper.entries.map((e) => '${e.key}: ${e.value}').join('\n')}\n\n'
      'Per page:\n${[for (var p = 0; p < sizes.length; p++) '${p + 1}. ${sizes[p].$1.round()}x${sizes[p].$2.round()} pt '
            '(${_paperName(sizes[p].$1, sizes[p].$2)}, '
            '${sizes[p].$1 > sizes[p].$2 ? 'landscape' : 'portrait'}'
            '${sizes[p].$3 != 0 ? ', rotated ${sizes[p].$3}°' : ''})'].join('\n')}',
    );
  },
);

Widget pageSizeScreen(PickedInput? i) => _pdfForm(
  titleAr: 'حجم واتجاه صفحات PDF',
  titleEn: 'PDF Page Size & Orientation',
  noteAr:
      'الحجم الدقيق لكل صفحة بالنقاط والمليمتر والبوصة، ونوع الورق والتدوير.',
  noteEn: 'Exact size of every page in points, mm and inches, paper type and rotation.',
  input: i,
  actionAr: 'فحص',
  actionEn: 'Inspect',
  run: (f, v) async {
    final sizes = Pdf2.pageSizes(f.bytes);
    String fmt(double pt) =>
        '${pt.toStringAsFixed(1)} pt = ${(pt * 25.4 / 72).toStringAsFixed(1)} mm '
        '= ${(pt / 72).toStringAsFixed(2)} in';
    return _Res.text(
      [
        for (var p = 0; p < sizes.length; p++)
          'Page ${p + 1}: ${_paperName(sizes[p].$1, sizes[p].$2)}, '
              '${sizes[p].$1 > sizes[p].$2 ? 'landscape' : 'portrait'}, '
              'rotation ${sizes[p].$3}°\n  width ${fmt(sizes[p].$1)}\n  height ${fmt(sizes[p].$2)}',
      ].join('\n\n'),
    );
  },
);

Widget presentationScreen(PickedInput? i) =>
    _ViewerScreen(input: i, mode: 'presentation');

Widget screenshotScreen(PickedInput? i) =>
    _ViewerScreen(input: i, mode: 'screenshot');

Widget sizeAnalyzerScreen(PickedInput? i) => _pdfForm(
  titleAr: 'محلّل حجم PDF',
  titleEn: 'PDF Size Analyzer',
  noteAr: 'ما الذي يجعل الملف كبيرًا: الصور والخطوط والتيارات.',
  noteEn: 'What makes the PDF large: images, fonts and streams.',
  input: i,
  actionAr: 'تحليل',
  actionEn: 'Analyze',
  run: (f, v) async {
    final st = Pdf2.structure(f.bytes);
    final (images, unsupported) = Pdf2.extractImages(f.bytes, 'jpg');
    final imageBytes = images.fold<int>(0, (a, e) => a + e.$2.length);
    final total = f.bytes.length;
    String pct(int n) => '${(100 * n / total).toStringAsFixed(1)}%';
    return _Res.text(
      'File: ${fmtBytes(total)} · ${st['pages']} pages '
      '(${fmtBytes(total ~/ math.max(1, st['pages'] as int))}/page)\n\n'
      'Streams: ${st['streams']} (${fmtBytes(st['streamBytes'] as int)}, '
      '${pct(st['streamBytes'] as int)} of file)\n'
      'Embedded images: ${st['images']} '
      '(${fmtBytes(imageBytes)} extractable${unsupported > 0 ? ', $unsupported in other formats' : ''})\n'
      'Fonts: ${st['fonts']} '
      '(${Pdf2.fonts(f.bytes).where((x) => x['embedded'] == true).length} embedded)\n'
      'Attachments: ${st['attachments']}\n'
      'Annotations: ${st['annotations']}\n'
      'Metadata stream: ${st['hasMetadataStream']}\n'
      'Objects: ${st['objects']}',
    );
  },
);

Widget structureScreen(PickedInput? i) => _pdfForm(
  titleAr: 'فاحص بنية PDF',
  titleEn: 'PDF Structure Inspector',
  noteAr:
      'الإصدار والصفحات والخطوط والمرفقات والألوان والتعليقات في تقرير واحد.',
  noteEn: 'Version, pages, fonts, attachments, colors and annotations in one report.',
  input: i,
  actionAr: 'فحص',
  actionEn: 'Inspect',
  run: (f, v) async {
    final st = Pdf2.structure(f.bytes);
    final meta = Pdf2.metadata(f.bytes);
    return _Res.text(
      'PDF version: ${st['version']}\n'
      'Pages: ${st['pages']} · Objects: ${st['objects']} · Streams: ${st['streams']}\n'
      'File size: ${fmtBytes(st['fileBytes'] as int)}\n'
      'Encrypted: ${st['encrypted']}'
      '${st['encrypted'] == true ? ' (V${st['encryptV']} R${st['encryptR']}, ${st['encryptFilter']})' : ''}\n'
      'Tagged: ${st['tagged']} · Linearized (fast web view): ${st['linearized']}\n'
      'AcroForm: ${st['hasAcroForm']} · Outlines: ${st['hasOutlines']} · '
      'Metadata stream: ${st['hasMetadataStream']} · Object streams: ${st['objectStreams']}\n'
      'Images: ${st['images']} · Fonts: ${st['fonts']} · '
      'Attachments: ${st['attachments']} · Annotations: ${st['annotations']}\n'
      '${meta.isEmpty ? '' : '\nMetadata:\n${meta.entries.map((e) => '${e.key}: ${e.value}').join('\n')}'}',
    );
  },
);

Widget pdfToHtmlScreen(PickedInput? i) => _pdfForm(
  titleAr: 'PDF إلى HTML',
  titleEn: 'PDF to HTML',
  noteAr: 'طبقة النص إلى HTML دلالي مقسم بالصفحات.',
  noteEn: 'Text layer to semantic HTML, split by page.',
  input: i,
  actionAr: 'تحويل وحفظ',
  actionEn: 'Convert & save',
  run: (f, v) async => _Res(
    bytes: Uint8List.fromList(
      utf8.encode(pdfToHtml(f.bytes, baseName(f.name))),
    ),
    name: '${baseName(f.name)}.html',
    mime: 'text/html',
    text: pdfToHtml(f.bytes, baseName(f.name)),
  ),
);

Widget _pdfToImage(
  PickedInput? i,
  String format,
  String titleEn,
  String titleAr,
) => _pdfForm(
  titleAr: titleAr,
  titleEn: titleEn,
  noteAr: 'لا يوجد محرك رسم صفحات دون اتصال: استخرج الصور المدمجة كما هي، أو ارسم تخطيط النص المستخرج كصورة.',
  noteEn: 'No offline page renderer: extract embedded images as-is, or render the extracted text layout as an image.',
  input: i,
  fields: const [
    _Field(
      'mode',
      'الوضع',
      'Mode',
      kind: _FK.seg,
      initial: 'embedded',
      options: [
        ('embedded', 'صور مدمجة', 'Embedded images'),
        ('text', 'تخطيط النص', 'Text layout'),
      ],
    ),
  ],
  actionAr: 'تحويل وحفظ',
  actionEn: 'Convert & save',
  run: (f, v) async {
    if (_s(v, 'mode') == 'embedded') {
      final (images, unsupported) = Pdf2.extractImages(f.bytes, format);
      if (images.isEmpty) {
        throw PdfException(
          'No extractable embedded images in this PDF'
          '${unsupported > 0 ? ' ($unsupported in unsupported formats)' : ''}. '
          'Try Text layout mode.',
        );
      }
      if (images.length == 1) {
        return _Res(
          bytes: images.first.$2,
          name: '${baseName(f.name)}.$format',
          mime: 'image/$format',
        );
      }
      return _Res(
        bytes: zipOf({for (final (n, b) in images) n: b}),
        name: '${baseName(f.name)}-images.zip',
        mime: 'application/zip',
        note: tr(
          'استُخرجت ${images.length} صورة',
          'Extracted ${images.length} images',
        ),
      );
    }
    final pages = Pdf2.extractTextPages(f.bytes);
    Uint8List encode(img.Image image) => switch (format) {
      'jpg' => img.encodeJpg(image, quality: 90),
      'webp' => img.encodeWebP(image, lossless: false, quality: 85),
      _ => img.encodePng(image),
    };
    if (pages.length == 1) {
      return _Res(
        bytes: encode(Pdf2.renderTextPage(pages.first)),
        name: '${baseName(f.name)}.$format',
        mime: 'image/$format',
      );
    }
    return _Res(
      bytes: zipOf({
        for (var p = 0; p < pages.length; p++)
          'page-${p + 1}.$format': encode(Pdf2.renderTextPage(pages[p])),
      }),
      name: '${baseName(f.name)}-pages.zip',
      mime: 'application/zip',
    );
  },
);

Widget pdfToJpgScreen(PickedInput? i) =>
    _pdfToImage(i, 'jpg', 'PDF to JPG', 'PDF إلى JPG');
Widget pdfToPngScreen(PickedInput? i) =>
    _pdfToImage(i, 'png', 'PDF to PNG', 'PDF إلى PNG');
Widget pdfToWebpScreen(PickedInput? i) =>
    _pdfToImage(i, 'webp', 'PDF to WebP', 'PDF إلى WebP');

Widget pdfToTextScreen(PickedInput? i) => _pdfForm(
  titleAr: 'PDF إلى نص',
  titleEn: 'PDF to Text',
  noteAr: 'استخرج طبقة النص صفحة بصفحة. الصفحات الممسوحة ضوئيًا بلا نص لن تعطي شيئًا.',
  noteEn: 'Extract the text layer page by page. Scanned pages without text yield nothing.',
  input: i,
  actionAr: 'استخراج',
  actionEn: 'Extract',
  run: (f, v) async => _Res(
    bytes: Uint8List.fromList(utf8.encode(Pdf2.extractText(f.bytes))),
    name: '${baseName(f.name)}.txt',
    mime: 'text/plain',
    text: Pdf2.extractText(f.bytes),
  ),
);

Widget versionCheckerScreen(PickedInput? i) => _pdfForm(
  titleAr: 'فاحص إصدار PDF',
  titleEn: 'PDF Version Checker',
  noteAr: 'الإصدار والتشفير والوسم والعرض السريع على الويب.',
  noteEn: 'Version, encryption, tagging and fast web view.',
  input: i,
  actionAr: 'فحص',
  actionEn: 'Check',
  run: (f, v) async {
    final st = Pdf2.structure(f.bytes);
    return _Res.text(
      'PDF version: ${st['version']}\n'
      'Encrypted: ${st['encrypted']}'
      '${st['encrypted'] == true ? '\n  handler: ${st['encryptFilter']} V${st['encryptV']} R${st['encryptR']}\n  permissions (P): ${st['permissions']}' : ''}\n'
      'Tagged PDF: ${st['tagged']}\n'
      'Linearized / fast web view: ${st['linearized']}\n'
      'Object streams: ${st['objectStreams']}\n'
      'Pages: ${st['pages']}',
    );
  },
);

Widget viewerScreen(PickedInput? i) => _ViewerScreen(input: i, mode: 'viewer');

Widget wordCounterScreen(PickedInput? i) => _pdfForm(
  titleAr: 'عدّاد كلمات PDF',
  titleEn: 'PDF Word Counter',
  noteAr: 'الكلمات والأحرف وزمن القراءة لكل صفحة من طبقة النص.',
  noteEn: 'Words, characters and reading time per page from the text layer.',
  input: i,
  actionAr: 'عدّ',
  actionEn: 'Count',
  run: (f, v) async {
    final pages = Pdf2.extractTextPages(f.bytes);
    var totalWords = 0, totalChars = 0;
    final lines = <String>[];
    for (var p = 0; p < pages.length; p++) {
      final words = pages[p]
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty)
          .length;
      totalWords += words;
      totalChars += pages[p].length;
      lines.add('Page ${p + 1}: $words words, ${pages[p].length} chars');
    }
    final minutes = totalWords / 200;
    return _Res.text(
      'Total: $totalWords words, $totalChars characters, ${pages.length} pages\n'
      'Reading time: ~${minutes < 1 ? '${(minutes * 60).round()} seconds' : '${minutes.toStringAsFixed(1)} minutes'} (200 wpm)\n\n'
      '${lines.join('\n')}',
    );
  },
);

Widget powerpointToPdfScreen(PickedInput? i) => _pdfForm(
  titleAr: 'PowerPoint إلى PDF',
  titleEn: 'PowerPoint to PDF',
  noteAr: 'كل شريحة PPTX صفحة أفقية بنصها. الصور والتنسيق الدقيق لا يُنقلان.',
  noteEn: 'Each PPTX slide becomes a landscape page with its text. Images and exact styling are not carried over.',
  input: i,
  exts: const ['pptx'],
  run: (f, v) async => _Res.pdf(
    await blocksToPdf(
      pptxBlocks(f.bytes),
      title: baseName(f.name),
      landscape: true,
    ),
    '${baseName(f.name)}.pdf',
  ),
);

Widget protectScreen(PickedInput? i) => _pdfForm(
  titleAr: 'حماية PDF بكلمة مرور',
  titleEn: 'Protect PDF',
  noteAr: 'تشفير AES-128 (المعالج القياسي R4) بكلمة مرور للفتح، وكلمة مالك اختيارية للصلاحيات.',
  noteEn: 'AES-128 encryption (Standard handler R4) with an open password and optional owner password.',
  input: i,
  fields: const [
    _Field('user', 'كلمة مرور الفتح', 'Open password', kind: _FK.password),
    _Field(
      'owner',
      'كلمة مرور المالك (اختياري)',
      'Owner password (optional)',
      kind: _FK.password,
    ),
  ],
  run: (f, v) async {
    if (_s(v, 'user').isEmpty) throw PdfException('Enter a password');
    return _Res.pdf(
      Pdf2.protect(
        f.bytes,
        userPassword: _s(v, 'user'),
        ownerPassword: _s(v, 'owner'),
      ),
      _out(f, 'protected'),
    );
  },
);

Widget redactScreen(PickedInput? i) => _CanvasScreen(kind: 'redact', input: i);

Widget removeByRangeScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إزالة صفحات بنطاق',
  titleEn: 'Remove Pages by Range',
  noteAr: 'أسقط نطاقات مثل 2-4, 9 من المستند.',
  noteEn: 'Drop ranges like 2-4, 9 from the document.',
  input: i,
  fields: const [
    _Field(
      'range',
      'النطاقات المراد إسقاطها',
      'Ranges to drop',
      hint: '2-4, 9',
    ),
  ],
  run: (f, v) async {
    final pages = parsePageRanges(_s(v, 'range'), Pdf2.pageCount(f.bytes));
    if (pages.isEmpty) throw PdfException('Enter ranges to drop');
    return _Res.pdf(
      PdfEngine.deletePages(f.bytes, pages.toSet()),
      _out(f, 'trimmed'),
    );
  },
);

Widget removeMetadataScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إزالة بيانات PDF',
  titleEn: 'Remove PDF Metadata',
  noteAr: 'جرّد المؤلف والبرنامج وXMP وكل بيانات المستند.',
  noteEn: 'Strip author, software, XMP and all document info.',
  input: i,
  run: (f, v) async =>
      _Res.pdf(Pdf2.removeMetadata(f.bytes), _out(f, 'no-metadata')),
);

Widget removeWatermarkScreen(PickedInput? i) => _pdfForm(
  titleAr: 'إزالة علامة PDF المائية',
  titleEn: 'Remove PDF Watermark',
  noteAr: 'احذف تعليقات الختم، وعمليات النص التي تحتوي كلمة العلامة إن كتبتها. العلامات المدمجة كصور لا تُزال.',
  noteEn: 'Remove stamp annotations and text operations containing the watermark word, if given. Watermarks baked in as images cannot be removed.',
  input: i,
  fields: const [
    _Field(
      'term',
      'نص العلامة (اختياري)',
      'Watermark text (optional)',
      hint: 'DRAFT',
    ),
  ],
  run: (f, v) async {
    final (bytes, stamps, texts) = Pdf2.removeWatermark(
      f.bytes,
      term: _s(v, 'term'),
    );
    return _Res.pdf(
      bytes,
      _out(f, 'no-watermark'),
      note: tr(
        'أُزيل $stamps ختم و$texts عملية نص',
        'Removed $stamps stamp(s) and $texts text operation(s)',
      ),
    );
  },
);

Widget reorderScreen(PickedInput? i) => _OrganizerScreen(input: i, full: false);

Widget resizeScreen(PickedInput? i) => _pdfForm(
  titleAr: 'تغيير حجم صفحات PDF',
  titleEn: 'Resize PDF Pages',
  noteAr: 'كبّر أو صغّر الصفحات إلى A4 أو Letter أو A3 أو A5 أو Legal مع الحفاظ على النسبة.',
  noteEn: 'Scale pages to A4, Letter, A3, A5 or Legal, keeping aspect ratio.',
  input: i,
  fields: const [
    _Field(
      'paper',
      'حجم الورق',
      'Paper size',
      kind: _FK.seg,
      initial: 'a4',
      options: [
        ('a4', 'A4', 'A4'),
        ('letter', 'Letter', 'Letter'),
        ('a3', 'A3', 'A3'),
        ('a5', 'A5', 'A5'),
        ('legal', 'Legal', 'Legal'),
      ],
    ),
    _Field('landscape', 'أفقي', 'Landscape', kind: _FK.toggle),
    _Field(
      'stretch',
      'تمديد لملء الصفحة (تشويه)',
      'Stretch to fill (distorts)',
      kind: _FK.toggle,
    ),
  ],
  run: (f, v) async {
    var (w, h) = switch (_s(v, 'paper')) {
      'letter' => (612.0, 792.0),
      'a3' => (841.89, 1190.55),
      'a5' => (420.94, 595.28),
      'legal' => (612.0, 1008.0),
      _ => (595.28, 841.89),
    };
    if (_b(v, 'landscape')) (w, h) = (h, w);
    return _Res.pdf(
      Pdf2.resize(f.bytes, w, h, fit: !_b(v, 'stretch')),
      _out(f, 'resized'),
    );
  },
);

Widget restrictScreen(PickedInput? i) => _pdfForm(
  titleAr: 'تقييد صلاحيات PDF',
  titleEn: 'Restrict PDF Permissions',
  noteAr: 'يفتح بلا كلمة مرور لكن بصلاحيات مقيدة بكلمة مالك (AES-128). القيود يعتمد على احترام قارئ PDF لها.',
  noteEn: 'Opens without a password but with permissions locked by an owner password (AES-128). Restrictions rely on the PDF reader honoring them.',
  input: i,
  fields: const [
    _Field('owner', 'كلمة مرور المالك', 'Owner password', kind: _FK.password),
    _Field(
      'print',
      'السماح بالطباعة',
      'Allow printing',
      kind: _FK.toggle,
      initial: true,
    ),
    _Field('copy', 'السماح بالنسخ', 'Allow copying', kind: _FK.toggle),
    _Field('modify', 'السماح بالتعديل', 'Allow modifying', kind: _FK.toggle),
    _Field('annotate', 'السماح بالتعليق', 'Allow annotating', kind: _FK.toggle),
  ],
  run: (f, v) async {
    if (_s(v, 'owner').isEmpty) throw PdfException('Enter an owner password');
    return _Res.pdf(
      Pdf2.protect(
        f.bytes,
        userPassword: '',
        ownerPassword: _s(v, 'owner'),
        permissions: Pdf2.permissionBits(
          print: _b(v, 'print'),
          copy: _b(v, 'copy'),
          modify: _b(v, 'modify'),
          annotate: _b(v, 'annotate'),
        ),
      ),
      _out(f, 'restricted'),
    );
  },
);

Widget reverseScreen(PickedInput? i) => _pdfForm(
  titleAr: 'عكس ترتيب الصفحات',
  titleEn: 'Reverse Pages',
  noteAr: 'اقلب ترتيب الصفحات: الأخيرة أولًا.',
  noteEn: 'Flip the page order: last page first.',
  input: i,
  run: (f, v) async {
    final total = Pdf2.pageCount(f.bytes);
    return _Res.pdf(
      PdfEngine.reorderPages(f.bytes, [for (var p = total - 1; p >= 0; p--) p]),
      _out(f, 'reversed'),
    );
  },
);

Widget rotateScreen(PickedInput? i) => _pdfForm(
  titleAr: 'تدوير الصفحات',
  titleEn: 'Rotate Pages',
  noteAr: 'دوّر بعض الصفحات أو كلها.',
  noteEn: 'Rotate some or all pages.',
  input: i,
  fields: const [
    _Field(
      'deg',
      'الزاوية',
      'Angle',
      kind: _FK.seg,
      initial: '90',
      options: [
        ('90', '90°', '90°'),
        ('180', '180°', '180°'),
        ('270', '-90°', '-90°'),
      ],
    ),
    _Field(
      'pages',
      'صفحات محددة (فارغ = الكل)',
      'Specific pages (empty = all)',
      hint: '1, 3-5',
    ),
  ],
  run: (f, v) async {
    final pages = _s(v, 'pages').isEmpty
        ? null
        : parsePageRanges(_s(v, 'pages'), Pdf2.pageCount(f.bytes)).toSet();
    return _Res.pdf(
      PdfEngine.rotatePages(f.bytes, pages, int.parse(_s(v, 'deg'))),
      _out(f, 'rotated'),
    );
  },
);

Widget signScreen(PickedInput? i) => _CanvasScreen(kind: 'sign', input: i);

Widget textToPdfScreen(PickedInput? i) => _FormTool(
  titleAr: 'نص إلى PDF',
  titleEn: 'Text to PDF',
  noteAr: 'نص عادي إلى PDF مقسم صفحات.',
  noteEn: 'Plain text to a paginated PDF.',
  input: i,
  loadTextExts: const ['txt'],
  fields: const [
    _Field('title', 'العنوان (اختياري)', 'Title (optional)'),
    _Field('text', 'النص', 'Text', kind: _FK.multiline),
    _Field(
      'size',
      'حجم الخط',
      'Font size',
      kind: _FK.slider,
      initial: 11,
      min: 8,
      max: 20,
    ),
  ],
  actionAr: 'تحويل وحفظ PDF',
  actionEn: 'Convert & save PDF',
  run: (f, v) async {
    if (_s(v, 'text').isEmpty) throw PdfException('Enter some text');
    return _Res.pdf(
      await blocksToPdf([
        if (_s(v, 'title').isNotEmpty) ('h1', _s(v, 'title')),
        for (final para in _s(v, 'text').split(RegExp(r'\n{2,}')))
          ('p', para.replaceAll('\n', ' ')),
      ], fontSize: _d(v, 'size')),
      'text.pdf',
    );
  },
);

Widget wordToPdfScreen(PickedInput? i) => _pdfForm(
  titleAr: 'Word إلى PDF',
  titleEn: 'Word to PDF',
  noteAr: 'حوّل DOCX إلى PDF بنص قابل للتحديد: عناوين وفقرات وجداول. التنسيق الدقيق والصور تقريبية أو محذوفة.',
  noteEn: 'Convert DOCX to PDF with selectable text: headings, paragraphs and tables. Exact styling and images are approximated or dropped.',
  input: i,
  exts: const ['docx'],
  run: (f, v) async => _Res.pdf(
    await blocksToPdf(docxBlocks(f.bytes), title: baseName(f.name)),
    '${baseName(f.name)}.pdf',
  ),
);
