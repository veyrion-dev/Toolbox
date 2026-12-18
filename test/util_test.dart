import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';
import 'package:toolbox/cat_util.dart';
import 'package:toolbox/tools_util.dart';

List<List<bool>> qrMatrix(String data, {int level = QrErrorCorrectLevel.M}) {
  final image = QrImage(QrCode.fromData(data: data, errorCorrectLevel: level));
  final n = image.moduleCount;
  return List.generate(n, (r) => List.generate(n, (c) => image.isDark(r, c)));
}

Uint8List qrPng(String data, {bool inverted = false, int scale = 8}) {
  final modules = qrMatrix(data);
  final n = modules.length;
  const quiet = 4;
  final size = (n + quiet * 2) * scale;
  final image = img.Image(width: size, height: size);
  final bg = inverted ? img.ColorRgb8(0, 0, 0) : img.ColorRgb8(255, 255, 255);
  final fg = inverted ? img.ColorRgb8(255, 255, 255) : img.ColorRgb8(0, 0, 0);
  img.fill(image, color: bg);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (!modules[r][c]) continue;
      img.fillRect(
        image,
        x1: (c + quiet) * scale,
        y1: (r + quiet) * scale,
        x2: (c + quiet + 1) * scale - 1,
        y2: (r + quiet + 1) * scale - 1,
        color: fg,
      );
    }
  }
  return img.encodePng(image);
}

void main() {
  group('catalogue', () {
    test('exactly 78 unique tools with bilingual metadata', () {
      expect(catUtil.length, 78);
      final ids = catUtil.map((t) => t.id).toSet();
      expect(ids.length, 78);
      for (final tool in catUtil) {
        expect(tool.nameEn, isNotEmpty, reason: tool.id);
        expect(tool.nameAr, isNotEmpty, reason: tool.id);
        expect(tool.descEn, isNotEmpty, reason: tool.id);
        expect(tool.descAr, isNotEmpty, reason: tool.id);
        expect(
          ['developer', 'utilities', 'business'],
          contains(tool.category),
          reason: tool.id,
        );
        // Keywords carry both English and Arabic terms.
        expect(tool.keywords, matches(RegExp(r'[a-z]')), reason: tool.id);
        expect(
          tool.keywords,
          matches(RegExp(r'[\u0600-\u06FF]')),
          reason: tool.id,
        );
        expect(tool.builder(null), isA<Widget>(), reason: tool.id);
      }
    });

    test('spot-check spec ids exist', () {
      final ids = catUtil.map((t) => t.id).toSet();
      for (final id in [
        'number-base-converter',
        'qr-code-scanner',
        'scientific-calculator-pro',
        'wi-fi-qr-code',
        'world-clock',
        'working-days-calculator',
      ]) {
        expect(ids, contains(id));
      }
    });
  });

  group('finance formulas', () {
    test('loan payment / EMI', () {
      expect(loanPayment(100000, 10, 60), closeTo(2124.70, 0.01));
      expect(loanPayment(12000, 0, 12), 1000);
      // Mortgage principal & interest: 400k, 6%, 30 years.
      expect(loanPayment(400000, 6, 360), closeTo(2398.20, 0.01));
    });

    test('loan balance and payoff with extra payments', () {
      final pmt = loanPayment(200000, 12, 120);
      expect(loanBalance(200000, 12, pmt, 120), closeTo(0, 1));
      final faster = loanPayoffMonths(200000, 12, pmt + 500);
      expect(faster, lessThan(120));
      expect(faster, greaterThan(60));
      // Payment below first month's interest never pays off.
      expect(loanPayoffMonths(200000, 12, 100), -1);
    });

    test('compound interest', () {
      expect(
        compoundFutureValue(10000, 8, 10, compoundsPerYear: 12),
        closeTo(22196.40, 0.5),
      );
      expect(
        compoundFutureValue(0, 0, 5, monthlyContribution: 100),
        closeTo(6000, 0.01),
      );
      // Yearly compounding: 1000 at 10% for 2 years = 1210.
      expect(
        compoundFutureValue(1000, 10, 2, compoundsPerYear: 1),
        closeTo(1210, 0.01),
      );
    });

    test('SIP annuity-due future value', () {
      expect(sipFutureValue(500, 12, 10), closeTo(116169.5, 2));
      expect(sipFutureValue(100, 0, 1), closeTo(1200, 0.01));
    });

    test('CAGR', () {
      expect(cagrPct(10000, 25000, 5), closeTo(20.112, 0.01));
      expect(cagrPct(100, 100, 3), closeTo(0, 1e-9));
    });
  });

  group('health formulas', () {
    test('BMI and categories', () {
      expect(bmiValue(70, 1.75), closeTo(22.857, 0.001));
      expect(bmiCategory(17, ar: false), 'Underweight');
      expect(bmiCategory(22, ar: false), 'Normal');
      expect(bmiCategory(27, ar: false), 'Overweight');
      expect(bmiCategory(32, ar: false), 'Obese class I');
    });

    test('Mifflin-St Jeor BMR and TDEE', () {
      final male = bmrMifflin(
        male: true,
        weightKg: 70,
        heightCm: 175,
        ageYears: 25,
      );
      expect(male, closeTo(1673.75, 0.01));
      expect(
        bmrMifflin(male: false, weightKg: 70, heightCm: 175, ageYears: 25),
        closeTo(1507.75, 0.01),
      );
      expect(male * activityFactors['moderate']!, closeTo(2594.3, 0.5));
    });

    test('Navy body fat in a sane range', () {
      final bf = navyBodyFat(
        male: true,
        heightCm: 175,
        neckCm: 38,
        waistCm: 85,
      );
      expect(bf, inInclusiveRange(12, 22));
    });
  });

  group('math', () {
    test('number words and cheque amount', () {
      expect(
        numberToWords(BigInt.from(1234567)),
        'one million two hundred thirty-four thousand five hundred sixty-seven',
      );
      expect(numberToWords(BigInt.zero), 'zero');
      expect(numberToWords(BigInt.from(-42)), 'negative forty-two');
      expect(
        amountInWords(1234.56),
        'One thousand two hundred thirty-four dollars and 56/100 cents only',
      );
      expect(amountInWords(100), contains('and no cents'));
      // Rounding carry: 1.999 -> two dollars.
      expect(amountInWords(1.999), startsWith('Two dollars'));
    });

    test('roman numerals both ways + validation', () {
      expect(intToRoman(2026), 'MMXXVI');
      expect(intToRoman(3999), 'MMMCMXCIX');
      expect(romanToInt('MMXXVI'), 2026);
      expect(romanToInt('XLIX'), 49);
      expect(() => romanToInt('IIII'), throwsFormatException);
      expect(() => intToRoman(4000), throwsFormatException);
    });

    test('fractions', () {
      final a = Fraction.fromInts(3, 4);
      final b = Fraction.fromInts(2, 5);
      expect((a + b).toString(), '23/20');
      expect((a + b).mixed, '1 3/20');
      expect((a - b).toString(), '7/20');
      expect((a * b).toString(), '3/10');
      expect((a / b).toString(), '15/8');
      expect(Fraction.fromInts(6, 8).toString(), '3/4');
      expect(Fraction.fromInts(1, -2).toString(), '-1/2');
    });

    test('gcd / lcm', () {
      expect(BigInt.from(48).gcd(BigInt.from(180)), BigInt.from(12));
      expect(lcmBig(BigInt.from(48), BigInt.from(180)), BigInt.from(720));
    });

    test('factorial, trailing zeros, gamma', () {
      expect(factorialBig(20).toString(), '2432902008176640000');
      expect(factorialTrailingZeros(100), 24);
      expect(gammaLanczos(0.5), closeTo(math.sqrt(math.pi), 1e-9));
      expect(gammaLanczos(1.5), closeTo(math.sqrt(math.pi) / 2, 1e-9));
      expect(gammaLanczos(6), closeTo(120, 1e-6));
    });

    test('primes: Miller-Rabin, factorisation, neighbours', () {
      expect(isPrimeBig(BigInt.from(982451653)), isTrue);
      expect(isPrimeBig(BigInt.from(561)), isFalse); // Carmichael number
      expect(isPrimeBig(BigInt.two), isTrue);
      expect(isPrimeBig(BigInt.one), isFalse);
      final factors = primeFactors(BigInt.from(360));
      expect(factors[BigInt.two], 3);
      expect(factors[BigInt.from(3)], 2);
      expect(factors[BigInt.from(5)], 1);
      // Product of two large primes (Pollard rho path).
      final semiprime = BigInt.from(1000003) * BigInt.from(1000033);
      final f2 = primeFactors(semiprime);
      expect(f2.length, 2);
      expect(nextPrime(BigInt.from(100)), BigInt.from(101));
      expect(prevPrime(BigInt.from(100)), BigInt.from(97));
    });

    test('quadratic roots real and complex', () {
      final r = quadraticRoots(1, -5, 6);
      expect(r.disc, 1);
      expect({r.r1, r.r2}, {2.0, 3.0});
      final c = quadraticRoots(1, 0, 1);
      expect(c.r1, isNull);
      expect(c.real, closeTo(0, 1e-12));
      expect(c.imag, closeTo(1, 1e-12));
      expect(() => quadraticRoots(0, 1, 1), throwsFormatException);
    });

    test('expression evaluator', () {
      expect(evalExpression('2+3*4'), 14);
      expect(evalExpression('(2+3)*4'), 20);
      expect(evalExpression('2^3^2'), 512); // right-associative
      expect(evalExpression('sin(90)', degrees: true), closeTo(1, 1e-12));
      expect(evalExpression('sin(pi/2)'), closeTo(1, 1e-12));
      expect(evalExpression('5!'), 120);
      expect(evalExpression('log(1000)'), closeTo(3, 1e-12));
      expect(evalExpression('ln(e)'), closeTo(1, 1e-12));
      expect(evalExpression('3(1+2)'), 9); // implicit multiplication
      expect(evalExpression('2pi'), closeTo(2 * math.pi, 1e-12));
      expect(evalExpression('sqrt(16)+cbrt(-8)'), closeTo(2, 1e-12));
      expect(evalExpression('-3+5'), 2);
      expect(evalExpression('10%3'), 1);
      expect(evalExpression('1e3+1'), 1001);
      expect(() => evalExpression('2+'), throwsFormatException);
      expect(() => evalExpression('foo(1)'), throwsFormatException);
    });

    test('number bases with big integers', () {
      expect(parseInBase('FF', 16), BigInt.from(255));
      expect(parseInBase('0b1010', 2), BigInt.from(10));
      expect(toBase(BigInt.from(255), 16), 'FF');
      final big = BigInt.one << 64;
      expect(parseInBase(toBase(big, 36), 36), big);
      expect(() => parseInBase('2', 2), throwsFormatException);
    });
  });

  group('dates and zones', () {
    test('ISO week dates', () {
      expect(isoWeekDate(DateTime(2026, 1, 1)), (2026, 1, 4));
      expect(isoWeekDate(DateTime(2023, 1, 1)), (2022, 52, 7));
      expect(isoWeekDate(DateTime(2020, 12, 31)), (2020, 53, 4));
      expect(dayOfYear(DateTime(2024, 12, 31)), 366);
      expect(dayOfYear(DateTime(2026, 12, 31)), 365);
    });

    test('business days with weekend variants and holidays', () {
      final mon = DateTime(2026, 1, 5);
      final sat = DateTime(2026, 1, 10);
      expect(businessDays(mon, sat), 5); // Sat/Sun weekend
      expect(businessDays(mon, sat, weekend: {5, 6}), 4); // Fri/Sat weekend
      expect(businessDays(mon, sat, holidays: {'2026-01-06'}), 4);
    });

    test('age breakdown and next birthday', () {
      final age = ageBreakdown(DateTime(2000, 1, 15), DateTime(2026, 12, 18));
      expect((age.years, age.months, age.days), (26, 11, 3));
      expect(
        nextBirthday(DateTime(2000, 1, 15), DateTime(2026, 12, 18)),
        DateTime.utc(2027, 1, 15),
      );
    });

    test('duration parsing and ISO formatting', () {
      expect(parseDurationFlex('1h 30m'), const Duration(minutes: 90));
      expect(parseDurationFlex('PT1H30M'), const Duration(minutes: 90));
      expect(parseDurationFlex('1:30:00'), const Duration(minutes: 90));
      expect(parseDurationFlex('2d'), const Duration(days: 2));
      expect(iso8601Duration(const Duration(minutes: 90)), 'PT1H30M');
      expect(iso8601Duration(const Duration(days: 2, hours: 3)), 'P2DT3H');
      expect(() => parseDurationFlex('soon'), throwsFormatException);
    });

    test('relative time', () {
      final now = DateTime(2026, 12, 18, 12);
      expect(
        relativeTime(now.subtract(const Duration(days: 3)), now, ar: false),
        '3 days ago',
      );
      expect(
        relativeTime(now.add(const Duration(hours: 2)), now, ar: false),
        'in 2 hours',
      );
    });

    test('DST-aware zone offsets', () {
      final cairo = zoneById('cairo');
      expect(zoneOffsetMinutes(cairo, DateTime.utc(2026, 1, 15)), 120);
      expect(zoneOffsetMinutes(cairo, DateTime.utc(2026, 7, 15)), 180);
      final ny = zoneById('newyork');
      expect(zoneOffsetMinutes(ny, DateTime.utc(2026, 1, 15)), -300);
      expect(zoneOffsetMinutes(ny, DateTime.utc(2026, 7, 15)), -240);
      final london = zoneById('london');
      expect(zoneOffsetMinutes(london, DateTime.utc(2026, 7, 15)), 60);
      expect(zoneOffsetMinutes(london, DateTime.utc(2026, 1, 15)), 0);
      final sydney = zoneById('sydney');
      expect(zoneOffsetMinutes(sydney, DateTime.utc(2026, 1, 15)), 660);
      expect(zoneOffsetMinutes(sydney, DateTime.utc(2026, 7, 15)), 600);
      // Wall → UTC round trip in DST.
      final utc = zoneWallToUtc(cairo, DateTime(2026, 7, 1, 12));
      expect(utc, DateTime.utc(2026, 7, 1, 9));
      expect(zoneWallTime(cairo, utc).hour, 12);
    });
  });

  group('barcodes', () {
    test('EAN-13 check digit and structure', () {
      expect(ean13CheckDigit('590123412345'), 7);
      expect(completeEan13('590123412345'), '5901234123457');
      expect(completeEan13('5901234123457'), '5901234123457');
      expect(() => completeEan13('5901234123458'), throwsFormatException);
      final bits = ean13Bits('5901234123457');
      expect(bits.length, 95);
      expect(bits.startsWith('101'), isTrue);
      expect(bits.endsWith('101'), isTrue);
      expect(bits.substring(45, 50), '01010'); // centre guard
    });

    test('UPC-A check digit and structure', () {
      expect(upcCheckDigit('03600029145'), 2);
      expect(completeUpc('03600029145'), '036000291452');
      expect(() => completeUpc('036000291453'), throwsFormatException);
      final bits = upcBits('036000291452');
      expect(bits.length, 95);
      expect(bits.substring(45, 50), '01010');
    });

    test('Code 128 subset B values, checksum, width', () {
      // Start B=104, 'A'=33, checksum (104+33)%103=34, stop=106.
      expect(code128Values('A'), [104, 33, 34, 106]);
      expect(code128Bits('A').length, 3 * 11 + 13);
      // Every symbol except stop is 11 modules; stop is 13.
      expect(code128Bits('Hello-123').length, (9 + 2) * 11 + 13);
      expect(() => code128Values('héllo'), throwsFormatException);
    });

    test('Code 39 structure and charset', () {
      final bits = code39Bits('A');
      expect(bits.length, 12 * 3 + 2); // * A * plus gaps
      expect(code39Bits('abc'), code39Bits('ABC')); // upper-cased
      expect(() => code39Bits('a@b'), throwsFormatException);
    });
  });

  group('QR payloads and decoding', () {
    test('Wi-Fi payload escaping', () {
      expect(
        wifiQrPayload(ssid: 'Home;Net', password: 'p:ss', security: 'WPA'),
        r'WIFI:T:WPA;S:Home\;Net;P:p\:ss;;',
      );
      expect(
        wifiQrPayload(ssid: 'Cafe', password: '', security: 'nopass'),
        'WIFI:T:nopass;S:Cafe;;',
      );
    });

    test('vCard payload', () {
      final v = vcardPayload(
        name: 'Ahmed Test',
        phone: '+201000000000',
        email: 'a@example.com',
      );
      expect(v, contains('BEGIN:VCARD'));
      expect(v, contains('FN:Ahmed Test'));
      expect(v, contains('TEL;TYPE=CELL:+201000000000'));
      expect(v, contains('END:VCARD'));
    });

    test('decode matrix: byte, numeric, alphanumeric, long payload', () {
      expect(decodeQrModules(qrMatrix('Hello, Toolbox!')), 'Hello, Toolbox!');
      expect(decodeQrModules(qrMatrix('1234567890')), '1234567890');
      expect(decodeQrModules(qrMatrix('HELLO WORLD')), 'HELLO WORLD');
      final long =
          'WIFI:T:WPA;S:MyHomeNetwork;P:correct horse battery;;'
          'https://example.com/some/long/path?with=query&params=1234567890';
      expect(
        decodeQrModules(qrMatrix(long, level: QrErrorCorrectLevel.Q)),
        long,
      );
      expect(decodeQrModules(qrMatrix('مرحبا بالعالم')), 'مرحبا بالعالم');
      // True numeric / alphanumeric mode segments (not byte mode).
      List<List<bool>> matrixOf(QrImage image) {
        final n = image.moduleCount;
        return List.generate(
          n,
          (r) => List.generate(n, (c) => image.isDark(r, c)),
        );
      }

      final numeric = QrImage(
        QrCode(2, QrErrorCorrectLevel.M)..addNumeric('01234567890123456789'),
      );
      expect(decodeQrModules(matrixOf(numeric)), '01234567890123456789');
      final alnum = QrImage(
        QrCode(3, QrErrorCorrectLevel.Q)
          ..addAlphaNumeric(r'HELLO WORLD $%*+-./: 123'),
      );
      expect(decodeQrModules(matrixOf(alnum)), r'HELLO WORLD $%*+-./: 123');
      // Large multi-block symbol (version >= 10, many alignment patterns).
      final big = 'Toolbox QR payload. ' * 30;
      expect(decodeQrModules(qrMatrix(big, level: QrErrorCorrectLevel.L)), big);
    });

    test('decode matrix with corrupted modules (Reed-Solomon)', () {
      final data = 'Error correction should fix this QR code payload 12345';
      final modules = qrMatrix(data, level: QrErrorCorrectLevel.H);
      final n = modules.length;
      // Flip several data modules spread across the symbol.
      for (final (r, c) in [
        (n - 1, n - 1),
        (n - 5, n - 2),
        (12, n - 3),
        (n - 9, 12),
        (15, 15),
      ]) {
        modules[r][c] = !modules[r][c];
      }
      expect(decodeQrModules(modules), data);
    });

    test('decode from PNG image bytes, normal and inverted', () {
      expect(
        decodeQrImageBytes(qrPng('https://example.com/toolbox')),
        'https://example.com/toolbox',
      );
      expect(
        decodeQrImageBytes(qrPng('inverted code', inverted: true)),
        'inverted code',
      );
    });

    test('rejects non-QR images', () {
      final blank = img.Image(width: 100, height: 100);
      img.fill(blank, color: img.ColorRgb8(255, 255, 255));
      expect(
        () => decodeQrImageBytes(img.encodePng(blank)),
        throwsFormatException,
      );
    });
  });

  group('widget smoke', () {
    Future<void> pump(WidgetTester tester, Widget screen) async {
      await tester.pumpWidget(MaterialApp(home: screen));
      await tester.pump(const Duration(milliseconds: 600));
    }

    testWidgets('BMI calculator shows a result', (tester) async {
      await pump(tester, bmiTool());
      expect(find.textContaining('BMI:'), findsWidgets);
    });

    testWidgets('loan calculator shows monthly payment', (tester) async {
      await pump(tester, loanTool());
      expect(find.textContaining('Monthly payment'), findsWidgets);
    });

    testWidgets('unit converter renders conversion', (tester) async {
      await pump(
        tester,
        const UnitConverterScreen(
          titleAr: 'محول الطول',
          titleEn: 'Length Converter',
          catId: 'length',
        ),
      );
      expect(find.textContaining('km ='), findsWidgets);
    });

    testWidgets('barcode screen renders bars and text', (tester) async {
      await pump(
        tester,
        const BarcodeScreen(titleAr: 'باركود', titleEn: 'Barcode'),
      );
      // Input field plus the human-readable text under the bars.
      expect(find.text('Toolbox-123'), findsWidgets);
    });

    testWidgets('scientific calculator keypad computes', (tester) async {
      await pump(tester, const ScientificCalcScreen(pro: true));
      await tester.tap(find.text('7').first);
      await tester.pump();
      await tester.tap(find.text('+').first);
      await tester.pump();
      await tester.tap(find.text('8').first);
      await tester.pump();
      expect(find.textContaining('= 15'), findsWidgets);
    });

    testWidgets('stopwatch and countdown timer render', (tester) async {
      await pump(tester, const StopwatchScreen());
      expect(find.textContaining('00:00:00'), findsWidgets);
      await pump(tester, const CountdownTimerScreen());
      expect(find.textContaining('00:05:00'), findsWidgets);
    });

    testWidgets('world clock renders cities then disposes cleanly', (
      tester,
    ) async {
      await pump(tester, const WorldClockScreen());
      expect(find.textContaining('UTC'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
