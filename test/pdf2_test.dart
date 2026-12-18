import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:toolbox/cat_pdf.dart';
import 'package:toolbox/pdf_engine.dart';
import 'package:toolbox/tools_pdf2.dart';

/// Handcrafted multi-page PDF: text pages + info + stamp annot on page 1 +
/// embedded file + flate RGB image XObject.
Uint8List makeDoc(List<String> texts, {bool extras = false}) {
  final bodies = <Object>[];
  // 1 catalog, 2 pages, then (page, content) pairs, font, info, extras...
  final fontNum = 3 + texts.length * 2;
  final infoNum = fontNum + 1;
  final stampNum = infoNum + 1;
  final fileSpecNum = stampNum + 1;
  final embeddedNum = fileSpecNum + 1;
  final imageNum = embeddedNum + 1;
  final kids = [for (var i = 0; i < texts.length; i++) '${3 + i * 2} 0 R']
      .join(' ');
  bodies.add(
    '<< /Type /Catalog /Pages 2 0 R '
    '${extras ? '/Names << /EmbeddedFiles << /Names [(note.txt) $fileSpecNum 0 R] >> >>' : ''} >>',
  );
  bodies.add(
    '<< /Type /Pages /Kids [$kids] /Count ${texts.length} '
    '/MediaBox [0 0 612 792] '
    '/Resources << /Font << /F1 $fontNum 0 R >> '
    '${extras ? '/XObject << /Im1 $imageNum 0 R >>' : ''} >> >>',
  );
  for (var i = 0; i < texts.length; i++) {
    final contentNum = 4 + i * 2;
    bodies.add(
      '<< /Type /Page /Parent 2 0 R /Contents $contentNum 0 R '
      '${extras && i == 0 ? '/Annots [$stampNum 0 R]' : ''} >>',
    );
    final content = 'BT /F1 24 Tf 72 720 Td (${texts[i]}) Tj ET\n';
    bodies.add(('<< /Length ${content.length} >>', latin1.encode(content)));
  }
  bodies.add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
  bodies.add('<< /Title (Sample) /Author (Tester) /Creator (UnitTest) >>');
  if (extras) {
    bodies.add(
      '<< /Type /Annot /Subtype /Stamp /Rect [10 10 110 40] '
      '/Contents (DRAFT) >>',
    );
    bodies.add(
      '<< /Type /Filespec /F (note.txt) /EF << /F $embeddedNum 0 R >> >>',
    );
    final payload = utf8.encode('attached hello');
    bodies.add((
      '<< /Type /EmbeddedFile /Length ${payload.length} >>',
      payload,
    ));
    // 2x2 RGB image, flate.
    final raw = Uint8List.fromList([
      255, 0, 0, 0, 255, 0, //
      0, 0, 255, 255, 255, 0,
    ]);
    final comp = const ZLibEncoder().encodeBytes(raw);
    bodies.add((
      '<< /Type /XObject /Subtype /Image /Width 2 /Height 2 '
          '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode '
          '/Length ${comp.length} >>',
      comp,
    ));
  }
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
  final xref = builder.length;
  write('xref\n0 ${bodies.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  write(
    'trailer\n<< /Size ${bodies.length + 1} /Root 1 0 R '
    '/Info $infoNum 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return builder.toBytes();
}

Uint8List zipOf(Map<String, String> files) {
  final a = Archive();
  files.forEach((name, content) {
    final bytes = utf8.encode(content);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return Uint8List.fromList(ZipEncoder().encode(a));
}

void main() {
  final doc = makeDoc([
    'Hello World page one',
    'Second page SECRET text',
    'Third page here',
    'Fourth page end',
  ], extras: true);

  group('catalogue', () {
    test('exactly 55 unique tools, pdf-ish categories, bilingual', () {
      expect(catPdf.length, 55);
      expect(catPdf.map((t) => t.id).toSet().length, 55);
      for (final t in catPdf) {
        expect(t.nameAr, isNotEmpty, reason: t.id);
        expect(t.nameEn, isNotEmpty, reason: t.id);
        expect(t.descAr, isNotEmpty, reason: t.id);
        expect(t.descEn, isNotEmpty, reason: t.id);
        expect(t.keywords, isNotEmpty, reason: t.id);
        expect(
          ['pdf', 'security', 'developer', 'text'],
          contains(t.category),
          reason: t.id,
        );
      }
    });
  });

  group('extract & inspect', () {
    test('text extraction per page', () {
      final pages = Pdf2.extractTextPages(doc);
      expect(pages.length, 4);
      expect(pages[0], contains('Hello World'));
      expect(pages[1], contains('SECRET'));
    });

    test('metadata, structure, fonts, colors, sizes', () {
      expect(Pdf2.metadata(doc)['Title'], 'Sample');
      final st = Pdf2.structure(doc);
      expect(st['version'], '1.7');
      expect(st['pages'], 4);
      expect(st['images'], 1);
      expect(st['attachments'], 1);
      expect(st['encrypted'], false);
      final fonts = Pdf2.fonts(doc);
      expect(fonts.single['name'], 'Helvetica');
      expect(fonts.single['embedded'], false);
      expect(Pdf2.colorSpaces(doc), contains('DeviceRGB'));
      expect(Pdf2.pageSizes(doc).first.$1, 612);
    });

    test('attachments and embedded images', () {
      final atts = Pdf2.attachments(doc);
      expect(atts.single.$1, 'note.txt');
      expect(utf8.decode(atts.single.$2), 'attached hello');
      final (images, unsupported) = Pdf2.extractImages(doc, 'png');
      expect(unsupported, 0);
      expect(images.single.$1, 'image-1.png');
      expect(img.decodePng(images.single.$2)!.width, 2);
      final (jpgs, _) = Pdf2.extractImages(doc, 'jpg');
      expect(jpgs.single.$2.sublist(0, 2), [0xFF, 0xD8]);
    });

    test('compare finds the changed line', () {
      final other = makeDoc(['Hello World page one', 'Changed line']);
      final (diff, sim) = compareTexts(
        Pdf2.extractTextPages(doc).join('\n'),
        Pdf2.extractTextPages(other).join('\n'),
      );
      expect(diff, contains('+ Changed line'));
      expect(sim, lessThan(1));
    });
  });

  group('organize & transforms', () {
    test('interleave reverses B by default', () {
      final a = makeDoc(['A1', 'A2']);
      final b = makeDoc(['B1', 'B2']);
      final out = Pdf2.interleave(a, b);
      final pages = Pdf2.extractTextPages(out);
      expect(pages.length, 4);
      expect(pages[0], contains('A1'));
      expect(pages[1], contains('B2'));
      expect(pages[3], contains('B1'));
    });

    test('n-up and booklet page counts', () {
      expect(Pdf2.pageCount(Pdf2.nUp(doc, 4)), 1);
      expect(Pdf2.pageCount(Pdf2.nUp(doc, 2)), 2);
      final five = makeDoc(['1', '2', '3', '4', '5']);
      // padded to 8 -> 4 sheet sides
      expect(Pdf2.pageCount(Pdf2.booklet(five)), 4);
      expect(Pdf2.pageCount(Pdf2.booklet(doc)), 2);
    });

    test('crop, margins, resize change page box', () {
      final cropped = Pdf2.crop(doc, left: 36, right: 36, top: 36, bottom: 36);
      expect(Pdf2.pageSizes(cropped).first.$1, 540);
      final margined = Pdf2.addMargins(
        doc,
        left: 72,
        right: 0,
        top: 0,
        bottom: 0,
      );
      expect(Pdf2.pageSizes(margined).first.$1, 684);
      final resized = Pdf2.resize(doc, 595.28, 841.89);
      expect(Pdf2.pageSizes(resized).first.$1, closeTo(595.28, 0.1));
      // content survives transforms
      expect(Pdf2.extractTextPages(resized).first, contains('Hello'));
    });
  });

  group('stamps & overlays', () {
    test('page numbers, header/footer, bates, date, watermark', () {
      final numbered = Pdf2.pageNumbers(doc, format: 'Page {n} of {total}');
      expect(Pdf2.extractTextPages(numbered)[1], contains('Page 2 of 4'));
      final hf = Pdf2.headerFooter(doc, header: 'MyDoc', footer: '{n}/{total}');
      expect(Pdf2.extractTextPages(hf).first, contains('MyDoc'));
      final bates = Pdf2.bates(doc, prefix: 'ABC', startAt: 7);
      expect(Pdf2.extractTextPages(bates).first, contains('ABC000007'));
      final dated = Pdf2.dateStamp(doc, prefix: 'Date: ');
      expect(
        Pdf2.extractTextPages(dated).first,
        contains('${DateTime.now().year}-'),
      );
      final wm = Pdf2.watermark(doc, 'DRAFT');
      expect(Pdf2.extractTextPages(wm).first, contains('DRAFT'));
    });

    test('sign stamps image, annotate adds note and highlight', () {
      final image = img.Image(width: 40, height: 12, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(0, 0, 0, 255));
      final signed = Pdf2.stampImage(doc, 0, image);
      expect(Pdf2.pageCount(signed), 4);
      // original image + signature image + its alpha SMask
      expect(Pdf2.structure(signed)['images'], 3);
      final noted = Pdf2.addNote(doc, 0, 'check this');
      expect(latin1.decode(noted), contains('/Subtype /Text'));
      final highlighted = Pdf2.drawOnPage(
        doc,
        0,
        rects: [(0.1, 0.1, 0.5, 0.05)],
        color: (1, 0.85, 0),
        fillRects: true,
        opacity: 0.4,
      );
      expect(Pdf2.pageCount(highlighted), 4);
    });
  });

  group('flatten, redact, watermark removal, metadata', () {
    test('flatten drops stamp annotation', () {
      final (out, baked, dropped) = Pdf2.flatten(doc);
      expect(dropped, 1);
      expect(baked, 0); // stamp has no appearance stream
      expect(latin1.decode(out), isNot(contains('/Subtype /Stamp')));
    });

    test('redact removes term text ops and draws box', () {
      final (out, removed) = Pdf2.redact(
        doc,
        pageIndex: 1,
        rects: [(0.1, 0.1, 0.6, 0.06)],
        term: 'SECRET',
      );
      expect(removed, 1);
      expect(Pdf2.extractText(out), isNot(contains('SECRET')));
      expect(Pdf2.extractText(out), contains('Hello World'));
    });

    test('remove watermark drops stamp + matching text', () {
      final wm = Pdf2.watermark(doc, 'DRAFT');
      final (out, stamps, texts) = Pdf2.removeWatermark(wm, term: 'DRAFT');
      expect(stamps, 1);
      expect(texts, 4);
      expect(Pdf2.extractText(out), isNot(contains('DRAFT')));
    });

    test('set and remove metadata', () {
      final edited = Pdf2.setMetadata(doc, {
        'Title': 'New Title',
        'Author': '',
      });
      expect(Pdf2.metadata(edited)['Title'], 'New Title');
      expect(Pdf2.metadata(edited).containsKey('Author'), false);
      final stripped = Pdf2.removeMetadata(doc);
      expect(Pdf2.metadata(stripped), isEmpty);
      expect(Pdf2.pageCount(stripped), 4);
    });
  });

  group('security', () {
    test('protect -> unlock roundtrip, wrong password rejected', () {
      final protected = Pdf2.protect(
        doc,
        userPassword: 'open123',
        ownerPassword: 'owner456',
      );
      expect(PdfEngine.inspect(protected).encrypted, true);
      expect(Pdf2.structure(protected)['encryptR'], 4);
      expect(
        () => PdfEngine.unlock(protected, 'wrong'),
        throwsA(isA<PdfException>()),
      );
      final unlocked = PdfEngine.unlock(protected, 'open123');
      expect(Pdf2.extractText(unlocked), contains('Hello World'));
      // owner password also opens
      final byOwner = PdfEngine.unlock(protected, 'owner456');
      expect(Pdf2.pageCount(byOwner), 4);
    });

    test('restrict: empty user password, permission bits set', () {
      final restricted = Pdf2.protect(
        doc,
        userPassword: '',
        ownerPassword: 'own',
        permissions: Pdf2.permissionBits(
          print: true,
          copy: false,
          modify: false,
          annotate: false,
        ),
      );
      final st = Pdf2.structure(restricted);
      final p = st['permissions'] as int;
      expect(p & 0x4, isNot(0)); // print allowed
      expect(p & 0x10, 0); // copy blocked
      final unlocked = PdfEngine.unlock(restricted, '');
      expect(Pdf2.pageCount(unlocked), 4);
    });
  });

  group('conversions', () {
    test('markdown/html/text/latex blocks to PDF', () async {
      final md = await blocksToPdf(
        markdownBlocks('# Title\n\nHello **world**\n\n- a\n- b\n'),
      );
      expect(Pdf2.pageCount(md), greaterThanOrEqualTo(1));
      final html = await blocksToPdf(
        htmlBlocks('<h1>Hi</h1><p>Para</p><ul><li>One</li></ul>'),
      );
      expect(Pdf2.pageCount(html), 1);
      final tex = latexBlocks(
        r'\title{T}\begin{document}\section{S} $E=mc^2$ \alpha\end{document}',
      );
      expect(tex.map((b) => b.$2).join(' '), contains('α'));
      expect(Pdf2.pageCount(await blocksToPdf(tex)), 1);
    });

    test('pdf to html contains page text', () {
      final html = pdfToHtml(doc, 'Sample');
      expect(html, contains('Hello World'));
      expect(html, contains('Page 4'));
    });

    test('docx/pptx/xlsx/csv blocks', () async {
      final docx = zipOf({
        'word/document.xml':
            '<w:document><w:body>'
            '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr>'
            '<w:r><w:t>Heading</w:t></w:r></w:p>'
            '<w:p><w:r><w:t>Body text</w:t></w:r></w:p>'
            '</w:body></w:document>',
      });
      expect(docxBlocks(docx).first, ('h1', 'Heading'));
      expect(Pdf2.pageCount(await blocksToPdf(docxBlocks(docx))), 1);

      final pptx = zipOf({
        'ppt/slides/slide1.xml':
            '<p:sld><a:p><a:r><a:t>Slide Title</a:t></a:r></a:p>'
            '<a:p><a:r><a:t>Bullet</a:t></a:r></a:p></p:sld>',
        'ppt/slides/slide2.xml':
            '<p:sld><a:p><a:r><a:t>Second</a:t></a:r></a:p></p:sld>',
      });
      final pptxPdf = await blocksToPdf(pptxBlocks(pptx), landscape: true);
      expect(Pdf2.pageCount(pptxPdf), 2);

      final xlsx = zipOf({
        'xl/sharedStrings.xml':
            '<sst><si><t>Name</t></si><si><t>Age</t></si></sst>',
        'xl/worksheets/sheet1.xml':
            '<worksheet><sheetData>'
            '<row r="1"><c r="A1" t="s"><v>0</v></c>'
            '<c r="B1" t="s"><v>1</v></c></row>'
            '<row r="2"><c r="A2" t="inlineStr"><is><t>Ali</t></is></c>'
            '<c r="B2"><v>30</v></c></row>'
            '</sheetData></worksheet>',
      });
      final xBlocks = xlsxBlocks(xlsx);
      expect(xBlocks.last.$2, contains('Name\tAge'));
      expect(xBlocks.last.$2, contains('Ali\t30'));

      final csv = csvBlocks('a,b\n"x,y",2\n');
      expect(csv.single.$2, contains('x,y\t2'));
    });

    test('text layout render produces an image', () {
      final image = Pdf2.renderTextPage('Hello\nWorld');
      expect(image.width, 1240);
      expect(img.encodePng(image).sublist(1, 4), [0x50, 0x4E, 0x47]);
    });
  });
}
