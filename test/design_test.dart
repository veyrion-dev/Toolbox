import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:toolbox/cat_design.dart';
import 'package:toolbox/tools_design.dart';

void main() {
  group('catalogue', () {
    test('exactly 58 tools, unique ids, bilingual, mapped categories', () {
      expect(catDesign.length, 58);
      expect(catDesign.map((t) => t.id).toSet().length, 58);
      for (final t in catDesign) {
        expect(t.nameEn, isNotEmpty, reason: t.id);
        expect(t.nameAr, isNotEmpty, reason: t.id);
        expect(t.descEn, isNotEmpty, reason: t.id);
        expect(t.descAr, isNotEmpty, reason: t.id);
        expect(t.keywords, isNotEmpty, reason: t.id);
        expect(
          ['design', 'developer', 'social', 'text'],
          contains(t.category),
          reason: t.id,
        );
      }
    });

    test('spot-check ids from spec', () {
      final ids = catDesign.map((t) => t.id).toSet();
      for (final id in [
        'aspect-ratio-calculator',
        'palette-generator',
        'svg-viewer',
        'contrast-checker',
        'open-graph-image-1200-630',
        'thread-splitter',
        'youtube-banner-2560-1440',
        'fancy-text-generator',
        'upside-down-text',
      ]) {
        expect(ids, contains(id));
      }
    });
  });

  group('colour', () {
    test('harmonies include complementary/triadic/scale', () {
      final h = DesignLogic.harmonies((255, 0, 0));
      expect(h['Complementary']!.length, 2);
      // Complement of red is cyan-ish.
      final comp = h['Complementary']![1];
      expect(comp.$1, lessThan(60));
      expect(comp.$2, greaterThan(180));
      expect(h['Triadic']!.length, 3);
      expect(h['Scale 50–950']!.length, 11);
      expect(h['Analogous']!.length, 5);
    });

    test('contrast black/white = 21, same colour = 1', () {
      expect(
        DesignLogic.contrastRatio((0, 0, 0), (255, 255, 255)),
        closeTo(21, 0.01),
      );
      expect(DesignLogic.contrastRatio((10, 132, 255), (10, 132, 255)), 1);
    });

    test('colour blindness simulation changes red for protanopia', () {
      final sim = DesignLogic.simulateColorBlind((255, 0, 0), 'protanopia');
      expect(sim, isNot((255, 0, 0)));
      final grey = DesignLogic.simulateColorBlind((255, 0, 0), 'achromatopsia');
      expect(grey.$1, grey.$2);
      expect(grey.$2, grey.$3);
    });

    test('extract palette from a two-colour image', () {
      final image = img.Image(width: 40, height: 40, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(255, 0, 0, 255));
      img.fillRect(
        image,
        x1: 20,
        y1: 0,
        x2: 39,
        y2: 39,
        color: img.ColorRgba8(0, 0, 255, 255),
      );
      final pal = DesignLogic.extractPalette(img.encodePng(image));
      expect(pal.length, greaterThanOrEqualTo(2));
      expect(pal.any((c) => c.$1 > 200 && c.$3 < 80), isTrue);
      expect(pal.any((c) => c.$3 > 200 && c.$1 < 80), isTrue);
    });

    test('parseColor hex shorthand, rgb, hsl, names', () {
      expect(DesignLogic.parseColor('#f00'), (255, 0, 0));
      expect(DesignLogic.parseColor('rgb(10, 132, 255)'), (10, 132, 255));
      expect(DesignLogic.parseColor('hsl(0, 100%, 50%)'), (255, 0, 0));
      expect(DesignLogic.parseColor('teal'), (0, 128, 128));
    });
  });

  group('css / geometry', () {
    test('clamp interpolates endpoints', () {
      final css = DesignLogic.clampCss(16, 32, 360, 1440);
      expect(css, startsWith('clamp(1rem,'));
      expect(css, contains('2rem)'));
      expect(css, contains('vw'));
    });

    test('format + minify css round trip-ish', () {
      const css = '.a{color:#ffffff;margin:0px}/* hi */.b{padding:4px;}';
      final pretty = DesignLogic.formatCss(css);
      expect(pretty, contains('.a {'));
      expect(pretty, contains('color:#ffffff;'));
      final min = DesignLogic.minifyCss(css);
      expect(min, '.a{color:#fff;margin:0}.b{padding:4px}');
    });

    test('type scale, grid snap, ratio', () {
      final scale = DesignLogic.typeScale(16, 1.25);
      expect(scale.firstWhere((s) => s.$1 == 'base').$2, 16);
      expect(scale.firstWhere((s) => s.$1 == 'lg').$2, 20);
      expect(DesignLogic.snapToGrid(13, 8), 16);
      expect(DesignLogic.snapToGrid(11, 8), 8);
      expect(DesignLogic.reducedRatio(1920, 1080), (16, 9));
      expect(DesignLogic.nearestRatioName(1920, 1080), '16:9');
    });

    test('parseDeclarations from rule block', () {
      final d = DesignLogic.parseDeclarations(
        '.x { background: #fff; padding: 24px; }',
      );
      expect(d['background'], '#fff');
      expect(DesignLogic.cssPx(d['padding']), 24);
      expect(DesignLogic.cssPx('1.5rem'), 24);
    });
  });

  group('urls', () {
    test('cleanUrl strips tracking, keeps real params', () {
      final out = DesignLogic.cleanUrl(
        'https://example.com/p?id=42&utm_source=x&fbclid=abc&gclid=y',
      );
      expect(out, 'https://example.com/p?id=42');
      final kept = DesignLogic.cleanUrl(
        'https://example.com/p?utm_source=x&fbclid=abc',
        keepUtm: true,
      );
      expect(kept, contains('utm_source=x'));
      expect(kept, isNot(contains('fbclid')));
    });

    test('buildUtm normalises values', () {
      final out = DesignLogic.buildUtm(
        'example.com/landing',
        source: 'Instagram',
        medium: 'Social',
        campaign: 'Spring Launch',
      );
      expect(out, startsWith('https://example.com/landing?'));
      expect(out, contains('utm_source=instagram'));
      expect(out, contains('utm_campaign=spring_launch'));
    });
  });

  group('social text', () {
    test('hashtag formatting + generation', () {
      expect(DesignLogic.formatHashtag('golden hour'), '#GoldenHour');
      expect(DesignLogic.formatHashtags('#Travel, golden hour #travel'), [
        '#Travel',
        '#GoldenHour',
      ]);
      final gen = DesignLogic.generateHashtags('travel photography');
      expect(gen, contains('#Travel'));
      expect(gen, contains('#TravelPhotography'));
      expect(gen.length, lessThanOrEqualTo(30));
    });

    test('extract hashtags/mentions dedupe', () {
      expect(DesignLogic.extractHashtags('#a #B #a text'), ['#a', '#B']);
      expect(DesignLogic.extractMentions('hi @alex and @sara.dev @alex'), [
        '@alex',
        '@sara.dev',
      ]);
      // Emails are not mentions.
      expect(DesignLogic.extractMentions('mail me at a@b.com'), isEmpty);
    });

    test('thread splitter respects limit incl numbering', () {
      final text = List.filled(
        30,
        'This is a sentence about shipping tools.',
      ).join(' ');
      final posts = DesignLogic.splitThread(text, 280);
      expect(posts.length, greaterThan(2));
      for (final p in posts) {
        expect(p.length, lessThanOrEqualTo(280));
      }
      expect(posts.first, endsWith('1/${posts.length}'));
      final plain = DesignLogic.splitThread('short text', 280);
      expect(plain, ['short text']);
    });

    test('caption moves hashtags and protects blank lines', () {
      final out = DesignLogic.captionFormat('Hello #world\n\nBye #now');
      expect(out, startsWith('Hello'));
      expect(out, contains('\u2800'));
      expect(out.trim(), endsWith('#world #now'));
    });

    test('line break modes', () {
      expect(
        DesignLogic.lineBreakFormat('a\n\n\nb', 'preserve'),
        'a\n\u2800\nb',
      );
      expect(DesignLogic.lineBreakFormat('a\n\nb', 'single'), 'a\nb');
      expect(DesignLogic.lineBreakFormat('a\nb', 'double'), 'a\n\nb');
    });

    test('bio + username ideas', () {
      expect(
        DesignLogic.bioIdeas(
          'Alex',
          'Photographer',
          'portraits, travel',
        ).length,
        5,
      );
      final users = DesignLogic.usernameIdeas('Alex Doe', 'photo');
      expect(users, contains('alexdoe.photo'));
      expect(users.every((u) => u.length <= 30), isTrue);
    });

    test('lorem paragraphs + arabic', () {
      final out = DesignLogic.lorem(paragraphs: 2, sentences: 2);
      expect(out.split('\n\n').length, 2);
      expect(out, endsWith('.'));
      expect(
        DesignLogic.lorem(arabic: true),
        contains(RegExp(r'[\u0600-\u06FF]')),
      );
    });
  });

  group('unicode styles', () {
    test('at least 30 fancy styles, all transform', () {
      expect(unicodeStyles.length, greaterThanOrEqualTo(30));
      for (final e in unicodeStyles.entries) {
        expect(e.value('Hello 123'), isNot('Hello 123'), reason: e.key);
      }
    });

    test('specific styles', () {
      expect(unicodeStyles['Bold']!('Ab1'), '𝐀𝐛𝟏');
      expect(unicodeStyles['Italic']!('h'), 'ℎ');
      expect(unicodeStyles['Circled']!('A1'), 'Ⓐ①');
      expect(unicodeStyles['Small Caps']!('Hello'), 'ʜᴇʟʟᴏ');
      expect(unicodeStyles['Upside Down']!('hello'), 'oʅʅǝɥ');
      expect(unicodeStyles['Strikethrough']!('ab'), 'a\u0336b\u0336');
    });
  });

  group('svg', () {
    const svg =
        '<?xml version="1.0"?><!-- c -->'
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
        '<metadata>junk</metadata>'
        '<rect x="10.123456" y="10" width="80" height="80" fill="#FF0000"/>'
        '<script>alert(1)</script></svg>';

    test('inspect counts elements and flags script', () {
      final info = DesignLogic.inspectSvg(svg);
      expect(info['isSvg'], isTrue);
      expect(info['viewBox'], '0 0 100 100');
      expect((info['safety'] as List), contains('script element'));
      expect((info['elements'] as Map)['rect'], 1);
    });

    test('optimize strips metadata/comments and rounds', () {
      final out = DesignLogic.optimizeSvg(svg);
      expect(out, isNot(contains('metadata')));
      expect(out, isNot(contains('<?xml')));
      expect(out, contains('10.12'));
      expect(out.length, lessThan(svg.length));
    });

    test('build shape + parse round trip', () {
      final built = DesignLogic.buildSvgShape(
        'star',
        (255, 159, 10),
        (0, 0, 0),
        8,
        'Hi',
      );
      expect(built, contains('<polygon'));
      expect(built, contains('<text'));
      final shapes = parseSvgShapes(built);
      expect(shapes.map((s) => s.tag), containsAll(['polygon', 'text']));
      expect(svgViewBox(built), (0.0, 0.0, 512.0, 512.0));
    });

    test('png to svg trace + embed', () {
      final image = img.Image(width: 20, height: 10, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(0, 128, 255, 255));
      final bytes = img.encodePng(image);
      final traced = DesignLogic.pngToSvg(bytes, cellsWide: 20);
      expect(traced, contains('<rect'));
      expect(traced, contains('viewBox="0 0 20 10"'));
      final embedded = DesignLogic.pngToSvg(bytes, embed: true);
      expect(embedded, contains('data:image/png;base64,'));
    });

    test('svg to png renders exact width', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final png = await renderSvgPng(
        '<svg viewBox="0 0 100 50"><rect width="100" height="50" fill="#FF0000"/></svg>',
        200,
      );
      final decoded = img.decodeImage(png)!;
      expect(decoded.width, 200);
      expect(decoded.height, 100);
      final p = decoded.getPixel(100, 50);
      expect(p.r.toInt(), greaterThan(200));
    });
  });

  group('social rendering', () {
    test('template renders exact size incl odd height', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final png = await renderSocialPng(
        width: 300,
        height: 157, // odd, like 1200x627 scaled
        title: 'Hello',
        subtitle: 'World',
        colorA: (10, 132, 255),
        colorB: (48, 209, 88),
        textColor: (255, 255, 255),
      );
      final decoded = img.decodeImage(png)!;
      expect(decoded.width, 300);
      expect(decoded.height, 157);
    });

    test('social resizer fill and fit exact sizes', () {
      final image = img.Image(width: 80, height: 40, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(255, 0, 0, 255));
      final bytes = img.encodePng(image);
      final filled = img.decodeImage(
        resizeSocialImage(bytes, 108, 108, fill: true),
      )!;
      expect((filled.width, filled.height), (108, 108));
      final fitted = img.decodeImage(
        resizeSocialImage(bytes, 108, 108, fill: false, bg: (255, 255, 255)),
      )!;
      expect((fitted.width, fitted.height), (108, 108));
      // Corner is pad colour in fit mode.
      final corner = fitted.getPixel(2, 2);
      expect(corner.r.toInt(), greaterThan(240));
      expect(resizeSocialImage(Uint8List(0), 10, 10, fill: true), isEmpty);
    });

    test('code highlighter classifies tokens', () {
      final spans = highlightLine('final x = "hi"; // note', dark: true);
      final joined = spans.map((s) => s.$1).join();
      expect(joined, 'final x = "hi"; // note');
      expect(spans.length, greaterThan(3));
      expect(utf8.encode(joined).length, greaterThan(0));
    });
  });
}
