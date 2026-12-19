import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:toolbox/catalogue.dart';
import 'package:toolbox/core.dart';
import 'package:toolbox/tool_icons.dart';

void main() {
  group('category color system', () {
    test('all 12 categories have a color', () {
      expect(categoryColors.length, 12);
      for (final c in categoryNames.keys) {
        expect(categoryColors.containsKey(c), isTrue, reason: c);
      }
      // Every category used by the catalogue is covered.
      for (final t in catalogue) {
        expect(
          categoryColors.containsKey(t.category),
          isTrue,
          reason: '${t.id} category ${t.category}',
        );
      }
    });

    test('category colors are distinct in light and dark', () {
      for (final b in Brightness.values) {
        final colors = [
          for (final c in categoryColors.keys) categoryColorFor(c, b),
        ];
        expect(colors.toSet().length, colors.length, reason: '$b');
      }
    });

    test('category hues are spread apart (distinguishable)', () {
      double hueDist(double a, double b) {
        final d = (a - b).abs() % 360;
        return d > 180 ? 360 - d : d;
      }

      for (final b in Brightness.values) {
        final hues = [
          for (final c in categoryColors.keys)
            HSLColor.fromColor(categoryColorFor(c, b)),
        ];
        // Saturated categories must not share a hue neighbourhood;
        // slate/brown are intentionally desaturated neutrals (business
        // brown shares orange's hue family but reads as tan, not orange).
        final saturated = hues.where((h) => h.saturation > 0.55).toList();
        for (var i = 0; i < saturated.length; i++) {
          for (var j = i + 1; j < saturated.length; j++) {
            expect(
              hueDist(saturated[i].hue, saturated[j].hue),
              greaterThan(12),
              reason:
                  '$b hues ${saturated[i].hue} vs ${saturated[j].hue} too close',
            );
          }
        }
      }
    });
  });

  group('per-tool pictograms', () {
    test('every tool resolves to a pictogram', () {
      expect(catalogue.length, 552);
      for (final t in catalogue) {
        expect(t.pictogram, isNotNull, reason: t.id);
      }
    });

    test('no generic pictogram remains', () {
      final generic = {
        Icons.swap_horiz,
        Icons.text_fields,
        Icons.burst_mode,
        Icons.code,
        Icons.pin,
        Icons.info,
        Icons.search,
      };
      for (final t in catalogue) {
        expect(
          generic.contains(t.pictogram),
          isFalse,
          reason: '${t.id} still generic',
        );
      }
    });

    test('pictograms are specific: bounded reuse, wide coverage', () {
      final counts = <IconData, int>{};
      for (final t in catalogue) {
        counts[t.pictogram] = (counts[t.pictogram] ?? 0) + 1;
      }
      // 444 distinct pictograms for 552 tools at v2.1.0.
      expect(counts.length, greaterThanOrEqualTo(430));
      // The only 4x reuse is call_split for four literal splitters.
      expect(
        counts.values.reduce((a, b) => a > b ? a : b),
        lessThanOrEqualTo(4),
      );
    });

    test('overrides only target real tools', () {
      final ids = catalogue.map((t) => t.id).toSet();
      for (final id in toolPictogramOverrides.keys) {
        expect(ids.contains(id), isTrue, reason: id);
      }
      expect(toolPictogramOverrides.length, greaterThanOrEqualTo(200));
    });
  });
}
