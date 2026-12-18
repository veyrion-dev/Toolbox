import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:toolbox/cat_dev.dart';
import 'package:toolbox/tools_dev.dart';

void main() {
  group('catalogue', () {
    test('exactly 64 unique developer tools', () {
      expect(catDev.length, 64);
      expect(catDev.map((t) => t.id).toSet().length, 64);
      expect(catDev.every((t) => t.category == 'developer'), isTrue);
      expect(
        catDev.every(
          (t) =>
              t.nameEn.isNotEmpty &&
              t.nameAr.isNotEmpty &&
              t.descEn.isNotEmpty &&
              t.descAr.isNotEmpty &&
              t.keywords.isNotEmpty,
        ),
        isTrue,
      );
    });
  });

  group('encodings', () {
    test('base32 RFC4648 vectors', () {
      expect(DevLogic.base32Encode(utf8.encode('')), '');
      expect(DevLogic.base32Encode(utf8.encode('f')), 'MY======');
      expect(DevLogic.base32Encode(utf8.encode('fo')), 'MZXQ====');
      expect(DevLogic.base32Encode(utf8.encode('foo')), 'MZXW6===');
      expect(DevLogic.base32Encode(utf8.encode('foob')), 'MZXW6YQ=');
      expect(DevLogic.base32Encode(utf8.encode('fooba')), 'MZXW6YTB');
      expect(DevLogic.base32Encode(utf8.encode('foobar')), 'MZXW6YTBOI======');
      expect(utf8.decode(DevLogic.base32Decode('MZXW6YTBOI======')), 'foobar');
      expect(() => DevLogic.base32Decode('MZXW6!'), throwsFormatException);
    });
    test('base64 roundtrip incl unicode and data uri', () {
      expect(DevLogic.base64EncodeText('Hello'), 'SGVsbG8=');
      expect(
        DevLogic.base64DecodeText('SGVsbG8sIFdvcmxkIQ=='),
        'Hello, World!',
      );
      expect(
        DevLogic.base64DecodeText(DevLogic.base64EncodeText('مرحبا 😀')),
        'مرحبا 😀',
      );
      expect(
        DevLogic.base64DecodeText('data:text/plain;base64,SGVsbG8='),
        'Hello',
      );
    });
    test('hex', () {
      expect(DevLogic.hexEncode('Hello'), '48656c6c6f');
      expect(DevLogic.hexEncode('Hi', sep: ' ', upper: true), '48 69');
      expect(DevLogic.hexDecode('48 65 6c 6c 6f'), 'Hello');
      expect(DevLogic.hexDecode('0x4869'), 'Hi');
      expect(() => DevLogic.hexDecode('xyz'), throwsFormatException);
    });
    test('html entities', () {
      expect(
        DevLogic.htmlEncode('<p a="b">A & B</p>'),
        '&lt;p a=&quot;b&quot;&gt;A &amp; B&lt;/p&gt;',
      );
      expect(
        DevLogic.htmlDecode('&lt;p&gt;&copy; &#169; &#xA9; &eacute;'),
        '<p>© © © é',
      );
      expect(DevLogic.htmlEncode('©', nonAscii: true), '&#169;');
    });
    test('rot13 and caesar', () {
      expect(DevLogic.rot13('Hello, World!'), 'Uryyb, Jbeyq!');
      expect(DevLogic.rot13(DevLogic.rot13('Secret 123')), 'Secret 123');
      expect(DevLogic.rot('abc XYZ', 1), 'bcd YZA');
      expect(DevLogic.rot('bcd', -1), 'abc');
    });
    test('morse', () {
      expect(DevLogic.textToMorse('SOS'), '... --- ...');
      expect(DevLogic.morseToText('... --- ... / .... ..'), 'SOS HI');
      expect(
        DevLogic.morseToText(DevLogic.textToMorse('HELLO 123')),
        'HELLO 123',
      );
    });
    test('ascii/binary/octal/unicode', () {
      expect(DevLogic.textToAsciiCodes('Hi'), '72 105');
      expect(DevLogic.asciiCodesToText('72 105'), 'Hi');
      expect(DevLogic.textToBinary('A'), '01000001');
      expect(DevLogic.binaryToText('01001000 01101001'), 'Hi');
      expect(DevLogic.binaryToText('0100100001101001'), 'Hi');
      expect(DevLogic.textToOctal('A'), '101');
      expect(DevLogic.octalToText('110 151'), 'Hi');
      expect(DevLogic.textToUnicodePoints('Aé😀'), 'U+0041 U+00E9 U+1F600');
      expect(DevLogic.unicodePointsToText('U+0041 U+1F600'), 'A😀');
      expect(DevLogic.unicodeEscape('é😀'), r'\u00e9\ud83d\ude00');
      expect(DevLogic.unicodeUnescape(r'\u00e9\ud83d\ude00'), 'é😀');
      expect(DevLogic.unicodeUnescape(r'\u{1F600}'), '😀');
    });
    test('ascii table', () {
      final all = DevLogic.asciiTable();
      expect(all.split('\n').length, 129);
      expect(all, contains('65'));
      expect(DevLogic.asciiTable(query: 'DEL'), contains('127'));
    });
    test('nano id', () {
      final id = DevLogic.nanoId(length: 21, random: math.Random(1));
      expect(id.length, 21);
      expect(RegExp(r'^[\w-]+$').hasMatch(id), isTrue);
    });
  });

  group('url', () {
    test('encode/decode', () {
      expect(DevLogic.urlEncode('a b&c'), 'a%20b%26c');
      expect(DevLogic.urlDecode('a%20b+c'), 'a b c');
    });
    test('query parse/build', () {
      expect(DevLogic.parseQueryString('https://x.com/?a=1&b=hello+world'), {
        'a': '1',
        'b': 'hello world',
      });
      expect(DevLogic.buildQueryString({'q': 'a b', 'p': '2'}), '?q=a+b&p=2');
    });
    test('url parser + utm cleaner', () {
      final r = DevLogic.parseUrlReport(
        'https://user@example.com:8080/p?q=1#frag',
      );
      expect(r, contains('example.com'));
      expect(r, contains('8080'));
      expect(r, contains('frag'));
      expect(
        DevLogic.cleanUtm('https://x.com/a?utm_source=fb&id=42&gclid=zz'),
        'https://x.com/a?id=42',
      );
    });
    test('github url', () {
      final r = DevLogic.parseGithubUrl(
        'https://github.com/veyrion-dev/Toolbox/blob/main/lib/core.dart',
      );
      expect(r, contains('Owner : veyrion-dev'));
      expect(
        r,
        contains(
          'raw.githubusercontent.com/veyrion-dev/Toolbox/main/lib/core.dart',
        ),
      );
      expect(
        DevLogic.parseGithubUrl('git@github.com:a/b.git'),
        contains('Repo  : b'),
      );
    });
    test('user agent', () {
      final r = DevGen.parseUserAgent(
        'Mozilla/5.0 (Linux; Android 14; Infinix X6525) AppleWebKit/537.36 Chrome/126.0 Mobile Safari/537.36',
      );
      expect(r, contains('Chrome 126.0'));
      expect(r, contains('Android 14'));
      expect(r, contains('Mobile : yes'));
    });
  });

  group('regex', () {
    test('escape/extract/split', () {
      expect(DevLogic.regexEscape(r'a.b*c'), r'a\.b\*c');
      final ex = DevLogic.regexExtract(r'(\w+)@(\w+)', '', 'a@x b@y');
      expect(ex, contains('2 match'));
      expect(ex, contains('group 1: a'));
      expect(
        DevLogic.regexExtract(r'(?<word>\w+)', '', 'hi'),
        contains('<word>: hi'),
      );
      expect(
        DevLogic.regexSplit(r'\s*,\s*', '', 'a, b ,c'),
        contains('3 part'),
      );
      expect(DevLogic.regexExtract('z+', 'i', 'abc'), 'No matches.');
    });
    test('reference patterns match their examples', () {
      for (final p in DevRef.regexPatterns) {
        expect(RegExp(p.$2).hasMatch(p.$3), isTrue, reason: p.$1);
      }
    });
  });

  group('chmod', () {
    test('octal and symbolic agree', () {
      expect(DevLogic.chmodReport('755'), contains('rwxr-xr-x'));
      expect(DevLogic.chmodReport('rwxr-xr-x'), contains('Octal    : 755'));
      expect(DevLogic.chmodReport('4755'), contains('setuid'));
      expect(
        DevLogic.chmodReport('755', umask: '022'),
        contains('new file 644'),
      );
      expect(() => DevLogic.chmodReport('999'), throwsFormatException);
    });
  });

  group('network', () {
    test('ip convert', () {
      final r = DevNet.ipConvert('192.168.1.1');
      expect(r, contains('3232235777'));
      expect(r, contains('0xC0A80101'));
      expect(r, contains('::ffff:192.168.1.1'));
      expect(DevNet.ipConvert('3232235777'), contains('192.168.1.1'));
      expect(() => DevNet.parseIpv4('256.1.1.1'), throwsFormatException);
    });
    test('subnet', () {
      final r = DevNet.subnetReport('192.168.1.10/24');
      expect(r, contains('192.168.1.0/24'));
      expect(r, contains('255.255.255.0'));
      expect(r, contains('192.168.1.255'));
      expect(r, contains('Usable    : 254'));
      expect(DevNet.subnetReport('10.0.0.0/31'), contains('RFC 3021'));
    });
    test('split + range to cidr', () {
      expect(DevNet.splitSubnet('192.168.1.0/24', 26).length, 4);
      expect(
        DevNet.splitSubnet('192.168.1.0/24', 26).first,
        contains('192.168.1.0/26'),
      );
      expect(DevNet.rangeToCidr('192.168.1.0', '192.168.1.255'), [
        '192.168.1.0/24',
      ]);
      expect(DevNet.rangeToCidr('10.0.0.1', '10.0.0.6'), [
        '10.0.0.1/32',
        '10.0.0.2/31',
        '10.0.0.4/31',
        '10.0.0.6/32',
      ]);
    });
    test('ipv6', () {
      expect(
        DevNet.compressIpv6(DevNet.parseIpv6('2001:0db8:0:0:0:ff00:42:8329')),
        '2001:db8::ff00:42:8329',
      );
      expect(DevNet.ipv6Report('::1'), contains('Loopback'));
      expect(DevNet.ipv6Report('fe80::1'), contains('Link-local'));
      expect(DevNet.ipv6Report('::ffff:192.168.1.1'), contains('192.168.1.1'));
      expect(DevNet.ipv6Report('2001:db8::1/64'), contains('2001:db8::/64'));
      expect(() => DevNet.parseIpv6('1::2::3'), throwsFormatException);
    });
  });

  group('semver', () {
    test('parse/compare/bump', () {
      final v = SemVer.parse('v1.4.4-beta.1+build5');
      expect(v.major, 1);
      expect(v.pre, ['beta', '1']);
      expect(v.build, 'build5');
      expect(
        SemVer.parse('1.0.0').compareTo(SemVer.parse('1.0.0-rc.1')),
        greaterThan(0),
      );
      expect(
        SemVer.parse('1.0.0-alpha').compareTo(SemVer.parse('1.0.0-alpha.1')),
        lessThan(0),
      );
      expect(SemVer.parse('1.2.3').bump('minor').toString(), '1.3.0');
      expect(SemVer.parse('1.2.3').bump('major').toString(), '2.0.0');
    });
    test('npm ranges', () {
      bool s(String v, String r) => SemVer.satisfies(SemVer.parse(v), r);
      expect(s('1.4.4', '^1.2.0'), isTrue);
      expect(s('2.0.0', '^1.2.0'), isFalse);
      expect(s('0.2.9', '^0.2.3'), isTrue);
      expect(s('0.3.0', '^0.2.3'), isFalse);
      expect(s('1.2.9', '~1.2.3'), isTrue);
      expect(s('1.3.0', '~1.2.3'), isFalse);
      expect(s('1.5.0', '>=1.0.0 <2.0.0'), isTrue);
      expect(s('3.0.0', '^1.0.0 || ^3.0.0'), isTrue);
      expect(s('1.2.5', '1.2.x'), isTrue);
      expect(s('1.5.0', '1.2.3 - 1.8.0'), isTrue);
      expect(s('9.9.9', '*'), isTrue);
    });
  });

  group('cron', () {
    test('parse/explain/next', () {
      final c = CronExpr.parse('*/15 9-17 * * MON-FRI');
      expect(c.minute, {0, 15, 30, 45});
      expect(c.dow, {1, 2, 3, 4, 5});
      final next = c.nextRuns(DateTime(2026, 12, 18, 10, 7), 3);
      expect(next.first, DateTime(2026, 12, 18, 10, 15));
      expect(CronExpr.parse('@daily').hour, {0});
      expect(
        CronExpr.parse('0 0 29 2 *').nextRuns(DateTime(2027, 1, 1), 1).first,
        DateTime(2028, 2, 29),
      );
      expect(() => CronExpr.parse('61 * * * *'), throwsFormatException);
      expect(CronExpr.parse('0 9 * JAN *').explain(), contains('Jan'));
    });
    test('dom/dow OR semantics', () {
      // 1st of month OR Monday
      final c = CronExpr.parse('0 0 1 * MON');
      expect(c.matches(DateTime(2026, 12, 1)), isTrue); // Tuesday 1st
      expect(c.matches(DateTime(2026, 12, 7)), isTrue); // Monday
      expect(c.matches(DateTime(2026, 12, 8)), isFalse);
    });
  });

  group('formatters', () {
    test('css minify/format keep strings', () {
      final min = DevFmt.cssMinify(
        '.a { color: #fff; margin: 0px; content: "a; b"; } /* x */ .a:hover { top: 0.5em; }',
      );
      expect(min, '.a{color:#fff;margin:0;content:"a; b"}.a:hover{top:.5em}');
      expect(DevFmt.cssFormat('.a{color:red}'), contains('color: red'));
      expect(
        DevFmt.cssMinify('@media screen and (max-width: 600px){.a{color:red}}'),
        contains('and (max-width:600px)'),
      );
    });
    test('html minify/format preserve pre', () {
      expect(
        DevFmt.htmlMinify('<div>  <p> hi   there </p> <!-- c --> </div>'),
        '<div><p> hi there </p></div>',
      );
      expect(
        DevFmt.htmlMinify('<pre>  keep   spaces\n</pre>'),
        contains('  keep   spaces'),
      );
      final fmt = DevFmt.htmlFormat('<div><p>hi</p><br></div>');
      expect(fmt, contains('  <p>'));
      expect(fmt, contains('    hi'));
    });
    test('xml validate/format', () {
      expect(DevFmt.xmlValidate('<a x="1"><b>text</b></a>'), isNull);
      expect(DevFmt.xmlValidate('<a><b></a></b>'), contains('Mismatched'));
      expect(DevFmt.xmlValidate('<a>fish & chips</a>'), contains('Unescaped'));
      expect(DevFmt.xmlValidate('<a/><b/>'), contains('Multiple root'));
      expect(DevFmt.xmlFormat('<a><b>hi</b></a>'), contains('<b>hi</b>'));
      expect(DevFmt.xmlFormat('<a> <b/> </a>', minify: true), '<a><b/></a>');
    });
    test('sql format/minify keep strings', () {
      const sql =
          "select id, name from users where city = 'New York; --x' and age > 18 order by name limit 5;";
      final fmt = DevFmt.sqlFormat(sql);
      expect(fmt, contains('SELECT'));
      expect(fmt, contains('\nFROM'));
      expect(fmt, contains("'New York; --x'"));
      final min = DevFmt.sqlMinify('select  *  from   t -- note\nwhere a=1');
      expect(min, 'SELECT * FROM t WHERE a = 1');
    });
    test('sql in/insert', () {
      expect(DevFmt.sqlInClause("a\nb's", column: 'x'), "x IN ('a', 'b''s')");
      expect(DevFmt.sqlInClause('1,2,3', quote: false), 'IN (1, 2, 3)');
      final ins = DevFmt.sqlInsert('users', 'name,age\nAhmed,21\nSara,25');
      expect(ins, contains('INSERT INTO `users` (`name`, `age`)'));
      expect(ins, contains("('Ahmed', 21)"));
      expect(
        DevFmt.sqlInsert('t', 'a\ntrue', dialect: 'postgres'),
        contains('(TRUE)'),
      );
    });
    test('yaml parse/format/json', () {
      final parsed = DevFmt.yamlParse(
        'name: Toolbox\ncount: 3\nok: true\ntags:\n  - a\n  - b\nauthor:\n  name: Ahmed\n  age: 21\nflow: [1, 2]\nempty: null',
      );
      expect(parsed, isA<Map>());
      final m = parsed as Map;
      expect(m['name'], 'Toolbox');
      expect(m['count'], 3);
      expect(m['tags'], ['a', 'b']);
      expect((m['author'] as Map)['age'], 21);
      expect(m['flow'], [1, 2]);
      expect(DevFmt.yamlDump(parsed), contains('name: Toolbox'));
      expect(() => DevFmt.yamlParse('a:\n\tb: 1'), throwsFormatException);
      final list = DevFmt.yamlParse('- name: a\n  age: 1\n- name: b\n  age: 2');
      expect((list as List).length, 2);
      expect(((list)[1] as Map)['name'], 'b');
    });
    test('diff', () {
      final d = DevFmt.diffText('a\nb\nc', 'a\nx\nc\nd');
      expect(d, contains('Added: 2'));
      expect(d, contains('Removed: 1'));
      expect(d, contains('- b'));
      expect(d, contains('+ x'));
    });
  });

  group('generators', () {
    test('curl parse + convert', () {
      final r = DevGen.parseCurl(
        "curl -X POST 'https://api.example.com/users' -H 'Content-Type: application/json' -d '{\"name\":\"Ahmed\"}'",
      );
      expect(r.method, 'POST');
      expect(r.url, 'https://api.example.com/users');
      expect(r.headers['Content-Type'], 'application/json');
      expect(
        DevGen.toFetch(r),
        contains('fetch("https://api.example.com/users"'),
      );
      expect(DevGen.toAxios(r), contains('axios({'));
      expect(DevGen.toPython(r), contains('requests.request'));
      expect(DevGen.toGo(r), contains('http.NewRequest'));
      expect(DevGen.toPhp(r), contains('curl_init'));
      expect(DevGen.toHttpie(r), contains('name=Ahmed'));
      expect(DevGen.toCurl(r), contains('-X POST'));
      final basic = DevGen.parseCurl('curl -u user:pass https://x.com');
      expect(
        basic.headers['Authorization'],
        'Basic ${base64Encode(utf8.encode('user:pass'))}',
      );
    });
    test('git helpers', () {
      expect(
        DevGen.branchName('feature', 'PROJ-123', 'Add Login Page!'),
        contains('feature/proj-123/add-login-page'),
      );
      final c = DevGen.conventionalCommit(
        type: 'feat',
        scope: 'api',
        description: 'add login',
        footer: 'Closes #1',
        breaking: true,
      );
      expect(c, contains('feat(api)!: add login'));
      expect(c, contains('BREAKING CHANGE'));
      final ig = DevGen.gitignore(['Node', 'Python']);
      expect(ig, contains('node_modules/'));
      expect(ig, contains('__pycache__/'));
      // dedupe .env across templates
      expect('^\\.env\$'.allMatches(ig).length, 0); // sanity no crash
      expect(RegExp(r'^\.env$', multiLine: true).allMatches(ig).length, 1);
    });
    test('mock json schema + template, seeded', () {
      final out = DevGen.mockJson(
        'id: id\nname: name\nemail: email\nage: int(18-65)\nrole: enum(admin|user)',
        count: 3,
        seed: 7,
      );
      final decoded = jsonDecode(out) as List;
      expect(decoded.length, 3);
      expect(decoded[0]['id'], 1);
      expect(decoded[0]['email'], contains('@example.com'));
      expect(decoded[0]['age'], inInclusiveRange(18, 65));
      expect(['admin', 'user'], contains(decoded[0]['role']));
      // deterministic with same seed
      expect(
        DevGen.mockJson('name: name', count: 2, seed: 7),
        DevGen.mockJson('name: name', count: 2, seed: 7),
      );
      final tpl = DevGen.mockJson(
        '{"id": "{{uuid}}", "n": "{{int}}"}',
        count: 1,
        seed: 3,
      );
      final obj = jsonDecode(tpl) as Map;
      expect(obj['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(obj['n'], isA<int>());
      final nested = DevGen.mockJson(
        'user:\n  name: name\n  city: city',
        count: 1,
        seed: 1,
      );
      expect((jsonDecode(nested) as Map)['user']['name'], isA<String>());
    });
  });

  group('js interpreter', () {
    test('arithmetic, loops, functions, arrays, templates', () {
      final r = JsInterpreter().run('''
        function fib(n) { return n < 2 ? n : fib(n-1) + fib(n-2); }
        let total = 0;
        for (let i = 1; i <= 5; i++) total += i;
        const nums = [1,2,3];
        console.log(fib(10), total, nums.map(x => x*x).join("-"));
        console.log(`sum=\${nums.reduce((a,b)=>a+b,0)}`);
        console.log("hi".toUpperCase(), Math.max(3,9), typeof 5);
        let o = {a: 1}; o.b = 2; console.log(o.a + o.b);
        let s = 0, i = 0; while (i < 4) { s += i; i++; } console.log(s);
        if (total > 10) console.log("big"); else console.log("small");
      ''');
      expect(r.error, isNull);
      expect(r.logs, ['55 15 1-4-9', 'sum=6', 'HI 9 number', '3', '6', 'big']);
    });
    test('errors are reported, infinite loop capped', () {
      expect(JsInterpreter().run('nope + 1').error, contains('not defined'));
      expect(JsInterpreter().run('while (true) {}').error, contains('limit'));
    });
  });

  group('references', () {
    test('counts', () {
      expect(DevRef.httpStatus.length, greaterThanOrEqualTo(55));
      expect(DevRef.httpHeaders.length, greaterThanOrEqualTo(35));
      expect(DevRef.gitCommands.length, greaterThanOrEqualTo(30));
      expect(DevRef.regexPatterns.length, greaterThanOrEqualTo(20));
    });
  });
}
