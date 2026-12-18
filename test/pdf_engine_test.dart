import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/api.dart' show KeyParameter, ParametersWithIV;
import 'package:pointycastle/block/aes.dart' show AESEngine;
import 'package:pointycastle/block/modes/cbc.dart' show CBCBlockCipher;
import 'package:toolbox/pdf_engine.dart';

// ---------------------------------------------------------------------------
// Handcrafted PDF fixture builder (correct xref, though the engine ignores
// xref offsets and scans objects).
// ---------------------------------------------------------------------------

/// Each body is either a String (object value) or a (dict, streamBytes)
/// record. Object numbers are index + 1.
Uint8List buildPdf(
  List<Object> bodies, {
  int root = 1,
  int? info,
  String trailerExtra = '',
}) {
  final builder = BytesBuilder();
  void write(String s) => builder.add(latin1.encode(s));
  write('%PDF-1.7\n');
  final offsets = <int>[];
  for (var i = 0; i < bodies.length; i++) {
    offsets.add(builder.length);
    write('${i + 1} 0 obj\n');
    final body = bodies[i];
    if (body is (String, List<int>)) {
      write('${body.$1}\nstream\n');
      builder.add(body.$2);
      write('\nendstream\n');
    } else {
      write('$body\n');
    }
    write('endobj\n');
  }
  final xrefPos = builder.length;
  write('xref\n0 ${bodies.length + 1}\n');
  write('0000000000 65535 f \n');
  for (final offset in offsets) {
    write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size ${bodies.length + 1} /Root $root 0 R '
      '${info != null ? '/Info $info 0 R ' : ''}$trailerExtra >>\n');
  write('startxref\n$xrefPos\n%%EOF\n');
  return builder.toBytes();
}

/// A multi-page PDF. /MediaBox and /Resources live on the /Pages node so
/// inheritance into pages is exercised.
Uint8List makeDoc(
  List<String> pageTexts, {
  String? title,
  String? author,
}) {
  // Layout: 1 catalog, 2 pages, then (page, content) pairs, font, info.
  final fontNum = 3 + pageTexts.length * 2;
  final infoNum = fontNum + 1;
  final kids = [
    for (var i = 0; i < pageTexts.length; i++) '${3 + i * 2} 0 R',
  ].join(' ');
  final bodies = <Object>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [$kids] /Count ${pageTexts.length} '
        '/MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 $fontNum 0 R >> >> >>',
  ];
  for (var i = 0; i < pageTexts.length; i++) {
    final contentNum = 4 + i * 2;
    bodies.add('<< /Type /Page /Parent 2 0 R /Contents $contentNum 0 R >>');
    final content = 'BT /F1 24 Tf 72 720 Td (${pageTexts[i]}) Tj ET\n';
    bodies.add((
      '<< /Length ${content.length} >>',
      latin1.encode(content),
    ));
  }
  bodies.add(
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  bodies.add('<< ${title != null ? '/Title ($title) ' : ''}'
      '${author != null ? '/Author ($author) ' : ''}>>');
  return buildPdf(bodies, info: infoNum);
}

String asText(Uint8List bytes) => latin1.decode(bytes);

// ---------------------------------------------------------------------------
// In-test Standard-security encryptor (R3 RC4-128 and R4 AESV2), written
// from the PDF spec algorithms, to produce unlock fixtures.
// ---------------------------------------------------------------------------

const _padding = <int>[
  0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41,
  0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
  0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80,
  0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
];

Uint8List _md5(List<int> data) => Uint8List.fromList(md5.convert(data).bytes);

Uint8List _rc4(List<int> key, List<int> data) {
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

Uint8List _pad(String password) {
  final pw = password.codeUnits;
  return Uint8List.fromList([
    for (var i = 0; i < 32; i++)
      i < pw.length ? pw[i] : _padding[i - pw.length],
  ]);
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Builds a 1-page encrypted PDF. [aes] selects V4/AESV2, otherwise V2 RC4.
/// User password 'userpw', owner password 'ownerpw'.
Uint8List makeEncrypted({required bool aes, int revision = 3}) {
  const userPw = 'userpw';
  const ownerPw = 'ownerpw';
  const permissions = -3904;
  final keyLength = revision == 2 ? 5 : 16;
  final fileId = List<int>.generate(16, (i) => i + 1);

  // /O: encrypt padded user password with owner-derived key (R >= 3).
  var digest = _md5(_pad(ownerPw));
  if (revision >= 3) {
    for (var i = 0; i < 50; i++) {
      digest = _md5(digest);
    }
  }
  final ownerKey = digest.sublist(0, keyLength);
  var oValue = _pad(userPw);
  if (revision == 2) {
    oValue = _rc4(ownerKey, oValue);
  } else {
    for (var i = 0; i <= 19; i++) {
      oValue = _rc4([for (final b in ownerKey) b ^ i], oValue);
    }
  }

  // Encryption key from the user password.
  var keyDigest = _md5([
    ..._pad(userPw),
    ...oValue,
    permissions & 0xFF,
    (permissions >> 8) & 0xFF,
    (permissions >> 16) & 0xFF,
    (permissions >> 24) & 0xFF,
    ...fileId,
  ]);
  if (revision >= 3) {
    for (var i = 0; i < 50; i++) {
      keyDigest = _md5(keyDigest.sublist(0, keyLength));
    }
  }
  final fileKey = keyDigest.sublist(0, keyLength);

  // /U (R >= 3): RC4 chain over MD5(padding + ID), padded to 32 bytes.
  final List<int> uValue;
  if (revision == 2) {
    uValue = _rc4(fileKey, _padding);
  } else {
    var uData = _rc4(fileKey, _md5([..._padding, ...fileId]));
    for (var i = 1; i <= 19; i++) {
      uData = _rc4([for (final b in fileKey) b ^ i], uData);
    }
    uValue = [...uData, ...List<int>.filled(16, 0)];
  }

  Uint8List encryptObject(int num, List<int> data) {
    final keyData = <int>[
      ...fileKey,
      num & 0xFF,
      (num >> 8) & 0xFF,
      (num >> 16) & 0xFF,
      0,
      0,
      if (aes) ...'sAlT'.codeUnits,
    ];
    final objectKey = _md5(keyData).sublist(0, keyLength + 5 > 16 ? 16 : keyLength + 5);
    if (!aes) return _rc4(objectKey, data);
    final iv = List<int>.generate(16, (i) => 0xA0 + i);
    final padLength = 16 - (data.length % 16);
    final padded = [...data, ...List<int>.filled(padLength, padLength)];
    final cipher = CBCBlockCipher(AESEngine())
      ..init(true, ParametersWithIV(
          KeyParameter(Uint8List.fromList(objectKey)),
          Uint8List.fromList(iv)));
    final out = Uint8List(padded.length);
    for (var offset = 0; offset < padded.length; offset += 16) {
      cipher.processBlock(
          Uint8List.fromList(padded), offset, out, offset);
    }
    return Uint8List.fromList([...iv, ...out]);
  }

  final content = latin1.encode('BT /F1 24 Tf 72 720 Td (SecretPage) Tj ET\n');
  final encryptedContent = encryptObject(4, content);
  final encryptedTitle = encryptObject(6, latin1.encode('Secret Title'));

  final encryptDict = aes
      ? '<< /Filter /Standard /V 4 /R $revision /Length 128 '
          '/CF << /StdCF << /CFM /AESV2 /Length 16 /AuthEvent /DocOpen >> >> '
          '/StmF /StdCF /StrF /StdCF '
          '/O <${_hex(oValue)}> /U <${_hex(uValue)}> /P $permissions >>'
      : '<< /Filter /Standard /V ${revision == 2 ? 1 : 2} /R $revision '
          '/Length ${keyLength * 8} '
          '/O <${_hex(oValue)}> /U <${_hex(uValue)}> /P $permissions >>';

  return buildPdf(
    [
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] '
          '/Resources << /Font << /F1 5 0 R >> >> >>',
      '<< /Type /Page /Parent 2 0 R /Contents 4 0 R >>',
      ('<< /Length ${encryptedContent.length} >>', encryptedContent),
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
      '<< /Title <${_hex(encryptedTitle)}> /Author '
          '<${_hex(encryptObject(6, latin1.encode('Hidden Author')))}> >>',
      encryptDict,
    ],
    info: 6,
    trailerExtra: '/Encrypt 7 0 R /ID [<${_hex(fileId)}><${_hex(fileId)}>]',
  );
}

// ---------------------------------------------------------------------------

void main() {
  group('inspect', () {
    test('page count, metadata, not encrypted', () {
      final doc = makeDoc(['One', 'Two', 'Three'],
          title: 'My Title', author: 'Ahmed');
      final info = PdfEngine.inspect(doc);
      expect(info.pageCount, 3);
      expect(info.encrypted, isFalse);
      expect(info.title, 'My Title');
      expect(info.author, 'Ahmed');
    });

    test('encrypted document reports encrypted, hides metadata', () {
      final info = PdfEngine.inspect(makeEncrypted(aes: false));
      expect(info.pageCount, 1);
      expect(info.encrypted, isTrue);
      expect(info.title, isNull);
    });

    test('garbage input throws', () {
      expect(
        () => PdfEngine.inspect(Uint8List.fromList('not a pdf'.codeUnits)),
        throwsA(isA<PdfException>()),
      );
    });

    test('object streams throw object-streams-unsupported', () {
      final doc = buildPdf([
        '<< /Type /Catalog /Pages 99 0 R >>',
        ('<< /Type /ObjStm /N 1 /First 4 /Length 8 >>',
            latin1.encode('99 0 xxx')),
      ]);
      expect(
        () => PdfEngine.inspect(doc),
        throwsA(predicate<PdfException>(
            (e) => e.message == 'object-streams-unsupported')),
      );
    });
  });

  group('page operations', () {
    test('merge combines pages and preserves content', () {
      final a = makeDoc(['Alpha1', 'Alpha2'], title: 'A');
      final b = makeDoc(['Beta1', 'Beta2', 'Beta3']);
      final merged = PdfEngine.merge([a, b]);
      expect(PdfEngine.inspect(merged).pageCount, 5);
      final text = asText(merged);
      expect(text, contains('Alpha1'));
      expect(text, contains('Beta3'));
      expect(PdfEngine.inspect(merged).title, 'A');
    });

    test('merge with no documents throws', () {
      expect(() => PdfEngine.merge([]), throwsA(isA<PdfException>()));
    });

    test('extract keeps order', () {
      final doc = makeDoc(['First', 'Second', 'Third']);
      final out = PdfEngine.extractPages(doc, [2, 0]);
      expect(PdfEngine.inspect(out).pageCount, 2);
      final text = asText(out);
      expect(text.indexOf('Third'), lessThan(text.indexOf('First')));
      expect(text, isNot(contains('Second')));
    });

    test('extract out of range throws', () {
      final doc = makeDoc(['Only']);
      expect(() => PdfEngine.extractPages(doc, [1]),
          throwsA(isA<PdfException>()));
    });

    test('delete pages', () {
      final doc = makeDoc(['Keep1', 'DropMe', 'Keep2']);
      final out = PdfEngine.deletePages(doc, {1});
      expect(PdfEngine.inspect(out).pageCount, 2);
      expect(asText(out), isNot(contains('DropMe')));
    });

    test('deleting every page throws', () {
      final doc = makeDoc(['Only']);
      expect(() => PdfEngine.deletePages(doc, {0}),
          throwsA(isA<PdfException>()));
    });

    test('reorder pages', () {
      final doc = makeDoc(['PageA', 'PageB', 'PageC']);
      final out = PdfEngine.reorderPages(doc, [2, 1, 0]);
      expect(PdfEngine.inspect(out).pageCount, 3);
      final text = asText(out);
      expect(text.indexOf('PageC'), lessThan(text.indexOf('PageB')));
      expect(text.indexOf('PageB'), lessThan(text.indexOf('PageA')));
    });

    test('rotate all pages writes /Rotate', () {
      final doc = makeDoc(['One', 'Two']);
      final out = PdfEngine.rotatePages(doc, null, 90);
      expect(PdfEngine.inspect(out).pageCount, 2);
      expect('/Rotate 90'.allMatches(asText(out)).length, 2);
    });

    test('rotate subset and accumulate', () {
      final doc = makeDoc(['One', 'Two']);
      final once = PdfEngine.rotatePages(doc, {0}, 90);
      expect('/Rotate 90'.allMatches(asText(once)).length, 1);
      final twice = PdfEngine.rotatePages(once, {0}, 90);
      expect(asText(twice), contains('/Rotate 180'));
      final wrapped = PdfEngine.rotatePages(doc, null, 450);
      expect(asText(wrapped), contains('/Rotate 90'));
    });

    test('add blank page at end and start', () {
      final doc = makeDoc(['One', 'Two']);
      expect(PdfEngine.inspect(PdfEngine.addBlankPage(doc)).pageCount, 3);
      final atStart = PdfEngine.addBlankPage(doc, atEnd: false);
      expect(PdfEngine.inspect(atStart).pageCount, 3);
      // Inherited MediaBox is materialized on copied pages.
      expect(asText(atStart), contains('/MediaBox [0 0 612 792]'));
    });
  });

  group('metadata and stamp', () {
    test('setMetadata round-trips, including Arabic (UTF-16BE)', () {
      final doc = makeDoc(['One'], title: 'Old', author: 'Old Author');
      final out = PdfEngine.setMetadata(doc,
          title: 'عنوان جديد', author: 'New Author');
      final info = PdfEngine.inspect(out);
      expect(info.title, 'عنوان جديد');
      expect(info.author, 'New Author');
    });

    test('setMetadata with one field keeps the other', () {
      final doc = makeDoc(['One'], title: 'Keep Me', author: 'Someone');
      final out = PdfEngine.setMetadata(doc, author: 'Changed');
      final info = PdfEngine.inspect(out);
      expect(info.title, 'Keep Me');
      expect(info.author, 'Changed');
    });

    test('stamp text lands in output, page count unchanged', () {
      final doc = makeDoc(['One', 'Two']);
      final out = PdfEngine.addTextStamp(doc, 'CONFIDENTIAL');
      expect(PdfEngine.inspect(out).pageCount, 2);
      expect(asText(out), contains('(CONFIDENTIAL) Tj'));
      expect(asText(out), contains('/ExtGState'));
    });

    test('stamp subset only, non-Latin becomes ?', () {
      final doc = makeDoc(['One', 'Two']);
      final out = PdfEngine.addTextStamp(doc, 'سري', pages: {1});
      expect(asText(out), contains('(???) Tj'));
      expect('(???) Tj'.allMatches(asText(out)).length, 1);
    });
  });

  group('compress', () {
    test('repetitive content compresses and stays valid', () {
      final big = 'RepeatedWord ' * 400;
      final doc = makeDoc([big, big]);
      final (out, saved) = PdfEngine.compress(doc);
      expect(saved, greaterThan(0.3));
      expect(out.length, lessThan(doc.length));
      expect(PdfEngine.inspect(out).pageCount, 2);
      expect(asText(out), contains('/FlateDecode'));
    });

    test('compressing an already-compressed file stays valid', () {
      final big = 'RepeatedWord ' * 400;
      final (once, _) = PdfEngine.compress(makeDoc([big]));
      final (twice, saved) = PdfEngine.compress(once);
      expect(saved, greaterThanOrEqualTo(0));
      expect(PdfEngine.inspect(twice).pageCount, 1);
    });

    test('unreferenced objects are dropped', () {
      final junk = 'JUNKJUNK' * 500;
      final doc = buildPdf([
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
        '<< /Type /Page /Parent 2 0 R >>',
        '<< /Unused ($junk) >>',
      ]);
      final (out, saved) = PdfEngine.compress(doc);
      expect(saved, greaterThan(0));
      expect(asText(out), isNot(contains('JUNKJUNK')));
      expect(PdfEngine.inspect(out).pageCount, 1);
    });
  });

  group('unlock', () {
    test('wrong password throws wrong-password', () {
      expect(
        () => PdfEngine.unlock(makeEncrypted(aes: false), 'nope'),
        throwsA(predicate<PdfException>((e) => e.message == 'wrong-password')),
      );
    });

    test('RC4 R3 unlock with user password', () {
      final out = PdfEngine.unlock(makeEncrypted(aes: false), 'userpw');
      final info = PdfEngine.inspect(out);
      expect(info.encrypted, isFalse);
      expect(info.pageCount, 1);
      expect(info.title, 'Secret Title');
      expect(info.author, 'Hidden Author');
      expect(asText(out), contains('SecretPage'));
    });

    test('RC4 R3 unlock with owner password', () {
      final out = PdfEngine.unlock(makeEncrypted(aes: false), 'ownerpw');
      expect(PdfEngine.inspect(out).title, 'Secret Title');
      expect(asText(out), contains('SecretPage'));
    });

    test('RC4 R2 (40-bit) unlock with user and owner passwords', () {
      for (final pw in ['userpw', 'ownerpw']) {
        final out =
            PdfEngine.unlock(makeEncrypted(aes: false, revision: 2), pw);
        expect(PdfEngine.inspect(out).title, 'Secret Title');
        expect(asText(out), contains('SecretPage'));
      }
    });

    test('AESV2 R4 unlock with user and owner passwords', () {
      for (final pw in ['userpw', 'ownerpw']) {
        final out =
            PdfEngine.unlock(makeEncrypted(aes: true, revision: 4), pw);
        final info = PdfEngine.inspect(out);
        expect(info.encrypted, isFalse);
        expect(info.title, 'Secret Title');
        expect(asText(out), contains('SecretPage'));
      }
    });

    test('encrypted input to other ops throws encrypted', () {
      final doc = makeEncrypted(aes: false);
      expect(
        () => PdfEngine.extractPages(doc, [0]),
        throwsA(predicate<PdfException>((e) => e.message == 'encrypted')),
      );
      expect(
        () => PdfEngine.merge([doc]),
        throwsA(predicate<PdfException>((e) => e.message == 'encrypted')),
      );
    });

    test('R5 throws unsupported-encryption', () {
      final doc = buildPdf(
        [
          '<< /Type /Catalog /Pages 2 0 R >>',
          '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
          '<< /Type /Page /Parent 2 0 R >>',
          '<< /Filter /Standard /V 5 /R 5 /Length 256 '
              '/O <${'00' * 48}> /U <${'00' * 48}> /P -3904 >>',
        ],
        trailerExtra: '/Encrypt 4 0 R /ID [<${'11' * 16}><${'11' * 16}>]',
      );
      expect(
        () => PdfEngine.unlock(doc, 'whatever'),
        throwsA(predicate<PdfException>(
            (e) => e.message.startsWith('unsupported-encryption'))),
      );
    });

    test('unlock of plain PDF rebuilds it', () {
      final doc = makeDoc(['Plain'], title: 'T');
      final out = PdfEngine.unlock(doc, 'ignored');
      expect(PdfEngine.inspect(out).pageCount, 1);
      expect(PdfEngine.inspect(out).title, 'T');
    });
  });

  test('round-trip chain: merge -> extract -> rotate -> stamp -> compress',
      () {
    final merged = PdfEngine.merge([
      makeDoc(['A1', 'A2']),
      makeDoc(['B1', 'B2']),
    ]);
    final extracted = PdfEngine.extractPages(merged, [3, 0, 1]);
    final rotated = PdfEngine.rotatePages(extracted, null, 90);
    final stamped = PdfEngine.addTextStamp(rotated, 'DRAFT');
    final (compressed, _) = PdfEngine.compress(stamped);
    final info = PdfEngine.inspect(compressed);
    expect(info.pageCount, 3);
    expect(info.encrypted, isFalse);
  });
}
