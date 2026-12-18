import 'dart:convert';

// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:toolbox/cat_data.dart';
import 'package:toolbox/tools_data.dart';

void main() {
  group('catalogue', () {
    test('exactly 36 data tools with unique ids', () {
      expect(catData.length, 36);
      expect(catData.map((t) => t.id).toSet().length, 36);
      for (final t in catData) {
        expect(t.category, 'data', reason: t.id);
        expect(t.nameEn, isNotEmpty, reason: t.id);
        expect(t.nameAr, isNotEmpty, reason: t.id);
        expect(t.descEn, isNotEmpty, reason: t.id);
        expect(t.descAr, isNotEmpty, reason: t.id);
        // keywords carry both English and Arabic terms
        expect(RegExp(r'[A-Za-z]').hasMatch(t.keywords), isTrue, reason: t.id);
        expect(
          RegExp(r'[\u0600-\u06FF]').hasMatch(t.keywords),
          isTrue,
          reason: t.id,
        );
      }
    });
  });

  group('delimited', () {
    test('detect + parse semicolon and pipe', () {
      expect(Delim.detect('a;b;c\n1;2;3'), ';');
      expect(Delim.detect('a|b\n1|2'), '|');
      expect(Delim.detect('a\tb\n1\t2'), '\t');
      expect(Delim.parse('a;b\n"x;y";2', ';')[1][0], 'x;y');
    });

    test('encode quotes delimiter and quotes', () {
      final out = Delim.encode([
        ['a', 'b;c'],
        ['he said "hi"', 'x'],
      ], ';');
      expect(out, contains('"b;c"'));
      expect(Delim.parse(out, ';')[1][0], 'he said "hi"');
    });

    test('type inference', () {
      expect(inferCellType('42'), 'integer');
      expect(inferCellType('4.25'), 'number');
      expect(inferCellType('true'), 'boolean');
      expect(inferCellType('2026-12-18'), 'date');
      expect(inferCellType(''), 'empty');
      expect(typedCell('42'), 42);
      expect(typedCell('yes'), isTrue);
      expect(typedCell(''), isNull);
    });
  });

  group('csv ops', () {
    final rows = Delim.parse(
      'name,city,age\nLayla,Cairo,29\nOmar,Giza,\nLayla,Cairo,29\nMia,Prague,41',
      ',',
    );

    test('analyze reports types, missing, outliers info', () {
      final out = CsvOps.analyze(rows);
      expect(out, contains('age — integer'));
      expect(out, contains('missing 1'));
      expect(out, contains('unique 3'));
    });

    test('validate flags ragged, dup headers, unclosed quote', () {
      final bad = 'id,name,name\n1,Layla\n2,"Omar,3';
      final out = CsvOps.validate(bad, Delim.parse(bad, ','));
      expect(out, contains('Duplicate header'));
      expect(out, contains('ragged'));
      expect(out, contains('INVALID'));
      expect(
        CsvOps.validate('a,b\n1,2', Delim.parse('a,b\n1,2', ',')),
        contains('VALID'),
      );
    });

    test('clean trims, dedupes, fills, renames', () {
      final messy = Delim.parse(' name ,age\n Layla ,29\nLayla,29\nOmar,', ',');
      final cleaned = CsvOps.clean(
        messy,
        fillMissing: '0',
        renameSpec: 'age=years',
      );
      expect(cleaned.length, 3);
      expect(cleaned[0], ['name', 'years']);
      expect(cleaned[2], ['Omar', '0']);
    });

    test('missing report + fill strategies', () {
      expect(CsvOps.missingReport(rows, 'report'), contains('age: 1/4'));
      final filled = CsvOps.fillMissing(rows, 'mean');
      expect(filled[2][2], '33'); // (29+29+41)/3
      expect(CsvOps.fillMissing(rows, 'drop').length, 4);
      expect(CsvOps.fillMissing(rows, 'mode')[2][2], '29');
    });

    test('duplicates counted and removed', () {
      final out = CsvOps.duplicateReport(rows, true);
      expect(out, contains('1 duplicate copies'));
      expect(out, contains('Deduplicated CSV (3 rows)'));
    });

    test('merge and split columns round trip', () {
      final people = Delim.parse('first,last,city\nLayla,Hassan,Cairo', ',');
      final merged = CsvOps.mergeColumns(people, [0, 1], ' ', 'full', false);
      expect(merged[0], ['full', 'city']);
      expect(merged[1][0], 'Layla Hassan');
      final split = CsvOps.splitColumn(
        Delim.parse('name,address\nLayla,"Cairo, Egypt"', ','),
        1,
        ', ',
        0,
      );
      expect(split[0], ['name', 'address_1', 'address_2']);
      expect(split[1], ['Layla', 'Cairo', 'Egypt']);
    });

    test('sort and filter numeric and text', () {
      final out = CsvOps.sortFilter(
        rows,
        sortCol: 2,
        ascending: false,
        filterSpec: 'age >= 29',
      );
      expect(out.length, 4); // header + 3 (empty age filtered out)
      expect(out[1][0], 'Mia');
      final text = CsvOps.sortFilter(
        rows,
        sortCol: 0,
        ascending: true,
        filterSpec: 'city contains air',
      );
      expect(text.length, 3);
    });

    test('conversions: records, sql, markdown, html, xml', () {
      final records = CsvOps.toRecords(rows);
      expect(records.first['age'], 29);
      expect(records[1]['age'], isNull);
      final sql = CsvOps.toSql(records, 'people', createTable: true);
      expect(sql, contains('CREATE TABLE people'));
      expect(
        sql,
        contains(
          "INSERT INTO people (name, city, age) VALUES ('Layla', 'Cairo', 29);",
        ),
      );
      expect(sql, contains('NULL'));
      expect(CsvOps.toMarkdown(rows), contains('| name | city | age |'));
      expect(CsvOps.toHtml(rows), contains('<th>name</th>'));
      expect(CsvOps.toXml(rows), contains('<name>Layla</name>'));
    });
  });

  group('statistics', () {
    final xs = Stats.parseNumbers('2, 4, 4, 4, 5, 5, 7, 9');

    test('mean median mode sd quartiles', () {
      expect(Stats.mean(xs), 5);
      expect(Stats.median(xs), 4.5);
      expect(Stats.modes(xs), [4.0]);
      expect(Stats.stdev(xs, sample: false), closeTo(2, 1e-9));
      expect(Stats.percentile(xs, 25), 4);
      expect(Stats.percentile(xs, 90), closeTo(7.6, 1e-9));
      expect(Stats.describe(xs), contains('Outliers'));
    });

    test('outliers, correlation, regression', () {
      expect(Stats.outliers([1, 2, 3, 4, 5, 100]), [100.0]);
      expect(Stats.correlation([1, 2, 3], [2, 4, 6]), closeTo(1, 1e-9));
      final (slope, intercept, r2) = Stats.regression([1, 2, 3], [3, 5, 7]);
      expect(slope, closeTo(2, 1e-9));
      expect(intercept, closeTo(1, 1e-9));
      expect(r2, closeTo(1, 1e-9));
    });

    test('parse numbers rejects junk', () {
      expect(() => Stats.parseNumbers('1, x, 3'), throwsFormatException);
    });
  });

  group('json ops', () {
    test('flatten / unflatten round trip with arrays', () {
      final v = {
        'user': {'name': 'Layla', 'age': 29},
        'tags': ['dart', 'data'],
      };
      final flat = JsonOps.flatten(v);
      expect(flat['user.name'], 'Layla');
      expect(flat['tags.1'], 'data');
      expect(JsonOps.unflatten(flat), v);
    });

    test('diff ignores key order, reports changes', () {
      expect(
        JsonOps.diff({'a': 1, 'b': 2}, {'b': 2, 'a': 1}),
        contains('Identical'),
      );
      final d = JsonOps.diff({'a': 1}, {'a': 2, 'c': 3});
      expect(d, contains('~ \$.a: 1 → 2'));
      expect(d, contains('+ \$.c'));
    });

    test('schema inference merges array items, validation catches errors', () {
      final schema = JsonOps.inferSchema([
        {'id': 1, 'email': 'a@b.com'},
        {'id': 2},
      ]);
      final items = (schema['items'] as Map).cast<String, Object?>();
      expect(items['required'], ['id']);
      final props = (items['properties'] as Map).cast<String, Object?>();
      expect((props['email'] as Map)['format'], 'email');
      final errors = JsonOps.validateAgainstSchema(
        {'id': 'x', 'extra': 1},
        {
          'type': 'object',
          'properties': {
            'id': {'type': 'integer', 'minimum': 1},
          },
          'required': ['id', 'name'],
          'additionalProperties': false,
        },
      );
      expect(errors.length, 3);
    });

    test('jsonpath subset', () {
      final doc = jsonDecode(
        '{"store":{"book":[{"title":"A","price":10},{"title":"B","price":30}]}}',
      );
      expect(JsonOps.jsonPath(doc, r'$.store.book[0].title'), ['A']);
      expect(JsonOps.jsonPath(doc, r'$..price'), [10, 30]);
      expect(JsonOps.jsonPath(doc, r'$.store.book[?(@.price < 20)].title'), [
        'A',
      ]);
      expect(JsonOps.jsonPath(doc, r'$.store.book[-1].title'), ['B']);
      expect(JsonOps.jsonPath(doc, r'$.store.book[*].title'), ['A', 'B']);
    });

    test('to csv / xml / typescript', () {
      final rows = JsonOps.toCsvRows([
        {
          'id': 1,
          'addr': {'city': 'Cairo'},
        },
        {'id': 2, 'name': 'Omar'},
      ]);
      expect(rows.first, ['id', 'addr.city', 'name']);
      expect(rows[1], ['1', 'Cairo', '']);
      expect(
        JsonOps.toXml({
          'a': [1, 2],
        }),
        contains('<a>1</a>'),
      );
      final ts = JsonOps.toTypeScript([
        {'id': 1, 'name': 'Layla'},
        {'id': 2},
      ], 'Person');
      expect(ts, contains('interface PersonItem'));
      expect(ts, contains('name?: string;'));
      expect(ts, contains('type Person = PersonItem[];'));
    });

    test('error describes line and column', () {
      expect(
        () => JsonOps.parse('{\n  "a": 1,\n}'),
        throwsA(predicate((e) => e.toString().contains('line 3'))),
      );
    });
  });

  group('yaml', () {
    test('parses maps, lists, scalars, comments, block scalar', () {
      final v = Yaml.parse('''
# comment
app:
  name: Toolbox
  free: true
  ratio: 0.75
  count: 42
features:
  - csv
  - json
people:
  - name: Layla
    age: 29
  - name: Omar
    age: 34
notes: |
  line one
  line two
flow: [1, two, {x: 3}]
quoted: "hi: there"
nothing: ~
''') as Map;
      expect((v['app'] as Map)['free'], isTrue);
      expect((v['app'] as Map)['count'], 42);
      expect(v['features'], ['csv', 'json']);
      expect(((v['people'] as List)[1] as Map)['name'], 'Omar');
      expect(v['notes'], 'line one\nline two');
      expect(v['flow'], [
        1,
        'two',
        {'x': 3},
      ]);
      expect(v['quoted'], 'hi: there');
      expect(v['nothing'], isNull);
    });

    test('anchors, aliases and merge keys', () {
      final v = Yaml.parse('''
base: &base
  retries: 3
  timeout: 10
prod:
  <<: *base
  timeout: 30
''') as Map;
      expect((v['prod'] as Map)['retries'], 3);
      expect((v['prod'] as Map)['timeout'], 30);
    });

    test('encode round trips through parse', () {
      final original = {
        'name': 'Toolbox',
        'tags': ['a', 'b'],
        'nested': {
          'on': true,
          'items': [
            {'id': 1, 'label': 'x: y'},
            {'id': 2, 'label': 'plain'},
          ],
        },
        'empty': <String, Object?>{},
        'count': 3,
      };
      final encoded = Yaml.encode(original);
      expect(Yaml.parse(encoded), original);
    });
  });

  group('mock data', () {
    test('seeded generation is deterministic and typed', () {
      final a = MockData.generate(
        'id:id, name:name, age:int:18-70, email:email, active:bool',
        5,
        42,
      );
      final b = MockData.generate(
        'id:id, name:name, age:int:18-70, email:email, active:bool',
        5,
        42,
      );
      expect(a, b);
      expect(a.length, 5);
      expect(a.first['id'], 1);
      expect(a.first['age'], inInclusiveRange(18, 70));
      expect('${a.first['email']}', contains('@example.com'));
      expect(MockData.render(a, 'csv', 'users'), contains('id,name,age'));
      expect(MockData.render(a, 'sql', 'users'), contains('INSERT INTO users'));
      expect(() => MockData.generate('x:bogus', 1, 1), throwsFormatException);
    });
  });

  group('widgets', () {
    Finder outputContaining(String needle) => find.byWidgetPredicate(
      (w) => w is SelectableText && (w.data ?? '').contains(needle),
    );

    Future<void> pumpTool(WidgetTester tester, String id) async {
      tester.view.physicalSize = const Size(1200, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final tool = catData.firstWhere((t) => t.id == id);
      await tester.pumpWidget(MaterialApp(home: tool.builder(null)));
      await tester.pumpAndSettle();
    }

    testWidgets('csv-to-json sample run produces typed JSON', (tester) async {
      await pumpTool(tester, 'csv-to-json');
      await tester.tap(find.text('Sample data'));
      await tester.pumpAndSettle();
      expect(outputContaining('"name": "Layla Hassan"'), findsWidgets);
      expect(outputContaining('"age": 29'), findsWidgets);
    });

    testWidgets('csv-charts sample draws a chart', (tester) async {
      await pumpTool(tester, 'csv-charts');
      await tester.tap(find.text('Sample data'));
      await tester.pumpAndSettle();
      expect(find.byType(CustomPaint), findsWidgets);
      expect(find.textContaining('sales by month'), findsOneWidget);
    });

    testWidgets('json-viewer sample shows tree', (tester) async {
      await pumpTool(tester, 'json-viewer');
      await tester.tap(find.text('Sample data'));
      await tester.pumpAndSettle();
      expect(find.textContaining('store'), findsWidgets);
    });

    testWidgets('yaml-to-json sample converts', (tester) async {
      await pumpTool(tester, 'yaml-to-json');
      await tester.tap(find.text('Sample data'));
      await tester.pumpAndSettle();
      expect(outputContaining('"name": "Toolbox"'), findsWidgets);
    });

    testWidgets('mock generator runs without input', (tester) async {
      await pumpTool(tester, 'mock-data-generator');
      await tester.tap(find.text('Run'));
      await tester.pumpAndSettle();
      expect(outputContaining('"email"'), findsWidgets);
    });

    testWidgets('invalid json shows friendly error', (tester) async {
      await pumpTool(tester, 'json-studio');
      await tester.enterText(find.byType(TextField).first, '{bad');
      await tester.tap(find.text('Run'));
      await tester.pumpAndSettle();
      expect(outputContaining('Invalid JSON'), findsOneWidget);
    });
  });
}
