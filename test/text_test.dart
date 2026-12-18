import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:toolbox/cat_text.dart';
import 'package:toolbox/tools_text.dart';

void main() {
  group('catalogue', () {
    test('exactly 48 tools with unique ids matching the spec', () {
      expect(catText.length, 48);
      final ids = catText.map((t) => t.id).toList();
      expect(ids.toSet().length, 48);
      expect(ids, [
        'camelcase',
        'constant-case',
        'dot-case',
        'kebab-case',
        'lowercase',
        'pascalcase',
        'path-case',
        'sentence-case',
        'slug-generator',
        'snake-case',
        'title-case',
        'unicode-character-inspector',
        'uppercase',
        'whitespace-visualizer',
        'case-converter',
        'character-counter',
        'duplicate-word-finder',
        'extract-emails',
        'extract-numbers',
        'extract-phone-numbers',
        'extract-urls',
        'fancy-text-to-plain-text',
        'find-and-replace',
        'html-to-markdown',
        'line-counter',
        'line-numbers',
        'markdown-diff',
        'markdown-formatter',
        'markdown-link-extractor',
        'markdown-preview',
        'markdown-to-html',
        'markdown-toc-generator',
        'paragraph-counter',
        'reading-time',
        'remove-duplicate-lines',
        'remove-empty-lines',
        'remove-extra-spaces',
        'repeated-phrase-finder',
        'reverse-lines',
        'sentence-counter',
        'shuffle-lines',
        'smart-quotes-to-straight',
        'sort-lines',
        'strip-html-tags',
        'text-analyzer',
        'text-cleaner',
        'text-diff',
        'trim-whitespace',
      ]);
    });

    test('categories mapped: Developer+Text -> developer, Text -> text', () {
      expect(catText.where((t) => t.category == 'developer').length, 14);
      expect(catText.where((t) => t.category == 'text').length, 34);
      for (final t in catText) {
        expect(t.nameEn, isNotEmpty);
        expect(t.nameAr, isNotEmpty);
        expect(t.descEn, isNotEmpty);
        expect(t.descAr, isNotEmpty);
        expect(t.keywords, isNotEmpty);
      }
    });

    test('every tool dispatches and produces output for a sample', () {
      for (final t in catText) {
        final r = runTextTool(
          t.id,
          '# Title\nHello world 42. The quick brown fox. The quick brown fox. '
          'Contact a@b.com, +20 108 025 6019 or [site](https://x.io)\nsecond line\nsecond line',
          second: 'Hello world. Changed line',
          find: 'world',
          replace: 'there',
          password: 'pw',
          mode: t.id == 'text-cleaner' ? 'clean' : '',
        );
        expect(r.error, isNull, reason: t.id);
        expect(r.output, isNotEmpty, reason: t.id);
      }
    });
  });

  group('case conversion', () {
    test('word splitting handles camel, acronyms, separators', () {
      expect(TextX.splitWords('parseXMLDocument'), [
        'parse',
        'XML',
        'Document',
      ]);
      expect(TextX.splitWords('hello_world-foo bar'), [
        'hello',
        'world',
        'foo',
        'bar',
      ]);
      expect(TextX.splitWords("don't stop"), ['dont', 'stop']);
    });

    test('all case styles', () {
      const s = 'hello beautiful world';
      expect(TextX.camelCase(s), 'helloBeautifulWorld');
      expect(TextX.pascalCase(s), 'HelloBeautifulWorld');
      expect(TextX.snakeCase(s), 'hello_beautiful_world');
      expect(TextX.constantCase(s), 'HELLO_BEAUTIFUL_WORLD');
      expect(TextX.kebabCase(s), 'hello-beautiful-world');
      expect(TextX.dotCase(s), 'hello.beautiful.world');
      expect(TextX.pathCase(s), 'hello/beautiful/world');
      expect(TextX.camelCase('parse XML file'), 'parseXmlFile');
      expect(TextX.lowerCase('AbC'), 'abc');
      expect(TextX.upperCase('AbC'), 'ABC');
    });

    test('sentence case capitalises after terminators, fixes I', () {
      expect(
        TextX.sentenceCase('hello WORLD. i am HERE! are YOU ok?'),
        'Hello world. I am here! Are you ok?',
      );
    });

    test('title case keeps minor words and acronyms', () {
      expect(TextX.titleCase('the lord of the rings'), 'The Lord of the Rings');
      expect(
        TextX.titleCase('using the NASA API today'),
        'Using the NASA API Today',
      );
      expect(
        TextX.titleCase('a tale of two cities: a story'),
        'A Tale of Two Cities: A Story',
      );
    });

    test('slugify: punctuation, diacritics, Arabic, max length', () {
      expect(TextX.slugify('Hello, World! 2026'), 'hello-world-2026');
      expect(TextX.slugify('Café déjà vu — naïve'), 'cafe-deja-vu-naive');
      expect(TextX.slugify('أفضل أدوات نصية'), 'afdl-adwat-nsya');
      expect(TextX.slugify('one two three four', maxLength: 10), 'one-two');
      expect(TextX.slugify('!!!'), '');
      expect(TextX.slugify('Rock & Roll'), 'rock-and-roll');
    });
  });

  group('fancy text', () {
    test('styles generate and round-trip to plain', () {
      final styles = TextX.fancyStyles('Hello 42');
      expect(
        styles.keys,
        containsAll(['Bold', 'Script', 'Circled', 'Fullwidth']),
      );
      for (final entry in styles.entries) {
        final plain = TextX.fancyToPlain(entry.value);
        if (entry.key == 'Small caps' || entry.key == 'Superscript') {
          expect(plain.toLowerCase(), contains('hello'), reason: entry.key);
        } else {
          expect(plain, 'Hello 42', reason: entry.key);
        }
      }
    });

    test('letterlike exceptions decode', () {
      expect(TextX.fancyToPlain('ℂℍℕℙℚℝℤ ℎ ℯ'), 'CHNPQRZ h e');
      expect(TextX.fancyToPlain('Ⓐⓑ①②'), 'Ab12');
      expect(TextX.fancyToPlain('🇪🇬'), 'EG');
    });

    test('zalgo and zero-width stripped, accents folded', () {
      expect(TextX.fancyToPlain('h\u0301e\u0302l\u0303lo\u200B'), 'hello');
      expect(TextX.fancyToPlain('café\u00A0menu'), 'cafe menu');
    });
  });

  group('counting and analysis', () {
    test('graphemes: emoji ZWJ, flags, combining marks', () {
      expect(TextX.graphemes('hello'), 5);
      expect(TextX.graphemes('e\u0301'), 1);
      expect(TextX.graphemes('🇪🇬'), 1);
      expect(TextX.graphemes('👨‍👩‍👧'), 1);
      expect(TextX.graphemes('a😀b'), 3);
    });

    test('character report numbers', () {
      final r = TextX.characterReport('Hello world!');
      expect(r, contains('Code points: 12'));
      expect(r, contains('Without spaces: 11'));
      expect(r, contains('Words: 2'));
      expect(r, contains('Longest word: world'));
    });

    test('line / paragraph / sentence reports', () {
      expect(TextX.lineReport('a\n\nbb\na'), contains('Total lines: 4'));
      expect(TextX.lineReport('a\n\nbb\na'), contains('Duplicate lines: 1'));
      expect(
        TextX.paragraphReport('One two.\n\nThree four five.'),
        contains('Paragraphs: 2'),
      );
      final s = TextX.sentenceReport('Short one. Another short one!');
      expect(s, contains('Sentences: 2'));
      expect(s, contains('Flesch'));
    });

    test('readability: simple text scores easier than dense text', () {
      final easy = TextX.readability('The cat sat. The dog ran. We had fun.');
      final hard = TextX.readability(
        'The epistemological ramifications of institutional '
        'characterization necessitate comprehensive interdisciplinary '
        'investigation and methodological reconsideration.',
      );
      expect(easy.flesch, greaterThan(hard.flesch));
      expect(TextX.syllables('hello'), 2);
      expect(TextX.syllables('beautiful'), 3);
    });

    test('word frequency excludes stop words, deterministic ties', () {
      final f = TextX.wordFrequency('the cat and the dog and the cat');
      expect(f.first.key, 'cat');
      expect(f.first.value, 2);
      expect(f.map((e) => e.key), isNot(contains('the')));
    });

    test('sentiment lexicon with negation and Arabic', () {
      expect(
        TextX.sentiment('I love this, it is great and fast').label,
        'Positive',
      );
      expect(TextX.sentiment('terrible, slow and broken').label, 'Negative');
      expect(TextX.sentiment('this is not good').label, 'Negative');
      expect(TextX.sentiment('هذا منتج ممتاز ورائع').label, 'Positive');
      expect(TextX.sentiment('the table is wooden').label, 'Neutral');
    });

    test('analyzer report includes sentiment, frequency, hashtags', () {
      final r = TextX.analyzerReport(
        'Great tool, great results! #toolbox @dev',
      );
      expect(r, contains('Sentiment: Positive'));
      expect(r, contains('great: 2'));
      expect(r, contains('#toolbox'));
      expect(r, contains('@dev'));
    });

    test('reading time scales with wpm', () {
      final text = List.filled(200, 'word').join(' ');
      final r = TextX.readingTimeReport(text, wpm: 200);
      expect(r, contains('Words: 200'));
      expect(r, contains('Average reading (200 wpm): 1m'));
      expect(r, contains('Speaking aloud'));
    });

    test('unicode inspector shows code points and blocks', () {
      final r = TextX.unicodeReport('Aم😀');
      expect(r, contains('U+0041'));
      expect(r, contains('U+0645'));
      expect(r, contains('Arabic'));
      expect(r, contains('UTF-8 [F0 9F 98 80]'));
    });

    test('whitespace visualizer reveals invisibles with counts', () {
      final r = TextX.whitespaceVisualize('a b\tc\u00A0d\u200Be');
      expect(r, contains('a·b⇥c⍽d⟨ZWSP⟩e'));
      expect(r, contains('space: 1'));
      expect(r, contains('tab: 1'));
    });
  });

  group('extractors', () {
    test('emails deduped and lowercased', () {
      expect(TextX.extractEmails('a@x.com, B@y.org; a@x.com; bad@, @no.com'), [
        'a@x.com',
        'b@y.org',
      ]);
    });

    test('urls trimmed of trailing punctuation/brackets', () {
      expect(TextX.extractUrls('see https://a.com/x?q=1, (www.b.org/y). end'), [
        'https://a.com/x?q=1',
        'www.b.org/y',
      ]);
    });

    test('phones filtered by digit count', () {
      final phones = TextX.extractPhones(
        'call +20 108 025 6019 or (555) 123-4567, order 12345, year 2026',
      );
      expect(phones, contains('+20 108 025 6019'));
      expect(phones, contains('(555) 123-4567'));
      expect(phones.length, 2);
    });

    test('numbers with commas, decimals, percent, negatives', () {
      expect(TextX.extractNumbers('pay 1,299.50, off 15%, temp -4.5, n=42'), [
        '1,299.50',
        '15%',
        '-4.5',
        '42',
      ]);
      final r = runTextTool('extract-numbers', '10 and 20 and 30');
      expect(r.note, contains('Σ 60'));
      expect(r.note, contains('avg 20'));
    });

    test('hashtags and mentions', () {
      expect(TextX.extractHashtags('#one #two #one'), ['#one', '#two']);
      expect(TextX.extractMentions('hi @ahmed and @sara.dev'), [
        '@ahmed',
        '@sara.dev',
      ]);
    });

    test('duplicate words incl. consecutive repeats', () {
      final r = TextX.duplicateWordsReport('the the cat and the dog');
      expect(r, contains('Consecutive repeats: 1'));
      expect(r, contains('the: 3×'));
      expect(
        TextX.duplicateWordsReport('all unique words here'),
        contains('No duplicate'),
      );
    });

    test('repeated phrases by n-gram size', () {
      const s = 'the quick brown fox. the quick brown fox runs.';
      expect(TextX.repeatedPhrases(s, n: 3).first.key, 'the quick brown');
      expect(TextX.repeatedPhrases(s, n: 3).first.value, 2);
      expect(TextX.repeatedPhrases('a b c d e', n: 2), isEmpty);
    });
  });

  group('line tools', () {
    test('sort modes', () {
      expect(TextX.sortLines('banana\nApple\ncherry'), 'Apple\nbanana\ncherry');
      expect(TextX.sortLines('a\nc\nb', mode: 'za'), 'c\nb\na');
      expect(
        TextX.sortLines('file10\nfile2\nfile1', mode: 'natural'),
        'file1\nfile2\nfile10',
      );
      expect(TextX.sortLines('ccc\na\nbb', mode: 'length'), 'a\nbb\nccc');
      expect(
        TextX.sortLines('item 30\nitem 5\nitem 100', mode: 'numeric'),
        'item 5\nitem 30\nitem 100',
      );
      expect(TextX.sortLines('b\na\nb', unique: true), 'a\nb');
    });

    test('dedupe / empty / spaces / trim', () {
      expect(TextX.removeDuplicateLines('a\nb\na\nc\nb'), 'a\nb\nc');
      expect(
        TextX.removeDuplicateLines('Apple\napple', caseInsensitive: true),
        'Apple',
      );
      expect(TextX.removeEmptyLines('a\n\n  \nb'), 'a\nb');
      expect(TextX.removeExtraSpaces('a    b\t c\n\n\n\nd'), 'a b c\n\nd');
      expect(TextX.trimWhitespace('  a  \n  b '), 'a\nb');
      expect(TextX.trimWhitespace('  a  ', mode: 'leading'), 'a  ');
    });

    test('reverse and shuffle', () {
      expect(TextX.reverseLines('a\nb\nc'), 'c\nb\na');
      expect(TextX.reverseLines('abc\nde', mode: 'chars'), 'cba\ned');
      expect(TextX.reverseLines('abc\nde', mode: 'both'), 'ed\ncba');
      const input = 'a\nb\nc\nd\ne';
      final shuffled = TextX.shuffleLines(input, seed: 7);
      expect(shuffled.split('\n')..sort(), ['a', 'b', 'c', 'd', 'e']);
      expect(TextX.shuffleLines(input, seed: 7), shuffled); // deterministic
    });

    test('line numbers add/remove round-trip', () {
      final numbered = TextX.addLineNumbers('a\nb\nc', start: 5);
      expect(numbered, '5. a\n6. b\n7. c');
      expect(TextX.removeLineNumbers(numbered), 'a\nb\nc');
      expect(
        TextX.removeLineNumbers('1) one\n[2] two\n#3 three'),
        'one\ntwo\nthree',
      );
      expect(TextX.addLineNumbers('a\n\nb', skipEmpty: true), '1. a\n\n2. b');
    });

    test('smart quotes both ways', () {
      expect(
        TextX.smartToStraight('“Hi,” she said. ‘It’s…’ — ok'),
        '"Hi," she said. \'It\'s...\' -- ok',
      );
      expect(TextX.straightToSmart('"Hi," she said.'), '“Hi,” she said.');
    });
  });

  group('find/replace, cleaner, redactor', () {
    test('plain, whole-word, case options', () {
      expect(
        TextX.findReplace('cat Cat', find: 'cat', replace: 'dog').output,
        'dog Cat',
      );
      expect(
        TextX.findReplace(
          'cat cats',
          find: 'cat',
          replace: 'dog',
          wholeWord: true,
        ).output,
        'dog cats',
      );
      expect(
        TextX.findReplace(
          'Cat cat',
          find: 'cat',
          replace: 'dog',
          caseSensitive: false,
        ).note,
        contains('2'),
      );
    });

    test('regex with capture groups and invalid pattern', () {
      final r = TextX.findReplace(
        '2026-12-18',
        find: r'(\d{4})-(\d{2})-(\d{2})',
        replace: r'$3/$2/$1',
        regex: true,
      );
      expect(r.output, '18/12/2026');
      final bad = TextX.findReplace('x', find: '(', replace: '', regex: true);
      expect(bad.error, isNotNull);
    });

    test('redactor masks email, phone, card', () {
      final r = TextX.redact(
        'mail ahmed@example.com, call +20 108 025 6019, card 4242 4242 4242 4242',
      );
      expect(r, contains('a***@example.com'));
      expect(r, contains('•••• •••• •••• 4242'));
      expect(r, isNot(contains('108 025')));
    });

    test('cleaner pipeline', () {
      final r = TextX.cleanText(
        '  Hello   “world”  \n\n  Hello   “world”  ',
        removeEmpty: true,
        dedupe: true,
        straightQuotes: true,
      );
      expect(r, 'Hello "world"');
      final html = TextX.cleanText('<p>Hi</p>', stripHtml: true);
      expect(html, 'Hi');
    });

    test('strip HTML tags + entities, script removed', () {
      expect(
        TextX.stripHtmlTags(
          '<div><h1>Head</h1><p>A &amp; B &#8212; C</p>'
          '<ul><li>One</li><li>Two</li></ul><script>alert(1)</script></div>',
        ),
        'Head\nA & B — C\n• One\n• Two',
      );
    });
  });

  group('diff', () {
    test('line diff marks additions/removals', () {
      final r = TextX.diff('a\nb\nc', 'a\nx\nc\nd');
      expect(r.output, contains('- b'));
      expect(r.output, contains('+ x'));
      expect(r.output, contains('+ d'));
      expect(r.output, contains('  a'));
      expect(r.note, contains('+2'));
    });

    test('word and char diff inline markers', () {
      final w = TextX.diff('the quick fox', 'the slow fox', mode: 'words');
      expect(w.output, contains('[-quick-]'));
      expect(w.output, contains('{+slow+}'));
      final c = TextX.diff('abc', 'adc', mode: 'chars');
      expect(c.output, contains('[-b-]'));
      expect(c.output, contains('{+d+}'));
    });

    test('identical texts and ignore-case', () {
      final r = TextX.diff('Hello', 'hello', ignoreCase: true);
      expect(r.note, contains('−0'));
    });
  });

  group('markdown', () {
    test('md to html: headings, emphasis, links, lists, tables, code', () {
      final html = TextX.markdownToHtml(
        '# Title **Bold**\n\nPara with [link](https://x.io) and `code`.\n\n'
        '- one\n- [x] done\n\n| A | B |\n|---|---:|\n| 1 | 2 |\n\n'
        '```dart\nvoid main() {}\n```',
      );
      expect(
        html,
        contains('<h1 id="title-bold">Title <strong>Bold</strong></h1>'),
      );
      expect(html, contains('<a href="https://x.io">link</a>'));
      expect(html, contains('<code>code</code>'));
      expect(html, contains('<li>one</li>'));
      expect(html, contains('type="checkbox" disabled checked'));
      expect(html, contains('<th>A</th>'));
      expect(html, contains('text-align:right'));
      expect(html, contains('language-dart'));
    });

    test('md to html sanitizes raw html and unsafe links', () {
      final html = TextX.markdownToHtml(
        '<script>alert(1)</script>\n\n[click](javascript:alert(1))',
      );
      expect(html, isNot(contains('<script>')));
      expect(html, isNot(contains('javascript:')));
      expect(html, contains('click'));
    });

    test('html to markdown: structure, links, lists, table', () {
      final md = TextX.htmlToMarkdown(
        '<h1>Title</h1><p>Hello <strong>bold</strong> '
        '<a href="https://x.io">link</a></p>'
        '<ul><li>One</li><li>Two</li></ul>'
        '<ol><li>First</li><li>Second</li></ol>'
        '<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>',
      );
      expect(md, contains('# Title'));
      expect(md, contains('**bold**'));
      expect(md, contains('[link](https://x.io)'));
      expect(md, contains('- One'));
      expect(md, contains('1. First'));
      expect(md, contains('2. Second'));
      expect(md, contains('| A | B |'));
      expect(md, contains('| 1 | 2 |'));
    });

    test('formatter normalizes headings, lists, tables', () {
      final out = TextX.formatMarkdown(
        '#Title\n\ntext   \n\n* a\n+ b\n\n3. x\n7. y\n\n'
        '| Name | Age |\n|---|---|\n| Ahmed | 21 |',
      );
      expect(out, contains('# Title'));
      expect(out, contains('- a'));
      expect(out, contains('- b'));
      expect(out, contains('1. x'));
      expect(out, contains('2. y'));
      expect(out, contains('| Name  | Age |'));
      expect(out.endsWith('\n'), isTrue);
    });

    test('csv to markdown table escapes pipes', () {
      final t = TextX.csvToMarkdownTable('name,note\nAhmed,"a|b"\nSara,ok');
      expect(t, contains('| name  | note |'));
      expect(t, contains(r'a\|b'));
      expect(TextX.csvToMarkdownTable('a\tb\n1\t2'), contains('| a   | b   |'));
    });

    test('toc with GitHub anchors and duplicate headings', () {
      final toc = TextX.markdownToc(
        '# Guide\n## Getting Started\n### Install\n## Getting Started\n## Tips & Tricks!',
      );
      expect(toc, contains('- [Guide](#guide)'));
      expect(toc, contains('  - [Getting Started](#getting-started)'));
      expect(toc, contains('- [Getting Started](#getting-started-1)'));
      expect(toc, contains('[Tips & Tricks!](#tips--tricks)'));
      final shallow = TextX.markdownToc('# A\n## B\n### C', maxDepth: 2);
      expect(shallow, isNot(contains('C]')));
    });

    test(
      'link extractor: inline, image, reference, autolink, code ignored',
      () {
        final links = TextX.markdownLinks(
          '[a](https://a.io) ![img](i.png) [ref][r] <https://auto.io>\n'
          '`[fake](https://fake.io)`\n\n[r]: https://ref.io',
        );
        final urls = links.map((l) => l.url).toList();
        expect(
          urls,
          containsAll([
            'https://a.io',
            'i.png',
            'https://ref.io',
            'https://auto.io',
          ]),
        );
        expect(urls, isNot(contains('https://fake.io')));
        expect(links.where((l) => l.type == 'image').length, 1);
      },
    );

    test('markdown to plain and markdown diff summary', () {
      expect(
        TextX.markdownToPlain('# Hi\n\n- **bold** [link](https://x.io)'),
        contains('• bold link (https://x.io)'),
      );
      final d = TextX.markdownDiff(
        '# A\n\n[old](https://old.io)',
        '# A\n\n## B\n\n[new](https://new.io)',
      );
      expect(d.output, contains('Headings added: B'));
      expect(d.output, contains('Links added: 1'));
    });
  });

  group('crypto and lorem', () {
    test('AES-GCM round-trip, wrong password fails, tamper fails', () {
      final enc = TextX.encryptText(
        'secret message مرحبا',
        'correct horse',
        salt: Uint8List.fromList(List.filled(16, 1)),
        iv: Uint8List.fromList(List.filled(12, 2)),
        iterations: 1000,
      );
      expect(enc, startsWith('TBX1:'));
      expect(
        TextX.decryptText(enc, 'correct horse', iterations: 1000),
        'secret message مرحبا',
      );
      expect(
        () => TextX.decryptText(enc, 'wrong', iterations: 1000),
        throwsA(anything),
      );
      final raw = base64.decode(enc.substring(5));
      raw[raw.length - 1] ^= 0xFF;
      expect(
        () => TextX.decryptText(
          'TBX1:${base64.encode(raw)}',
          'correct horse',
          iterations: 1000,
        ),
        throwsA(anything),
      );
      expect(
        () => TextX.decryptText('not encrypted', 'pw', iterations: 1000),
        throwsFormatException,
      );
    });

    test('dispatch encrypt/decrypt via text-cleaner modes', () {
      final enc = runTextTool(
        'text-cleaner',
        'hello',
        mode: 'encrypt',
        password: 'pw12345',
      );
      expect(enc.error, isNull);
      final dec = runTextTool(
        'text-cleaner',
        enc.output,
        mode: 'decrypt',
        password: 'pw12345',
      );
      expect(dec.output, 'hello');
      final bad = runTextTool(
        'text-cleaner',
        enc.output,
        mode: 'decrypt',
        password: 'nope',
      );
      expect(bad.error, isNotNull);
    });

    test('lorem paragraphs are deterministic with a seed', () {
      final a = TextX.lorem(paragraphs: 2, seed: 42);
      expect(a, TextX.lorem(paragraphs: 2, seed: 42));
      expect(a.split('\n\n').length, 2);
      expect(a, contains('.'));
    });
  });
}
