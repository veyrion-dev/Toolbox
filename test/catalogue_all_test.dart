import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toolbox/catalogue.dart';

void main() {
  test('catalogue has exactly 552 unique tools matching inventory', () {
    // Slug list vendored from the source inventory so this test is
    // self-contained and passes in CI, where ../jellykit-app-plan
    // does not exist.
    final inv = jsonDecode(
      File('test/fixtures/inventory_slugs.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final slugs = {for (final s in inv['slugs'] as List) s as String};
    final ids = catalogue.map((t) => t.id).toList();
    expect(ids.length, 552);
    expect(ids.toSet().length, 552, reason: 'duplicate ids');
    expect(ids.toSet(), slugs, reason: 'ids must match inventory slugs');
    for (final t in catalogue) {
      expect(t.nameEn, isNotEmpty, reason: t.id);
      expect(t.nameAr, isNotEmpty, reason: t.id);
      expect(t.descEn, isNotEmpty, reason: t.id);
      expect(categoryNames.containsKey(t.category), isTrue, reason: t.id);
    }
  });

  testWidgets('every tool screen opens without exceptions', (tester) async {
    final failures = <String>[];
    for (final tool in catalogue) {
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: (_) => tool.builder(null))),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final e = tester.takeException();
      if (e != null) failures.add('${tool.id}: $e');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 10));
      tester.takeException();
    }
    expect(failures, isEmpty, reason: failures.take(20).join('\n'));
  });
}
