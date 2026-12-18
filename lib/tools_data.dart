import 'dart:convert';
import 'dart:math' as math;

// Matches core.dart, which uses material_ui for shared widgets.
// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core.dart';
import 'engines.dart';

// ============================ shared helpers ============================

String fmtNum(double v) {
  if (!v.isFinite) return v.isNaN ? 'NaN' : (v > 0 ? '∞' : '-∞');
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  var s = (v.abs() >= 100000 || (v.abs() < 0.0001 && v != 0))
      ? v.toStringAsPrecision(8)
      : v.toStringAsFixed(6);
  if (s.contains('.') && !s.contains('e')) {
    s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return s;
}

String _pct(double part, double total) =>
    total == 0 ? '0%' : '${(part / total * 100).toStringAsFixed(1)}%';

List<String> _headers(List<List<String>> rows) =>
    rows.isEmpty ? const [] : rows.first;

String _cell(List<String> row, int i) => i < row.length ? row[i] : '';

/// Resolve a column reference given as a header name or 1-based index.
int resolveColumn(List<List<String>> rows, String ref, {int fallback = 0}) {
  final r = ref.trim();
  if (rows.isEmpty || r.isEmpty) return fallback;
  final head = _headers(rows);
  for (var i = 0; i < head.length; i++) {
    if (head[i].trim().toLowerCase() == r.toLowerCase()) return i;
  }
  final n = int.tryParse(r);
  if (n != null && n >= 1 && n <= head.length) return n - 1;
  throw FormatException(
    'Column "$ref" not found. Available: ${head.join(', ')}',
  );
}

List<int> resolveColumns(List<List<String>> rows, String refs) {
  final parts = refs.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty);
  if (parts.isEmpty) {
    return [for (var i = 0; i < _headers(rows).length; i++) i];
  }
  return [for (final p in parts) resolveColumn(rows, p)];
}

// ============================ delimited text ============================

class Delim {
  /// Parse delimited text with RFC-4180-style quoting for any delimiter.
  static List<List<String>> parse(String text, String delimiter) {
    if (delimiter == ',' && !text.contains('\r')) {
      // Reuse the shared engine for plain comma CSV, but keep blank
      // interior rows visible to the validator by re-checking below.
      final rows = Csv.parse(text);
      if (rows.isNotEmpty) return rows;
    }
    final rows = <List<String>>[];
    var row = <String>[];
    var field = StringBuffer();
    var inQuotes = false;
    var i = 0;
    final s = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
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
      if (c == '"' && field.isEmpty) {
        inQuotes = true;
        i++;
      } else if (c == delimiter) {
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
    while (rows.isNotEmpty &&
        rows.last.length == 1 &&
        rows.last.first.trim().isEmpty) {
      rows.removeLast();
    }
    return rows;
  }

  static String encode(List<List<String>> rows, String delimiter) {
    if (delimiter == ',') return Csv.encode(rows);
    String esc(String v) =>
        (v.contains(delimiter) || v.contains('"') || v.contains('\n'))
        ? '"${v.replaceAll('"', '""')}"'
        : v;
    return rows.map((r) => r.map(esc).join(delimiter)).join('\n');
  }

  /// Guess the delimiter from the first non-empty lines.
  static String detect(String text) {
    final lines = text
        .split(RegExp(r'\r?\n'))
        .where((l) => l.trim().isNotEmpty)
        .take(10)
        .toList();
    if (lines.isEmpty) return ',';
    var best = ',';
    var bestScore = -1.0;
    for (final d in [',', ';', '\t', '|']) {
      final counts = lines.map((l) => d.allMatches(l).length).toList();
      final avg = counts.reduce((a, b) => a + b) / counts.length;
      final consistent = counts.every((c) => c == counts.first) ? 1.0 : 0.4;
      final score = avg * consistent;
      if (score > bestScore) {
        bestScore = score;
        best = d;
      }
    }
    return bestScore <= 0 ? ',' : best;
  }

  static String name(String d) => switch (d) {
    ',' => 'comma',
    ';' => 'semicolon',
    '\t' => 'tab',
    '|' => 'pipe',
    _ => d,
  };

  static String fromName(String n) => switch (n.trim().toLowerCase()) {
    'semicolon' || ';' => ';',
    'tab' || r'\t' || 'tsv' => '\t',
    'pipe' || '|' => '|',
    _ => ',',
  };

  static bool hasUnclosedQuote(String text) {
    var inQuotes = false;
    for (var i = 0; i < text.length; i++) {
      if (text[i] == '"') {
        if (inQuotes && i + 1 < text.length && text[i + 1] == '"') {
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      }
    }
    return inQuotes;
  }
}

/// Infer a cell type: empty | integer | number | boolean | date | string.
String inferCellType(String raw) {
  final v = raw.trim();
  if (v.isEmpty) return 'empty';
  if (RegExp(r'^[+-]?\d+$').hasMatch(v)) return 'integer';
  if (double.tryParse(v.replaceAll(',', '')) != null &&
      RegExp(r'^[+-]?[\d.,eE+-]+$').hasMatch(v)) {
    return 'number';
  }
  final low = v.toLowerCase();
  if (low == 'true' || low == 'false' || low == 'yes' || low == 'no') {
    return 'boolean';
  }
  if (RegExp(r'^\d{4}-\d{2}-\d{2}([T ].*)?$').hasMatch(v) ||
      RegExp(r'^\d{1,2}/\d{1,2}/\d{2,4}$').hasMatch(v)) {
    return 'date';
  }
  return 'string';
}

Object? typedCell(String raw) {
  final v = raw.trim();
  switch (inferCellType(v)) {
    case 'empty':
      return null;
    case 'integer':
      return int.tryParse(v) ?? v;
    case 'number':
      return double.tryParse(v.replaceAll(',', '')) ?? v;
    case 'boolean':
      return v.toLowerCase() == 'true' || v.toLowerCase() == 'yes';
    default:
      return raw;
  }
}

String dominantType(Iterable<String> values) {
  final counts = <String, int>{};
  for (final v in values) {
    final t = inferCellType(v);
    if (t != 'empty') counts[t] = (counts[t] ?? 0) + 1;
  }
  if (counts.isEmpty) return 'empty';
  // integer+number collapse to number when mixed.
  if (counts.containsKey('integer') && counts.containsKey('number')) {
    counts['number'] = counts['number']! + counts.remove('integer')!;
  }
  final sorted = counts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return sorted.first.key;
}

// ============================ statistics ============================

class Stats {
  static List<double> parseNumbers(String text) {
    final tokens = text
        .split(RegExp(r'[\s,;|]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final out = <double>[];
    final bad = <String>[];
    for (final t in tokens) {
      final v = double.tryParse(t);
      if (v == null) {
        bad.add(t);
      } else {
        out.add(v);
      }
    }
    if (bad.isNotEmpty) {
      throw FormatException('Not numbers: ${bad.take(8).join(', ')}');
    }
    if (out.isEmpty) throw const FormatException('No numbers found.');
    return out;
  }

  static double mean(List<double> xs) => xs.reduce((a, b) => a + b) / xs.length;

  static List<double> sorted(List<double> xs) => [...xs]..sort();

  /// Linear-interpolation percentile (numpy default), p in 0..100.
  static double percentile(List<double> xs, double p) {
    if (xs.isEmpty) return double.nan;
    final s = sorted(xs);
    if (s.length == 1) return s.first;
    final rank = (p.clamp(0, 100) / 100) * (s.length - 1);
    final lo = rank.floor();
    final hi = rank.ceil();
    if (lo == hi) return s[lo];
    return s[lo] + (s[hi] - s[lo]) * (rank - lo);
  }

  static double median(List<double> xs) => percentile(xs, 50);

  static List<double> modes(List<double> xs) {
    final freq = <double, int>{};
    for (final x in xs) {
      freq[x] = (freq[x] ?? 0) + 1;
    }
    final maxF = freq.values.reduce(math.max);
    if (maxF <= 1) return const [];
    return freq.entries.where((e) => e.value == maxF).map((e) => e.key).toList()
      ..sort();
  }

  static double variance(List<double> xs, {bool sample = true}) {
    if (xs.isEmpty || (sample && xs.length < 2)) return double.nan;
    final m = mean(xs);
    final ss = xs.fold(0.0, (a, x) => a + (x - m) * (x - m));
    return ss / (sample ? xs.length - 1 : xs.length);
  }

  static double stdev(List<double> xs, {bool sample = true}) =>
      math.sqrt(variance(xs, sample: sample));

  static double skewness(List<double> xs) {
    if (xs.length < 3) return double.nan;
    final m = mean(xs);
    final sd = stdev(xs, sample: false);
    if (sd == 0) return 0;
    final n = xs.length;
    final sum = xs.fold(0.0, (a, x) => a + math.pow((x - m) / sd, 3));
    return (n / ((n - 1) * (n - 2))) * sum;
  }

  static List<double> outliers(List<double> xs) {
    if (xs.length < 4) return const [];
    final q1 = percentile(xs, 25);
    final q3 = percentile(xs, 75);
    final iqr = q3 - q1;
    final lo = q1 - 1.5 * iqr;
    final hi = q3 + 1.5 * iqr;
    return xs.where((x) => x < lo || x > hi).toList()..sort();
  }

  static double correlation(List<double> xs, List<double> ys) {
    final n = math.min(xs.length, ys.length);
    if (n < 2) return double.nan;
    final mx = mean(xs.take(n).toList());
    final my = mean(ys.take(n).toList());
    var num = 0.0, dx = 0.0, dy = 0.0;
    for (var i = 0; i < n; i++) {
      num += (xs[i] - mx) * (ys[i] - my);
      dx += (xs[i] - mx) * (xs[i] - mx);
      dy += (ys[i] - my) * (ys[i] - my);
    }
    if (dx == 0 || dy == 0) return double.nan;
    return num / math.sqrt(dx * dy);
  }

  static List<double> ranks(List<double> xs) {
    final idx = [for (var i = 0; i < xs.length; i++) i]
      ..sort((a, b) => xs[a].compareTo(xs[b]));
    final out = List<double>.filled(xs.length, 0);
    var i = 0;
    while (i < idx.length) {
      var j = i;
      while (j + 1 < idx.length && xs[idx[j + 1]] == xs[idx[i]]) {
        j++;
      }
      final avgRank = (i + j) / 2 + 1;
      for (var k = i; k <= j; k++) {
        out[idx[k]] = avgRank;
      }
      i = j + 1;
    }
    return out;
  }

  /// Returns (slope, intercept, rSquared).
  static (double, double, double) regression(List<double> xs, List<double> ys) {
    final n = math.min(xs.length, ys.length);
    if (n < 2) return (double.nan, double.nan, double.nan);
    final mx = mean(xs.take(n).toList());
    final my = mean(ys.take(n).toList());
    var num = 0.0, den = 0.0;
    for (var i = 0; i < n; i++) {
      num += (xs[i] - mx) * (ys[i] - my);
      den += (xs[i] - mx) * (xs[i] - mx);
    }
    if (den == 0) return (double.nan, double.nan, double.nan);
    final slope = num / den;
    final intercept = my - slope * mx;
    final r = correlation(xs, ys);
    return (slope, intercept, r * r);
  }

  static String describe(List<double> xs, {String label = 'Values'}) {
    final s = sorted(xs);
    final m = modes(xs);
    final out = outliers(xs);
    final q1 = percentile(xs, 25);
    final q3 = percentile(xs, 75);
    final b = StringBuffer()
      ..writeln('$label: ${xs.length} values')
      ..writeln('Sum            ${fmtNum(xs.reduce((a, b) => a + b))}')
      ..writeln('Mean           ${fmtNum(mean(xs))}')
      ..writeln('Median         ${fmtNum(median(xs))}')
      ..writeln(
        'Mode           ${m.isEmpty ? 'none (all unique)' : m.map(fmtNum).join(', ')}',
      )
      ..writeln('Min / Max      ${fmtNum(s.first)} / ${fmtNum(s.last)}')
      ..writeln('Range          ${fmtNum(s.last - s.first)}')
      ..writeln('Q1 / Q3        ${fmtNum(q1)} / ${fmtNum(q3)}')
      ..writeln('IQR            ${fmtNum(q3 - q1)}')
      ..writeln(
        'Variance (sample / population)  '
        '${fmtNum(variance(xs))} / ${fmtNum(variance(xs, sample: false))}',
      )
      ..writeln(
        'Std dev (sample / population)   '
        '${fmtNum(stdev(xs))} / ${fmtNum(stdev(xs, sample: false))}',
      )
      ..writeln('Skewness       ${fmtNum(skewness(xs))}')
      ..writeln(
        'Percentiles    P10 ${fmtNum(percentile(xs, 10))} · '
        'P25 ${fmtNum(q1)} · P75 ${fmtNum(q3)} · '
        'P90 ${fmtNum(percentile(xs, 90))} · P99 ${fmtNum(percentile(xs, 99))}',
      )
      ..writeln(
        'Outliers (1.5×IQR)  '
        '${out.isEmpty ? 'none' : out.map(fmtNum).join(', ')}',
      );
    return b.toString().trimRight();
  }
}

// ============================ CSV operations ============================

class CsvOps {
  static void requireRows(List<List<String>> rows) {
    if (rows.isEmpty) {
      throw const FormatException(
        'No rows found. Paste CSV with a header row.',
      );
    }
  }

  static String analyze(List<List<String>> rows) {
    requireRows(rows);
    final head = _headers(rows);
    final data = rows.skip(1).toList();
    final b = StringBuffer()
      ..writeln(
        'Rows: ${data.length} data + 1 header · Columns: ${head.length}',
      )
      ..writeln(
        'Cells: ${data.fold(0, (a, r) => a + r.length)} · '
        'Missing cells: ${data.fold(0, (a, r) => a + r.where((c) => c.trim().isEmpty).length)}',
      );
    for (var c = 0; c < head.length; c++) {
      final values = [for (final r in data) _cell(r, c)];
      final present = values.where((v) => v.trim().isNotEmpty).toList();
      final type = dominantType(values);
      final unique = present.toSet();
      b
        ..writeln()
        ..writeln(
          '▸ ${head[c].isEmpty ? '(column ${c + 1})' : head[c]} — $type',
        )
        ..writeln(
          '  present ${present.length}/${values.length} '
          '(${_pct(present.length.toDouble(), values.length.toDouble())}) · '
          'missing ${values.length - present.length} · unique ${unique.length}',
        );
      final nums = present
          .map((v) => double.tryParse(v.replaceAll(',', '')))
          .whereType<double>()
          .toList();
      if (nums.length >= 2 && nums.length == present.length) {
        final out = Stats.outliers(nums);
        b.writeln(
          '  min ${fmtNum(nums.reduce(math.min))} · '
          'max ${fmtNum(nums.reduce(math.max))} · '
          'mean ${fmtNum(Stats.mean(nums))} · '
          'median ${fmtNum(Stats.median(nums))} · '
          'sd ${fmtNum(Stats.stdev(nums))} · '
          'Q1 ${fmtNum(Stats.percentile(nums, 25))} · '
          'Q3 ${fmtNum(Stats.percentile(nums, 75))}',
        );
        b.writeln(
          '  outliers: ${out.isEmpty ? 'none' : out.map(fmtNum).join(', ')}',
        );
      } else if (present.isNotEmpty) {
        final freq = <String, int>{};
        for (final v in present) {
          freq[v] = (freq[v] ?? 0) + 1;
        }
        final top = freq.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        b.writeln(
          '  top: ${top.take(5).map((e) => '${e.key} (${e.value})').join(', ')}',
        );
        final lens = present.map((v) => v.length);
        b.writeln(
          '  length min ${lens.reduce(math.min)} · '
          'max ${lens.reduce(math.max)} chars',
        );
      }
    }
    return b.toString().trimRight();
  }

  static String validate(String text, List<List<String>> rows) {
    final problems = <String>[];
    final warnings = <String>[];
    if (text.trim().isEmpty) return '✗ Empty input.';
    if (Delim.hasUnclosedQuote(text)) {
      problems.add('Unclosed quoted field (odd number of " characters).');
    }
    if (rows.isEmpty) return '✗ No rows could be parsed.';
    final head = _headers(rows);
    final seen = <String, int>{};
    for (var i = 0; i < head.length; i++) {
      final h = head[i].trim();
      if (h.isEmpty) problems.add('Header ${i + 1} is empty.');
      final key = h.toLowerCase();
      if (seen.containsKey(key) && h.isNotEmpty) {
        problems.add(
          'Duplicate header "$h" (columns ${seen[key]! + 1} and ${i + 1}).',
        );
      }
      seen[key] = i;
    }
    for (var r = 1; r < rows.length; r++) {
      if (rows[r].length != head.length) {
        problems.add(
          'Row ${r + 1}: ${rows[r].length} fields, expected ${head.length} '
          '(ragged row).',
        );
      }
      if (rows[r].every((c) => c.trim().isEmpty)) {
        warnings.add('Row ${r + 1} is completely empty.');
      }
    }
    for (var c = 0; c < head.length; c++) {
      final types = <String>{};
      for (var r = 1; r < rows.length; r++) {
        final t = inferCellType(_cell(rows[r], c));
        if (t != 'empty') types.add(t);
      }
      final numericMix =
          types.contains('integer') &&
          types.contains('number') &&
          types.length == 2;
      if (types.length > 1 && !numericMix) {
        warnings.add('Column "${head[c]}" mixes types: ${types.join(', ')}.');
      }
      if (types.isEmpty && rows.length > 1) {
        warnings.add('Column "${head[c]}" is entirely empty.');
      }
    }
    final b = StringBuffer()
      ..writeln(
        'Parsed ${rows.length - 1} data rows × ${head.length} columns.',
      );
    if (problems.isEmpty && warnings.isEmpty) {
      b.writeln('✓ Valid — no problems found.');
    }
    for (final p in problems) {
      b.writeln('✗ $p');
    }
    for (final w in warnings) {
      b.writeln('⚠ $w');
    }
    b.writeln(
      'Result: ${problems.isEmpty ? 'VALID' : 'INVALID'} '
      '(${problems.length} errors, ${warnings.length} warnings)',
    );
    return b.toString().trimRight();
  }

  static List<List<String>> clean(
    List<List<String>> rows, {
    bool trim = true,
    bool dedupe = true,
    bool dropEmptyRows = true,
    bool dropEmptyCols = false,
    bool lowerHeaders = false,
    String fillMissing = '',
    String renameSpec = '',
  }) {
    requireRows(rows);
    var out = [
      for (final r in rows) [for (final c in r) trim ? c.trim() : c],
    ];
    final width = out.map((r) => r.length).reduce(math.max);
    out = [
      for (final r in out) [...r, ...List.filled(width - r.length, '')],
    ];
    if (lowerHeaders && out.isNotEmpty) {
      out[0] = [for (final h in out[0]) h.toLowerCase().replaceAll(' ', '_')];
    }
    if (renameSpec.trim().isNotEmpty && out.isNotEmpty) {
      for (final pair in renameSpec.split(',')) {
        final kv = pair.split('=');
        if (kv.length == 2) {
          final idx = out[0].indexWhere(
            (h) => h.trim().toLowerCase() == kv[0].trim().toLowerCase(),
          );
          if (idx >= 0) out[0][idx] = kv[1].trim();
        }
      }
    }
    if (fillMissing.isNotEmpty) {
      for (var r = 1; r < out.length; r++) {
        for (var c = 0; c < out[r].length; c++) {
          if (out[r][c].trim().isEmpty) out[r][c] = fillMissing;
        }
      }
    }
    if (dropEmptyRows) {
      out = [
        out.first,
        ...out.skip(1).where((r) => r.any((c) => c.trim().isNotEmpty)),
      ];
    }
    if (dedupe) {
      final seen = <String>{};
      out = [
        out.first,
        ...out.skip(1).where((r) => seen.add(r.join('\u0001'))),
      ];
    }
    if (dropEmptyCols && out.isNotEmpty) {
      final keep = <int>[];
      for (var c = 0; c < width; c++) {
        final allEmpty = out.skip(1).every((r) => _cell(r, c).trim().isEmpty);
        if (!allEmpty) keep.add(c);
      }
      if (keep.isNotEmpty) {
        out = [
          for (final r in out) [for (final c in keep) _cell(r, c)],
        ];
      }
    }
    return out;
  }

  static String missingReport(List<List<String>> rows, String strategy) {
    requireRows(rows);
    final head = _headers(rows);
    final data = rows.skip(1).toList();
    final b = StringBuffer();
    var totalMissing = 0;
    for (var c = 0; c < head.length; c++) {
      final values = [for (final r in data) _cell(r, c)];
      final missing = values.where((v) => v.trim().isEmpty).length;
      totalMissing += missing;
      final rowsMissing = [
        for (var r = 0; r < values.length; r++)
          if (values[r].trim().isEmpty) r + 2,
      ];
      b.writeln(
        '${head[c]}: $missing/${values.length} missing '
        '(${_pct(missing.toDouble(), values.length.toDouble())})'
        '${rowsMissing.isEmpty ? '' : ' — rows ${rowsMissing.take(12).join(', ')}${rowsMissing.length > 12 ? '…' : ''}'}',
      );
    }
    final total = data.length * head.length;
    b.writeln(
      'Total: $totalMissing/$total cells missing '
      '(${_pct(totalMissing.toDouble(), total.toDouble())})',
    );
    if (strategy.trim().isNotEmpty && strategy.trim() != 'report') {
      final filled = fillMissing(rows, strategy.trim());
      b
        ..writeln()
        ..writeln('--- Filled CSV (strategy: ${strategy.trim()}) ---')
        ..write(Delim.encode(filled, ','));
    }
    return b.toString().trimRight();
  }

  /// strategy: mean | median | mode | zero | drop | any literal value.
  static List<List<String>> fillMissing(
    List<List<String>> rows,
    String strategy,
  ) {
    requireRows(rows);
    final s = strategy.toLowerCase();
    if (s == 'drop') {
      return [
        rows.first,
        ...rows.skip(1).where((r) => r.every((c) => c.trim().isNotEmpty)),
      ];
    }
    final out = [
      for (final r in rows) [...r],
    ];
    final head = _headers(rows);
    for (var c = 0; c < head.length; c++) {
      final present = [
        for (var r = 1; r < rows.length; r++)
          if (_cell(rows[r], c).trim().isNotEmpty) _cell(rows[r], c).trim(),
      ];
      String fill;
      final nums = present
          .map((v) => double.tryParse(v.replaceAll(',', '')))
          .whereType<double>()
          .toList();
      switch (s) {
        case 'mean':
          fill = nums.isEmpty ? '' : fmtNum(Stats.mean(nums));
        case 'median':
          fill = nums.isEmpty ? '' : fmtNum(Stats.median(nums));
        case 'mode':
          if (present.isEmpty) {
            fill = '';
          } else {
            final freq = <String, int>{};
            for (final v in present) {
              freq[v] = (freq[v] ?? 0) + 1;
            }
            fill =
                (freq.entries.toList()
                      ..sort((a, b) => b.value.compareTo(a.value)))
                    .first
                    .key;
          }
        case 'zero':
          fill = '0';
        default:
          fill = strategy;
      }
      for (var r = 1; r < out.length; r++) {
        while (out[r].length <= c) {
          out[r].add('');
        }
        if (out[r][c].trim().isEmpty) out[r][c] = fill;
      }
    }
    return out;
  }

  static String duplicateReport(List<List<String>> rows, bool remove) {
    requireRows(rows);
    final counts = <String, List<int>>{};
    for (var r = 1; r < rows.length; r++) {
      counts.putIfAbsent(rows[r].join('\u0001'), () => []).add(r + 1);
    }
    final dupGroups = counts.entries.where((e) => e.value.length > 1).toList();
    final extra = dupGroups.fold(0, (a, e) => a + e.value.length - 1);
    final b = StringBuffer()
      ..writeln(
        '${rows.length - 1} data rows · ${counts.length} unique · '
        '$extra duplicate copies in ${dupGroups.length} groups',
      );
    for (final e in dupGroups.take(20)) {
      b.writeln(
        '×${e.value.length} rows ${e.value.join(', ')}: '
        '${e.key.split('\u0001').join(' | ')}',
      );
    }
    if (dupGroups.isEmpty) b.writeln('✓ No duplicate rows.');
    if (remove) {
      final seen = <String>{};
      final kept = [
        rows.first,
        ...rows.skip(1).where((r) => seen.add(r.join('\u0001'))),
      ];
      b
        ..writeln()
        ..writeln('--- Deduplicated CSV (${kept.length - 1} rows) ---')
        ..write(Delim.encode(kept, ','));
    }
    return b.toString().trimRight();
  }

  static List<List<String>> mergeColumns(
    List<List<String>> rows,
    List<int> cols,
    String separator,
    String newName,
    bool keepOriginals,
  ) {
    requireRows(rows);
    if (cols.length < 2) {
      throw const FormatException('Pick at least two columns to merge.');
    }
    final head = _headers(rows);
    final name = newName.trim().isEmpty
        ? cols.map((c) => head[c]).join('_')
        : newName.trim();
    final insertAt = cols.first;
    final out = <List<String>>[];
    for (var r = 0; r < rows.length; r++) {
      final merged = r == 0
          ? name
          : cols
                .map((c) => _cell(rows[r], c))
                .where((v) => v.isNotEmpty)
                .join(separator);
      final row = <String>[];
      for (var c = 0; c < head.length; c++) {
        if (c == insertAt) row.add(merged);
        if (keepOriginals || !cols.contains(c)) row.add(_cell(rows[r], c));
      }
      out.add(row);
    }
    return out;
  }

  static List<List<String>> splitColumn(
    List<List<String>> rows,
    int col,
    String delimiter,
    int maxParts,
  ) {
    requireRows(rows);
    if (delimiter.isEmpty) {
      throw const FormatException('Enter a split delimiter.');
    }
    final head = _headers(rows);
    var parts = maxParts;
    if (parts <= 0) {
      parts = 1;
      for (var r = 1; r < rows.length; r++) {
        parts = math.max(parts, _cell(rows[r], col).split(delimiter).length);
      }
    }
    final out = <List<String>>[];
    for (var r = 0; r < rows.length; r++) {
      final pieces = r == 0
          ? [for (var i = 1; i <= parts; i++) '${head[col]}_$i']
          : _cell(rows[r], col).split(delimiter);
      final row = <String>[];
      for (var c = 0; c < head.length; c++) {
        if (c == col) {
          for (var i = 0; i < parts; i++) {
            if (i == parts - 1 && pieces.length > parts) {
              row.add(pieces.sublist(i).join(delimiter));
            } else {
              row.add(i < pieces.length ? pieces[i] : '');
            }
          }
        } else {
          row.add(_cell(rows[r], c));
        }
      }
      out.add(row);
    }
    return out;
  }

  static List<List<String>> sortFilter(
    List<List<String>> rows, {
    required int sortCol,
    required bool ascending,
    required String filterSpec,
  }) {
    requireRows(rows);
    var data = rows.skip(1).toList();
    final spec = filterSpec.trim();
    if (spec.isNotEmpty) {
      // Format: column operator value   e.g.  age >= 18 · city = Cairo ·
      // name contains ali · status != done
      final m = RegExp(
        r'^(.+?)\s*(>=|<=|!=|<>|=|>|<|contains|not contains)\s*(.+)$',
        caseSensitive: false,
      ).firstMatch(spec);
      if (m == null) {
        throw const FormatException(
          'Filter format: column operator value, e.g. age >= 18 or city = Cairo',
        );
      }
      final col = resolveColumn(rows, m[1]!.trim());
      final op = m[2]!.toLowerCase();
      final raw = m[3]!.trim();
      final numVal = double.tryParse(raw);
      data = data.where((r) {
        final cell = _cell(r, col).trim();
        final cellNum = double.tryParse(cell.replaceAll(',', ''));
        if (numVal != null && cellNum != null && op != 'contains') {
          return switch (op) {
            '=' => cellNum == numVal,
            '!=' || '<>' => cellNum != numVal,
            '>' => cellNum > numVal,
            '<' => cellNum < numVal,
            '>=' => cellNum >= numVal,
            '<=' => cellNum <= numVal,
            _ => true,
          };
        }
        final a = cell.toLowerCase();
        final b = raw.toLowerCase();
        return switch (op) {
          '=' => a == b,
          '!=' || '<>' => a != b,
          '>' => a.compareTo(b) > 0,
          '<' => a.compareTo(b) < 0,
          '>=' => a.compareTo(b) >= 0,
          '<=' => a.compareTo(b) <= 0,
          'contains' => a.contains(b),
          'not contains' => !a.contains(b),
          _ => true,
        };
      }).toList();
    }
    data.sort((a, b) {
      final av = _cell(a, sortCol).trim();
      final bv = _cell(b, sortCol).trim();
      final an = double.tryParse(av.replaceAll(',', ''));
      final bn = double.tryParse(bv.replaceAll(',', ''));
      int cmp;
      if (av.isEmpty && bv.isEmpty) {
        cmp = 0;
      } else if (av.isEmpty) {
        cmp = 1; // empties last
      } else if (bv.isEmpty) {
        cmp = -1;
      } else if (an != null && bn != null) {
        cmp = an.compareTo(bn);
      } else {
        cmp = av.toLowerCase().compareTo(bv.toLowerCase());
      }
      return ascending ? cmp : -cmp;
    });
    return [rows.first, ...data];
  }

  static List<Map<String, Object?>> toRecords(
    List<List<String>> rows, {
    bool typed = true,
  }) {
    requireRows(rows);
    final head = _headers(rows);
    return [
      for (var r = 1; r < rows.length; r++)
        {
          for (var c = 0; c < head.length; c++)
            (head[c].trim().isEmpty ? 'column_${c + 1}' : head[c].trim()): typed
                ? typedCell(_cell(rows[r], c))
                : _cell(rows[r], c),
        },
    ];
  }

  static String sqlLiteral(Object? v) {
    if (v == null) return 'NULL';
    if (v is num) return fmtNum(v.toDouble());
    if (v is bool) return v ? 'TRUE' : 'FALSE';
    return "'${v.toString().replaceAll("'", "''")}'";
  }

  static String sqlIdent(String name) {
    var s = name.trim().replaceAll(RegExp(r'[^A-Za-z0-9_]+'), '_');
    if (s.isEmpty) s = 'column';
    if (RegExp(r'^\d').hasMatch(s)) s = 'c_$s';
    return s;
  }

  static String toSql(
    List<Map<String, Object?>> records,
    String table, {
    bool createTable = false,
    bool typed = true,
  }) {
    if (records.isEmpty) throw const FormatException('No records to insert.');
    final cols = <String>[];
    for (final r in records) {
      for (final k in r.keys) {
        if (!cols.contains(k)) cols.add(k);
      }
    }
    final t = sqlIdent(table.trim().isEmpty ? 'my_table' : table);
    final b = StringBuffer();
    if (createTable) {
      b.writeln('CREATE TABLE $t (');
      final defs = <String>[];
      for (final c in cols) {
        final values = records.map((r) => r[c]).where((v) => v != null);
        final type = values.isEmpty
            ? 'TEXT'
            : values.every((v) => v is int)
            ? 'INTEGER'
            : values.every((v) => v is num)
            ? 'REAL'
            : values.every((v) => v is bool)
            ? 'BOOLEAN'
            : 'TEXT';
        defs.add('  ${sqlIdent(c)} $type');
      }
      b
        ..writeln(defs.join(',\n'))
        ..writeln(');')
        ..writeln();
    }
    final colList = cols.map(sqlIdent).join(', ');
    for (final r in records) {
      final vals = cols
          .map((c) => sqlLiteral(typed ? r[c] : r[c]?.toString()))
          .join(', ');
      b.writeln('INSERT INTO $t ($colList) VALUES ($vals);');
    }
    return b.toString().trimRight();
  }

  static String toMarkdown(List<List<String>> rows) {
    requireRows(rows);
    String esc(String v) => v.replaceAll('|', r'\|').replaceAll('\n', '<br>');
    final head = _headers(rows);
    final b = StringBuffer()
      ..writeln('| ${head.map(esc).join(' | ')} |')
      ..writeln('| ${head.map((_) => '---').join(' | ')} |');
    for (var r = 1; r < rows.length; r++) {
      b.writeln(
        '| ${[for (var c = 0; c < head.length; c++) esc(_cell(rows[r], c))].join(' | ')} |',
      );
    }
    return b.toString().trimRight();
  }

  static String toHtml(List<List<String>> rows) {
    requireRows(rows);
    String esc(String v) => v
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    final head = _headers(rows);
    final b = StringBuffer()
      ..writeln('<table>')
      ..writeln('  <thead><tr>')
      ..writeln(head.map((h) => '    <th>${esc(h)}</th>').join('\n'))
      ..writeln('  </tr></thead>')
      ..writeln('  <tbody>');
    for (var r = 1; r < rows.length; r++) {
      b.writeln(
        '    <tr>${[for (var c = 0; c < head.length; c++) '<td>${esc(_cell(rows[r], c))}</td>'].join()}</tr>',
      );
    }
    b
      ..writeln('  </tbody>')
      ..write('</table>');
    return b.toString();
  }

  static String xmlTag(String name) {
    var s = name.trim().replaceAll(RegExp(r'[^A-Za-z0-9_.-]+'), '_');
    if (s.isEmpty || RegExp(r'^[^A-Za-z_]').hasMatch(s)) s = 'field_$s';
    return s;
  }

  static String xmlEscape(String v) => v
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String toXml(List<List<String>> rows, {String root = 'rows'}) {
    requireRows(rows);
    final head = _headers(rows);
    final b = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln('<$root>');
    for (var r = 1; r < rows.length; r++) {
      b.writeln('  <row>');
      for (var c = 0; c < head.length; c++) {
        final tag = xmlTag(head[c]);
        b.writeln('    <$tag>${xmlEscape(_cell(rows[r], c))}</$tag>');
      }
      b.writeln('  </row>');
    }
    b.write('</$root>');
    return b.toString();
  }
}

// ============================ JSON operations ============================

class JsonOps {
  static Object? parse(String text) {
    try {
      return jsonDecode(text);
    } on FormatException catch (e) {
      throw FormatException(describeError(text, e));
    }
  }

  /// Turn a jsonDecode failure into a line/column message.
  static String describeError(String text, FormatException e) {
    final offset = e.offset;
    if (offset == null || offset < 0 || offset > text.length) {
      return 'Invalid JSON: ${e.message}';
    }
    var line = 1;
    var col = 1;
    for (var i = 0; i < offset && i < text.length; i++) {
      if (text[i] == '\n') {
        line++;
        col = 1;
      } else {
        col++;
      }
    }
    final lines = text.split('\n');
    final snippet = line - 1 < lines.length ? lines[line - 1].trim() : '';
    return 'Invalid JSON at line $line, column $col: ${e.message}'
        '${snippet.isEmpty ? '' : '\n> $snippet'}';
  }

  static String pretty(Object? v) =>
      const JsonEncoder.withIndent('  ').convert(v);

  static String typeName(Object? v) => switch (v) {
    null => 'null',
    bool _ => 'boolean',
    int _ => 'integer',
    num _ => 'number',
    String _ => 'string',
    List _ => 'array',
    Map _ => 'object',
    _ => 'unknown',
  };

  static Object? sortKeys(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => k.toString()).toList()..sort();
      return {for (final k in keys) k: sortKeys(v[k])};
    }
    if (v is List) return [for (final e in v) sortKeys(e)];
    return v;
  }

  static Map<String, Object?> flatten(Object? v, {String sep = '.'}) {
    final out = <String, Object?>{};
    void walk(Object? cur, String prefix) {
      if (cur is Map) {
        if (cur.isEmpty) {
          out[prefix] = cur;
          return;
        }
        cur.forEach((k, val) {
          walk(val, prefix.isEmpty ? '$k' : '$prefix$sep$k');
        });
      } else if (cur is List) {
        if (cur.isEmpty) {
          out[prefix] = cur;
          return;
        }
        for (var i = 0; i < cur.length; i++) {
          walk(cur[i], prefix.isEmpty ? '$i' : '$prefix$sep$i');
        }
      } else {
        out[prefix] = cur;
      }
    }

    walk(v, '');
    return out;
  }

  static Object? unflatten(Map<String, Object?> flat, {String sep = '.'}) {
    Object? root;
    for (final entry in flat.entries) {
      final parts = entry.key.split(sep);
      root = _setPath(root, parts, entry.value);
    }
    return root ?? <String, Object?>{};
  }

  static Object? _setPath(Object? node, List<String> parts, Object? value) {
    if (parts.isEmpty) return value;
    final head = parts.first;
    final index = int.tryParse(head);
    if (index != null && index >= 0) {
      final list = node is List ? node : <Object?>[];
      while (list.length <= index) {
        list.add(null);
      }
      list[index] = _setPath(list[index], parts.sublist(1), value);
      return list;
    }
    final map = node is Map<String, Object?> ? node : <String, Object?>{};
    map[head] = _setPath(map[head], parts.sublist(1), value);
    return map;
  }

  /// Structural diff ignoring object key order.
  static String diff(Object? a, Object? b) {
    final lines = <String>[];
    void walk(Object? x, Object? y, String path) {
      if (x is Map && y is Map) {
        final keys = {
          ...x.keys.map((k) => '$k'),
          ...y.keys.map((k) => '$k'),
        }.toList()..sort();
        for (final k in keys) {
          final p = path.isEmpty ? k : '$path.$k';
          if (!x.containsKey(k)) {
            lines.add('+ $p: ${jsonEncode(y[k])} (added)');
          } else if (!y.containsKey(k)) {
            lines.add('- $p: ${jsonEncode(x[k])} (removed)');
          } else {
            walk(x[k], y[k], p);
          }
        }
      } else if (x is List && y is List) {
        final n = math.max(x.length, y.length);
        for (var i = 0; i < n; i++) {
          final p = '$path[$i]';
          if (i >= x.length) {
            lines.add('+ $p: ${jsonEncode(y[i])} (added)');
          } else if (i >= y.length) {
            lines.add('- $p: ${jsonEncode(x[i])} (removed)');
          } else {
            walk(x[i], y[i], p);
          }
        }
      } else if (jsonEncode(sortKeys(x)) != jsonEncode(sortKeys(y))) {
        lines.add('~ $path: ${jsonEncode(x)} → ${jsonEncode(y)}');
      }
    }

    walk(a, b, r'$');
    if (lines.isEmpty) return '✓ Identical (ignoring key order).';
    return '${lines.length} difference(s):\n${lines.join('\n')}';
  }

  static Map<String, Object?> inferSchema(Object? v) {
    if (v is Map) {
      final props = <String, Object?>{};
      v.forEach((k, val) {
        props['$k'] = inferSchema(val);
      });
      return {
        'type': 'object',
        'properties': props,
        'required': [for (final k in v.keys) '$k'],
        'additionalProperties': false,
      };
    }
    if (v is List) {
      if (v.isEmpty) return {'type': 'array', 'items': <String, Object?>{}};
      var itemSchema = inferSchema(v.first);
      for (final e in v.skip(1)) {
        itemSchema = _mergeSchemas(itemSchema, inferSchema(e));
      }
      return {'type': 'array', 'items': itemSchema};
    }
    if (v is String) {
      final schema = <String, Object?>{'type': 'string'};
      if (RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v)) {
        schema['format'] = 'email';
      } else if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(v)) {
        schema['format'] = 'date';
      } else if (v.startsWith('http://') || v.startsWith('https://')) {
        schema['format'] = 'uri';
      }
      return schema;
    }
    return {'type': typeName(v)};
  }

  static Map<String, Object?> _mergeSchemas(
    Map<String, Object?> a,
    Map<String, Object?> b,
  ) {
    if (jsonEncode(a) == jsonEncode(b)) return a;
    final ta = a['type'];
    final tb = b['type'];
    if (ta == 'object' && tb == 'object') {
      final pa = (a['properties'] as Map).cast<String, Object?>();
      final pb = (b['properties'] as Map).cast<String, Object?>();
      final props = <String, Object?>{};
      for (final k in {...pa.keys, ...pb.keys}) {
        if (pa.containsKey(k) && pb.containsKey(k)) {
          props[k] = _mergeSchemas(
            (pa[k] as Map).cast<String, Object?>(),
            (pb[k] as Map).cast<String, Object?>(),
          );
        } else {
          props[k] = pa[k] ?? pb[k];
        }
      }
      final ra = (a['required'] as List).cast<String>().toSet();
      final rb = (b['required'] as List).cast<String>().toSet();
      return {
        'type': 'object',
        'properties': props,
        'required': ra.intersection(rb).toList()..sort(),
      };
    }
    if (ta == 'array' && tb == 'array') {
      return {
        'type': 'array',
        'items': _mergeSchemas(
          (a['items'] as Map).cast<String, Object?>(),
          (b['items'] as Map).cast<String, Object?>(),
        ),
      };
    }
    if ((ta == 'integer' && tb == 'number') ||
        (ta == 'number' && tb == 'integer')) {
      return {'type': 'number'};
    }
    final types = <String>{
      if (ta is String) ta,
      if (ta is List) ...ta.cast<String>(),
      if (tb is String) tb,
      if (tb is List) ...tb.cast<String>(),
    };
    return {'type': types.toList()..sort()};
  }

  /// Validate against the common JSON-Schema subset: type (incl. list),
  /// properties/required/additionalProperties, items, enum, minimum,
  /// maximum, minLength/maxLength, pattern, minItems.
  static List<String> validateAgainstSchema(
    Object? v,
    Map<String, Object?> schema, [
    String path = r'$',
  ]) {
    final errors = <String>[];
    final type = schema['type'];
    if (type != null) {
      final allowed = type is List ? type.map((e) => '$e').toList() : ['$type'];
      final actual = typeName(v);
      final ok =
          allowed.contains(actual) ||
          (actual == 'integer' && allowed.contains('number'));
      if (!ok) {
        errors.add('$path: expected ${allowed.join('|')}, got $actual');
        return errors;
      }
    }
    if (schema['enum'] is List) {
      final options = (schema['enum'] as List).map(jsonEncode).toSet();
      if (!options.contains(jsonEncode(v))) {
        errors.add('$path: ${jsonEncode(v)} is not one of the enum values');
      }
    }
    if (v is Map) {
      final props = schema['properties'];
      final required = schema['required'];
      if (required is List) {
        for (final k in required) {
          if (!v.containsKey(k)) errors.add('$path.$k: required but missing');
        }
      }
      if (props is Map) {
        props.forEach((k, sub) {
          if (v.containsKey(k) && sub is Map) {
            errors.addAll(
              validateAgainstSchema(
                v[k],
                sub.cast<String, Object?>(),
                '$path.$k',
              ),
            );
          }
        });
        if (schema['additionalProperties'] == false) {
          for (final k in v.keys) {
            if (!props.containsKey(k)) {
              errors.add('$path.$k: additional property not allowed');
            }
          }
        }
      }
    }
    if (v is List) {
      final items = schema['items'];
      if (items is Map) {
        for (var i = 0; i < v.length; i++) {
          errors.addAll(
            validateAgainstSchema(
              v[i],
              items.cast<String, Object?>(),
              '$path[$i]',
            ),
          );
        }
      }
      final minItems = schema['minItems'];
      if (minItems is num && v.length < minItems) {
        errors.add('$path: ${v.length} items, minimum is $minItems');
      }
    }
    if (v is num) {
      final min = schema['minimum'];
      final max = schema['maximum'];
      if (min is num && v < min) errors.add('$path: $v < minimum $min');
      if (max is num && v > max) errors.add('$path: $v > maximum $max');
    }
    if (v is String) {
      final minL = schema['minLength'];
      final maxL = schema['maxLength'];
      final pattern = schema['pattern'];
      if (minL is num && v.length < minL) {
        errors.add('$path: shorter than minLength $minL');
      }
      if (maxL is num && v.length > maxL) {
        errors.add('$path: longer than maxLength $maxL');
      }
      if (pattern is String && !RegExp(pattern).hasMatch(v)) {
        errors.add('$path: does not match pattern $pattern');
      }
    }
    return errors;
  }

  /// JSONPath subset: $, .key, ['key'], [n], [-1], [*], ..key (recursive),
  /// [?(@.key op value)] and [?(@ op value)] with = != > < >= <=.
  static List<Object?> jsonPath(Object? root, String query) {
    final q = query.trim();
    if (!q.startsWith(r'$')) {
      throw const FormatException(r'Query must start with $');
    }
    var current = <Object?>[root];
    var i = 1;
    while (i < q.length) {
      if (q.startsWith('..', i)) {
        i += 2;
        final m = RegExp(r'^[A-Za-z0-9_]+').firstMatch(q.substring(i));
        if (m == null) throw FormatException('Bad recursive step at $i');
        final key = m[0]!;
        i += key.length;
        final next = <Object?>[];
        void collect(Object? node) {
          if (node is Map) {
            if (node.containsKey(key)) next.add(node[key]);
            node.values.forEach(collect);
          } else if (node is List) {
            node.forEach(collect);
          }
        }

        current.forEach(collect);
        current = next;
      } else if (q[i] == '.') {
        i++;
        if (i < q.length && q[i] == '*') {
          i++;
          current = [
            for (final node in current)
              if (node is Map) ...node.values else if (node is List) ...node,
          ];
          continue;
        }
        final m = RegExp(r'^[A-Za-z0-9_]+').firstMatch(q.substring(i));
        if (m == null) throw FormatException('Bad key at position $i');
        final key = m[0]!;
        i += key.length;
        current = [
          for (final node in current)
            if (node is Map && node.containsKey(key)) node[key],
        ];
      } else if (q[i] == '[') {
        final close = _matchingBracket(q, i);
        if (close < 0) throw const FormatException('Unclosed [ in query');
        final inside = q.substring(i + 1, close).trim();
        i = close + 1;
        current = _applyBracket(current, inside);
      } else {
        throw FormatException('Unexpected "${q[i]}" at position $i');
      }
    }
    return current;
  }

  static int _matchingBracket(String q, int start) {
    var depth = 0;
    String? quote;
    for (var i = start; i < q.length; i++) {
      final c = q[i];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == "'" || c == '"') {
        quote = c;
      } else if (c == '[') {
        depth++;
      } else if (c == ']') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static List<Object?> _applyBracket(List<Object?> current, String inside) {
    if (inside == '*') {
      return [
        for (final node in current)
          if (node is Map) ...node.values else if (node is List) ...node,
      ];
    }
    final quoted = RegExp(r'''^['"](.+)['"]$''').firstMatch(inside);
    if (quoted != null) {
      final key = quoted[1]!;
      return [
        for (final node in current)
          if (node is Map && node.containsKey(key)) node[key],
      ];
    }
    final index = int.tryParse(inside);
    if (index != null) {
      return [
        for (final node in current)
          if (node is List)
            if ((index < 0 ? node.length + index : index) >= 0 &&
                (index < 0 ? node.length + index : index) < node.length)
              node[index < 0 ? node.length + index : index],
      ];
    }
    final filter = RegExp(
      r'^\?\(\s*@(?:\.([A-Za-z0-9_]+))?\s*(==|!=|>=|<=|>|<|=)\s*(.+?)\s*\)$',
    ).firstMatch(inside);
    if (filter != null) {
      final key = filter[1];
      final op = filter[2]!;
      final rawValue = filter[3]!.trim();
      Object? expected;
      if ((rawValue.startsWith("'") && rawValue.endsWith("'")) ||
          (rawValue.startsWith('"') && rawValue.endsWith('"'))) {
        expected = rawValue.substring(1, rawValue.length - 1);
      } else {
        expected =
            num.tryParse(rawValue) ??
            (rawValue == 'true'
                ? true
                : rawValue == 'false'
                ? false
                : rawValue == 'null'
                ? null
                : rawValue);
      }
      bool test(Object? actual) {
        if (actual is num && expected is num) {
          return switch (op) {
            '=' || '==' => actual == expected,
            '!=' => actual != expected,
            '>' => actual > expected,
            '<' => actual < expected,
            '>=' => actual >= expected,
            '<=' => actual <= expected,
            _ => false,
          };
        }
        return switch (op) {
          '=' || '==' => '$actual' == '$expected',
          '!=' => '$actual' != '$expected',
          _ => false,
        };
      }

      final out = <Object?>[];
      for (final node in current) {
        final items = node is List ? node : [node];
        for (final item in items) {
          final actual = key == null ? item : (item is Map ? item[key] : null);
          if (test(actual)) out.add(item);
        }
      }
      return out;
    }
    throw FormatException('Unsupported bracket step: [$inside]');
  }

  static List<List<String>> toCsvRows(Object? v) {
    List<Map<String, Object?>> records;
    if (v is List) {
      records = [
        for (final e in v) e is Map ? flatten(e) : {'value': e},
      ];
    } else if (v is Map) {
      records = [flatten(v)];
    } else {
      records = [
        {'value': v},
      ];
    }
    if (records.isEmpty) return const [];
    final cols = <String>[];
    for (final r in records) {
      for (final k in r.keys) {
        if (!cols.contains(k)) cols.add(k);
      }
    }
    String cell(Object? x) => switch (x) {
      null => '',
      Map _ || List _ => jsonEncode(x),
      _ => '$x',
    };
    return [
      cols,
      for (final r in records) [for (final c in cols) cell(r[c])],
    ];
  }

  static String toXml(Object? v, {String root = 'root'}) {
    final b = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n');
    void write(String tag, Object? value, int indent) {
      final pad = '  ' * indent;
      if (value is Map) {
        if (value.isEmpty) {
          b.writeln('$pad<$tag/>');
          return;
        }
        b.writeln('$pad<$tag>');
        value.forEach((k, val) {
          write(CsvOps.xmlTag('$k'), val, indent + 1);
        });
        b.writeln('$pad</$tag>');
      } else if (value is List) {
        if (value.isEmpty) {
          b.writeln('$pad<$tag/>');
          return;
        }
        for (final e in value) {
          write(tag, e, indent);
        }
      } else {
        b.writeln(
          '$pad<$tag>${CsvOps.xmlEscape(value?.toString() ?? '')}</$tag>',
        );
      }
    }

    write(CsvOps.xmlTag(root), v, 0);
    return b.toString().trimRight();
  }

  static String toTypeScript(Object? v, String rootName) {
    final interfaces = <String, Map<String, String>>{};
    final optional = <String, Set<String>>{};

    String pascal(String s) {
      final parts = s
          .split(RegExp(r'[^A-Za-z0-9]+'))
          .where((e) => e.isNotEmpty);
      final joined = parts
          .map((p) => p[0].toUpperCase() + p.substring(1))
          .join();
      return joined.isEmpty ? 'Item' : joined;
    }

    String tsType(Object? value, String hint) {
      if (value is Map) {
        final name = pascal(hint);
        final fields = interfaces.putIfAbsent(name, () => {});
        final opt = optional.putIfAbsent(name, () => {});
        final seen = value.keys.map((k) => '$k').toSet();
        for (final existing in fields.keys) {
          if (!seen.contains(existing)) opt.add(existing);
        }
        value.forEach((k, val) {
          final key = '$k';
          final t = tsType(val, '${name}_$key');
          if (fields.containsKey(key) && fields[key] != t) {
            final merged = {fields[key]!, t}.join(' | ');
            fields[key] = merged;
          } else {
            fields[key] = t;
          }
        });
        return name;
      }
      if (value is List) {
        if (value.isEmpty) return 'unknown[]';
        final types = <String>{};
        for (final e in value) {
          types.add(tsType(e, '${hint}Item'));
        }
        final inner = types.join(' | ');
        return types.length > 1 ? '($inner)[]' : '$inner[]';
      }
      return switch (value) {
        null => 'null',
        bool _ => 'boolean',
        num _ => 'number',
        String _ => 'string',
        _ => 'unknown',
      };
    }

    final rootType = tsType(v, rootName.trim().isEmpty ? 'Root' : rootName);
    final b = StringBuffer();
    if (interfaces.isEmpty) {
      b.writeln('type ${pascal(rootName)} = $rootType;');
      return b.toString().trimRight();
    }
    for (final entry in interfaces.entries) {
      b.writeln('interface ${entry.key} {');
      entry.value.forEach((field, type) {
        final opt = optional[entry.key]?.contains(field) ?? false;
        final safe = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(field)
            ? field
            : jsonEncode(field);
        b.writeln('  $safe${opt ? '?' : ''}: $type;');
      });
      b
        ..writeln('}')
        ..writeln();
    }
    if (v is List) {
      b.writeln('type ${pascal(rootName)} = $rootType;');
    }
    return b.toString().trimRight();
  }
}

// ============================ YAML (subset) ============================

/// A real YAML subset parser: block mappings/sequences by indentation,
/// flow collections [..] {..}, quoted/plain scalars with typing,
/// comments, block scalars (| and >), anchors/aliases and merge keys.
/// Not supported: tags, complex keys, multiple documents (first only).
class Yaml {
  static Object? parse(String text) => _YamlParser(text).parseDocument();

  static String encode(Object? v) {
    final b = StringBuffer();
    _encodeInto(b, v, 0, topLevel: true);
    return b.toString().trimRight();
  }

  static String _scalar(Object? v) {
    if (v == null) return 'null';
    if (v is bool || v is num) return '$v';
    final s = '$v';
    if (s.isEmpty) return '""';
    final needsQuote =
        RegExp(r'^[\s\-?:,\[\]{}#&*!|>\x27"%@`]').hasMatch(s) ||
        s.contains(': ') ||
        s.contains(' #') ||
        s.contains('\n') ||
        const {
          'true',
          'false',
          'null',
          '~',
          'yes',
          'no',
          'on',
          'off',
        }.contains(s.toLowerCase()) ||
        num.tryParse(s) != null;
    return needsQuote ? jsonEncode(s) : s;
  }

  static void _encodeInto(
    StringBuffer b,
    Object? v,
    int indent, {
    bool topLevel = false,
  }) {
    final pad = '  ' * indent;
    if (v is Map) {
      if (v.isEmpty) {
        b.writeln('${topLevel ? '' : pad}{}');
        return;
      }
      v.forEach((k, val) {
        final key = _scalar('$k');
        if (val is Map && val.isNotEmpty) {
          b.writeln('$pad$key:');
          _encodeInto(b, val, indent + 1);
        } else if (val is List && val.isNotEmpty) {
          b.writeln('$pad$key:');
          _encodeInto(b, val, indent + 1);
        } else if (val is Map) {
          b.writeln('$pad$key: {}');
        } else if (val is List) {
          b.writeln('$pad$key: []');
        } else {
          b.writeln('$pad$key: ${_scalar(val)}');
        }
      });
    } else if (v is List) {
      if (v.isEmpty) {
        b.writeln('${topLevel ? '' : pad}[]');
        return;
      }
      for (final e in v) {
        if (e is Map && e.isNotEmpty) {
          final inner = StringBuffer();
          _encodeInto(inner, e, indent + 1);
          final lines = inner.toString().trimRight().split('\n');
          b.writeln('$pad- ${lines.first.trimLeft()}');
          for (final line in lines.skip(1)) {
            b.writeln(line);
          }
        } else if (e is List && e.isNotEmpty) {
          b.writeln('$pad-');
          _encodeInto(b, e, indent + 1);
        } else if (e is Map) {
          b.writeln('$pad- {}');
        } else if (e is List) {
          b.writeln('$pad- []');
        } else {
          b.writeln('$pad- ${_scalar(e)}');
        }
      }
    } else {
      b.writeln('$pad${_scalar(v)}');
    }
  }
}

class _YamlLine {
  final int indent;
  final String content;
  final int rawIndex;
  const _YamlLine(this.indent, this.content, this.rawIndex);
}

class _YamlParser {
  final List<String> _raw;
  final List<_YamlLine> _lines = [];
  final Map<String, Object?> _anchors = {};
  int _pos = 0;
  _YamlLine? _pending;

  _YamlParser(String text) : _raw = text.replaceAll('\r\n', '\n').split('\n') {
    for (var i = 0; i < _raw.length; i++) {
      final raw = _raw[i].replaceAll('\t', '  ');
      final stripped = _stripComment(raw).trimRight();
      if (stripped.trim().isEmpty) continue;
      if (stripped.trim() == '---' || stripped.trim() == '...') continue;
      final indent = stripped.length - stripped.trimLeft().length;
      _lines.add(_YamlLine(indent, stripped.trim(), i));
    }
  }

  static String _stripComment(String line) {
    String? quote;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '#' && (i == 0 || line[i - 1] == ' ')) {
        return line.substring(0, i);
      }
    }
    return line;
  }

  Object? parseDocument() {
    if (_lines.isEmpty) return null;
    final v = _parseBlock(_lines.first.indent);
    return v;
  }

  _YamlLine? get _peek =>
      _pending ?? (_pos < _lines.length ? _lines[_pos] : null);

  _YamlLine? _consume() {
    if (_pending != null) {
      final p = _pending;
      _pending = null;
      return p;
    }
    return _pos < _lines.length ? _lines[_pos++] : null;
  }

  Object? _parseBlock(int indent) {
    final line = _peek;
    if (line == null) return null;
    if (line.content == '-' || line.content.startsWith('- ')) {
      return _parseSequence(indent);
    }
    if (_splitKey(line.content) != null) return _parseMapping(indent);
    // Plain scalar document / value.
    _consume();
    return _parseInline(line.content);
  }

  List<Object?> _parseSequence(int indent) {
    final out = <Object?>[];
    while (true) {
      final line = _peek;
      if (line == null ||
          line.indent != indent ||
          !(line.content == '-' || line.content.startsWith('- '))) {
        break;
      }
      _consume();
      final rest = line.content == '-' ? '' : line.content.substring(2).trim();
      if (rest.isEmpty) {
        final next = _peek;
        if (next != null && next.indent > indent) {
          out.add(_parseBlock(next.indent));
        } else {
          out.add(null);
        }
      } else {
        _pending = _YamlLine(indent + 2, rest, line.rawIndex);
        out.add(_parseBlock(indent + 2));
      }
    }
    return out;
  }

  Map<String, Object?> _parseMapping(int indent) {
    final out = <String, Object?>{};
    while (true) {
      final line = _peek;
      if (line == null || line.indent != indent) break;
      final split = _splitKey(line.content);
      if (split == null) break;
      _consume();
      final key = _parseKey(split.$1);
      final rest = split.$2.trim();
      Object? value;
      if (rest == '|' || rest == '>' || rest == '|-' || rest == '>-') {
        value = _parseBlockScalar(line, rest.startsWith('>'));
      } else if (rest.isNotEmpty) {
        value = _parseInline(rest);
        // Anchored block value: "key: &name" followed by indented block.
        if (rest.startsWith('&') && !rest.contains(' ')) {
          final next = _peek;
          if (next != null && next.indent > indent) {
            value = _parseBlock(next.indent);
            _anchors[rest.substring(1)] = value;
          }
        }
      } else {
        final next = _peek;
        if (next != null && next.indent > indent) {
          value = _parseBlock(next.indent);
        } else if (next != null &&
            next.indent == indent &&
            (next.content == '-' || next.content.startsWith('- '))) {
          value = _parseSequence(indent);
        } else {
          value = null;
        }
      }
      if (key == '<<' && value is Map) {
        value.forEach((k, v) {
          out.putIfAbsent('$k', () => v);
        });
      } else {
        out[key] = value;
      }
    }
    return out;
  }

  String _parseBlockScalar(_YamlLine header, bool folded) {
    final collected = <String>[];
    var blockIndent = -1;
    var lastRaw = header.rawIndex;
    for (var i = header.rawIndex + 1; i < _raw.length; i++) {
      final raw = _raw[i].replaceAll('\t', '  ');
      if (raw.trim().isEmpty) {
        collected.add('');
        lastRaw = i;
        continue;
      }
      final indent = raw.length - raw.trimLeft().length;
      if (blockIndent < 0) {
        if (indent <= header.indent) break;
        blockIndent = indent;
      }
      if (indent < blockIndent) break;
      collected.add(raw.substring(blockIndent));
      lastRaw = i;
    }
    while (collected.isNotEmpty && collected.last.isEmpty) {
      collected.removeLast();
    }
    // Advance the preprocessed cursor past consumed raw lines.
    while (_pos < _lines.length && _lines[_pos].rawIndex <= lastRaw) {
      _pos++;
    }
    if (folded) {
      final paragraphs = <String>[];
      var current = <String>[];
      for (final l in collected) {
        if (l.isEmpty) {
          if (current.isNotEmpty) paragraphs.add(current.join(' '));
          current = [];
        } else {
          current.add(l.trim());
        }
      }
      if (current.isNotEmpty) paragraphs.add(current.join(' '));
      return paragraphs.join('\n');
    }
    return collected.join('\n');
  }

  /// Split "key: value" / "key:" outside quotes and flow collections.
  (String, String)? _splitKey(String content) {
    if (content.startsWith('[') || content.startsWith('{')) return null;
    String? quote;
    var depth = 0;
    for (var i = 0; i < content.length; i++) {
      final c = content[i];
      if (quote != null) {
        if (c == quote) quote = null;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '[' || c == '{') {
        depth++;
      } else if (c == ']' || c == '}') {
        depth--;
      } else if (c == ':' && depth == 0) {
        if (i == content.length - 1) {
          return (content.substring(0, i), '');
        }
        if (content[i + 1] == ' ') {
          return (content.substring(0, i), content.substring(i + 2));
        }
      }
    }
    return null;
  }

  String _parseKey(String raw) {
    final k = raw.trim();
    if ((k.startsWith('"') && k.endsWith('"')) ||
        (k.startsWith("'") && k.endsWith("'"))) {
      return '${_parseInline(k)}';
    }
    return k;
  }

  Object? _parseInline(String text) {
    final s = text.trim();
    if (s.startsWith('&')) {
      final space = s.indexOf(' ');
      if (space > 0) {
        final value = _parseInline(s.substring(space + 1));
        _anchors[s.substring(1, space)] = value;
        return value;
      }
      return null;
    }
    if (s.startsWith('*')) {
      final name = s.substring(1).trim();
      if (!_anchors.containsKey(name)) {
        throw FormatException('Unknown YAML alias *$name');
      }
      return _anchors[name];
    }
    if (s.startsWith('[') || s.startsWith('{')) {
      final flow = _FlowParser(s, _anchors);
      final v = flow.parseValue();
      flow.skipWs();
      if (!flow.atEnd) {
        throw FormatException('Trailing characters in flow value: $s');
      }
      return v;
    }
    return _scalarValue(s);
  }

  static Object? _scalarValue(String s) {
    if (s.isEmpty || s == '~' || s.toLowerCase() == 'null') return null;
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      try {
        return jsonDecode(s);
      } catch (_) {
        return s.substring(1, s.length - 1);
      }
    }
    if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
      return s.substring(1, s.length - 1).replaceAll("''", "'");
    }
    final low = s.toLowerCase();
    if (low == 'true' || low == 'yes' || low == 'on') return true;
    if (low == 'false' || low == 'no' || low == 'off') return false;
    if (low == '.inf') return double.infinity;
    if (low == '-.inf') return double.negativeInfinity;
    if (low == '.nan') return double.nan;
    final hex = RegExp(r'^0x[0-9a-fA-F]+$').firstMatch(s);
    if (hex != null) return int.parse(s.substring(2), radix: 16);
    final asInt = int.tryParse(s.replaceAll('_', ''));
    if (asInt != null && RegExp(r'^[+-]?\d[\d_]*$').hasMatch(s)) {
      return asInt;
    }
    final asDouble = double.tryParse(s.replaceAll('_', ''));
    if (asDouble != null &&
        RegExp(r'^[+-]?(\d+\.\d*|\.\d+|\d+)([eE][+-]?\d+)?$').hasMatch(s) &&
        (s.contains('.') || s.contains('e') || s.contains('E'))) {
      return asDouble;
    }
    return s;
  }
}

class _FlowParser {
  final String s;
  final Map<String, Object?> anchors;
  int i = 0;
  _FlowParser(this.s, this.anchors);

  bool get atEnd => i >= s.length;
  void skipWs() {
    while (i < s.length && (s[i] == ' ' || s[i] == '\t')) {
      i++;
    }
  }

  Object? parseValue() {
    skipWs();
    if (atEnd) return null;
    final c = s[i];
    if (c == '[') return _parseList();
    if (c == '{') return _parseMap();
    if (c == '"' || c == "'") return _parseQuoted();
    if (c == '*') {
      i++;
      final name = _readPlain();
      if (!anchors.containsKey(name)) {
        throw FormatException('Unknown YAML alias *$name');
      }
      return anchors[name];
    }
    if (c == '&') {
      i++;
      final name = _readPlain();
      final value = parseValue();
      anchors[name] = value;
      return value;
    }
    return _YamlParser._scalarValue(_readPlain());
  }

  String _readPlain() {
    skipWs();
    final start = i;
    while (i < s.length && !',]}:'.contains(s[i])) {
      i++;
    }
    return s.substring(start, i).trim();
  }

  String _parseQuoted() {
    final quote = s[i];
    final start = i;
    i++;
    while (i < s.length) {
      if (quote == '"' && s[i] == r'\') {
        i += 2;
        continue;
      }
      if (s[i] == quote) {
        if (quote == "'" && i + 1 < s.length && s[i + 1] == "'") {
          i += 2;
          continue;
        }
        i++;
        break;
      }
      i++;
    }
    return '${_YamlParser._scalarValue(s.substring(start, i))}';
  }

  List<Object?> _parseList() {
    i++; // [
    final out = <Object?>[];
    while (true) {
      skipWs();
      if (atEnd) throw const FormatException('Unclosed [ in YAML flow list');
      if (s[i] == ']') {
        i++;
        return out;
      }
      // Single-pair map inside a list: [key: value]
      final save = i;
      final first = parseValue();
      skipWs();
      if (!atEnd && s[i] == ':') {
        i++;
        final value = parseValue();
        out.add({'$first': value});
      } else {
        i = save;
        out.add(parseValue());
      }
      skipWs();
      if (!atEnd && s[i] == ',') {
        i++;
      } else if (!atEnd && s[i] == ']') {
        i++;
        return out;
      } else if (atEnd) {
        throw const FormatException('Unclosed [ in YAML flow list');
      }
    }
  }

  Map<String, Object?> _parseMap() {
    i++; // {
    final out = <String, Object?>{};
    while (true) {
      skipWs();
      if (atEnd) throw const FormatException('Unclosed { in YAML flow map');
      if (s[i] == '}') {
        i++;
        return out;
      }
      final key = parseValue();
      skipWs();
      Object? value;
      if (!atEnd && s[i] == ':') {
        i++;
        value = parseValue();
      }
      out['$key'] = value;
      skipWs();
      if (!atEnd && s[i] == ',') {
        i++;
      } else if (!atEnd && s[i] == '}') {
        i++;
        return out;
      } else if (atEnd) {
        throw const FormatException('Unclosed { in YAML flow map');
      }
    }
  }
}

// ============================ mock data ============================

class MockData {
  static const _firstNames = [
    'Liam',
    'Emma',
    'Noah',
    'Olivia',
    'Omar',
    'Layla',
    'Yusuf',
    'Mia',
    'Lucas',
    'Ava',
    'Karim',
    'Sara',
    'Ethan',
    'Zoe',
    'Adam',
    'Nour',
    'Felix',
    'Ivy',
    'Hugo',
    'Lena',
  ];
  static const _lastNames = [
    'Smith',
    'Hassan',
    'Garcia',
    'Müller',
    'Rossi',
    'Kim',
    'Novak',
    'Ali',
    'Brown',
    'Dubois',
    'Ivanov',
    'Silva',
    'Tanaka',
    'Larsen',
    'Costa',
    'Weber',
    'Fischer',
    'Ahmed',
    'Kowalski',
    'Nagy',
  ];
  static const _cities = [
    'Cairo',
    'Berlin',
    'Lisbon',
    'Toronto',
    'Osaka',
    'Nairobi',
    'Warsaw',
    'Austin',
    'Milan',
    'Seoul',
    'Prague',
    'Dublin',
    'Hanoi',
    'Lima',
    'Oslo',
    'Athens',
  ];
  static const _countries = [
    'Egypt',
    'Germany',
    'Portugal',
    'Canada',
    'Japan',
    'Kenya',
    'Poland',
    'USA',
    'Italy',
    'Norway',
    'Greece',
    'Vietnam',
  ];
  static const _companies = [
    'Northwind',
    'Acme Labs',
    'Bluepeak',
    'Hexalab',
    'Sunrise Co',
    'Quantumly',
    'Fieldstone',
    'NovaWorks',
    'Pixelforge',
    'Atlas Group',
  ];
  static const _words = [
    'amber',
    'brisk',
    'cinder',
    'delta',
    'ember',
    'fable',
    'glacier',
    'harbor',
    'indigo',
    'juniper',
    'kepler',
    'lumen',
    'meadow',
    'nectar',
    'onyx',
    'prairie',
    'quartz',
    'ridge',
    'saffron',
    'tundra',
  ];
  static const _products = [
    'Wireless Mouse',
    'Ceramic Mug',
    'Notebook A5',
    'Desk Lamp',
    'Backpack',
    'Water Bottle',
    'Keyboard',
    'Headphones',
    'Plant Pot',
    'Wall Clock',
    'Yoga Mat',
    'Phone Stand',
  ];
  static const _colors = [
    'red',
    'blue',
    'green',
    'amber',
    'violet',
    'teal',
    'coral',
    'slate',
    'ivory',
    'olive',
  ];

  /// Schema spec: "name:name, age:int:18-70, email:email, price:float:1-100"
  /// Types: name first last email username phone city country company
  /// product color word sentence uuid id int float bool date.
  static List<Map<String, Object?>> generate(
    String schemaSpec,
    int count,
    int seed,
  ) {
    final rnd = math.Random(seed);
    final fields = <(String, String, String)>[];
    for (final part in schemaSpec.split(',')) {
      final bits = part.trim().split(':');
      if (bits.isEmpty || bits.first.trim().isEmpty) continue;
      final name = bits.first.trim();
      final type = bits.length > 1 ? bits[1].trim().toLowerCase() : 'word';
      final range = bits.length > 2 ? bits[2].trim() : '';
      fields.add((name, type, range));
    }
    if (fields.isEmpty) {
      throw const FormatException(
        'Schema example: name:name, age:int:18-70, email:email',
      );
    }
    String pick(List<String> xs) => xs[rnd.nextInt(xs.length)];
    (double, double) rangeOf(String range, double dLo, double dHi) {
      final m = RegExp(r'^(-?[\d.]+)\s*-\s*(-?[\d.]+)$').firstMatch(range);
      if (m == null) return (dLo, dHi);
      return (double.parse(m[1]!), double.parse(m[2]!));
    }

    Object? valueFor(String type, String range, int row) {
      switch (type) {
        case 'name':
          return '${pick(_firstNames)} ${pick(_lastNames)}';
        case 'first':
        case 'firstname':
          return pick(_firstNames);
        case 'last':
        case 'lastname':
          return pick(_lastNames);
        case 'email':
          return '${pick(_firstNames).toLowerCase()}.${pick(_lastNames).toLowerCase()}${rnd.nextInt(90) + 10}@example.com';
        case 'username':
          return '${pick(_words)}${rnd.nextInt(900) + 100}';
        case 'phone':
          return '+1-555-${100 + rnd.nextInt(900)}-${1000 + rnd.nextInt(9000)}';
        case 'city':
          return pick(_cities);
        case 'country':
          return pick(_countries);
        case 'company':
          return pick(_companies);
        case 'product':
          return pick(_products);
        case 'color':
          return pick(_colors);
        case 'word':
          return pick(_words);
        case 'sentence':
          final words = [
            for (var i = 0; i < 5 + rnd.nextInt(6); i++) pick(_words),
          ];
          return '${words.first[0].toUpperCase()}${words.first.substring(1)} '
              '${words.skip(1).join(' ')}.';
        case 'uuid':
          String hex(int n) => List.generate(
            n,
            (_) => '0123456789abcdef'[rnd.nextInt(16)],
          ).join();
          return '${hex(8)}-${hex(4)}-4${hex(3)}-${'89ab'[rnd.nextInt(4)]}${hex(3)}-${hex(12)}';
        case 'id':
          return row + 1;
        case 'int':
        case 'integer':
        case 'age':
          final (lo, hi) = rangeOf(range, 1, 100);
          return lo.toInt() + rnd.nextInt((hi - lo).toInt() + 1);
        case 'float':
        case 'price':
        case 'number':
          final (lo, hi) = rangeOf(range, 0, 100);
          return ((lo + rnd.nextDouble() * (hi - lo)) * 100).round() / 100;
        case 'bool':
        case 'boolean':
          return rnd.nextBool();
        case 'date':
          final d = DateTime(
            2023 + rnd.nextInt(3),
            1 + rnd.nextInt(12),
            1 + rnd.nextInt(28),
          );
          return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
        default:
          throw FormatException(
            'Unknown mock type "$type". Types: name, first, last, email, '
            'username, phone, city, country, company, product, color, '
            'word, sentence, uuid, id, int, float, bool, date',
          );
      }
    }

    return [
      for (var r = 0; r < count.clamp(1, 10000); r++)
        {for (final f in fields) f.$1: valueFor(f.$2, f.$3, r)},
    ];
  }

  static String render(
    List<Map<String, Object?>> records,
    String format,
    String rootName,
  ) {
    switch (format) {
      case 'csv':
        final cols = records.first.keys.toList();
        return Delim.encode([
          cols,
          for (final r in records) [for (final c in cols) '${r[c] ?? ''}'],
        ], ',');
      case 'sql':
        return CsvOps.toSql(records, rootName, createTable: true);
      case 'ts':
        return JsonOps.toTypeScript(records, rootName);
      default:
        return JsonOps.pretty(records);
    }
  }
}

// ============================ charts ============================

class ChartData {
  final String type; // bar | line | pie | histogram | scatter
  final List<String> labels;
  final List<double> values;
  final List<double> xs;
  final String xName;
  final String yName;
  const ChartData({
    required this.type,
    required this.labels,
    required this.values,
    this.xs = const [],
    this.xName = '',
    this.yName = '',
  });
}

const _chartPalette = <Color>[
  Color(0xFF0A84FF),
  Color(0xFF30D158),
  Color(0xFFFF9F0A),
  Color(0xFFFF375F),
  Color(0xFFBF5AF2),
  Color(0xFF64D2FF),
  Color(0xFFFFD60A),
  Color(0xFFAC8E68),
  Color(0xFF5E5CE6),
  Color(0xFFFF6482),
];

class _ChartPainter extends CustomPainter {
  final ChartData data;
  final Color fg;
  final Color grid;
  const _ChartPainter(this.data, this.fg, this.grid);

  void _text(Canvas canvas, String s, Offset at, {double size = 11}) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(color: fg, fontSize: size),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 90);
    tp.paint(canvas, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (data.values.isEmpty) return;
    if (data.type == 'pie') {
      _paintPie(canvas, size);
      return;
    }
    const left = 52.0;
    const bottom = 30.0;
    const top = 14.0;
    final plotW = size.width - left - 12;
    final plotH = size.height - top - bottom;
    var minV = data.values.reduce(math.min);
    var maxV = data.values.reduce(math.max);
    if (data.type != 'scatter' && minV > 0) minV = 0;
    if (maxV == minV) maxV = minV + 1;
    double yOf(double v) => top + plotH - (v - minV) / (maxV - minV) * plotH;

    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 0.7;
    for (var g = 0; g <= 4; g++) {
      final v = minV + (maxV - minV) * g / 4;
      final y = yOf(v);
      canvas.drawLine(Offset(left, y), Offset(left + plotW, y), gridPaint);
      _text(canvas, fmtNum(v), Offset(2, y - 7), size: 10);
    }

    if (data.type == 'scatter') {
      var minX = data.xs.reduce(math.min);
      var maxX = data.xs.reduce(math.max);
      if (maxX == minX) maxX = minX + 1;
      double xOf(double v) => left + (v - minX) / (maxX - minX) * plotW;
      final (slope, intercept, _) = Stats.regression(data.xs, data.values);
      if (slope.isFinite) {
        canvas.drawLine(
          Offset(xOf(minX), yOf(slope * minX + intercept)),
          Offset(xOf(maxX), yOf(slope * maxX + intercept)),
          Paint()
            ..color = _chartPalette[3]
            ..strokeWidth = 2,
        );
      }
      final dot = Paint()..color = _chartPalette[0];
      for (var i = 0; i < data.values.length; i++) {
        canvas.drawCircle(Offset(xOf(data.xs[i]), yOf(data.values[i])), 4, dot);
      }
      _text(canvas, fmtNum(minX), Offset(left, size.height - 18), size: 10);
      _text(
        canvas,
        fmtNum(maxX),
        Offset(left + plotW - 40, size.height - 18),
        size: 10,
      );
      return;
    }

    final n = data.values.length;
    final step = plotW / n;
    if (data.type == 'line') {
      final points = [
        for (var i = 0; i < n; i++)
          Offset(left + step * (i + 0.5), yOf(data.values[i])),
      ];
      final area = Path()..moveTo(points.first.dx, top + plotH);
      for (final p in points) {
        area.lineTo(p.dx, p.dy);
      }
      area
        ..lineTo(points.last.dx, top + plotH)
        ..close();
      canvas.drawPath(
        area,
        Paint()..color = _chartPalette[0].withValues(alpha: 0.18),
      );
      final line = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        line.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        line,
        Paint()
          ..color = _chartPalette[0]
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round,
      );
      final dot = Paint()..color = _chartPalette[0];
      for (final p in points) {
        canvas.drawCircle(p, 3.5, dot);
      }
    } else {
      // bar / histogram
      final zeroY = yOf(math.max(minV, 0.0).clamp(minV, maxV));
      for (var i = 0; i < n; i++) {
        final v = data.values[i];
        final x = left + step * i + step * 0.15;
        final w = step * 0.7;
        final y = yOf(v);
        final rect = RRect.fromRectAndCorners(
          Rect.fromLTRB(x, math.min(y, zeroY), x + w, math.max(y, zeroY)),
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        );
        canvas.drawRRect(
          rect,
          Paint()..color = _chartPalette[i % _chartPalette.length],
        );
      }
    }
    // X labels: at most ~8.
    final labelStep = math.max(1, (n / 8).ceil());
    for (var i = 0; i < n; i += labelStep) {
      if (i < data.labels.length) {
        _text(
          canvas,
          data.labels[i],
          Offset(left + step * i, size.height - 18),
          size: 10,
        );
      }
    }
  }

  void _paintPie(Canvas canvas, Size size) {
    final total = data.values.fold(0.0, (a, b) => a + b.abs());
    if (total == 0) return;
    final radius = math.min(size.width, size.height) / 2 - 16;
    final center = Offset(size.width / 2, size.height / 2);
    var start = -math.pi / 2;
    for (var i = 0; i < data.values.length; i++) {
      final sweep = data.values[i].abs() / total * 2 * math.pi;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        start,
        sweep,
        true,
        Paint()..color = _chartPalette[i % _chartPalette.length],
      );
      start += sweep;
    }
    canvas.drawCircle(
      center,
      radius * 0.45,
      Paint()..color = grid.withValues(alpha: 0.0),
    );
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.data != data || old.fg != fg || old.grid != grid;
}

class ChartView extends StatelessWidget {
  final ChartData data;
  const ChartView({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? Colors.white70 : Colors.black54;
    final grid = dark ? Colors.white24 : Colors.black12;
    final total = data.values.fold(0.0, (a, b) => a + b.abs());
    return Glass(
      radius: 18,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${data.yName}${data.xName.isEmpty ? '' : ' by ${data.xName}'}',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 260,
            width: double.infinity,
            child: CustomPaint(painter: _ChartPainter(data, fg, grid)),
          ),
          if (data.type == 'pie') ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                for (var i = 0; i < data.labels.length; i++)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          color: _chartPalette[i % _chartPalette.length],
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${data.labels[i]} · '
                        '${total == 0 ? '0' : (data.values[i].abs() / total * 100).toStringAsFixed(1)}%',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ============================ JSON tree ============================

class JsonTree extends StatelessWidget {
  final Object? value;
  const JsonTree({super.key, required this.value});

  @override
  Widget build(BuildContext context) {
    return Glass(
      radius: 18,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Material(
        type: MaterialType.transparency,
        child: _node(r'$', value, 0),
      ),
    );
  }

  Widget _node(String name, Object? v, int depth) {
    if (v is Map) {
      final entries = v.entries.take(200).toList();
      return ExpansionTile(
        initiallyExpanded: depth < 2,
        tilePadding: EdgeInsets.only(left: 12.0 + depth * 14, right: 8),
        title: Text(
          '$name  {${v.length}}',
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        children: [
          for (final e in entries) _node('${e.key}', e.value, depth + 1),
          if (v.length > 200)
            ListTile(title: Text('… ${v.length - 200} more keys')),
        ],
      );
    }
    if (v is List) {
      final items = v.take(200).toList();
      return ExpansionTile(
        initiallyExpanded: depth < 2,
        tilePadding: EdgeInsets.only(left: 12.0 + depth * 14, right: 8),
        title: Text(
          '$name  [${v.length}]',
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        children: [
          for (var i = 0; i < items.length; i++)
            _node('[$i]', items[i], depth + 1),
          if (v.length > 200)
            ListTile(title: Text('… ${v.length - 200} more items')),
        ],
      );
    }
    final color = switch (v) {
      String _ => const Color(0xFF30D158),
      num _ => const Color(0xFFFF9F0A),
      bool _ => const Color(0xFFBF5AF2),
      _ => Colors.grey,
    };
    return Padding(
      padding: EdgeInsets.fromLTRB(28.0 + depth * 14, 5, 12, 5),
      child: SelectableText.rich(
        TextSpan(
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
          children: [
            TextSpan(text: '$name: '),
            TextSpan(
              text: v is String ? jsonEncode(v) : '$v',
              style: TextStyle(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================ tool configuration ============================

const _csvSample = '''name,city,age,salary,active
Layla Hassan,Cairo,29,5200,true
Omar Ali,Giza,34,6100,true
Mia Novak,Prague,41,,false
Layla Hassan,Cairo,29,5200,true
Yusuf Kim,Seoul,,4800,true
Sara Rossi,Milan,26,3900,false''';

const _mergeSample = '''first_name,last_name,city
Layla,Hassan,Cairo
Omar,Ali,Giza
Mia,Novak,Prague''';

const _splitSample = '''name,address,score
Layla,"Cairo, Egypt",91
Omar,"Giza, Egypt",84
Mia,"Prague, Czechia",97''';

const _chartSample = '''month,sales,visitors
Jan,420,1200
Feb,380,1050
Mar,510,1400
Apr,640,1750
May,590,1600
Jun,720,1980
Jul,810,2210
Aug,760,2050''';

const _jsonSample = '''{
  "store": {
    "name": "Toolbox Books",
    "book": [
      {"title": "Dart in Action", "price": 24.5, "tags": ["code", "dart"]},
      {"title": "Data Basics", "price": 12.0, "tags": ["data"]},
      {"title": "Flutter UI", "price": 31.99, "tags": ["code", "ui"]}
    ],
    "open": true
  }
}''';

const _jsonSampleB = '''{
  "store": {
    "open": true,
    "name": "Toolbox Books",
    "book": [
      {"title": "Dart in Action", "price": 19.99, "tags": ["code", "dart"]},
      {"title": "Data Basics", "price": 12.0, "tags": ["data"]},
      {"title": "New Title", "price": 9.5, "tags": []}
    ],
    "rating": 4.8
  }
}''';

const _flatSample = '''{
  "user.name": "Layla",
  "user.age": 29,
  "user.address.city": "Cairo",
  "tags.0": "dart",
  "tags.1": "data"
}''';

const _recordsSample = '''[
  {"id": 1, "name": "Layla Hassan", "city": "Cairo", "score": 91.5},
  {"id": 2, "name": "Omar Ali", "city": "Giza", "score": 84},
  {"id": 3, "name": "Mia Novak", "city": "Prague", "score": 97.25}
]''';

const _yamlSample = '''# Toolbox config
app:
  name: Toolbox
  version: 1.0
  free: true
features:
  - csv
  - json
  - yaml
limits:
  maxRows: 10000
  ratio: 0.75
owner:
  name: "Layla Hassan"
  email: layla@example.com
notes: |
  First line
  Second line''';

const _numbersSample = '12, 15, 12, 18, 22, 15, 30, 15, 9, 42, 18, 15';

class _Param {
  final String key, ar, en, def;
  final String? hint;
  const _Param(this.key, this.ar, this.en, this.def, {this.hint});
}

class _Toggle {
  final String key, ar, en;
  final bool def;
  const _Toggle(this.key, this.ar, this.en, {this.def = false});
}

class _In {
  final String a, b, seg;
  final Map<String, String> p;
  final Set<String> on;
  const _In(this.a, this.b, this.seg, this.p, this.on);
  String param(String key) => p[key] ?? '';
  bool flag(String key) => on.contains(key);
}

class _Result {
  final String text;
  final ChartData? chart;
  final Object? tree;
  final bool hasTree;
  const _Result(this.text, {this.chart, this.tree, this.hasTree = false});
}

_Result _r(String text) => _Result(text);

class _Cfg {
  final String kind; // csv | json | text | numbers | yaml | none
  final String sample;
  final String sample2;
  final String? secondAr, secondEn;
  final List<_Param> params;
  final List<_Toggle> toggles;
  final List<(String, String, String)> segOptions; // value, ar, en
  final String ext;
  final String Function(_In)? extFn;
  final _Result Function(_In) run;
  const _Cfg({
    required this.kind,
    this.sample = '',
    this.sample2 = '',
    this.secondAr,
    this.secondEn,
    this.params = const [],
    this.toggles = const [],
    this.segOptions = const [],
    this.ext = 'txt',
    this.extFn,
    required this.run,
  });
}

List<List<String>> _csvIn(_In i) {
  final rows = Delim.parse(i.a, Delim.detect(i.a));
  CsvOps.requireRows(rows);
  return rows;
}

Object? _jsonIn(_In i) => JsonOps.parse(i.a);

String _prettyOrCompact(Object? v, String seg) =>
    seg == 'compact' ? jsonEncode(v) : JsonOps.pretty(v);

Map<String, _Cfg> _cfgs() => {
  'column-merger': _Cfg(
    kind: 'csv',
    sample: _mergeSample,
    ext: 'csv',
    params: const [
      _Param('columns', 'الأعمدة', 'Columns to merge', 'first_name,last_name'),
      _Param('separator', 'الفاصل', 'Separator', ' '),
      _Param('name', 'اسم العمود الجديد', 'New column name', 'full_name'),
    ],
    toggles: const [
      _Toggle('keep', 'الاحتفاظ بالأعمدة الأصلية', 'Keep original columns'),
    ],
    run: (i) {
      final rows = _csvIn(i);
      final cols = resolveColumns(rows, i.param('columns'));
      return _r(
        Delim.encode(
          CsvOps.mergeColumns(
            rows,
            cols,
            i.param('separator'),
            i.param('name'),
            i.flag('keep'),
          ),
          ',',
        ),
      );
    },
  ),
  'column-splitter': _Cfg(
    kind: 'csv',
    sample: _splitSample,
    ext: 'csv',
    params: const [
      _Param('column', 'العمود', 'Column', 'address'),
      _Param('delimiter', 'الفاصل', 'Split on', ', '),
      _Param('parts', 'أقصى أجزاء (0 = تلقائي)', 'Max parts (0 = auto)', '0'),
    ],
    run: (i) {
      final rows = _csvIn(i);
      return _r(
        Delim.encode(
          CsvOps.splitColumn(
            rows,
            resolveColumn(rows, i.param('column')),
            i.param('delimiter'),
            int.tryParse(i.param('parts')) ?? 0,
          ),
          ',',
        ),
      );
    },
  ),
  'csv-analyzer': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    run: (i) => _r(CsvOps.analyze(_csvIn(i))),
  ),
  'csv-charts': _Cfg(
    kind: 'csv',
    sample: _chartSample,
    segOptions: const [
      ('bar', 'أعمدة', 'Bar'),
      ('line', 'خطي', 'Line'),
      ('pie', 'دائري', 'Pie'),
      ('histogram', 'تكراري', 'Hist'),
      ('scatter', 'انتشار', 'Scatter'),
    ],
    params: const [
      _Param('label', 'عمود التسمية / X', 'Label / X column', 'month'),
      _Param('value', 'عمود القيمة / Y', 'Value / Y column', 'sales'),
    ],
    run: (i) {
      final rows = _csvIn(i);
      final labelCol = resolveColumn(rows, i.param('label'));
      final valueCol = resolveColumn(rows, i.param('value'));
      final head = _headers(rows);
      final labels = <String>[];
      final values = <double>[];
      final xs = <double>[];
      for (var r = 1; r < rows.length; r++) {
        final v = double.tryParse(_cell(rows[r], valueCol).replaceAll(',', ''));
        if (v == null) continue;
        labels.add(_cell(rows[r], labelCol));
        values.add(v);
        xs.add(
          double.tryParse(_cell(rows[r], labelCol).replaceAll(',', '')) ??
              (r - 1).toDouble(),
        );
      }
      if (values.isEmpty) {
        throw FormatException(
          'No numeric values in column "${head[valueCol]}".',
        );
      }
      ChartData chart;
      String summary;
      if (i.seg == 'pie') {
        final agg = <String, double>{};
        for (var k = 0; k < labels.length; k++) {
          agg[labels[k]] = (agg[labels[k]] ?? 0) + values[k];
        }
        final entries = agg.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        final top = entries.take(9).toList();
        final rest = entries.skip(9).fold(0.0, (a, e) => a + e.value);
        chart = ChartData(
          type: 'pie',
          labels: [for (final e in top) e.key, if (rest != 0) 'Other'],
          values: [for (final e in top) e.value, if (rest != 0) rest],
          yName: head[valueCol],
          xName: head[labelCol],
        );
        summary = entries.map((e) => '${e.key}: ${fmtNum(e.value)}').join('\n');
      } else if (i.seg == 'histogram') {
        final bins = math.max(3, math.sqrt(values.length).ceil());
        final lo = values.reduce(math.min);
        final hi = values.reduce(math.max);
        final width = hi == lo ? 1.0 : (hi - lo) / bins;
        final counts = List<double>.filled(bins, 0);
        for (final v in values) {
          var idx = ((v - lo) / width).floor();
          if (idx >= bins) idx = bins - 1;
          counts[idx]++;
        }
        chart = ChartData(
          type: 'histogram',
          labels: [for (var k = 0; k < bins; k++) fmtNum(lo + width * k)],
          values: counts,
          yName: 'Count',
          xName: head[valueCol],
        );
        summary = [
          for (var k = 0; k < bins; k++)
            '${fmtNum(lo + width * k)}–${fmtNum(lo + width * (k + 1))}: '
                '${counts[k].toInt()}',
        ].join('\n');
      } else {
        chart = ChartData(
          type: i.seg,
          labels: labels,
          values: values,
          xs: xs,
          yName: head[valueCol],
          xName: head[labelCol],
        );
        summary = Stats.describe(values, label: head[valueCol]);
        if (i.seg == 'scatter') {
          final (slope, intercept, r2) = Stats.regression(xs, values);
          summary +=
              '\nCorrelation r = ${fmtNum(Stats.correlation(xs, values))}'
              '\nRegression: y = ${fmtNum(slope)}x + ${fmtNum(intercept)} '
              '(R² = ${fmtNum(r2)})';
        }
      }
      return _Result(summary, chart: chart);
    },
  ),
  'csv-cleaner': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'csv',
    params: const [
      _Param('fill', 'ملء الفراغات بـ', 'Fill missing with', ''),
      _Param(
        'rename',
        'إعادة تسمية',
        'Rename columns',
        '',
        hint: 'old=new, age=years',
      ),
    ],
    toggles: const [
      _Toggle('trim', 'قص المسافات', 'Trim whitespace', def: true),
      _Toggle(
        'dedupe',
        'حذف الصفوف المكررة',
        'Remove duplicate rows',
        def: true,
      ),
      _Toggle('dropRows', 'حذف الصفوف الفارغة', 'Drop empty rows', def: true),
      _Toggle('dropCols', 'حذف الأعمدة الفارغة', 'Drop empty columns'),
      _Toggle('lower', 'عناوين صغيرة بشرطة سفلية', 'snake_case headers'),
    ],
    run: (i) => _r(
      Delim.encode(
        CsvOps.clean(
          _csvIn(i),
          trim: i.flag('trim'),
          dedupe: i.flag('dedupe'),
          dropEmptyRows: i.flag('dropRows'),
          dropEmptyCols: i.flag('dropCols'),
          lowerHeaders: i.flag('lower'),
          fillMissing: i.param('fill'),
          renameSpec: i.param('rename'),
        ),
        ',',
      ),
    ),
  ),
  'csv-delimiter-converter': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'csv',
    segOptions: const [
      (',', 'فاصلة', 'Comma'),
      (';', 'منقوطة', 'Semi ;'),
      ('\t', 'تاب', 'Tab'),
      ('|', 'أنبوب', 'Pipe |'),
    ],
    extFn: (i) => i.seg == '\t' ? 'tsv' : 'csv',
    run: (i) {
      final source = Delim.detect(i.a);
      final rows = Delim.parse(i.a, source);
      CsvOps.requireRows(rows);
      return _r(Delim.encode(rows, i.seg));
    },
  ),
  'csv-formatter': _Cfg(
    kind: 'csv',
    sample: 'name , city , note\n" Layla " , Cairo , "said ""hi"""\nOmar,Giza,',
    ext: 'csv',
    segOptions: const [('lf', 'LF', 'LF'), ('crlf', 'CRLF', 'CRLF')],
    toggles: const [
      _Toggle('trim', 'قص المسافات', 'Trim cells', def: true),
      _Toggle('dropRows', 'حذف الصفوف الفارغة', 'Drop empty rows', def: true),
      _Toggle('quoteAll', 'اقتباس كل الحقول', 'Quote all fields'),
    ],
    run: (i) {
      var rows = _csvIn(i);
      if (i.flag('trim')) {
        rows = [
          for (final r in rows) [for (final c in r) c.trim()],
        ];
      }
      if (i.flag('dropRows') && rows.isNotEmpty) {
        rows = [
          rows.first,
          ...rows.skip(1).where((r) => r.any((c) => c.trim().isNotEmpty)),
        ];
      }
      final String out;
      if (i.flag('quoteAll')) {
        out = rows
            .map((r) => r.map((c) => '"${c.replaceAll('"', '""')}"').join(','))
            .join('\n');
      } else {
        out = Delim.encode(rows, ',');
      }
      return _r(i.seg == 'crlf' ? out.replaceAll('\n', '\r\n') : out);
    },
  ),
  'csv-to-json': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'json',
    segOptions: const [
      ('json', 'JSON', 'JSON'),
      ('markdown', 'Markdown', 'Markdown'),
      ('html', 'HTML', 'HTML'),
      ('xml', 'XML', 'XML'),
    ],
    extFn: (i) => switch (i.seg) {
      'markdown' => 'md',
      'html' => 'html',
      'xml' => 'xml',
      _ => 'json',
    },
    toggles: const [
      _Toggle(
        'typed',
        'أنواع تلقائية (أرقام/منطقي)',
        'Typed values',
        def: true,
      ),
      _Toggle('compact', 'مضغوط', 'Compact JSON'),
    ],
    run: (i) {
      final rows = _csvIn(i);
      return _r(switch (i.seg) {
        'markdown' => CsvOps.toMarkdown(rows),
        'html' => CsvOps.toHtml(rows),
        'xml' => CsvOps.toXml(rows),
        _ => _prettyOrCompact(
          CsvOps.toRecords(rows, typed: i.flag('typed')),
          i.flag('compact') ? 'compact' : 'pretty',
        ),
      });
    },
  ),
  'csv-to-sql-insert': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'sql',
    params: const [_Param('table', 'اسم الجدول', 'Table name', 'people')],
    toggles: const [
      _Toggle(
        'create',
        'إضافة CREATE TABLE',
        'Include CREATE TABLE',
        def: true,
      ),
      _Toggle('typed', 'قيم مكتوبة الأنواع', 'Typed values', def: true),
    ],
    run: (i) => _r(
      CsvOps.toSql(
        CsvOps.toRecords(_csvIn(i), typed: i.flag('typed')),
        i.param('table'),
        createTable: i.flag('create'),
        typed: i.flag('typed'),
      ),
    ),
  ),
  'csv-to-tsv': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'tsv',
    run: (i) => _r(Delim.encode(_csvIn(i), '\t')),
  ),
  'csv-validator': _Cfg(
    kind: 'csv',
    sample: 'id,name,name,age\n1,Layla,L,29\n2,Omar,34\n3,,M,notanumber\n4,Sara,S,26,extra',
    run: (i) {
      final rows = Delim.parse(i.a, Delim.detect(i.a));
      return _r(CsvOps.validate(i.a, rows));
    },
  ),
  'duplicate-row-finder': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'csv',
    toggles: const [
      _Toggle(
        'remove',
        'إخراج نسخة منقّاة',
        'Output deduplicated CSV',
        def: true,
      ),
    ],
    run: (i) => _r(CsvOps.duplicateReport(_csvIn(i), i.flag('remove'))),
  ),
  'json-diff': _Cfg(
    kind: 'json',
    sample: _jsonSample,
    sample2: _jsonSampleB,
    secondAr: 'JSON الثاني',
    secondEn: 'Second JSON',
    run: (i) {
      if (i.b.trim().isEmpty) {
        throw const FormatException('Paste the second JSON to compare.');
      }
      return _r(JsonOps.diff(_jsonIn(i), JsonOps.parse(i.b)));
    },
  ),
  'json-escape': _Cfg(
    kind: 'text',
    sample: 'She said "hi"\nthen left \\ quickly\t!',
    segOptions: const [
      ('quoted', 'نص JSON', 'JSON string'),
      ('bare', 'بدون علامات', 'Bare escaped'),
    ],
    run: (i) {
      final encoded = jsonEncode(i.a);
      return _r(
        i.seg == 'bare' ? encoded.substring(1, encoded.length - 1) : encoded,
      );
    },
  ),
  'json-flatten': _Cfg(
    kind: 'json',
    sample: _jsonSample,
    ext: 'json',
    params: const [_Param('sep', 'الفاصل', 'Separator', '.')],
    run: (i) => _r(
      JsonOps.pretty(
        JsonOps.flatten(
          _jsonIn(i),
          sep: i.param('sep').isEmpty ? '.' : i.param('sep'),
        ),
      ),
    ),
  ),
  'json-minifier': _Cfg(
    kind: 'json',
    sample: _jsonSample,
    ext: 'json',
    run: (i) {
      final min = JsonTools.minify(i.a);
      final before = utf8.encode(i.a.trim()).length;
      final after = utf8.encode(min).length;
      final saved = before - after;
      return _r(
        '$min\n\n// $before → $after bytes '
        '(saved $saved, ${before == 0 ? '0' : (saved / before * 100).toStringAsFixed(1)}%)',
      );
    },
  ),
  'json-schema-generator': _Cfg(
    kind: 'json',
    sample: _recordsSample,
    ext: 'json',
    toggles: const [
      _Toggle(
        'header',
        'إضافة \$schema وtitle',
        'Add \$schema header',
        def: true,
      ),
    ],
    run: (i) {
      final schema = JsonOps.inferSchema(_jsonIn(i));
      final out = i.flag('header')
          ? {
              r'$schema': 'https://json-schema.org/draft/2020-12/schema',
              'title': 'Generated schema',
              ...schema,
            }
          : schema;
      return _r(JsonOps.pretty(out));
    },
  ),
  'json-sort-keys': _Cfg(
    kind: 'json',
    sample: '{"zebra":1,"apple":{"y":2,"b":3},"mango":[3,{"q":1,"a":2}]}',
    ext: 'json',
    segOptions: const [
      ('pretty', 'منسق', 'Pretty'),
      ('compact', 'مضغوط', 'Compact'),
    ],
    toggles: const [_Toggle('desc', 'تنازلي', 'Descending')],
    run: (i) {
      Object? sorted = JsonOps.sortKeys(_jsonIn(i));
      if (i.flag('desc')) {
        Object? reverse(Object? v) {
          if (v is Map) {
            final keys = v.keys.map((k) => '$k').toList()
              ..sort((a, b) => b.compareTo(a));
            return {for (final k in keys) k: reverse(v[k])};
          }
          if (v is List) return [for (final e in v) reverse(e)];
          return v;
        }

        sorted = reverse(sorted);
      }
      return _r(_prettyOrCompact(sorted, i.seg));
    },
  ),
  'json-studio': _Cfg(
    kind: 'json',
    sample: _jsonSample,
    ext: 'json',
    secondAr: 'مخطط JSON للتحقق (اختياري)',
    secondEn: 'JSON Schema to validate against (optional)',
    segOptions: const [
      ('format', 'تنسيق', 'Format'),
      ('minify', 'تصغير', 'Minify'),
      ('validate', 'تحقق', 'Validate'),
      ('stats', 'إحصاء', 'Stats'),
      ('csv', 'CSV', 'To CSV'),
      ('xml', 'XML', 'To XML'),
      ('yaml', 'YAML', 'To YAML'),
      ('sort', 'فرز المفاتيح', 'Sort keys'),
    ],
    extFn: (i) => switch (i.seg) {
      'csv' => 'csv',
      'xml' => 'xml',
      'yaml' => 'yaml',
      'stats' || 'validate' => 'txt',
      _ => 'json',
    },
    run: (i) {
      final v = _jsonIn(i);
      switch (i.seg) {
        case 'minify':
          return _r(jsonEncode(v));
        case 'validate':
          if (i.b.trim().isNotEmpty) {
            final schema = JsonOps.parse(i.b);
            if (schema is! Map) {
              throw const FormatException('Schema must be a JSON object.');
            }
            final errors = JsonOps.validateAgainstSchema(
              v,
              schema.cast<String, Object?>(),
            );
            return _r(
              errors.isEmpty
                  ? '✓ Valid against the schema.'
                  : '✗ ${errors.length} schema error(s):\n'
                        '${errors.map((e) => '• $e').join('\n')}',
            );
          }
          return _r('✓ Valid JSON (${JsonOps.typeName(v)} at root).');
        case 'stats':
          final s = JsonTools.stats(i.a);
          return _r(
            'Objects: ${s['objects']}\nArrays: ${s['arrays']}\n'
            'Strings: ${s['strings']}\nNumbers: ${s['numbers']}\n'
            'Booleans: ${s['booleans']}\nNulls: ${s['nulls']}\n'
            'Max depth: ${s['maxDepth']}\n'
            'Size: ${utf8.encode(i.a).length} bytes → '
            '${utf8.encode(jsonEncode(v)).length} minified',
          );
        case 'csv':
          return _r(Delim.encode(JsonOps.toCsvRows(v), ','));
        case 'xml':
          return _r(JsonOps.toXml(v));
        case 'yaml':
          return _r(Yaml.encode(v));
        case 'sort':
          return _r(JsonOps.pretty(JsonOps.sortKeys(v)));
        default:
          return _r(JsonTools.format(i.a));
      }
    },
  ),
  'json-to-csv': _Cfg(
    kind: 'json',
    sample: _recordsSample,
    ext: 'csv',
    run: (i) => _r(Delim.encode(JsonOps.toCsvRows(_jsonIn(i)), ',')),
  ),
  'json-to-sql-insert': _Cfg(
    kind: 'json',
    sample: _recordsSample,
    ext: 'sql',
    params: const [_Param('table', 'اسم الجدول', 'Table name', 'people')],
    toggles: const [
      _Toggle('create', 'إضافة CREATE TABLE', 'Include CREATE TABLE'),
    ],
    run: (i) {
      final v = _jsonIn(i);
      final List<Map<String, Object?>> records;
      if (v is List) {
        records = [
          for (final e in v)
            e is Map ? JsonOps.flatten(e) : <String, Object?>{'value': e},
        ];
      } else if (v is Map) {
        records = [JsonOps.flatten(v)];
      } else {
        records = [
          {'value': v},
        ];
      }
      return _r(
        CsvOps.toSql(records, i.param('table'), createTable: i.flag('create')),
      );
    },
  ),
  'json-to-typescript': _Cfg(
    kind: 'json',
    sample: _recordsSample,
    ext: 'ts',
    params: const [_Param('root', 'اسم الجذر', 'Root type name', 'Person')],
    run: (i) => _r(JsonOps.toTypeScript(_jsonIn(i), i.param('root'))),
  ),
  'json-unescape': _Cfg(
    kind: 'text',
    sample: r'"She said \"hi\"\nthen left \\ quickly\t!"',
    run: (i) {
      final s = i.a.trim();
      try {
        final v = jsonDecode(s.startsWith('"') ? s : '"$s"');
        if (v is String) return _r(v);
        throw const FormatException('Not a JSON string literal.');
      } on FormatException catch (e) {
        throw FormatException(
          'Could not unescape: ${e.message}. '
          'Paste a JSON string literal like "a\\nb".',
        );
      }
    },
  ),
  'json-unflatten': _Cfg(
    kind: 'json',
    sample: _flatSample,
    ext: 'json',
    params: const [_Param('sep', 'الفاصل', 'Separator', '.')],
    run: (i) {
      final v = _jsonIn(i);
      final sep = i.param('sep').isEmpty ? '.' : i.param('sep');
      if (v is Map) {
        return _r(
          JsonOps.pretty(
            JsonOps.unflatten(v.cast<String, Object?>(), sep: sep),
          ),
        );
      }
      if (v is List) {
        return _r(
          JsonOps.pretty([
            for (final e in v)
              e is Map
                  ? JsonOps.unflatten(e.cast<String, Object?>(), sep: sep)
                  : e,
          ]),
        );
      }
      throw const FormatException('Input must be a flat JSON object.');
    },
  ),
  'json-validator': _Cfg(
    kind: 'json',
    sample: '{\n  "name": "Layla",\n  "age": 29,\n}',
    run: (i) {
      try {
        final v = jsonDecode(i.a);
        final s = JsonTools.stats(i.a);
        return _r(
          '✓ Valid JSON — root is ${JsonOps.typeName(v)}.\n'
          'Objects ${s['objects']} · arrays ${s['arrays']} · '
          'strings ${s['strings']} · numbers ${s['numbers']} · '
          'booleans ${s['booleans']} · nulls ${s['nulls']} · '
          'max depth ${s['maxDepth']}',
        );
      } on FormatException catch (e) {
        return _r('✗ ${JsonOps.describeError(i.a, e)}');
      }
    },
  ),
  'json-viewer': _Cfg(
    kind: 'json',
    sample: _jsonSample,
    ext: 'json',
    run: (i) {
      final v = _jsonIn(i);
      return _Result(JsonOps.pretty(v), tree: v, hasTree: true);
    },
  ),
  'jsonpath-tester': _Cfg(
    kind: 'json',
    sample: _jsonSample,
    ext: 'json',
    params: const [
      _Param(
        'query',
        'استعلام JSONPath',
        'JSONPath query',
        r'$.store.book[?(@.price < 20)].title',
        hint: r'$.a.b[0] · $..price · $.items[*].id',
      ),
    ],
    run: (i) {
      final matches = JsonOps.jsonPath(_jsonIn(i), i.param('query'));
      return _r(
        '${matches.length} match(es) for ${i.param('query')}:\n'
        '${JsonOps.pretty(matches)}',
      );
    },
  ),
  'missing-value-analyzer': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    segOptions: const [
      ('report', 'تقرير', 'Report'),
      ('mean', 'المتوسط', 'Mean'),
      ('median', 'الوسيط', 'Median'),
      ('mode', 'المنوال', 'Mode'),
      ('zero', 'صفر', 'Zero'),
      ('drop', 'حذف الصفوف', 'Drop rows'),
      ('value', 'قيمة', 'Value'),
    ],
    params: const [
      _Param('fill', 'قيمة الملء', 'Fill value (for Value mode)', 'N/A'),
    ],
    run: (i) => _r(
      CsvOps.missingReport(
        _csvIn(i),
        i.seg == 'value' ? i.param('fill') : i.seg,
      ),
    ),
  ),
  'mock-csv-generator': _Cfg(
    kind: 'none',
    ext: 'csv',
    params: const [
      _Param(
        'schema',
        'المخطط',
        'Schema',
        'id:id, name:name, email:email, age:int:18-70, city:city',
        hint: 'name:type, age:int:18-70, price:float:1-100',
      ),
      _Param('count', 'عدد الصفوف', 'Rows', '10'),
      _Param('seed', 'البذرة', 'Seed', '42'),
    ],
    run: (i) => _r(
      MockData.render(
        MockData.generate(
          i.param('schema'),
          int.tryParse(i.param('count')) ?? 10,
          int.tryParse(i.param('seed')) ?? 42,
        ),
        'csv',
        'mock_data',
      ),
    ),
  ),
  'mock-data-generator': _Cfg(
    kind: 'none',
    segOptions: const [
      ('json', 'JSON', 'JSON'),
      ('csv', 'CSV', 'CSV'),
      ('sql', 'SQL', 'SQL'),
      ('ts', 'TypeScript', 'TypeScript'),
    ],
    extFn: (i) => i.seg == 'ts' ? 'ts' : i.seg,
    params: const [
      _Param(
        'schema',
        'المخطط',
        'Schema',
        'id:id, name:name, email:email, score:float:0-100, active:bool, joined:date',
        hint: 'types: name email city int float bool date uuid…',
      ),
      _Param('count', 'عدد السجلات', 'Records', '10'),
      _Param('seed', 'البذرة', 'Seed', '42'),
      _Param('root', 'اسم الجدول/النوع', 'Table / type name', 'users'),
    ],
    run: (i) => _r(
      MockData.render(
        MockData.generate(
          i.param('schema'),
          int.tryParse(i.param('count')) ?? 10,
          int.tryParse(i.param('seed')) ?? 42,
        ),
        i.seg,
        i.param('root').isEmpty ? 'mock_data' : i.param('root'),
      ),
    ),
  ),
  'percentile-calculator': _Cfg(
    kind: 'numbers',
    sample: _numbersSample,
    params: const [
      _Param('percentiles', 'المئويات', 'Percentiles', '10,25,50,75,90,95,99'),
      _Param(
        'value',
        'رتبة قيمة (اختياري)',
        'Percentile rank of value (optional)',
        '',
      ),
    ],
    run: (i) {
      final xs = Stats.parseNumbers(i.a);
      final b = StringBuffer()
        ..writeln(
          '${xs.length} values · sorted: '
          '${Stats.sorted(xs).map(fmtNum).join(', ')}',
        )
        ..writeln(
          'Q1 ${fmtNum(Stats.percentile(xs, 25))} · '
          'median ${fmtNum(Stats.median(xs))} · '
          'Q3 ${fmtNum(Stats.percentile(xs, 75))} · '
          'IQR ${fmtNum(Stats.percentile(xs, 75) - Stats.percentile(xs, 25))}',
        );
      for (final part in i.param('percentiles').split(',')) {
        final p = double.tryParse(part.trim());
        if (p == null || p < 0 || p > 100) continue;
        b.writeln('P${fmtNum(p)} = ${fmtNum(Stats.percentile(xs, p))}');
      }
      final v = double.tryParse(i.param('value').trim());
      if (v != null) {
        final below = xs.where((x) => x < v).length;
        final equal = xs.where((x) => x == v).length;
        final rank = (below + 0.5 * equal) / xs.length * 100;
        b.writeln(
          'Value ${fmtNum(v)} is at percentile ${rank.toStringAsFixed(1)} '
          '($below below, $equal equal)',
        );
      }
      return _r(b.toString().trimRight());
    },
  ),
  'sort-and-filter-data': _Cfg(
    kind: 'csv',
    sample: _csvSample,
    ext: 'csv',
    segOptions: const [
      ('asc', 'تصاعدي', 'Ascending'),
      ('desc', 'تنازلي', 'Descending'),
    ],
    params: const [
      _Param('sort', 'الفرز حسب عمود', 'Sort by column', 'salary'),
      _Param(
        'filter',
        'التصفية',
        'Filter',
        'age >= 26',
        hint: 'age >= 18 · city = Cairo · name contains ali',
      ),
    ],
    run: (i) {
      final rows = _csvIn(i);
      final out = CsvOps.sortFilter(
        rows,
        sortCol: resolveColumn(rows, i.param('sort')),
        ascending: i.seg == 'asc',
        filterSpec: i.param('filter'),
      );
      return _r(
        '# ${out.length - 1} of ${rows.length - 1} rows\n'
        '${Delim.encode(out, ',')}',
      );
    },
  ),
  'standard-deviation-calculator': _Cfg(
    kind: 'numbers',
    sample: _numbersSample,
    run: (i) {
      final xs = Stats.parseNumbers(i.a);
      final m = Stats.mean(xs);
      final sdSample = Stats.stdev(xs);
      final b = StringBuffer()
        ..writeln('${xs.length} values · mean ${fmtNum(m)}')
        ..writeln('Sample variance      ${fmtNum(Stats.variance(xs))}')
        ..writeln('Sample std dev       ${fmtNum(sdSample)}')
        ..writeln(
          'Population variance  ${fmtNum(Stats.variance(xs, sample: false))}',
        )
        ..writeln(
          'Population std dev   ${fmtNum(Stats.stdev(xs, sample: false))}',
        )
        ..writeln(
          'Std error of mean    '
          '${xs.length > 1 ? fmtNum(sdSample / math.sqrt(xs.length)) : '—'}',
        )
        ..writeln(
          'Coefficient of variation  '
          '${m == 0 ? '—' : '${(sdSample / m.abs() * 100).toStringAsFixed(2)}%'}',
        )
        ..writeln(
          'Mean ± 1 SD: ${fmtNum(m - sdSample)} … ${fmtNum(m + sdSample)}',
        )
        ..writeln(
          'Mean ± 2 SD: ${fmtNum(m - 2 * sdSample)} … ${fmtNum(m + 2 * sdSample)}',
        );
      return _r(b.toString().trimRight());
    },
  ),
  'statistics-calculator': _Cfg(
    kind: 'numbers',
    sample: _numbersSample,
    sample2: '20, 24, 21, 30, 38, 25, 47, 26, 15, 60, 29, 24',
    secondAr: 'سلسلة Y للارتباط/الانحدار (اختياري)',
    secondEn: 'Y series for correlation / regression (optional)',
    params: const [
      _Param(
        'predict',
        'التنبؤ عند X (اختياري)',
        'Predict Y at X (optional)',
        '',
      ),
    ],
    run: (i) {
      final xs = Stats.parseNumbers(i.a);
      final b = StringBuffer(Stats.describe(xs));
      if (i.b.trim().isNotEmpty) {
        final ys = Stats.parseNumbers(i.b);
        final n = math.min(xs.length, ys.length);
        final (slope, intercept, r2) = Stats.regression(xs, ys);
        b
          ..writeln()
          ..writeln()
          ..writeln('Paired values: $n')
          ..writeln('Pearson r    ${fmtNum(Stats.correlation(xs, ys))}')
          ..writeln(
            'Spearman ρ   '
            '${fmtNum(Stats.correlation(Stats.ranks(xs.take(n).toList()), Stats.ranks(ys.take(n).toList())))}',
          )
          ..writeln(
            'Regression   y = ${fmtNum(slope)}x + ${fmtNum(intercept)} '
            '(R² = ${fmtNum(r2)})',
          );
        final px = double.tryParse(i.param('predict').trim());
        if (px != null && slope.isFinite) {
          b.writeln(
            'Predicted y at x=${fmtNum(px)}: ${fmtNum(slope * px + intercept)}',
          );
        }
      }
      return _r(b.toString());
    },
  ),
  'tsv-to-csv': _Cfg(
    kind: 'csv',
    sample: 'name\tcity\tage\nLayla\tCairo\t29\nOmar\tGiza\t34',
    ext: 'csv',
    run: (i) {
      final rows = Delim.parse(i.a, '\t');
      CsvOps.requireRows(rows);
      return _r(Delim.encode(rows, ','));
    },
  ),
  'yaml-to-json': _Cfg(
    kind: 'yaml',
    sample: _yamlSample,
    sample2: _jsonSample,
    segOptions: const [
      ('yaml-to-json', 'YAML ← JSON', 'YAML → JSON'),
      ('json-to-yaml', 'JSON ← YAML', 'JSON → YAML'),
    ],
    extFn: (i) => i.seg == 'json-to-yaml' ? 'yaml' : 'json',
    run: (i) {
      if (i.seg == 'json-to-yaml') {
        return _r(Yaml.encode(JsonOps.parse(i.a)));
      }
      return _r(JsonOps.pretty(Yaml.parse(i.a)));
    },
  ),
};

// ============================ page ============================

class DataToolPage extends StatefulWidget {
  final String id;
  final String title;
  final PickedInput? input;
  const DataToolPage({
    super.key,
    required this.id,
    required this.title,
    this.input,
  });

  @override
  State<DataToolPage> createState() => _DataToolPageState();
}

class _DataToolPageState extends State<DataToolPage> {
  late final _Cfg _cfg;
  final _a = TextEditingController();
  final _b = TextEditingController();
  final Map<String, TextEditingController> _params = {};
  late String _seg;
  late final Set<String> _on;
  String _output = '';
  String? _error;
  ChartData? _chart;
  Object? _tree;
  bool _hasTree = false;

  @override
  void initState() {
    super.initState();
    _cfg = _cfgs()[widget.id]!;
    _seg = _cfg.segOptions.isEmpty ? '' : _cfg.segOptions.first.$1;
    _on = {
      for (final t in _cfg.toggles)
        if (t.def) t.key,
    };
    for (final p in _cfg.params) {
      _params[p.key] = TextEditingController(text: p.def);
    }
    if (widget.input != null) {
      _a.text = utf8.decode(widget.input!.bytes, allowMalformed: true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _run());
    }
  }

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    for (final c in _params.values) {
      c.dispose();
    }
    super.dispose();
  }

  _In get _input => _In(_a.text, _b.text, _seg, {
    for (final e in _params.entries) e.key: e.value.text,
  }, _on);

  void _run() {
    try {
      final result = _cfg.run(_input);
      setState(() {
        _output = result.text;
        _chart = result.chart;
        _tree = result.tree;
        _hasTree = result.hasTree;
        _error = null;
      });
    } catch (e) {
      setState(() {
        _error = e
            .toString()
            .replaceFirst('FormatException: ', '')
            .replaceFirst('Exception: ', '');
        _output = '';
        _chart = null;
        _hasTree = false;
      });
    }
  }

  String get _ext => _cfg.extFn?.call(_input) ?? _cfg.ext;

  String get _mime => switch (_ext) {
    'csv' => 'text/csv',
    'tsv' => 'text/tab-separated-values',
    'json' => 'application/json',
    'xml' => 'application/xml',
    'html' => 'text/html',
    'md' => 'text/markdown',
    'sql' => 'application/sql',
    'yaml' => 'application/yaml',
    'ts' => 'text/typescript',
    _ => 'text/plain',
  };

  List<String> get _pickExtensions => switch (_cfg.kind) {
    'csv' => ['csv', 'tsv', 'txt'],
    'json' => ['json', 'txt'],
    'yaml' => ['yaml', 'yml', 'json', 'txt'],
    'numbers' => ['txt', 'csv'],
    _ => ['txt', 'csv', 'json', 'yaml', 'yml', 'md'],
  };

  String get _inputLabel => switch (_cfg.kind) {
    'csv' => tr('بيانات CSV / جدولية', 'CSV / tabular data'),
    'json' => tr('بيانات JSON', 'JSON input'),
    'yaml' =>
      _seg == 'json-to-yaml'
          ? tr('بيانات JSON', 'JSON input')
          : tr('بيانات YAML', 'YAML input'),
    'numbers' => tr('الأرقام', 'Numbers'),
    _ => tr('النص', 'Text input'),
  };

  Future<void> _pick() async {
    final picked = await pickOne(extensions: _pickExtensions);
    if (picked == null || !mounted) return;
    setState(() {
      _a.text = utf8.decode(picked.bytes, allowMalformed: true);
    });
    _run();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData('text/plain');
    if (!mounted) return;
    if (data?.text == null || data!.text!.isEmpty) {
      snack(context, tr('الحافظة فارغة', 'Clipboard is empty'));
      return;
    }
    setState(() => _a.text = data.text!);
  }

  void _sample() {
    setState(() {
      _a.text =
          (widget.id == 'yaml-to-json' &&
              _seg == 'json-to-yaml' &&
              _cfg.sample2.isNotEmpty)
          ? _cfg.sample2
          : _cfg.sample;
      if (_cfg.sample2.isNotEmpty && _cfg.secondEn != null) {
        _b.text = _cfg.sample2;
      }
    });
    _run();
  }

  Widget _sp([double h = 14]) => SizedBox(height: h);

  Widget _field(
    TextEditingController c,
    String label, {
    String? hint,
    int maxLines = 1,
    bool mono = false,
  }) => TextField(
    controller: c,
    maxLines: maxLines,
    style: mono
        ? const TextStyle(fontFamily: 'monospace', fontSize: 13.5)
        : null,
    decoration: fieldDeco(label, hint: hint),
  );

  @override
  Widget build(BuildContext context) {
    final hasInput = _cfg.kind != 'none';
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          if (hasInput) ...[
            _field(_a, _inputLabel, maxLines: 8, mono: true),
            _sp(10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                GhostButton(
                  label: tr('بيانات تجريبية', 'Sample data'),
                  icon: Icons.science_outlined,
                  onTap: _sample,
                ),
                GhostButton(
                  label: tr('فتح ملف', 'Pick file'),
                  icon: Icons.folder_open,
                  onTap: _pick,
                ),
                GhostButton(
                  label: tr('لصق', 'Paste'),
                  icon: Icons.content_paste,
                  onTap: _paste,
                ),
              ],
            ),
            _sp(),
          ],
          if (_cfg.secondEn != null) ...[
            _field(
              _b,
              tr(_cfg.secondAr!, _cfg.secondEn!),
              maxLines: 6,
              mono: true,
            ),
            _sp(),
          ],
          if (_cfg.segOptions.isNotEmpty) ...[
            if (_cfg.segOptions.length <= 5)
              SegControl<String>(
                options: [
                  for (final o in _cfg.segOptions) (o.$1, tr(o.$2, o.$3)),
                ],
                value: _seg,
                onChanged: (v) => setState(() => _seg = v),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final o in _cfg.segOptions)
                    PressScale(
                      onTap: () => setState(() => _seg = o.$1),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: _seg == o.$1
                              ? kAccent
                              : Colors.white.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          tr(o.$2, o.$3),
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: _seg == o.$1 ? Colors.white : null,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            _sp(),
          ],
          for (final p in _cfg.params) ...[
            _field(
              _params[p.key]!,
              tr(p.ar, p.en),
              hint: p.hint,
              maxLines: p.key == 'schema' ? 2 : 1,
            ),
            _sp(10),
          ],
          for (final t in _cfg.toggles)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 2,
                ),
                child: Row(
                  children: [
                    Expanded(child: Text(tr(t.ar, t.en))),
                    Switch(
                      value: _on.contains(t.key),
                      onChanged: (v) => setState(() {
                        if (v) {
                          _on.add(t.key);
                        } else {
                          _on.remove(t.key);
                        }
                      }),
                    ),
                  ],
                ),
              ),
            ),
          if (_cfg.toggles.isNotEmpty) _sp(4),
          SizedBox(
            width: double.infinity,
            child: PrimaryButton(
              label: tr('تشغيل', 'Run'),
              icon: Icons.play_arrow,
              onTap: _run,
            ),
          ),
          _sp(),
          if (_error != null) ...[
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.error_outline,
                    color: Color(0xFFFF375F),
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: SelectableText(_error!)),
                ],
              ),
            ),
            _sp(),
          ],
          if (_chart != null) ...[ChartView(data: _chart!), _sp()],
          if (_hasTree) ...[JsonTree(value: _tree), _sp()],
          Text(
            tr('الناتج', 'Output'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          _sp(8),
          OutputBox(text: _output, maxLines: 40),
          _sp(12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              GhostButton(
                label: tr('نسخ', 'Copy'),
                icon: Icons.copy,
                onTap: _output.isEmpty
                    ? null
                    : () => copyText(context, _output),
              ),
              GhostButton(
                label: tr('مشاركة', 'Share'),
                icon: Icons.share_outlined,
                onTap: _output.isEmpty
                    ? null
                    : () => shareBytes(
                        Uint8List.fromList(utf8.encode(_output)),
                        '${widget.id}-output.$_ext',
                        mimeType: _mime,
                      ),
              ),
              GhostButton(
                label: tr('حفظ ملف', 'Save file'),
                icon: Icons.save_alt,
                onTap: _output.isEmpty
                    ? null
                    : () => saveBytes(
                        context,
                        Uint8List.fromList(utf8.encode(_output)),
                        '${widget.id}-output.$_ext',
                        mimeType: _mime,
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
