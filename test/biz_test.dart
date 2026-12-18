import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:toolbox/cat_biz.dart';
import 'package:toolbox/core.dart';
import 'package:toolbox/tools_biz.dart';

void main() {
  group('catalogue', () {
    test('exactly 52 unique tools with bilingual metadata', () {
      expect(catBiz.length, 52);
      expect(catBiz.map((t) => t.id).toSet().length, 52);
      for (final t in catBiz) {
        expect(t.nameEn, isNotEmpty, reason: t.id);
        expect(t.nameAr, isNotEmpty, reason: t.id);
        expect(t.descEn, isNotEmpty, reason: t.id);
        expect(t.descAr, isNotEmpty, reason: t.id);
        expect(
          ['business', 'developer', 'files', 'security', 'text'],
          contains(t.category),
          reason: t.id,
        );
        // keywords carry both English and Arabic terms
        expect(RegExp(r'[a-z]').hasMatch(t.keywords), isTrue, reason: t.id);
        expect(RegExp(r'[؀-ۿ]').hasMatch(t.keywords), isTrue, reason: t.id);
      }
    });
  });

  group('business calculators', () {
    test('break-even', () {
      final r = BizCalc.breakEven(
        fixedCosts: 10000,
        price: 50,
        variableCost: 30,
        targetProfit: 5000,
      );
      expect(r['units'], 500);
      expect(r['revenue'], 25000);
      expect(r['marginPct'], 40);
      expect(r['targetUnits'], 750);
    });

    test('commission with quota bonus', () {
      final r = BizCalc.commission(
        sales: 50000,
        ratePct: 5,
        baseSalary: 3000,
        quota: 40000,
        bonusRatePct: 8,
      );
      expect(r['baseCommission'], 2000);
      expect(r['bonus'], 800);
      expect(r['totalPay'], 5800);
      expect(r['quotaPct'], 125);
    });

    test('conversion / cpc / cpm / ctr', () {
      expect(
        BizCalc.conversion(visitors: 10000, conversions: 350)['ratePct'],
        closeTo(3.5, 1e-9),
      );
      expect(BizCalc.cpc(spend: 1000, clicks: 500)['cpc'], 2);
      expect(BizCalc.cpm(spend: 1000, impressions: 200000)['cpm'], 5);
      expect(BizCalc.ctr(impressions: 50000, clicks: 1500)['ctrPct'], 3);
    });

    test('markup vs margin differ', () {
      final mk = BizCalc.markup(cost: 40, markupPct: 50);
      expect(mk['price'], 60);
      expect(mk['marginPct'], closeTo(33.333, 0.001));
      final mg = BizCalc.margin(cost: 40, price: 60);
      expect(mg['marginPct'], closeTo(33.333, 0.001));
      expect(mg['markupPct'], 50);
    });

    test('revenue projection compounds', () {
      final r = BizCalc.revenue(
        units: 100,
        price: 10,
        growthPct: 10,
        months: 3,
        costs: 400,
      );
      expect(r['monthly'], 1000);
      expect(r['projected'], closeTo(1000 + 1100 + 1210, 0.001));
      expect(r['profit'], 600);
    });

    test('roas and break-even roas', () {
      final r = BizCalc.roas(adSpend: 2000, revenue: 10000, cogsPct: 40);
      expect(r['roas'], 5);
      expect(r['netProfit'], 4000);
      expect(r['breakEvenRoas'], closeTo(1.6667, 0.001));
    });

    test('document totals with discount, tax and credit', () {
      final lines = [BizLine('a', 2, 50), BizLine('b', 1, 100)];
      final t = BizDocMath.totals(lines, discountPct: 10, taxPct: 14);
      expect(t.subtotal, 200);
      expect(t.discount, 20);
      expect(t.tax, closeTo(25.2, 0.001));
      expect(t.total, closeTo(205.2, 0.001));
      final credit = BizDocMath.totals(lines, credit: true);
      expect(credit.total, -200);
    });
  });

  group('totp / hashes / jwt', () {
    test('RFC 4226/6238 vector', () {
      final secret = utf8.encode('12345678901234567890');
      expect(Totp.code(secret, epochSeconds: 59, digits: 8), '94287082');
      expect(Totp.base32Encode(secret), 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
      expect(Totp.base32Decode('gezdgnbvgy3tqojqgezdgnbvgy3tqojq'), secret);
      expect(
        Totp.otpauthUri(
          secretBase32: 'GEZDGNBVGY3TQOJQ',
          account: 'a@b.c',
          issuer: 'Toolbox',
        ),
        contains('otpauth://totp/Toolbox%3Aa%40b.c'),
      );
    });

    test('hashes of "abc" and HMAC', () {
      final h = hashAll(utf8.encode('abc'), hmacKey: 'key');
      expect(
        h['SHA-256'],
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(h['MD5'], '900150983cd24fb0d6963f7d28e17f72');
      expect(h['HMAC-SHA256'], isNotEmpty);
    });

    test('HS256 known jwt.io token, verify, expiry', () {
      final token = JwtTools.signHs({
        'sub': '1234567890',
        'name': 'John Doe',
        'iat': 1516239022,
      }, 'your-256-bit-secret');
      expect(
        token,
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.'
        'eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.'
        'SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c',
      );
      expect(JwtTools.verifyHs(token, 'your-256-bit-secret'), isTrue);
      expect(JwtTools.verifyHs(token, 'wrong'), isFalse);
      final d = JwtTools.decode(token);
      expect(d.payload['name'], 'John Doe');
      expect(JwtTools.timeStatus({'exp': 100}, 200), 'expired');
      expect(JwtTools.timeStatus({'exp': 300}, 200), 'valid');
      expect(JwtTools.timeStatus({'nbf': 300}, 200), 'not-yet-valid');
      expect(JwtTools.timeStatus({}, 200), 'no-expiry');
    });

    test('asymmetric JWT signing ES256/EdDSA/RS256/PS256', () {
      for (final alg in ['ES256', 'EdDSA', 'RS256', 'PS256']) {
        final (token, pubPem, jwk) = KeyTools.signJwtAsymmetric(alg, {
          'sub': 'test',
        });
        final d = JwtTools.decode(token);
        expect(d.header['alg'], alg);
        expect(pubPem, contains('BEGIN PUBLIC KEY'));
        expect(jsonDecode(jwk), isA<Map>());
        expect(d.signature.length, greaterThan(32), reason: alg);
      }
    });
  });

  group('crypto box', () {
    test('PBKDF2-HMAC-SHA256 known vector', () {
      final key = CryptoBox.deriveKey('password', utf8.encode('salt'), 1);
      expect(
        hexOf(key),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
    });

    test('encrypt/decrypt round trip keeps name', () {
      final plain = utf8.encode('hello toolbox');
      final enc = CryptoBox.encryptBytes(
        plain,
        'correct horse',
        name: 'note.txt',
        iterations: 2000,
      );
      expect(utf8.decode(enc.sublist(0, 4)), 'TBX1');
      final dec = CryptoBox.decryptBytes(enc, 'correct horse');
      expect(dec.name, 'note.txt');
      expect(dec.plain, plain);
    });

    test('wrong password and tampering are rejected', () {
      final enc = CryptoBox.encryptBytes(
        utf8.encode('secret'),
        'pw-one',
        iterations: 2000,
      );
      expect(
        () => CryptoBox.decryptBytes(enc, 'pw-two'),
        throwsFormatException,
      );
      final tampered = Uint8List.fromList(enc);
      tampered[tampered.length - 1] ^= 1;
      expect(
        () => CryptoBox.decryptBytes(tampered, 'pw-one'),
        throwsFormatException,
      );
      expect(
        () => CryptoBox.decryptBytes(
          utf8.encode('not an enc file at all......'),
          'x',
        ),
        throwsFormatException,
      );
    });

    test('text envelope round trip', () {
      final enc = CryptoBox.encryptText('رسالة سرية', 'pw');
      expect(CryptoBox.decryptText(enc, 'pw'), 'رسالة سرية');
    });
  });

  group('ed25519 and keys', () {
    test('RFC 8032 test vector 1', () {
      final seed = unhex(
        '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
      )!;
      final pub = Ed25519.publicKeyFromSeed(seed);
      expect(
        hexOf(pub),
        'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      );
      final sig = Ed25519.sign(seed, const []);
      expect(
        hexOf(sig),
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
        '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
      );
      expect(Ed25519.verify(pub, const [], sig), isTrue);
      expect(Ed25519.verify(pub, utf8.encode('x'), sig), isFalse);
    });

    test('ed25519 key formats', () {
      final k = KeyTools.ed25519(comment: 'me@example.com');
      expect(k['publicPem'], contains('BEGIN PUBLIC KEY'));
      expect(k['sshPublic'], startsWith('ssh-ed25519 AAAA'));
      expect(k['sshPublic'], endsWith('me@example.com'));
      expect(k['sshPrivate'], contains('BEGIN OPENSSH PRIVATE KEY'));
      expect(k['fingerprint'], startsWith('SHA256:'));
      final jwk = jsonDecode(k['jwk']!) as Map;
      expect(jwk['kty'], 'OKP');
      // SSH public blob really starts with the type string
      final blob = base64.decode(k['sshPublic']!.split(' ')[1]);
      expect(utf8.decode(blob.sublist(4, 15)), 'ssh-ed25519');
    });

    test('EC P-256 key formats', () {
      final k = KeyTools.ec('P-256', comment: 'ec@test');
      expect(k['publicPem'], contains('BEGIN PUBLIC KEY'));
      expect(k['privatePem'], contains('BEGIN EC PRIVATE KEY'));
      expect(k['sshPublic'], startsWith('ecdsa-sha2-nistp256 AAAA'));
      final jwk = jsonDecode(k['jwk']!) as Map;
      expect(jwk['crv'], 'P-256');
      expect(b64urlDecode(jwk['x'] as String).length, 32);
    });

    test('RSA 2048 key formats', () {
      final k = KeyTools.rsa(2048, comment: 'rsa@test');
      expect(k['publicPem'], contains('BEGIN PUBLIC KEY'));
      expect(k['privatePem'], contains('BEGIN RSA PRIVATE KEY'));
      expect(k['privatePkcs8'], contains('BEGIN PRIVATE KEY'));
      expect(k['sshPublic'], startsWith('ssh-rsa AAAA'));
      final jwk = jsonDecode(k['jwkPublic']!) as Map;
      expect(
        b64urlDecode(jwk['n'] as String).length,
        inInclusiveRange(255, 256),
      );
      expect(b64urlDecode(jwk['e'] as String), [1, 0, 1]);
    });
  });

  group('generators', () {
    test('wordlist size and passphrase shape', () {
      expect(dicewareWords.length, greaterThanOrEqualTo(256));
      expect(dicewareWords.toSet().length, dicewareWords.length);
      final p = GenTools.passphrase(words: 4, separator: '-');
      final parts = p.split('-');
      expect(parts.length, 4);
      for (final w in parts) {
        expect(dicewareWords, contains(w));
      }
      expect(GenTools.passphraseEntropy(5), closeTo(41.14, 0.1));
    });

    test('PIN avoids weak patterns', () {
      for (var i = 0; i < 200; i++) {
        final pin = GenTools.pin(4);
        expect(pin.length, 4);
        expect(RegExp(r'^\d{4}$').hasMatch(pin), isTrue);
        expect(pin, isNot('1234'));
        expect(
          pin[0] == pin[1] && pin[1] == pin[2] && pin[2] == pin[3],
          isFalse,
        );
      }
    });

    test('UUID v4/v7 versions and v7 timestamp', () {
      expect(GenTools.uuidVersion(GenTools.uuidV4()), 4);
      final ms = 1700000000000;
      final v7 = GenTools.uuidV7(epochMs: ms);
      expect(GenTools.uuidVersion(v7), 7);
      final hex = v7.replaceAll('-', '');
      expect(int.parse(hex.substring(0, 12), radix: 16), ms);
      expect(GenTools.uuidVersion('not-a-uuid'), isNull);
    });

    test('random string charset rules', () {
      final s = GenTools.randomString(
        64,
        lower: false,
        upper: false,
        digits: true,
      );
      expect(RegExp(r'^\d{64}$').hasMatch(s), isTrue);
      final custom = GenTools.randomString(32, custom: 'ab');
      expect(RegExp(r'^[ab]{32}$').hasMatch(custom), isTrue);
    });

    test('strength analyzer ordering and issues', () {
      expect(GenTools.strength('password123').score, lessThan(2));
      expect(
        GenTools.strength('Tr0ub4dor&3xtra-Long-Passphrase!').score,
        greaterThan(2),
      );
      expect(GenTools.strength('abc').issues, contains('short'));
      expect(GenTools.strength('abcdefgh').issues, contains('no-upper'));
    });

    test('mime lookup both directions', () {
      expect(mimeLookup('png').first.value, 'image/png');
      expect(mimeLookup('image/png').map((e) => e.key), contains('png'));
      expect(mimeLookup('application/pdf').map((e) => e.key), contains('pdf'));
    });
  });

  group('file logic', () {
    test('rename patterns, find/replace, case, dedupe', () {
      expect(
        FileLogic.renameOne('{name}-{n:03}', 'photo.jpg', 4),
        'photo-005.jpg',
      );
      expect(FileLogic.renameOne('img_{n}.{ext}', 'photo.jpg', 0), 'img_1.jpg');
      expect(
        FileLogic.renameOne(
          '{name}',
          'IMG_2024.png',
          0,
          find: 'IMG_',
          replace: 'trip-',
          caseMode: 'lower',
        ),
        'trip-2024.png',
      );
      expect(FileLogic.dedupeNames(['a.txt', 'a.txt', 'A.txt', 'b']), [
        'a.txt',
        'a-2.txt',
        'A-3.txt',
        'b',
      ]);
    });

    test('duplicate groups by hash', () {
      final files = [
        PickedInput('a.txt', Uint8List.fromList(utf8.encode('same'))),
        PickedInput('b.txt', Uint8List.fromList(utf8.encode('same'))),
        PickedInput('c.txt', Uint8List.fromList(utf8.encode('diff'))),
      ];
      final groups = FileLogic.duplicateGroups(files);
      expect(groups.length, 1);
      expect(groups.values.first, ['a.txt', 'b.txt']);
    });

    test('compare and line diff', () {
      final a = Uint8List.fromList(utf8.encode('hello'));
      final b = Uint8List.fromList(utf8.encode('hallo!'));
      final c = FileLogic.compare(a, b);
      expect(c.identical, isFalse);
      expect(c.firstDiff, 1);
      expect(FileLogic.compare(a, a).identical, isTrue);
      final diff = FileLogic.diffLines('one\ntwo\nthree', 'one\n2\nthree');
      expect(diff, contains('- two'));
      expect(diff, contains('+ 2'));
      expect(diff, contains('  one'));
    });

    test('hex dump and search', () {
      final bytes = Uint8List.fromList(utf8.encode('Hello, hex world!'));
      expect(FileLogic.hexDump(bytes), contains('48 65 6c 6c 6f'));
      expect(FileLogic.hexDump(bytes), contains('Hello'));
      expect(FileLogic.searchBytes(bytes, utf8.encode('hex')), [7]);
      expect(FileLogic.searchBytes(bytes, [0xDE, 0xAD]), isEmpty);
    });

    test('categories', () {
      expect(FileLogic.categoryOf('photo.JPG'), 'Images');
      expect(FileLogic.categoryOf('song.mp3'), 'Audio');
      expect(FileLogic.categoryOf('main.dart'), 'Code');
      expect(FileLogic.categoryOf('mystery.xyz'), 'Other');
    });
  });

  group('redactor and exif', () {
    test('redacts email, phone, Luhn card and custom term only', () {
      final r = Redactor.redact(
        'Mail ahmed@example.com or call +20 100 123 4567. '
        'Card 4242 4242 4242 4242, fake 4242 4242 4242 4241. Ahmed signed.',
        customTerms: ['Ahmed'],
        style: 'label',
      );
      expect(r.text, isNot(contains('ahmed@example.com')));
      expect(r.text, contains('[EMAIL]'));
      expect(r.text, contains('[PHONE]'));
      expect(r.text, contains('[CARD]'));
      expect(r.text, contains('4242 4242 4242 4241')); // not Luhn-valid
      expect(r.text, contains('[TERM] signed'));
      expect(r.counts['email'], 1);
    });

    test('exif strip removes tags and keeps a decodable image', () {
      final image = img.Image(width: 16, height: 12);
      img.fill(image, color: img.ColorRgb8(200, 30, 30));
      image.exif.imageIfd[0x010F] = img.IfdValueAscii('TestMake');
      image.exif.imageIfd[0x0110] = img.IfdValueAscii('TestModel');
      final jpg = img.encodeJpg(image);
      final tags = ExifTools.readTags(jpg);
      expect(tags.join('\n'), contains('TestMake'));
      final stripped = ExifTools.strip(jpg);
      expect(stripped.tagsRemoved, greaterThanOrEqualTo(2));
      final after = ExifTools.readTags(stripped.bytes).join('\n');
      expect(after, isNot(contains('TestMake')));
      expect(img.decodeImage(stripped.bytes), isNotNull);
    });
  });
}
