import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toolbox/catalogue.dart';
import 'package:toolbox/core.dart';
import 'package:toolbox/engines.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:toolbox/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  group('engines', () {
    test('csv parse/encode round trip with quotes', () {
      final rows = Csv.parse('a,b\n"x,y","he said ""hi"""\n1,2');
      expect(rows.length, 3);
      expect(rows[1][0], 'x,y');
      expect(rows[1][1], 'he said "hi"');
      expect(Csv.parse(Csv.encode(rows)), rows);
    });

    test('csv column stats', () {
      final rows = Csv.parse('n\n10\n20\n30');
      final s = Csv.columnStats(rows, 0);
      expect(s['sum'], 60);
      expect(s['avg'], 20);
      expect(s['median'], 20);
    });

    test('json format/minify/stats', () {
      expect(JsonTools.minify('{ "a": [1, 2] }'), '{"a":[1,2]}');
      expect(JsonTools.format('{"a":1}'), contains('"a": 1'));
      final s = JsonTools.stats('{"a":[1,"x",true,null]}');
      expect(s['objects'], 1);
      expect(s['arrays'], 1);
      expect(s['numbers'], 1);
      expect(() => JsonTools.format('{bad'), throwsFormatException);
    });

    test('unit conversion', () {
      final length = unitCats.firstWhere((c) => c.id == 'length');
      expect(convertUnit(length, 1, 'km', 'm'), 1000);
      expect(convertUnit(length, 1, 'mi', 'km'), closeTo(1.609344, 1e-9));
      expect(convertTemp(100, 'C', 'F'), 212);
      expect(convertTemp(32, 'F', 'K'), closeTo(273.15, 1e-9));
    });

    test('password generator honours options', () {
      final pw = PasswordGen.generate(
        length: 24,
        lower: true,
        upper: false,
        digits: true,
        symbols: false,
      );
      expect(pw.length, 24);
      expect(RegExp(r'^[a-z0-9]+$').hasMatch(pw), isTrue);
      final pw2 = PasswordGen.generate(length: 32);
      expect(pw2.length, 32);
    });

    test('word stats', () {
      final s = WordStats.analyze('Hello world. Hello toolbox!\n\nNew para.');
      expect(s.words, 6);
      expect(s.sentences, 3);
      expect(s.paragraphs, 2);
      expect(s.topWords.first.key, 'hello');
    });

    test('markdown to html', () {
      final html = Markdown.toHtml(
        '# Title\n\nSome **bold** and [link](https://x.dev)\n\n- one\n- two',
      );
      expect(html, contains('<h1>Title</h1>'));
      expect(html, contains('<strong>bold</strong>'));
      expect(html, contains('<a href="https://x.dev">link</a>'));
      expect(html, contains('<li>one</li>'));
    });

    test('zip create and list', () {
      final zip = ZipTools.create({
        'a.txt': Uint8List.fromList(utf8.encode('hello')),
        'b.txt': Uint8List.fromList(utf8.encode('world!')),
      });
      final entries = ZipTools.listEntries(zip);
      expect(entries.length, 2);
      expect(entries.first, contains('a.txt'));
    });

    test('file inspector magic and hashes', () {
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
      expect(FileInspect.magicType(png), 'PNG image');
      expect(
        FileInspect.magicType(Uint8List.fromList(utf8.encode('%PDF-1.7'))),
        'PDF document',
      );
      expect(
        FileInspect.sha256Hex(Uint8List.fromList(utf8.encode('abc'))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(FileInspect.hexPreview(png), contains('89 50 4e 47'));
    });

    test('color tools', () {
      expect(ColorTools.hex(10, 132, 255), '#0A84FF');
      expect(ColorTools.parseHex('#0A84FF'), (10, 132, 255));
      expect(ColorTools.parseHex('nope'), isNull);
      expect(ColorTools.palette(10, 132, 255).length, 6);
    });
  });

  group('catalogue', () {
    test('batch 1 has exactly 25 unique tools', () {
      expect(catalogue.length, 25);
      expect(catalogue.map((t) => t.id).toSet().length, 25);
    });

    test('search matches Arabic and English', () {
      expect(catalogue.where((t) => t.matches('merge')).length, 1);
      expect(catalogue.where((t) => t.matches('دمج')).length, 1);
      expect(
        catalogue.where((t) => t.matches('pdf')).length,
        greaterThanOrEqualTo(6),
      );
    });

    test('extension routing', () {
      expect(toolsForExtension('pdf').map((t) => t.id), contains('merge-pdf'));
      expect(
        toolsForExtension('png').map((t) => t.id),
        contains('photo-editor'),
      );
      expect(toolsForExtension('csv').first.id, 'csv-studio');
      expect(toolsForExtension('xyz').first.id, 'file-inspector');
    });
  });

  group('shell widget', () {
    testWidgets('app builds, shows tools, language switches to Arabic RTL', (
      tester,
    ) async {
      await AppState.init();
      await tester.pumpWidget(const ToolboxApp());
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Toolbox'), findsWidgets);
      await AppState.setLangMode('ar');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('صندوق الأدوات'), findsWidgets);
      final dir = Directionality.of(
        tester.element(find.text('صندوق الأدوات').first),
      );
      expect(dir, TextDirection.rtl);
      await AppState.setLangMode('en');
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Toolbox'), findsWidgets);
    });

    testWidgets('every catalogue tool opens a working screen', (tester) async {
      await AppState.init();
      await AppState.setLangMode('en');
      for (final tool in catalogue) {
        await tester.pumpWidget(MaterialApp(home: tool.builder(null)));
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byType(ToolScaffold),
          findsOneWidget,
          reason: '${tool.id} should open a ToolScaffold',
        );
        expect(
          tester.takeException(),
          isNull,
          reason: '${tool.id} threw while opening',
        );
      }
    });
  });
}
