// Utility tools (batch 10): calculators, converters, barcodes/QR,
// random generators, timers, clocks. Pure logic first (unit-tested in
// test/util_test.dart), then the shared calculator framework and screens.
//
// Honest limits (also disclosed in-app where relevant):
//  * QR scanner decodes clean, axis-aligned QR images (screenshots/exports)
//    picked from files; there is no camera dependency in this app, and
//    photographed/perspective QR codes are not supported.
//  * World-clock / time-zone offsets use built-in DST rules for the listed
//    zones (US/EU/UK/Egypt/AU/NZ); other zones are fixed offsets.
//  * Countdown/stopwatch alerts use the system sound + haptics; there is no
//    audio-player dependency, so no custom alarm tones.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import 'core.dart';
import 'engines.dart';

// ================= formatting helpers =================

/// Compact number: up to [digits] decimals, trailing zeros trimmed.
String fmtN(double v, [int digits = 6]) {
  if (v.isNaN) return 'NaN';
  if (v.isInfinite) return v > 0 ? '∞' : '-∞';
  if (v != 0 && (v.abs() >= 1e15 || v.abs() < 1e-9)) {
    return v.toStringAsExponential(6);
  }
  var s = v.toStringAsFixed(digits);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s == '-0' ? '0' : s;
}

/// Thousands-grouped, fixed decimals (money-like).
String fmtMoney(double v, [int digits = 2]) {
  if (!v.isFinite) return fmtN(v);
  final neg = v < 0;
  final s = v.abs().toStringAsFixed(digits);
  final parts = s.split('.');
  final intPart = parts[0];
  final buf = StringBuffer();
  for (var i = 0; i < intPart.length; i++) {
    if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
    buf.write(intPart[i]);
  }
  final frac = parts.length > 1 ? '.${parts[1]}' : '';
  return '${neg ? '-' : ''}$buf$frac';
}

String fmtBig(BigInt v) {
  final s = v.abs().toString();
  final buf = StringBuffer(v.isNegative ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return buf.toString();
}

List<double> parseNumList(String text) {
  final out = <double>[];
  for (final tok in text.split(RegExp(r'[\s,;]+'))) {
    if (tok.trim().isEmpty) continue;
    final v = double.tryParse(tok.trim());
    if (v == null) throw FormatException('Not a number: $tok');
    out.add(v);
  }
  return out;
}

String fmtDurationHms(Duration d) {
  final neg = d.isNegative;
  final a = d.abs();
  final h = a.inHours;
  final m = a.inMinutes % 60;
  final s = a.inSeconds % 60;
  final core =
      '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  return neg ? '-$core' : core;
}

// ================= finance / health formulas =================

/// Level monthly payment for a loan (annual rate in percent).
double loanPayment(double principal, double annualRatePct, int months) {
  if (months <= 0) throw const FormatException('Term must be positive');
  final r = annualRatePct / 100 / 12;
  if (r == 0) return principal / months;
  return principal * r / (1 - math.pow(1 + r, -months));
}

/// Balance remaining after [paidMonths] payments of [payment].
double loanBalance(
  double principal,
  double annualRatePct,
  double payment,
  int paidMonths,
) {
  final r = annualRatePct / 100 / 12;
  var bal = principal;
  for (var i = 0; i < paidMonths && bal > 0; i++) {
    bal = bal * (1 + r) - payment;
  }
  return math.max(0, bal);
}

/// Months to pay off with a fixed [payment]; -1 if payment <= first interest.
int loanPayoffMonths(double principal, double annualRatePct, double payment) {
  final r = annualRatePct / 100 / 12;
  if (payment <= principal * r) return -1;
  var bal = principal;
  var months = 0;
  while (bal > 0.005 && months < 12000) {
    bal = bal * (1 + r) - payment;
    months++;
  }
  return months;
}

double compoundFutureValue(
  double principal,
  double annualRatePct,
  double years, {
  int compoundsPerYear = 12,
  double monthlyContribution = 0,
}) {
  final r = annualRatePct / 100;
  final n = compoundsPerYear;
  var fv = principal * math.pow(1 + r / n, n * years);
  if (monthlyContribution != 0) {
    // Contributions are monthly regardless of compounding frequency:
    // convert to the effective monthly rate.
    final rm = math.pow(1 + r / n, n / 12) - 1;
    final months = (years * 12).round();
    fv += rm == 0
        ? monthlyContribution * months
        : monthlyContribution * ((math.pow(1 + rm, months) - 1) / rm);
  }
  return fv.toDouble();
}

/// SIP: monthly investment at start of each month (annuity due).
double sipFutureValue(
  double monthly,
  double annualRatePct,
  double years, {
  double annualStepUpPct = 0,
}) {
  final rm = annualRatePct / 100 / 12;
  var balance = 0.0;
  var amount = monthly;
  final months = (years * 12).round();
  for (var m = 0; m < months; m++) {
    if (m > 0 && m % 12 == 0) amount *= 1 + annualStepUpPct / 100;
    balance = (balance + amount) * (1 + rm);
  }
  return balance;
}

double cagrPct(double begin, double end, double years) {
  if (begin <= 0 || years <= 0) {
    throw const FormatException('Begin value and years must be positive');
  }
  return (math.pow(end / begin, 1 / years) - 1) * 100;
}

double bmiValue(double weightKg, double heightM) =>
    weightKg / (heightM * heightM);

String bmiCategory(double bmi, {required bool ar}) {
  if (bmi < 18.5) return ar ? 'نقص وزن' : 'Underweight';
  if (bmi < 25) return ar ? 'وزن طبيعي' : 'Normal';
  if (bmi < 30) return ar ? 'زيادة وزن' : 'Overweight';
  if (bmi < 35) return ar ? 'سمنة درجة ١' : 'Obese class I';
  if (bmi < 40) return ar ? 'سمنة درجة ٢' : 'Obese class II';
  return ar ? 'سمنة درجة ٣' : 'Obese class III';
}

/// Mifflin–St Jeor BMR (kcal/day).
double bmrMifflin({
  required bool male,
  required double weightKg,
  required double heightCm,
  required double ageYears,
}) => 10 * weightKg + 6.25 * heightCm - 5 * ageYears + (male ? 5 : -161);

const activityFactors = <String, double>{
  'sedentary': 1.2,
  'light': 1.375,
  'moderate': 1.55,
  'active': 1.725,
  'athlete': 1.9,
};

/// US Navy body-fat estimate (percent). Measurements in cm.
double navyBodyFat({
  required bool male,
  required double heightCm,
  required double neckCm,
  required double waistCm,
  double hipCm = 0,
}) {
  double log10(double x) => math.log(x) / math.ln10;
  if (male) {
    return 495 /
            (1.0324 -
                0.19077 * log10(waistCm - neckCm) +
                0.15456 * log10(heightCm)) -
        450;
  }
  return 495 /
          (1.29579 -
              0.35004 * log10(waistCm + hipCm - neckCm) +
              0.22100 * log10(heightCm)) -
      450;
}

// ================= number words / roman =================

const _ones = [
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'ten',
  'eleven',
  'twelve',
  'thirteen',
  'fourteen',
  'fifteen',
  'sixteen',
  'seventeen',
  'eighteen',
  'nineteen',
];
const _tens = [
  '',
  '',
  'twenty',
  'thirty',
  'forty',
  'fifty',
  'sixty',
  'seventy',
  'eighty',
  'ninety',
];
const _scales = [
  '',
  'thousand',
  'million',
  'billion',
  'trillion',
  'quadrillion',
  'quintillion',
];

String _wordsUnder1000(int n) {
  final parts = <String>[];
  if (n >= 100) {
    parts.add('${_ones[n ~/ 100]} hundred');
    n %= 100;
  }
  if (n >= 20) {
    parts.add(_tens[n ~/ 10] + (n % 10 > 0 ? '-${_ones[n % 10]}' : ''));
  } else if (n > 0) {
    parts.add(_ones[n]);
  }
  return parts.join(' ');
}

/// English words for an integer (supports up to quintillions).
String numberToWords(BigInt value) {
  if (value == BigInt.zero) return 'zero';
  final neg = value.isNegative;
  var v = value.abs();
  final groups = <String>[];
  var scale = 0;
  final thousand = BigInt.from(1000);
  while (v > BigInt.zero) {
    final g = (v % thousand).toInt();
    if (g > 0) {
      if (scale >= _scales.length) {
        throw const FormatException('Number too large (max quintillions)');
      }
      groups.add(
        _wordsUnder1000(g) +
            (_scales[scale].isEmpty ? '' : ' ${_scales[scale]}'),
      );
    }
    v ~/= thousand;
    scale++;
  }
  return (neg ? 'negative ' : '') + groups.reversed.join(' ');
}

/// Cheque-style amount in words, e.g. "One thousand two hundred ... dollars
/// and 45/100 only".
String amountInWords(
  double amount, {
  String unit = 'dollars',
  String subunit = 'cents',
}) {
  final neg = amount < 0;
  final a = amount.abs();
  final whole = a.floor();
  final cents = ((a - whole) * 100).round();
  var w = whole;
  var c = cents;
  if (c == 100) {
    w += 1;
    c = 0;
  }
  final wholeWords = numberToWords(BigInt.from(w));
  final cap = wholeWords[0].toUpperCase() + wholeWords.substring(1);
  final centPart = c == 0
      ? 'and no $subunit'
      : 'and ${c.toString().padLeft(2, '0')}/100 $subunit';
  return '${neg ? 'Minus ' : ''}$cap $unit $centPart only';
}

const _romanTable = <(int, String)>[
  (1000, 'M'),
  (900, 'CM'),
  (500, 'D'),
  (400, 'CD'),
  (100, 'C'),
  (90, 'XC'),
  (50, 'L'),
  (40, 'XL'),
  (10, 'X'),
  (9, 'IX'),
  (5, 'V'),
  (4, 'IV'),
  (1, 'I'),
];

String intToRoman(int n) {
  if (n < 1 || n > 3999) {
    throw const FormatException('Roman numerals cover 1–3999');
  }
  final buf = StringBuffer();
  var v = n;
  for (final (value, symbol) in _romanTable) {
    while (v >= value) {
      buf.write(symbol);
      v -= value;
    }
  }
  return buf.toString();
}

int romanToInt(String s) {
  final t = s.trim().toUpperCase();
  if (!RegExp(r'^M{0,3}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$')
          .hasMatch(t) ||
      t.isEmpty) {
    throw const FormatException('Not a valid Roman numeral');
  }
  const values = {
    'I': 1,
    'V': 5,
    'X': 10,
    'L': 50,
    'C': 100,
    'D': 500,
    'M': 1000,
  };
  var total = 0;
  for (var i = 0; i < t.length; i++) {
    final cur = values[t[i]]!;
    final next = i + 1 < t.length ? values[t[i + 1]]! : 0;
    total += cur < next ? -cur : cur;
  }
  return total;
}

// ================= fractions / integers / primes =================

class Fraction {
  final BigInt n;
  final BigInt d; // always > 0, reduced
  Fraction._(this.n, this.d);
  factory Fraction(BigInt n, BigInt d) {
    if (d == BigInt.zero) throw const FormatException('Denominator is zero');
    var nn = n, dd = d;
    if (dd.isNegative) {
      nn = -nn;
      dd = -dd;
    }
    final g = nn.abs().gcd(dd);
    if (g > BigInt.zero) {
      nn ~/= g;
      dd ~/= g;
    }
    return Fraction._(nn, dd);
  }
  factory Fraction.fromInts(int n, int d) =>
      Fraction(BigInt.from(n), BigInt.from(d));
  Fraction operator +(Fraction o) => Fraction(n * o.d + o.n * d, d * o.d);
  Fraction operator -(Fraction o) => Fraction(n * o.d - o.n * d, d * o.d);
  Fraction operator *(Fraction o) => Fraction(n * o.n, d * o.d);
  Fraction operator /(Fraction o) {
    if (o.n == BigInt.zero) {
      throw const FormatException('Division by a zero fraction');
    }
    return Fraction(n * o.d, d * o.n);
  }

  double get value => n.toDouble() / d.toDouble();
  String get mixed {
    if (d == BigInt.one) return '$n';
    final whole = n ~/ d; // truncates toward zero
    final rem = (n - whole * d).abs();
    if (whole == BigInt.zero || rem == BigInt.zero) return '$n/$d';
    return '$whole $rem/$d';
  }

  @override
  String toString() => d == BigInt.one ? '$n' : '$n/$d';
}

BigInt lcmBig(BigInt a, BigInt b) {
  if (a == BigInt.zero || b == BigInt.zero) return BigInt.zero;
  return (a.abs() ~/ a.abs().gcd(b.abs())) * b.abs();
}

BigInt factorialBig(int n) {
  if (n < 0) throw const FormatException('Factorial of a negative number');
  var r = BigInt.one;
  for (var i = 2; i <= n; i++) {
    r *= BigInt.from(i);
  }
  return r;
}

int factorialTrailingZeros(int n) {
  var count = 0;
  var p = 5;
  while (p <= n) {
    count += n ~/ p;
    if (p > n ~/ 5) break;
    p *= 5;
  }
  return count;
}

/// Lanczos approximation of the Gamma function.
double gammaLanczos(double x) {
  const p = [
    0.99999999999980993,
    676.5203681218851,
    -1259.1392167224028,
    771.32342877765313,
    -176.61502916214059,
    12.507343278686905,
    -0.13857109526572012,
    9.9843695780195716e-6,
    1.5056327351493116e-7,
  ];
  if (x < 0.5) {
    return math.pi / (math.sin(math.pi * x) * gammaLanczos(1 - x));
  }
  final z = x - 1;
  var a = p[0];
  for (var i = 1; i < p.length; i++) {
    a += p[i] / (z + i);
  }
  final t = z + 7.5;
  return math.sqrt(2 * math.pi) * math.pow(t, z + 0.5) * math.exp(-t) * a;
}

BigInt _modPow(BigInt base, BigInt exp, BigInt mod) {
  var result = BigInt.one;
  var b = base % mod;
  var e = exp;
  while (e > BigInt.zero) {
    if (e.isOdd) result = (result * b) % mod;
    e >>= 1;
    b = (b * b) % mod;
  }
  return result;
}

/// Miller–Rabin; deterministic for n < 3.3e24 with these bases, and a very
/// strong probable-prime test beyond that.
bool isPrimeBig(BigInt n) {
  if (n < BigInt.two) return false;
  final small = [2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37];
  for (final p in small) {
    final bp = BigInt.from(p);
    if (n == bp) return true;
    if (n % bp == BigInt.zero) return false;
  }
  var d = n - BigInt.one;
  var s = 0;
  while (d.isEven) {
    d >>= 1;
    s++;
  }
  for (final a in small) {
    var x = _modPow(BigInt.from(a), d, n);
    if (x == BigInt.one || x == n - BigInt.one) continue;
    var composite = true;
    for (var r = 1; r < s; r++) {
      x = (x * x) % n;
      if (x == n - BigInt.one) {
        composite = false;
        break;
      }
    }
    if (composite) return false;
  }
  return true;
}

final _pollardRandom = math.Random(1234567);

BigInt _pollardRho(BigInt n) {
  if (n.isEven) return BigInt.two;
  final c = BigInt.from(_pollardRandom.nextInt(1000000) + 1) % n;
  var x = BigInt.from(_pollardRandom.nextInt(1000000)) % n;
  var y = x;
  var d = BigInt.one;
  BigInt f(BigInt v) => (v * v + c) % n;
  var guard = 0;
  while (d == BigInt.one && guard++ < 1000000) {
    x = f(x);
    y = f(f(y));
    d = (x - y).abs().gcd(n);
  }
  return d == n ? _pollardRho(n) : d;
}

/// Prime factorisation as {prime: exponent}, sorted by prime.
Map<BigInt, int> primeFactors(BigInt n) {
  if (n < BigInt.two) {
    throw const FormatException('Enter an integer ≥ 2');
  }
  final out = <BigInt, int>{};
  void factor(BigInt v) {
    if (v == BigInt.one) return;
    if (isPrimeBig(v)) {
      out[v] = (out[v] ?? 0) + 1;
      return;
    }
    final d = _pollardRho(v);
    factor(d);
    factor(v ~/ d);
  }

  factor(n);
  final keys = out.keys.toList()..sort();
  return {for (final k in keys) k: out[k]!};
}

BigInt nextPrime(BigInt n) {
  var c = n + BigInt.one;
  if (c <= BigInt.two) return BigInt.two;
  if (c.isEven) c += BigInt.one;
  while (!isPrimeBig(c)) {
    c += BigInt.two;
  }
  return c;
}

BigInt prevPrime(BigInt n) {
  var c = n - BigInt.one;
  if (c < BigInt.two) {
    throw const FormatException('No prime below this number');
  }
  if (c == BigInt.two) return c;
  if (c.isEven) c -= BigInt.one;
  while (c >= BigInt.two && !isPrimeBig(c)) {
    c -= BigInt.two;
  }
  if (c < BigInt.two) throw const FormatException('No prime below this number');
  return c;
}

/// Quadratic roots: (discriminant, root1 text parts...) — returns record with
/// real roots when discriminant >= 0, else complex parts.
({double disc, double? r1, double? r2, double real, double imag})
quadraticRoots(double a, double b, double c) {
  if (a == 0) throw const FormatException('a must not be zero (not quadratic)');
  final disc = b * b - 4 * a * c;
  if (disc >= 0) {
    final sq = math.sqrt(disc);
    // Numerically stable form.
    final q = b >= 0 ? -(b + sq) / 2 : -(b - sq) / 2;
    final r1 = q / a;
    final r2 = q == 0 ? r1 : c / q;
    return (disc: disc, r1: r1, r2: r2, real: -b / (2 * a), imag: 0);
  }
  return (
    disc: disc,
    r1: null,
    r2: null,
    real: -b / (2 * a),
    imag: math.sqrt(-disc) / (2 * a).abs(),
  );
}

// ================= expression evaluator (scientific calculators) =================

/// Recursive-descent evaluator: + - * / % ^ (right-assoc), unary minus,
/// postfix !, parentheses, functions sin/cos/tan/asin/acos/atan/sinh/cosh/
/// tanh/ln/log/log2/sqrt/cbrt/abs/exp/floor/ceil/round, constants pi/e/tau.
/// Implicit multiplication is supported (2pi, 3(1+2), 2sin(1)).
double evalExpression(String input, {bool degrees = false}) {
  final p = _ExprParser(input, degrees: degrees);
  final v = p.parseExpr();
  p.expectEnd();
  return v;
}

class _ExprParser {
  final String s;
  final bool degrees;
  int pos = 0;
  _ExprParser(String input, {required this.degrees})
    : s = input
          .replaceAll(' ', '')
          .replaceAll('×', '*')
          .replaceAll('÷', '/')
          .replaceAll('−', '-')
          .replaceAll('π', 'pi');

  String get _peek => pos < s.length ? s[pos] : '';
  bool _eat(String c) {
    if (_peek == c) {
      pos++;
      return true;
    }
    return false;
  }

  void expectEnd() {
    if (pos != s.length) {
      throw FormatException('Unexpected "${s.substring(pos)}"');
    }
  }

  double parseExpr() {
    var v = _parseTerm();
    while (true) {
      if (_eat('+')) {
        v += _parseTerm();
      } else if (_eat('-')) {
        v -= _parseTerm();
      } else {
        return v;
      }
    }
  }

  double _parseTerm() {
    var v = _parseFactor();
    while (true) {
      if (_eat('*')) {
        v *= _parseFactor();
      } else if (_eat('/')) {
        v /= _parseFactor();
      } else if (_eat('%')) {
        v %= _parseFactor();
      } else if (_peek == '(' || _isLetter(_peek) || _isDigit(_peek)) {
        v *= _parseFactor(); // implicit multiplication
      } else {
        return v;
      }
    }
  }

  double _parseFactor() {
    if (_eat('-')) return -_parseFactor();
    if (_eat('+')) return _parseFactor();
    var v = _parsePostfix();
    if (_eat('^')) {
      v = math.pow(v, _parseFactor()).toDouble();
    }
    return v;
  }

  double _parsePostfix() {
    var v = _parseAtom();
    while (_eat('!')) {
      v = v == v.roundToDouble() && v >= 0 && v <= 170
          ? factorialBig(v.toInt()).toDouble()
          : gammaLanczos(v + 1);
    }
    return v;
  }

  bool _isDigit(String c) => c.isNotEmpty && '0123456789.'.contains(c);
  bool _isLetter(String c) => c.isNotEmpty && RegExp(r'[a-zA-Z]').hasMatch(c);

  double _parseAtom() {
    if (_eat('(')) {
      final v = parseExpr();
      if (!_eat(')')) throw const FormatException('Missing closing )');
      return v;
    }
    if (_isDigit(_peek)) {
      final start = pos;
      while (pos < s.length && _isDigit(s[pos])) {
        pos++;
      }
      // Scientific notation, but not when 'e' starts a constant product.
      if (pos < s.length &&
          (s[pos] == 'e' || s[pos] == 'E') &&
          pos + 1 < s.length &&
          (RegExp(r'[0-9]').hasMatch(s[pos + 1]) ||
              ((s[pos + 1] == '-' || s[pos + 1] == '+') &&
                  pos + 2 < s.length &&
                  RegExp(r'[0-9]').hasMatch(s[pos + 2])))) {
        pos++;
        if (s[pos] == '-' || s[pos] == '+') pos++;
        while (pos < s.length && RegExp(r'[0-9]').hasMatch(s[pos])) {
          pos++;
        }
      }
      final v = double.tryParse(s.substring(start, pos));
      if (v == null) throw FormatException('Bad number at $start');
      return v;
    }
    if (_isLetter(_peek)) {
      final start = pos;
      while (pos < s.length && (RegExp(r'[a-zA-Z0-9]').hasMatch(s[pos]))) {
        pos++;
      }
      final name = s.substring(start, pos).toLowerCase();
      switch (name) {
        case 'pi':
          return math.pi;
        case 'tau':
          return 2 * math.pi;
        case 'e':
          return math.e;
      }
      if (!_eat('(')) throw FormatException('Unknown name: $name');
      final arg = parseExpr();
      if (!_eat(')')) throw const FormatException('Missing closing )');
      return _applyFunction(name, arg);
    }
    throw FormatException(
      _peek.isEmpty ? 'Unexpected end of expression' : 'Unexpected "$_peek"',
    );
  }

  double _applyFunction(String name, double x) {
    double rad(double v) => degrees ? v * math.pi / 180 : v;
    double deg(double v) => degrees ? v * 180 / math.pi : v;
    return switch (name) {
      'sin' => math.sin(rad(x)),
      'cos' => math.cos(rad(x)),
      'tan' => math.tan(rad(x)),
      'asin' => deg(math.asin(x)),
      'acos' => deg(math.acos(x)),
      'atan' => deg(math.atan(x)),
      'sinh' => (math.exp(x) - math.exp(-x)) / 2,
      'cosh' => (math.exp(x) + math.exp(-x)) / 2,
      'tanh' => (math.exp(2 * x) - 1) / (math.exp(2 * x) + 1),
      'ln' => math.log(x),
      'log' || 'log10' => math.log(x) / math.ln10,
      'log2' => math.log(x) / math.ln2,
      'sqrt' => math.sqrt(x),
      'cbrt' =>
        x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble(),
      'abs' => x.abs(),
      'exp' => math.exp(x),
      'floor' => x.floorToDouble(),
      'ceil' => x.ceilToDouble(),
      'round' => x.roundToDouble(),
      _ => throw FormatException('Unknown function: $name'),
    };
  }
}

// ================= dates =================

/// Parses YYYY-MM-DD, DD/MM/YYYY, with optional HH:MM[:SS], or full ISO 8601.
DateTime parseDateFlex(String text) {
  final t = text.trim();
  if (t.isEmpty) throw const FormatException('Enter a date');
  final iso = DateTime.tryParse(t.replaceFirst(' ', 'T'));
  if (iso != null && RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(t)) return iso;
  final m = RegExp(
    r'^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?$',
  ).firstMatch(t);
  if (m != null) {
    return DateTime(
      int.parse(m[3]!),
      int.parse(m[2]!),
      int.parse(m[1]!),
      int.parse(m[4] ?? '0'),
      int.parse(m[5] ?? '0'),
      int.parse(m[6] ?? '0'),
    );
  }
  throw FormatException('Use YYYY-MM-DD (got "$text")');
}

String fmtDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String fmtDateTime(DateTime d) =>
    '${fmtDate(d)} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';

const weekdayEn = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const weekdayAr = [
  'الاثنين',
  'الثلاثاء',
  'الأربعاء',
  'الخميس',
  'الجمعة',
  'السبت',
  'الأحد',
];
String weekdayName(DateTime d, {required bool ar}) =>
    (ar ? weekdayAr : weekdayEn)[d.weekday - 1];

/// ISO 8601 week date: (weekYear, week, weekday 1-7).
(int, int, int) isoWeekDate(DateTime date) {
  final d = DateTime.utc(date.year, date.month, date.day);
  // Thursday of the current week determines the week-year.
  final thursday = d.add(Duration(days: 4 - d.weekday));
  final weekYear = thursday.year;
  final jan1 = DateTime.utc(weekYear, 1, 1);
  final firstThursday = jan1.add(Duration(days: (4 - jan1.weekday) % 7));
  final week = 1 + thursday.difference(firstThursday).inDays ~/ 7;
  return (weekYear, week, d.weekday);
}

int dayOfYear(DateTime d) =>
    DateTime.utc(
      d.year,
      d.month,
      d.day,
    ).difference(DateTime.utc(d.year, 1, 1)).inDays +
    1;

bool isLeapYear(int y) => y % 4 == 0 && (y % 100 != 0 || y % 400 == 0);

/// Business days in [start, end] inclusive. [weekend] = weekday numbers
/// (Mon=1..Sun=7) treated as weekend; [holidays] = 'YYYY-MM-DD' strings.
int businessDays(
  DateTime start,
  DateTime end, {
  Set<int> weekend = const {6, 7},
  Set<String> holidays = const {},
}) {
  var a = DateTime.utc(start.year, start.month, start.day);
  var b = DateTime.utc(end.year, end.month, end.day);
  if (b.isBefore(a)) {
    final t = a;
    a = b;
    b = t;
  }
  var count = 0;
  var d = a;
  while (!d.isAfter(b)) {
    if (!weekend.contains(d.weekday) && !holidays.contains(fmtDate(d))) {
      count++;
    }
    d = d.add(const Duration(days: 1));
  }
  return count;
}

/// Exact age breakdown between [birth] and [at] (date parts only).
({int years, int months, int days, int totalDays}) ageBreakdown(
  DateTime birth,
  DateTime at,
) {
  final b = DateTime.utc(birth.year, birth.month, birth.day);
  final a = DateTime.utc(at.year, at.month, at.day);
  if (a.isBefore(b)) {
    throw const FormatException('Birth date is after the reference date');
  }
  var years = a.year - b.year;
  var months = a.month - b.month;
  var days = a.day - b.day;
  if (days < 0) {
    months--;
    final prevMonth = DateTime.utc(a.year, a.month, 0); // last day prev month
    days += prevMonth.day;
  }
  if (months < 0) {
    years--;
    months += 12;
  }
  return (
    years: years,
    months: months,
    days: days,
    totalDays: a.difference(b).inDays,
  );
}

DateTime nextBirthday(DateTime birth, DateTime at) {
  final today = DateTime.utc(at.year, at.month, at.day);
  var candidate = DateTime.utc(at.year, birth.month, birth.day);
  // Feb 29 birthdays: DateTime rolls to Mar 1 in non-leap years; keep that.
  if (!candidate.isAfter(today)) {
    candidate = DateTime.utc(at.year + 1, birth.month, birth.day);
  }
  return candidate;
}

String relativeTime(DateTime when, DateTime now, {required bool ar}) {
  final diff = when.difference(now);
  final future = !diff.isNegative;
  final a = diff.abs();
  String unit(int v, String en1, String enN, String ar1, String arN) {
    final word = ar ? (v == 1 ? ar1 : arN) : (v == 1 ? en1 : enN);
    return '$v $word';
  }

  final String core;
  if (a.inSeconds < 45) {
    core = ar ? 'الآن تقريباً' : 'just now';
    return core;
  } else if (a.inMinutes < 60) {
    core = unit(a.inMinutes, 'minute', 'minutes', 'دقيقة', 'دقائق');
  } else if (a.inHours < 24) {
    core = unit(a.inHours, 'hour', 'hours', 'ساعة', 'ساعات');
  } else if (a.inDays < 30) {
    core = unit(a.inDays, 'day', 'days', 'يوم', 'أيام');
  } else if (a.inDays < 365) {
    core = unit(a.inDays ~/ 30, 'month', 'months', 'شهر', 'أشهر');
  } else {
    final y = a.inDays ~/ 365;
    final remMonths = (a.inDays % 365) ~/ 30;
    core =
        unit(y, 'year', 'years', 'سنة', 'سنوات') +
        (remMonths > 0
            ? ' ${unit(remMonths, 'month', 'months', 'شهر', 'أشهر')}'
            : '');
  }
  if (ar) return future ? 'بعد $core' : 'قبل $core';
  return future ? 'in $core' : '$core ago';
}

/// Parses durations like "1h 30m", "2d 4h", "90s", "1:30:00", "PT1H30M".
Duration parseDurationFlex(String text) {
  final t = text.trim().toLowerCase();
  if (t.isEmpty) throw const FormatException('Enter a duration');
  final colon = RegExp(r'^(-)?(\d+):(\d{1,2})(?::(\d{1,2}))?$').firstMatch(t);
  if (colon != null) {
    final d = Duration(
      hours: int.parse(colon[2]!),
      minutes: int.parse(colon[3]!),
      seconds: int.parse(colon[4] ?? '0'),
    );
    return colon[1] == '-' ? -d : d;
  }
  final iso = RegExp(
    r'^(-)?p(?:(\d+(?:\.\d+)?)d)?(?:t(?:(\d+(?:\.\d+)?)h)?(?:(\d+(?:\.\d+)?)m)?(?:(\d+(?:\.\d+)?)s)?)?$',
  ).firstMatch(t);
  if (iso != null && t.startsWith(RegExp(r'-?p'))) {
    double g(int i) => double.parse(iso[i] ?? '0');
    final d = Duration(
      milliseconds: ((g(2) * 86400 + g(3) * 3600 + g(4) * 60 + g(5)) * 1000)
          .round(),
    );
    return iso[1] == '-' ? -d : d;
  }
  var total = Duration.zero;
  var matched = false;
  final rest = t.replaceAllMapped(
    RegExp(
      r'(\d+(?:\.\d+)?)\s*(d|h|m|s|days?|hours?|mins?|minutes?|secs?|seconds?)',
    ),
    (m) {
      matched = true;
      final v = double.parse(m[1]!);
      final u = m[2]!;
      final secs = u.startsWith('d')
          ? v * 86400
          : u.startsWith('h')
          ? v * 3600
          : u.startsWith('m')
          ? v * 60
          : v;
      total += Duration(milliseconds: (secs * 1000).round());
      return '';
    },
  );
  if (!matched || rest.replaceAll(RegExp(r'[\s,+]'), '').isNotEmpty) {
    throw FormatException('Use e.g. 1h 30m, 2d, 90s or 1:30:00 (got "$text")');
  }
  return total;
}

String iso8601Duration(Duration d) {
  final neg = d.isNegative;
  final a = d.abs();
  final days = a.inDays;
  final h = a.inHours % 24;
  final m = a.inMinutes % 60;
  final s = a.inSeconds % 60;
  final buf = StringBuffer(neg ? '-P' : 'P');
  if (days > 0) buf.write('${days}D');
  if (h > 0 || m > 0 || s > 0 || days == 0) {
    buf.write('T');
    if (h > 0) buf.write('${h}H');
    if (m > 0) buf.write('${m}M');
    if (s > 0 || (h == 0 && m == 0)) buf.write('${s}S');
  }
  return buf.toString();
}

// ================= number bases =================

BigInt parseInBase(String text, int base) {
  if (base < 2 || base > 36) {
    throw const FormatException('Base must be 2–36');
  }
  var t = text.trim().toLowerCase().replaceAll('_', '').replaceAll(' ', '');
  if (t.startsWith('0x') && base == 16) t = t.substring(2);
  if (t.startsWith('0b') && base == 2) t = t.substring(2);
  if (t.startsWith('0o') && base == 8) t = t.substring(2);
  if (t.isEmpty) throw const FormatException('Enter a number');
  try {
    return BigInt.parse(t, radix: base);
  } on FormatException {
    throw FormatException('"$text" is not valid in base $base');
  }
}

String toBase(BigInt value, int base) {
  if (base < 2 || base > 36) {
    throw const FormatException('Base must be 2–36');
  }
  return value.toRadixString(base).toUpperCase();
}

// ================= time zones =================

enum DstRule { none, us, eu, egypt, australia, newZealand }

class ZoneDef {
  final String id;
  final String cityEn;
  final String cityAr;
  final int stdOffsetMinutes;
  final DstRule dst;
  const ZoneDef(
    this.id,
    this.cityEn,
    this.cityAr,
    this.stdOffsetMinutes, [
    this.dst = DstRule.none,
  ]);
  String get city => tr(cityAr, cityEn);
}

const zoneDefs = <ZoneDef>[
  ZoneDef('utc', 'UTC', 'UTC', 0),
  ZoneDef('cairo', 'Cairo', 'القاهرة', 120, DstRule.egypt),
  ZoneDef('riyadh', 'Riyadh', 'الرياض', 180),
  ZoneDef('dubai', 'Dubai', 'دبي', 240),
  ZoneDef('london', 'London', 'لندن', 0, DstRule.eu),
  ZoneDef('paris', 'Paris / Berlin', 'باريس / برلين', 60, DstRule.eu),
  ZoneDef('moscow', 'Moscow', 'موسكو', 180),
  ZoneDef('istanbul', 'Istanbul', 'إسطنبول', 180),
  ZoneDef('lagos', 'Lagos', 'لاغوس', 60),
  ZoneDef('johannesburg', 'Johannesburg', 'جوهانسبرغ', 120),
  ZoneDef('karachi', 'Karachi', 'كراتشي', 300),
  ZoneDef('delhi', 'Delhi / Mumbai', 'دلهي / مومباي', 330),
  ZoneDef('dhaka', 'Dhaka', 'دكا', 360),
  ZoneDef('bangkok', 'Bangkok', 'بانكوك', 420),
  ZoneDef('singapore', 'Singapore', 'سنغافورة', 480),
  ZoneDef('shanghai', 'Beijing / Shanghai', 'بكين / شنغهاي', 480),
  ZoneDef('tokyo', 'Tokyo', 'طوكيو', 540),
  ZoneDef('sydney', 'Sydney', 'سيدني', 600, DstRule.australia),
  ZoneDef('auckland', 'Auckland', 'أوكلاند', 720, DstRule.newZealand),
  ZoneDef('newyork', 'New York', 'نيويورك', -300, DstRule.us),
  ZoneDef('chicago', 'Chicago', 'شيكاغو', -360, DstRule.us),
  ZoneDef('denver', 'Denver', 'دنفر', -420, DstRule.us),
  ZoneDef('losangeles', 'Los Angeles', 'لوس أنجلوس', -480, DstRule.us),
  ZoneDef('toronto', 'Toronto', 'تورونتو', -300, DstRule.us),
  ZoneDef('mexicocity', 'Mexico City', 'مكسيكو سيتي', -360),
  ZoneDef('saopaulo', 'São Paulo', 'ساو باولو', -180),
];

ZoneDef zoneById(String id) =>
    zoneDefs.firstWhere((z) => z.id == id, orElse: () => zoneDefs.first);

DateTime _nthWeekdayUtc(int year, int month, int weekday, int n, int hourUtc) {
  var d = DateTime.utc(year, month, 1);
  while (d.weekday != weekday) {
    d = d.add(const Duration(days: 1));
  }
  d = d.add(Duration(days: 7 * (n - 1)));
  return DateTime.utc(d.year, d.month, d.day, hourUtc);
}

DateTime _lastWeekdayUtc(int year, int month, int weekday, int hourUtc) {
  var d = DateTime.utc(year, month + 1, 0);
  while (d.weekday != weekday) {
    d = d.subtract(const Duration(days: 1));
  }
  return DateTime.utc(d.year, d.month, d.day, hourUtc);
}

/// UTC offset (minutes) of [zone] at instant [utc] (must be UTC).
int zoneOffsetMinutes(ZoneDef zone, DateTime utc) {
  final std = zone.stdOffsetMinutes;
  if (zone.dst == DstRule.none) return std;
  final y = utc.year;
  bool inDst;
  switch (zone.dst) {
    case DstRule.us:
      // 2nd Sun Mar 02:00 local std → 1st Sun Nov 02:00 local DST.
      final start = _nthWeekdayUtc(y, 3, 7, 2, 2 - std ~/ 60);
      final end = _nthWeekdayUtc(y, 11, 7, 1, 2 - (std + 60) ~/ 60);
      inDst = !utc.isBefore(start) && utc.isBefore(end);
    case DstRule.eu:
      final start = _lastWeekdayUtc(y, 3, 7, 1);
      final end = _lastWeekdayUtc(y, 10, 7, 1);
      inDst = !utc.isBefore(start) && utc.isBefore(end);
    case DstRule.egypt:
      // Last Fri Apr 00:00 local → last Thu Oct 24:00 local (approx).
      final start = _lastWeekdayUtc(
        y,
        4,
        5,
        0,
      ).subtract(Duration(minutes: std));
      final end = _lastWeekdayUtc(
        y,
        10,
        4,
        0,
      ).add(const Duration(days: 1)).subtract(Duration(minutes: std + 60));
      inDst = !utc.isBefore(start) && utc.isBefore(end);
    case DstRule.australia:
      // 1st Sun Oct 02:00 std → 1st Sun Apr 03:00 DST (southern).
      final start = _nthWeekdayUtc(y, 10, 7, 1, 2 - std ~/ 60);
      final end = _nthWeekdayUtc(y, 4, 7, 1, 3 - (std + 60) ~/ 60);
      inDst = !utc.isBefore(start) || utc.isBefore(end);
    case DstRule.newZealand:
      final start = _lastWeekdayUtc(y, 9, 7, 2 - std ~/ 60);
      final end = _nthWeekdayUtc(y, 4, 7, 1, 3 - (std + 60) ~/ 60);
      inDst = !utc.isBefore(start) || utc.isBefore(end);
    case DstRule.none:
      inDst = false;
  }
  return inDst ? std + 60 : std;
}

/// Wall-clock time in [zone] for a UTC instant (returned as a UTC DateTime
/// whose fields are the wall time).
DateTime zoneWallTime(ZoneDef zone, DateTime utc) =>
    utc.add(Duration(minutes: zoneOffsetMinutes(zone, utc)));

/// Converts a wall time in [zone] to the UTC instant (iterative offset fix).
DateTime zoneWallToUtc(ZoneDef zone, DateTime wall) {
  var guess = DateTime.utc(
    wall.year,
    wall.month,
    wall.day,
    wall.hour,
    wall.minute,
    wall.second,
  );
  for (var i = 0; i < 3; i++) {
    final offset = zoneOffsetMinutes(zone, guess);
    final corrected = DateTime.utc(
      wall.year,
      wall.month,
      wall.day,
      wall.hour,
      wall.minute,
      wall.second,
    ).subtract(Duration(minutes: offset));
    if (corrected == guess) break;
    guess = corrected;
  }
  return guess;
}

String fmtOffset(int minutes) {
  final sign = minutes < 0 ? '-' : '+';
  final a = minutes.abs();
  return 'UTC$sign${(a ~/ 60).toString().padLeft(2, '0')}:${(a % 60).toString().padLeft(2, '0')}';
}

// ================= barcodes (drawn manually) =================

int ean13CheckDigit(String first12) {
  if (!RegExp(r'^\d{12}$').hasMatch(first12)) {
    throw const FormatException('EAN-13 needs 12 digits (check digit added)');
  }
  var sum = 0;
  for (var i = 0; i < 12; i++) {
    final d = int.parse(first12[i]);
    sum += i.isEven ? d : d * 3;
  }
  return (10 - sum % 10) % 10;
}

int upcCheckDigit(String first11) {
  if (!RegExp(r'^\d{11}$').hasMatch(first11)) {
    throw const FormatException('UPC-A needs 11 digits (check digit added)');
  }
  var sum = 0;
  for (var i = 0; i < 11; i++) {
    final d = int.parse(first11[i]);
    sum += i.isEven ? d * 3 : d;
  }
  return (10 - sum % 10) % 10;
}

/// Accepts 12 digits (adds check) or 13 (validates).
String completeEan13(String input) {
  final t = input.replaceAll(RegExp(r'[\s-]'), '');
  if (RegExp(r'^\d{12}$').hasMatch(t)) return '$t${ean13CheckDigit(t)}';
  if (RegExp(r'^\d{13}$').hasMatch(t)) {
    if (ean13CheckDigit(t.substring(0, 12)) != int.parse(t[12])) {
      throw const FormatException('Invalid EAN-13 check digit');
    }
    return t;
  }
  throw const FormatException('Enter 12 or 13 digits for EAN-13');
}

String completeUpc(String input) {
  final t = input.replaceAll(RegExp(r'[\s-]'), '');
  if (RegExp(r'^\d{11}$').hasMatch(t)) return '$t${upcCheckDigit(t)}';
  if (RegExp(r'^\d{12}$').hasMatch(t)) {
    if (upcCheckDigit(t.substring(0, 11)) != int.parse(t[11])) {
      throw const FormatException('Invalid UPC-A check digit');
    }
    return t;
  }
  throw const FormatException('Enter 11 or 12 digits for UPC-A');
}

const _eanL = [
  '0001101',
  '0011001',
  '0010011',
  '0111101',
  '0100011',
  '0110001',
  '0101111',
  '0111011',
  '0110111',
  '0001011',
];
const _eanG = [
  '0100111',
  '0110011',
  '0011011',
  '0100001',
  '0011101',
  '0111001',
  '0000101',
  '0010001',
  '0001001',
  '0010111',
];
const _eanR = [
  '1110010',
  '1100110',
  '1101100',
  '1000010',
  '1011100',
  '1001110',
  '1010000',
  '1000100',
  '1001000',
  '1110100',
];
const _eanParity = [
  'LLLLLL',
  'LLGLGG',
  'LLGGLG',
  'LLGGGL',
  'LGLLGG',
  'LGGLLG',
  'LGGGLL',
  'LGLGLG',
  'LGLGGL',
  'LGGLGL',
];

/// Module string ('1' = bar) for a complete 13-digit EAN-13.
String ean13Bits(String digits13) {
  final d = completeEan13(digits13);
  final parity = _eanParity[int.parse(d[0])];
  final buf = StringBuffer('101');
  for (var i = 0; i < 6; i++) {
    final digit = int.parse(d[1 + i]);
    buf.write(parity[i] == 'L' ? _eanL[digit] : _eanG[digit]);
  }
  buf.write('01010');
  for (var i = 0; i < 6; i++) {
    buf.write(_eanR[int.parse(d[7 + i])]);
  }
  buf.write('101');
  return buf.toString();
}

/// Module string for a complete 12-digit UPC-A.
String upcBits(String digits12) {
  final d = completeUpc(digits12);
  final buf = StringBuffer('101');
  for (var i = 0; i < 6; i++) {
    buf.write(_eanL[int.parse(d[i])]);
  }
  buf.write('01010');
  for (var i = 0; i < 6; i++) {
    buf.write(_eanR[int.parse(d[6 + i])]);
  }
  buf.write('101');
  return buf.toString();
}

// Code 128 element widths (bar,space,...) for values 0–106.
const _code128Widths = [
  '212222',
  '222122',
  '222221',
  '121223',
  '121322',
  '131222',
  '122213',
  '122312',
  '132212',
  '221213',
  '221312',
  '231212',
  '112232',
  '122132',
  '122231',
  '113222',
  '123122',
  '123221',
  '223211',
  '221132',
  '221231',
  '213212',
  '223112',
  '312131',
  '311222',
  '321122',
  '321221',
  '312212',
  '322112',
  '322211',
  '212123',
  '212321',
  '232121',
  '111323',
  '131123',
  '131321',
  '112313',
  '132113',
  '132311',
  '211313',
  '231113',
  '231311',
  '112133',
  '112331',
  '132131',
  '113123',
  '113321',
  '133121',
  '313121',
  '211331',
  '231131',
  '213113',
  '213311',
  '213131',
  '311123',
  '311321',
  '331121',
  '312113',
  '312311',
  '332111',
  '314111',
  '221411',
  '431111',
  '111224',
  '111422',
  '121124',
  '121421',
  '141122',
  '141221',
  '112214',
  '112412',
  '122114',
  '122411',
  '142112',
  '142211',
  '241211',
  '221114',
  '413111',
  '241112',
  '134111',
  '111242',
  '121142',
  '121241',
  '114212',
  '124112',
  '124211',
  '411212',
  '421112',
  '421211',
  '212141',
  '214121',
  '412121',
  '111143',
  '111341',
  '131141',
  '114113',
  '114311',
  '411113',
  '411311',
  '113141',
  '114131',
  '311141',
  '411131',
  '211412',
  '211214',
  '211232',
  '2331112',
];

/// Code 128 subset B values including start (104), checksum and stop (106).
List<int> code128Values(String data) {
  if (data.isEmpty) throw const FormatException('Enter barcode text');
  final values = <int>[104];
  for (final unit in data.codeUnits) {
    if (unit < 32 || unit > 126) {
      throw const FormatException(
        'Code 128 (subset B) supports printable ASCII only',
      );
    }
    values.add(unit - 32);
  }
  var sum = 104;
  for (var i = 1; i < values.length; i++) {
    sum += i * values[i];
  }
  values.add(sum % 103);
  values.add(106);
  return values;
}

String code128Bits(String data) {
  final buf = StringBuffer();
  for (final v in code128Values(data)) {
    final widths = _code128Widths[v];
    for (var i = 0; i < widths.length; i++) {
      buf.write((i.isEven ? '1' : '0') * int.parse(widths[i]));
    }
  }
  return buf.toString();
}

// Code 39 module patterns (wide element = 2 modules), start/stop '*'.
const _code39Patterns = <String, String>{
  '0': '101001101101',
  '1': '110100101011',
  '2': '101100101011',
  '3': '110110010101',
  '4': '101001101011',
  '5': '110100110101',
  '6': '101100110101',
  '7': '101001011011',
  '8': '110100101101',
  '9': '101100101101',
  'A': '110101001011',
  'B': '101101001011',
  'C': '110110100101',
  'D': '101011001011',
  'E': '110101100101',
  'F': '101101100101',
  'G': '101010011011',
  'H': '110101001101',
  'I': '101101001101',
  'J': '101011001101',
  'K': '110101010011',
  'L': '101101010011',
  'M': '110110101001',
  'N': '101011010011',
  'O': '110101101001',
  'P': '101101101001',
  'Q': '101010110011',
  'R': '110101011001',
  'S': '101101011001',
  'T': '101011011001',
  'U': '110010101011',
  'V': '100110101011',
  'W': '110011010101',
  'X': '100101101011',
  'Y': '110010110101',
  'Z': '100110110101',
  '-': '100101011011',
  '.': '110010101101',
  ' ': '100110101101',
  r'$': '100100100101',
  '/': '100100101001',
  '+': '100101001001',
  '%': '101001001001',
  '*': '100101101101',
};

String code39Bits(String data) {
  final t = data.toUpperCase();
  if (t.isEmpty) throw const FormatException('Enter barcode text');
  for (final ch in t.split('')) {
    if (!_code39Patterns.containsKey(ch) || ch == '*') {
      throw FormatException(
        'Code 39 supports A–Z, 0–9, - . space \$ / + % (got "$ch")',
      );
    }
  }
  return [
    '*',
    ...t.split(''),
    '*',
  ].map((c) => _code39Patterns[c]!).join('0'); // one-module inter-character gap
}

/// Returns (module bits, human-readable text under the bars).
(String, String) barcodeBits(String type, String data) {
  switch (type) {
    case 'ean13':
      final d = completeEan13(data);
      return (ean13Bits(d), d);
    case 'upc':
      final d = completeUpc(data);
      return (upcBits(d), d);
    case 'code39':
      return (code39Bits(data), '*${data.toUpperCase()}*');
    default:
      return (code128Bits(data), data);
  }
}

// ================= QR payloads =================

String _escWifi(String s) =>
    s.replaceAllMapped(RegExp(r'([\\;,":])'), (m) => '\\${m[1]}');

String wifiQrPayload({
  required String ssid,
  required String password,
  required String security, // WPA | WEP | nopass
  bool hidden = false,
}) {
  if (ssid.trim().isEmpty) throw const FormatException('Enter the SSID');
  final buf = StringBuffer('WIFI:T:$security;S:${_escWifi(ssid.trim())};');
  if (security != 'nopass') buf.write('P:${_escWifi(password)};');
  if (hidden) buf.write('H:true;');
  buf.write(';');
  return buf.toString();
}

String vcardPayload({
  required String name,
  String phone = '',
  String email = '',
  String org = '',
  String title = '',
  String url = '',
  String address = '',
  String note = '',
}) {
  if (name.trim().isEmpty) throw const FormatException('Enter a name');
  String esc(String s) => s
      .replaceAll('\\', '\\\\')
      .replaceAll('\n', '\\n')
      .replaceAll(',', '\\,')
      .replaceAll(';', '\\;');
  final lines = <String>[
    'BEGIN:VCARD',
    'VERSION:3.0',
    'FN:${esc(name.trim())}',
    'N:${esc(name.trim())};;;;',
    if (org.trim().isNotEmpty) 'ORG:${esc(org.trim())}',
    if (title.trim().isNotEmpty) 'TITLE:${esc(title.trim())}',
    if (phone.trim().isNotEmpty) 'TEL;TYPE=CELL:${esc(phone.trim())}',
    if (email.trim().isNotEmpty) 'EMAIL:${esc(email.trim())}',
    if (url.trim().isNotEmpty) 'URL:${esc(url.trim())}',
    if (address.trim().isNotEmpty) 'ADR:;;${esc(address.trim())};;;;',
    if (note.trim().isNotEmpty) 'NOTE:${esc(note.trim())}',
    'END:VCARD',
  ];
  return lines.join('\n');
}

// ================= QR decoding (clean images) =================
// Reed–Solomon block table from the QR specification (count, total, data)
// per version 1–40 × level L/M/Q/H — standard constants, same values the
// `qr` encoder package uses.
const _rsBlockTable = <List<int>>[
  [1, 26, 19],
  [1, 26, 16],
  [1, 26, 13],
  [1, 26, 9],
  [1, 44, 34],
  [1, 44, 28],
  [1, 44, 22],
  [1, 44, 16],
  [1, 70, 55],
  [1, 70, 44],
  [2, 35, 17],
  [2, 35, 13],
  [1, 100, 80],
  [2, 50, 32],
  [2, 50, 24],
  [4, 25, 9],
  [1, 134, 108],
  [2, 67, 43],
  [2, 33, 15, 2, 34, 16],
  [2, 33, 11, 2, 34, 12],
  [2, 86, 68],
  [4, 43, 27],
  [4, 43, 19],
  [4, 43, 15],
  [2, 98, 78],
  [4, 49, 31],
  [2, 32, 14, 4, 33, 15],
  [4, 39, 13, 1, 40, 14],
  [2, 121, 97],
  [2, 60, 38, 2, 61, 39],
  [4, 40, 18, 2, 41, 19],
  [4, 40, 14, 2, 41, 15],
  [2, 146, 116],
  [3, 58, 36, 2, 59, 37],
  [4, 36, 16, 4, 37, 17],
  [4, 36, 12, 4, 37, 13],
  [2, 86, 68, 2, 87, 69],
  [4, 69, 43, 1, 70, 44],
  [6, 43, 19, 2, 44, 20],
  [6, 43, 15, 2, 44, 16],
  [4, 101, 81],
  [1, 80, 50, 4, 81, 51],
  [4, 50, 22, 4, 51, 23],
  [3, 36, 12, 8, 37, 13],
  [2, 116, 92, 2, 117, 93],
  [6, 58, 36, 2, 59, 37],
  [4, 46, 20, 6, 47, 21],
  [7, 42, 14, 4, 43, 15],
  [4, 133, 107],
  [8, 59, 37, 1, 60, 38],
  [8, 44, 20, 4, 45, 21],
  [12, 33, 11, 4, 34, 12],
  [3, 145, 115, 1, 146, 116],
  [4, 64, 40, 5, 65, 41],
  [11, 36, 16, 5, 37, 17],
  [11, 36, 12, 5, 37, 13],
  [5, 109, 87, 1, 110, 88],
  [5, 65, 41, 5, 66, 42],
  [5, 54, 24, 7, 55, 25],
  [11, 36, 12, 7, 37, 13],
  [5, 122, 98, 1, 123, 99],
  [7, 73, 45, 3, 74, 46],
  [15, 43, 19, 2, 44, 20],
  [3, 45, 15, 13, 46, 16],
  [1, 135, 107, 5, 136, 108],
  [10, 74, 46, 1, 75, 47],
  [1, 50, 22, 15, 51, 23],
  [2, 42, 14, 17, 43, 15],
  [5, 150, 120, 1, 151, 121],
  [9, 69, 43, 4, 70, 44],
  [17, 50, 22, 1, 51, 23],
  [2, 42, 14, 19, 43, 15],
  [3, 141, 113, 4, 142, 114],
  [3, 70, 44, 11, 71, 45],
  [17, 47, 21, 4, 48, 22],
  [9, 39, 13, 16, 40, 14],
  [3, 135, 107, 5, 136, 108],
  [3, 67, 41, 13, 68, 42],
  [15, 54, 24, 5, 55, 25],
  [15, 43, 15, 10, 44, 16],
  [4, 144, 116, 4, 145, 117],
  [17, 68, 42],
  [17, 50, 22, 6, 51, 23],
  [19, 46, 16, 6, 47, 17],
  [2, 139, 111, 7, 140, 112],
  [17, 74, 46],
  [7, 54, 24, 16, 55, 25],
  [34, 37, 13],
  [4, 151, 121, 5, 152, 122],
  [4, 75, 47, 14, 76, 48],
  [11, 54, 24, 14, 55, 25],
  [16, 45, 15, 14, 46, 16],
  [6, 147, 117, 4, 148, 118],
  [6, 73, 45, 14, 74, 46],
  [11, 54, 24, 16, 55, 25],
  [30, 46, 16, 2, 47, 17],
  [8, 132, 106, 4, 133, 107],
  [8, 75, 47, 13, 76, 48],
  [7, 54, 24, 22, 55, 25],
  [22, 45, 15, 13, 46, 16],
  [10, 142, 114, 2, 143, 115],
  [19, 74, 46, 4, 75, 47],
  [28, 50, 22, 6, 51, 23],
  [33, 46, 16, 4, 47, 17],
  [8, 152, 122, 4, 153, 123],
  [22, 73, 45, 3, 74, 46],
  [8, 53, 23, 26, 54, 24],
  [12, 45, 15, 28, 46, 16],
  [3, 147, 117, 10, 148, 118],
  [3, 73, 45, 23, 74, 46],
  [4, 54, 24, 31, 55, 25],
  [11, 45, 15, 31, 46, 16],
  [7, 146, 116, 7, 147, 117],
  [21, 73, 45, 7, 74, 46],
  [1, 53, 23, 37, 54, 24],
  [19, 45, 15, 26, 46, 16],
  [5, 145, 115, 10, 146, 116],
  [19, 75, 47, 10, 76, 48],
  [15, 54, 24, 25, 55, 25],
  [23, 45, 15, 25, 46, 16],
  [13, 145, 115, 3, 146, 116],
  [2, 74, 46, 29, 75, 47],
  [42, 54, 24, 1, 55, 25],
  [23, 45, 15, 28, 46, 16],
  [17, 145, 115],
  [10, 74, 46, 23, 75, 47],
  [10, 54, 24, 35, 55, 25],
  [19, 45, 15, 35, 46, 16],
  [17, 145, 115, 1, 146, 116],
  [14, 74, 46, 21, 75, 47],
  [29, 54, 24, 19, 55, 25],
  [11, 45, 15, 46, 46, 16],
  [13, 145, 115, 6, 146, 116],
  [14, 74, 46, 23, 75, 47],
  [44, 54, 24, 7, 55, 25],
  [59, 46, 16, 1, 47, 17],
  [12, 151, 121, 7, 152, 122],
  [12, 75, 47, 26, 76, 48],
  [39, 54, 24, 14, 55, 25],
  [22, 45, 15, 41, 46, 16],
  [6, 151, 121, 14, 152, 122],
  [6, 75, 47, 34, 76, 48],
  [46, 54, 24, 10, 55, 25],
  [2, 45, 15, 64, 46, 16],
  [17, 152, 122, 4, 153, 123],
  [29, 74, 46, 14, 75, 47],
  [49, 54, 24, 10, 55, 25],
  [24, 45, 15, 46, 46, 16],
  [4, 152, 122, 18, 153, 123],
  [13, 74, 46, 32, 75, 47],
  [48, 54, 24, 14, 55, 25],
  [42, 45, 15, 32, 46, 16],
  [20, 147, 117, 4, 148, 118],
  [40, 75, 47, 7, 76, 48],
  [43, 54, 24, 22, 55, 25],
  [10, 45, 15, 67, 46, 16],
  [19, 148, 118, 6, 149, 119],
  [18, 75, 47, 31, 76, 48],
  [34, 54, 24, 34, 55, 25],
  [20, 45, 15, 61, 46, 16],
];

const _alignmentCenters = <List<int>>[
  [],
  [6, 18],
  [6, 22],
  [6, 26],
  [6, 30],
  [6, 34],
  [6, 22, 38],
  [6, 24, 42],
  [6, 26, 46],
  [6, 28, 50],
  [6, 30, 54],
  [6, 32, 58],
  [6, 34, 62],
  [6, 26, 46, 66],
  [6, 26, 48, 70],
  [6, 26, 50, 74],
  [6, 30, 54, 78],
  [6, 30, 56, 82],
  [6, 30, 58, 86],
  [6, 34, 62, 90],
  [6, 28, 50, 72, 94],
  [6, 26, 50, 74, 98],
  [6, 30, 54, 78, 102],
  [6, 28, 54, 80, 106],
  [6, 32, 58, 84, 110],
  [6, 30, 58, 86, 114],
  [6, 34, 62, 90, 118],
  [6, 26, 50, 74, 98, 122],
  [6, 30, 54, 78, 102, 126],
  [6, 26, 52, 78, 104, 130],
  [6, 30, 56, 82, 108, 134],
  [6, 34, 60, 86, 112, 138],
  [6, 30, 58, 86, 114, 142],
  [6, 34, 62, 90, 118, 146],
  [6, 30, 54, 78, 102, 126, 150],
  [6, 24, 50, 76, 102, 128, 154],
  [6, 28, 54, 80, 106, 132, 158],
  [6, 32, 58, 84, 110, 136, 162],
  [6, 26, 54, 82, 110, 138, 166],
  [6, 30, 58, 86, 114, 142, 170],
];

// GF(256) with primitive polynomial 0x11D, generator 2.
final _gfExp = () {
  final exp = List<int>.filled(512, 0);
  var x = 1;
  for (var i = 0; i < 255; i++) {
    exp[i] = x;
    x <<= 1;
    if (x & 0x100 != 0) x ^= 0x11d;
  }
  for (var i = 255; i < 512; i++) {
    exp[i] = exp[i - 255];
  }
  return exp;
}();
final _gfLog = () {
  final log = List<int>.filled(256, 0);
  for (var i = 0; i < 255; i++) {
    log[_gfExp[i]] = i;
  }
  return log;
}();

int _gfMul(int a, int b) =>
    a == 0 || b == 0 ? 0 : _gfExp[_gfLog[a] + _gfLog[b]];
int _gfDiv(int a, int b) => a == 0 ? 0 : _gfExp[(_gfLog[a] - _gfLog[b]) % 255];

/// Reed–Solomon error correction in place style: returns corrected copy of
/// [msg] (data+EC codewords) or throws if beyond correction capacity.
List<int> rsCorrect(List<int> msg, int ecCount) {
  int evalHigh(List<int> p, int x) {
    var y = 0;
    for (final c in p) {
      y = _gfMul(y, x) ^ c;
    }
    return y;
  }

  int evalLow(List<int> p, int x) {
    var y = 0;
    for (var i = p.length - 1; i >= 0; i--) {
      y = _gfMul(y, x) ^ p[i];
    }
    return y;
  }

  final synd = [for (var i = 0; i < ecCount; i++) evalHigh(msg, _gfExp[i])];
  if (synd.every((v) => v == 0)) return List.of(msg);

  // Berlekamp–Massey → error locator polynomial (low→high, constant 1).
  var c = <int>[1];
  var b = <int>[1];
  var l = 0;
  var m = 1;
  var bb = 1;
  for (var n = 0; n < synd.length; n++) {
    var d = synd[n];
    for (var i = 1; i <= l; i++) {
      d ^= _gfMul(c[i], synd[n - i]);
    }
    if (d == 0) {
      m++;
      continue;
    }
    final coef = _gfDiv(d, bb);
    final needed = b.length + m;
    final next = List<int>.filled(math.max(c.length, needed), 0);
    for (var i = 0; i < c.length; i++) {
      next[i] = c[i];
    }
    for (var i = 0; i < b.length; i++) {
      next[i + m] ^= _gfMul(coef, b[i]);
    }
    if (2 * l <= n) {
      b = c;
      bb = d;
      l = n + 1 - l;
      m = 1;
    } else {
      m++;
    }
    c = next;
  }
  final lambda = c;
  // Chien search: error at index k iff Lambda(alpha^-(n-1-k)) == 0.
  final n = msg.length;
  final errors = <(int, int, int)>[]; // (index, X, X^-1)
  for (var k = 0; k < n; k++) {
    final x = _gfExp[(n - 1 - k) % 255];
    final xInv = _gfDiv(1, x);
    if (evalLow(lambda, xInv) == 0) errors.add((k, x, xInv));
  }
  if (errors.length != l) {
    throw const FormatException('Too many errors to correct');
  }
  // Omega(x) = S(x)·Lambda(x) mod x^ec.
  final omega = List<int>.filled(ecCount, 0);
  for (var i = 0; i < synd.length; i++) {
    for (var j = 0; j < lambda.length && i + j < ecCount; j++) {
      omega[i + j] ^= _gfMul(synd[i], lambda[j]);
    }
  }
  // Formal derivative in characteristic 2.
  final lambdaDeriv = List<int>.filled(math.max(1, lambda.length - 1), 0);
  for (var i = 1; i < lambda.length; i++) {
    if (i.isOdd) lambdaDeriv[i - 1] = lambda[i];
  }
  final out = List.of(msg);
  for (final (k, x, xInv) in errors) {
    final magnitude = _gfDiv(
      _gfMul(x, evalLow(omega, xInv)),
      evalLow(lambdaDeriv, xInv),
    );
    out[k] ^= magnitude;
  }
  // Verify.
  for (var i = 0; i < ecCount; i++) {
    if (evalHigh(out, _gfExp[i]) != 0) {
      throw const FormatException('Too many errors to correct');
    }
  }
  return out;
}

int _bchFormatInfo(int data) {
  const g15 =
      (1 << 10) |
      (1 << 8) |
      (1 << 5) |
      (1 << 4) |
      (1 << 2) |
      (1 << 1) |
      (1 << 0);
  const mask = (1 << 14) | (1 << 12) | (1 << 10) | (1 << 4) | (1 << 1);
  var d = data << 10;
  int digit(int v) {
    var r = 0;
    while (v != 0) {
      r++;
      v >>= 1;
    }
    return r;
  }

  while (digit(d) - digit(g15) >= 0) {
    d ^= g15 << (digit(d) - digit(g15));
  }
  return ((data << 10) | d) ^ mask;
}

bool _maskBit(int mask, int row, int col) => switch (mask) {
  0 => (row + col).isEven,
  1 => row.isEven,
  2 => col % 3 == 0,
  3 => (row + col) % 3 == 0,
  4 => ((row ~/ 2) + (col ~/ 3)).isEven,
  5 => (row * col) % 2 + (row * col) % 3 == 0,
  6 => ((row * col) % 2 + (row * col) % 3).isEven,
  _ => ((row * col) % 3 + (row + col) % 2).isEven,
};

/// Decodes a sampled QR module matrix (true = dark, no quiet zone).
/// Throws FormatException if it is not a readable QR code.
String decodeQrModules(List<List<bool>> modules) {
  final n = modules.length;
  if (n < 21 || (n - 17) % 4 != 0 || modules.any((r) => r.length != n)) {
    throw const FormatException('Not a QR module matrix');
  }
  final version = (n - 17) ~/ 4;
  if (version > 40) throw const FormatException('QR version too large');

  // Format information: read both copies, nearest valid codeword wins.
  int readVertical() {
    var bits = 0;
    for (var i = 0; i < 15; i++) {
      final bool dark;
      if (i < 6) {
        dark = modules[i][8];
      } else if (i < 8) {
        dark = modules[i + 1][8];
      } else {
        dark = modules[n - 15 + i][8];
      }
      if (dark) bits |= 1 << i;
    }
    return bits;
  }

  int readHorizontal() {
    var bits = 0;
    for (var i = 0; i < 15; i++) {
      final bool dark;
      if (i < 8) {
        dark = modules[8][n - i - 1];
      } else if (i < 9) {
        dark = modules[8][15 - i];
      } else {
        dark = modules[8][15 - i - 1];
      }
      if (dark) bits |= 1 << i;
    }
    return bits;
  }

  var bestData = -1;
  var bestDist = 16;
  for (final candidate in [readVertical(), readHorizontal()]) {
    for (var data = 0; data < 32; data++) {
      final dist = _popCount(candidate ^ _bchFormatInfo(data));
      if (dist < bestDist) {
        bestDist = dist;
        bestData = data;
      }
    }
  }
  if (bestDist > 3) {
    throw const FormatException('QR format information unreadable');
  }
  final ecBits = bestData >> 3; // 1=L 0=M 3=Q 2=H
  final mask = bestData & 7;
  final levelIndex = switch (ecBits) {
    1 => 0,
    0 => 1,
    3 => 2,
    _ => 3,
  };

  // Function-module map.
  final function = List.generate(n, (_) => List<bool>.filled(n, false));
  void mark(int r, int c) {
    if (r >= 0 && r < n && c >= 0 && c < n) function[r][c] = true;
  }

  for (final (fr, fc) in [(0, 0), (0, n - 7), (n - 7, 0)]) {
    for (var r = -1; r <= 7; r++) {
      for (var c = -1; c <= 7; c++) {
        mark(fr + r, fc + c);
      }
    }
  }
  for (var i = 0; i < n; i++) {
    mark(6, i);
    mark(i, 6);
  }
  for (var i = 0; i < 9; i++) {
    mark(8, i);
    mark(i, 8);
  }
  for (var i = 0; i < 8; i++) {
    mark(8, n - 1 - i);
    mark(n - 1 - i, 8);
  }
  final centers = _alignmentCenters[version - 1];
  for (final r in centers) {
    for (final c in centers) {
      // Skip only the three centres that overlap finder patterns; centres
      // on the timing lines (row/col 6) are real alignment patterns.
      final overlapsFinder =
          (r <= 8 && c <= 8) ||
          (r <= 8 && c >= n - 9) ||
          (r >= n - 9 && c <= 8);
      if (overlapsFinder) continue;
      for (var dr = -2; dr <= 2; dr++) {
        for (var dc = -2; dc <= 2; dc++) {
          mark(r + dr, c + dc);
        }
      }
    }
  }
  if (version >= 7) {
    for (var r = 0; r < 6; r++) {
      for (var c = 0; c < 3; c++) {
        mark(r, n - 11 + c);
        mark(n - 11 + c, r);
      }
    }
  }

  // Zigzag read of data modules, unmasking.
  final bits = <int>[];
  var row = n - 1;
  var inc = -1;
  for (var col = n - 1; col > 0; col -= 2) {
    if (col == 6) col--;
    while (true) {
      for (var c = 0; c < 2; c++) {
        final cc = col - c;
        if (!function[row][cc]) {
          var dark = modules[row][cc];
          if (_maskBit(mask, row, cc)) dark = !dark;
          bits.add(dark ? 1 : 0);
        }
      }
      row += inc;
      if (row < 0 || row >= n) {
        row -= inc;
        inc = -inc;
        break;
      }
    }
  }
  final codewords = <int>[];
  for (var i = 0; i + 8 <= bits.length; i += 8) {
    var v = 0;
    for (var j = 0; j < 8; j++) {
      v = (v << 1) | bits[i + j];
    }
    codewords.add(v);
  }

  // De-interleave blocks and correct each.
  final table = _rsBlockTable[(version - 1) * 4 + levelIndex];
  final blocks = <(int, int)>[]; // (total, data)
  for (var i = 0; i < table.length; i += 3) {
    for (var j = 0; j < table[i]; j++) {
      blocks.add((table[i + 1], table[i + 2]));
    }
  }
  final totalCodewords = blocks.fold(0, (s, b) => s + b.$1);
  if (codewords.length < totalCodewords) {
    throw const FormatException('QR data truncated');
  }
  final blockData = List.generate(blocks.length, (_) => <int>[]);
  final blockEc = List.generate(blocks.length, (_) => <int>[]);
  var idx = 0;
  final maxData = blocks.map((b) => b.$2).reduce(math.max);
  for (var i = 0; i < maxData; i++) {
    for (var b = 0; b < blocks.length; b++) {
      if (i < blocks[b].$2) blockData[b].add(codewords[idx++]);
    }
  }
  final ecPerBlock = blocks.first.$1 - blocks.first.$2;
  for (var i = 0; i < ecPerBlock; i++) {
    for (var b = 0; b < blocks.length; b++) {
      blockEc[b].add(codewords[idx++]);
    }
  }
  final dataBytes = <int>[];
  for (var b = 0; b < blocks.length; b++) {
    final corrected = rsCorrect([...blockData[b], ...blockEc[b]], ecPerBlock);
    dataBytes.addAll(corrected.take(blocks[b].$2));
  }
  return _parseQrSegments(dataBytes, version);
}

int _popCount(int v) {
  var c = 0;
  var x = v;
  while (x != 0) {
    c += x & 1;
    x >>= 1;
  }
  return c;
}

String _parseQrSegments(List<int> data, int version) {
  var pos = 0; // bit position
  int read(int count) {
    if (pos + count > data.length * 8) {
      throw const FormatException('QR payload truncated');
    }
    var v = 0;
    for (var i = 0; i < count; i++) {
      final byte = data[(pos + i) ~/ 8];
      v = (v << 1) | ((byte >> (7 - (pos + i) % 8)) & 1);
    }
    pos += count;
    return v;
  }

  int countBits(int mode) {
    final group = version <= 9 ? 0 : (version <= 26 ? 1 : 2);
    return switch ((mode, group)) {
      (1, 0) => 10,
      (1, 1) => 12,
      (1, _) => 14,
      (2, 0) => 9,
      (2, 1) => 11,
      (2, _) => 13,
      (4, 0) => 8,
      (4, _) => 16,
      (8, 0) => 8,
      (8, 1) => 10,
      (8, _) => 12,
      _ => 0,
    };
  }

  const alnum = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ \$%*+-./:';
  final out = StringBuffer();
  while (data.length * 8 - pos >= 4) {
    final mode = read(4);
    if (mode == 0) break;
    switch (mode) {
      case 1: // numeric
        var count = read(countBits(1));
        while (count >= 3) {
          out.write(read(10).toString().padLeft(3, '0'));
          count -= 3;
        }
        if (count == 2) out.write(read(7).toString().padLeft(2, '0'));
        if (count == 1) out.write(read(4).toString());
      case 2: // alphanumeric
        var count = read(countBits(2));
        while (count >= 2) {
          final v = read(11);
          out.write(alnum[v ~/ 45]);
          out.write(alnum[v % 45]);
          count -= 2;
        }
        if (count == 1) out.write(alnum[read(6)]);
      case 4: // byte (UTF-8 assumed, Latin-1 fallback)
        final count = read(countBits(4));
        final bytes = [for (var i = 0; i < count; i++) read(8)];
        try {
          out.write(utf8.decode(bytes));
        } on FormatException {
          out.write(latin1.decode(bytes));
        }
      case 7: // ECI: skip assignment number
        final first = read(8);
        if (first & 0x80 != 0) {
          final second = read(8);
          if (first & 0xC0 == 0xC0) read(8);
          if (second < 0) throw const FormatException('Bad ECI');
        }
      case 3: // structured append
        read(16);
      case 5 || 9: // FNC1
        break;
      case 8:
        throw const FormatException('Kanji-mode QR codes are not supported');
      default:
        throw FormatException('Unsupported QR mode $mode');
    }
  }
  if (out.isEmpty) throw const FormatException('QR code has no readable text');
  return out.toString();
}

/// Decodes a QR code from image bytes. Works for clean, axis-aligned images
/// (screenshots, exported PNGs) where the QR fills most of the frame or is
/// the only dark content; tries all rotations and inverted colours.
String decodeQrImageBytes(Uint8List bytes) {
  final image = img.decodeImage(bytes);
  if (image == null) throw const FormatException('Could not read that image');
  final w = image.width;
  final h = image.height;
  // Grayscale + Otsu threshold.
  final gray = Uint8List(w * h);
  final hist = List<int>.filled(256, 0);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = image.getPixel(x, y);
      final lum = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(
        0,
        255,
      );
      gray[y * w + x] = lum;
      hist[lum]++;
    }
  }
  var threshold = 128;
  var bestVariance = -1.0;
  final total = w * h;
  var sumAll = 0;
  for (var i = 0; i < 256; i++) {
    sumAll += i * hist[i];
  }
  var sumB = 0;
  var weightB = 0;
  for (var t = 0; t < 256; t++) {
    weightB += hist[t];
    if (weightB == 0) continue;
    final weightF = total - weightB;
    if (weightF == 0) break;
    sumB += t * hist[t];
    final meanB = sumB / weightB;
    final meanF = (sumAll - sumB) / weightF;
    final variance = weightB * weightF * (meanB - meanF) * (meanB - meanF);
    if (variance > bestVariance) {
      bestVariance = variance;
      threshold = t;
    }
  }

  for (final inverted in [false, true]) {
    bool isDark(int x, int y) {
      final dark = gray[y * w + x] <= threshold;
      return inverted ? !dark : dark;
    }

    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (isDark(x, y)) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < 0) continue;
    final boxW = maxX - minX + 1;
    final boxH = maxY - minY + 1;
    if ((boxW - boxH).abs() > math.max(boxW, boxH) * 0.15) continue;

    // Try every version; score by finder/timing pattern match, then decode
    // the best candidates (all rotations).
    final candidates = <(double, List<List<bool>>)>[];
    for (var n = 21; n <= 177; n += 4) {
      if (boxW < n) break; // need at least ~1px per module
      final modules = List.generate(n, (r) {
        return List.generate(n, (c) {
          final x = minX + ((c + 0.5) * boxW / n).floor().clamp(0, boxW - 1);
          final y = minY + ((r + 0.5) * boxH / n).floor().clamp(0, boxH - 1);
          return isDark(x, y);
        });
      });
      final score = _finderScore(modules);
      if (score > 0.85) candidates.add((score, modules));
    }
    candidates.sort((a, b) => b.$1.compareTo(a.$1));
    for (final (_, modules) in candidates.take(6)) {
      var m = modules;
      for (var rot = 0; rot < 4; rot++) {
        try {
          return decodeQrModules(m);
        } on FormatException {
          m = _rotateModules(m);
        }
      }
    }
  }
  throw const FormatException(
    'No QR code found. Use a clean, straight-on image where the QR code '
    'fills most of the frame (screenshot or exported PNG).',
  );
}

List<List<bool>> _rotateModules(List<List<bool>> m) {
  final n = m.length;
  return List.generate(n, (r) => List.generate(n, (c) => m[n - 1 - c][r]));
}

double _finderScore(List<List<bool>> m) {
  final n = m.length;
  var match = 0;
  var total = 0;
  bool finderExpected(int r, int c) {
    // 7x7 finder pattern.
    if (r == 0 || r == 6 || c == 0 || c == 6) return true;
    if (r >= 2 && r <= 4 && c >= 2 && c <= 4) return true;
    return false;
  }

  for (final (fr, fc) in [(0, 0), (0, n - 7), (n - 7, 0)]) {
    for (var r = 0; r < 7; r++) {
      for (var c = 0; c < 7; c++) {
        total++;
        if (m[fr + r][fc + c] == finderExpected(r, c)) match++;
      }
    }
  }
  for (var i = 8; i < n - 8; i++) {
    total += 2;
    if (m[6][i] == i.isEven) match++;
    if (m[i][6] == i.isEven) match++;
  }
  return total == 0 ? 0 : match / total;
}

// ================= shared UI framework =================

Widget _sp([double h = 14]) => SizedBox(height: h);

Widget _label(String s) => Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: Text(s, style: const TextStyle(fontWeight: FontWeight.w700)),
);

Widget _note(String s) => Padding(
  padding: const EdgeInsets.only(top: 14),
  child: Text(s, style: const TextStyle(fontSize: 12.5, color: Colors.grey)),
);

Widget _actions(List<Widget> buttons) =>
    Wrap(spacing: 10, runSpacing: 10, children: buttons);

Widget _textField(
  TextEditingController controller,
  String label, {
  TextInputType? keyboard,
  int maxLines = 1,
  ValueChanged<String>? onChanged,
  String? hint,
}) {
  return TextField(
    controller: controller,
    keyboardType: keyboard,
    maxLines: maxLines,
    onChanged: onChanged,
    decoration: fieldDeco(label, hint: hint),
  );
}

class CalcField {
  final String key;
  final String ar;
  final String en;
  final String initial;
  final bool text; // free text (date, list, ...) instead of a number
  final bool multiline;
  final String? hint;
  const CalcField(
    this.key,
    this.ar,
    this.en, {
    this.initial = '',
    this.text = false,
    this.multiline = false,
    this.hint,
  });
}

class CalcOption {
  final String key;
  final String ar;
  final String en;
  final List<(String, String, String)> options; // (value, ar, en)
  final String initial;
  const CalcOption(
    this.key,
    this.ar,
    this.en,
    this.options, {
    this.initial = '',
  });
  String get start => initial.isEmpty ? options.first.$1 : initial;
}

typedef CalcCompute = String Function(
  Map<String, double> v,
  Map<String, String> raw,
  Map<String, String> opts,
);

/// Generic calculator: fields + options → live result with copy/share.
class CalcScreen extends StatefulWidget {
  final String titleAr;
  final String titleEn;
  final List<CalcField> fields;
  final List<CalcOption> options;
  final CalcCompute compute;
  final String? noteAr;
  final String? noteEn;
  const CalcScreen({
    super.key,
    required this.titleAr,
    required this.titleEn,
    required this.fields,
    this.options = const [],
    required this.compute,
    this.noteAr,
    this.noteEn,
  });

  @override
  State<CalcScreen> createState() => _CalcScreenState();
}

class _CalcScreenState extends State<CalcScreen> {
  late final Map<String, TextEditingController> _controllers = {
    for (final f in widget.fields)
      f.key: TextEditingController(text: f.initial),
  };
  late final Map<String, String> _opts = {
    for (final o in widget.options) o.key: o.start,
  };

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  String get _result {
    final v = <String, double>{};
    final raw = <String, String>{};
    for (final f in widget.fields) {
      final text = _controllers[f.key]!.text.trim();
      raw[f.key] = text;
      if (!f.text) {
        if (text.isEmpty) {
          return tr('املأ كل الحقول', 'Fill in every field');
        }
        final parsed = double.tryParse(text.replaceAll(',', ''));
        if (parsed == null) {
          return tr('قيمة غير صالحة في: ${f.ar}', 'Invalid number in: ${f.en}');
        }
        v[f.key] = parsed;
      }
    }
    try {
      return widget.compute(v, raw, _opts);
    } on FormatException catch (e) {
      return '⚠ ${e.message}';
    } catch (e) {
      return '⚠ $e';
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          for (final o in widget.options) ...[
            _label(tr(o.ar, o.en)),
            if (o.options.length <= 4)
              SegControl<String>(
                options: [
                  for (final opt in o.options) (opt.$1, tr(opt.$2, opt.$3)),
                ],
                value: _opts[o.key]!,
                onChanged: (v) => setState(() => _opts[o.key] = v),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final opt in o.options)
                    ChoiceChip(
                      label: Text(tr(opt.$2, opt.$3)),
                      selected: _opts[o.key] == opt.$1,
                      onSelected: (_) => setState(() => _opts[o.key] = opt.$1),
                    ),
                ],
              ),
            _sp(14),
          ],
          for (final f in widget.fields) ...[
            _textField(
              _controllers[f.key]!,
              tr(f.ar, f.en),
              hint: f.hint,
              maxLines: f.multiline ? 4 : 1,
              keyboard: f.text
                  ? (f.multiline ? TextInputType.multiline : TextInputType.text)
                  : const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
              onChanged: (_) => setState(() {}),
            ),
            _sp(12),
          ],
          _label(tr('النتيجة', 'Result')),
          OutputBox(text: result, maxLines: 30),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('نسخ النتيجة', 'Copy result'),
              icon: Icons.copy,
              onTap: () => copyText(context, result),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: () => shareText(result),
            ),
          ]),
          if (widget.noteEn != null)
            _note(tr(widget.noteAr ?? widget.noteEn!, widget.noteEn!)),
        ],
      ),
    );
  }
}

CalcField _num(String key, String ar, String en, String initial) =>
    CalcField(key, ar, en, initial: initial);
CalcField _txt(
  String key,
  String ar,
  String en,
  String initial, {
  bool multiline = false,
  String? hint,
}) => CalcField(
  key,
  ar,
  en,
  initial: initial,
  text: true,
  multiline: multiline,
  hint: hint,
);

String _today() => fmtDate(DateTime.now());
String _nowText() => fmtDateTime(DateTime.now()).substring(0, 16);

// ================= unit converters =================

/// Extra units beyond engines.dart UnitCat, merged at runtime.
const _extraUnits = <String, Map<String, double>>{
  'length': {'nmi': 1852, 'AU': 149597870700},
  'mass': {'stone': 6.35029318, 'ton (US)': 907.18474, 'carat': 0.0002},
  'volume': {
    'tsp': 0.00492892,
    'tbsp': 0.0147868,
    'fl oz': 0.0295735,
    'pt': 0.473176,
    'qt': 0.946353,
    'cm3': 0.001,
  },
  'area': {
    'in2': 0.00064516,
    'yd2': 0.836127,
    'mi2': 2589988.11,
    'feddan': 4200.83,
    'dunum': 1000,
  },
  'speed': {'ft/s': 0.3048, 'c': 299792458},
  'data': {'bit': 0.125, 'TB': 1e12, 'PB': 1e15, 'TiB': 1099511627776},
};

class UnitConverterScreen extends StatefulWidget {
  final String titleAr;
  final String titleEn;
  final String catId; // UnitCat id, or 'temperature'
  const UnitConverterScreen({
    super.key,
    required this.titleAr,
    required this.titleEn,
    required this.catId,
  });

  @override
  State<UnitConverterScreen> createState() => _UnitConverterScreenState();
}

class _UnitConverterScreenState extends State<UnitConverterScreen> {
  final _controller = TextEditingController(text: '1');
  late String _from;
  late String _to;

  bool get _isTemp => widget.catId == 'temperature';
  Map<String, double> get _factors {
    if (_isTemp) return const {'°C': 1, '°F': 1, 'K': 1, '°R': 1};
    final cat = unitCats.firstWhere((c) => c.id == widget.catId);
    return {...cat.factors, ...?_extraUnits[widget.catId]};
  }

  @override
  void initState() {
    super.initState();
    final keys = _factors.keys.toList();
    _from = _isTemp ? '°C' : keys[math.min(2, keys.length - 1)];
    _to = _isTemp ? '°F' : keys.firstWhere((k) => k != _from);
    if (widget.catId == 'length') {
      _from = 'km';
      _to = 'mi';
    } else if (widget.catId == 'mass') {
      _from = 'kg';
      _to = 'lb';
    } else if (widget.catId == 'data') {
      _from = 'MB';
      _to = 'MiB';
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _convert(double v, String from, String to) {
    if (_isTemp) {
      double toC(double x, String u) => switch (u) {
        '°C' => x,
        '°F' => (x - 32) * 5 / 9,
        'K' => x - 273.15,
        _ => (x - 491.67) * 5 / 9, // °R
      };
      final c = toC(v, from);
      return switch (to) {
        '°C' => c,
        '°F' => c * 9 / 5 + 32,
        'K' => c + 273.15,
        _ => (c + 273.15) * 9 / 5,
      };
    }
    return v * _factors[from]! / _factors[to]!;
  }

  Widget _unitDropdown(String value, ValueChanged<String> onChanged) {
    return DropdownButtonFormField<String>(
      initialValue: value,
      decoration: fieldDeco(tr('الوحدة', 'Unit')),
      items: [
        for (final u in _factors.keys)
          DropdownMenuItem(value: u, child: Text(u)),
      ],
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final value = double.tryParse(_controller.text.replaceAll(',', ''));
    final result = value == null ? null : _convert(value, _from, _to);
    final all = value == null
        ? ''
        : _factors.keys
              .map((u) => '${fmtN(_convert(value, _from, u), 10)} $u')
              .join('\n');
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          _textField(
            _controller,
            tr('القيمة', 'Value'),
            keyboard: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
          _sp(14),
          Row(
            children: [
              Expanded(
                child: _unitDropdown(_from, (v) => setState(() => _from = v)),
              ),
              IconButton(
                icon: const Icon(Icons.swap_horiz),
                tooltip: tr('تبديل', 'Swap'),
                onPressed: () => setState(() {
                  final t = _from;
                  _from = _to;
                  _to = t;
                }),
              ),
              Expanded(
                child: _unitDropdown(_to, (v) => setState(() => _to = v)),
              ),
            ],
          ),
          _sp(18),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(20),
            child: Text(
              result == null
                  ? tr('أدخل قيمة صالحة', 'Enter a valid value')
                  : '${fmtN(value!, 10)} $_from = ${fmtN(result, 10)} $_to',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              textAlign: TextAlign.center,
            ),
          ),
          _sp(16),
          _label(tr('كل الوحدات', 'All units')),
          OutputBox(text: all, maxLines: 20),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: result == null
                  ? null
                  : () => copyText(
                      context,
                      '${fmtN(value!, 10)} $_from = ${fmtN(result, 10)} $_to',
                    ),
            ),
          ]),
        ],
      ),
    );
  }
}

// ================= barcode / QR screens =================

class _BarcodePainter extends CustomPainter {
  final String bits;
  const _BarcodePainter(this.bits);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final paint = Paint()..color = Colors.black;
    final module = size.width / bits.length;
    for (var i = 0; i < bits.length; i++) {
      if (bits[i] == '1') {
        canvas.drawRect(
          Rect.fromLTWH(i * module, 0, module + 0.5, size.height),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BarcodePainter old) => old.bits != bits;
}

class BarcodeScreen extends StatefulWidget {
  final String titleAr;
  final String titleEn;
  final String initialType; // code128 | ean13 | upc | code39
  final bool lockType;
  const BarcodeScreen({
    super.key,
    required this.titleAr,
    required this.titleEn,
    this.initialType = 'code128',
    this.lockType = false,
  });

  @override
  State<BarcodeScreen> createState() => _BarcodeScreenState();
}

class _BarcodeScreenState extends State<BarcodeScreen> {
  late String _type = widget.initialType;
  late final TextEditingController _controller = TextEditingController(
    text: switch (widget.initialType) {
      'ean13' => '590123412345',
      'upc' => '03600029145',
      'code39' => 'TOOLBOX-1',
      _ => 'Toolbox-123',
    },
  );
  final _boundaryKey = GlobalKey();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  (String, String)? get _barcode {
    try {
      return barcodeBits(_type, _controller.text.trim());
    } on FormatException {
      return null;
    }
  }

  String? get _error {
    try {
      barcodeBits(_type, _controller.text.trim());
      return null;
    } on FormatException catch (e) {
      return e.message;
    }
  }

  Future<void> _export({required bool share}) async {
    final png = await capturePng(_boundaryKey, pixelRatio: 4);
    if (png == null) return;
    if (share) {
      await shareBytes(png, 'barcode.png', mimeType: 'image/png');
    } else if (mounted) {
      await saveBytes(context, png, 'barcode.png', mimeType: 'image/png');
    }
  }

  @override
  Widget build(BuildContext context) {
    final barcode = _barcode;
    return ToolScaffold(
      title: tr(widget.titleAr, widget.titleEn),
      child: ToolBody(
        children: [
          if (!widget.lockType) ...[
            _label(tr('النوع', 'Type')),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final t in const [
                  ('code128', 'Code 128'),
                  ('ean13', 'EAN-13'),
                  ('upc', 'UPC-A'),
                  ('code39', 'Code 39'),
                ])
                  ChoiceChip(
                    label: Text(t.$2),
                    selected: _type == t.$1,
                    onSelected: (_) => setState(() => _type = t.$1),
                  ),
              ],
            ),
            _sp(14),
          ],
          _textField(
            _controller,
            tr('محتوى الباركود', 'Barcode content'),
            onChanged: (_) => setState(() {}),
            hint: switch (_type) {
              'ean13' => '12 digits (check digit auto)',
              'upc' => '11 digits (check digit auto)',
              'code39' => r'A-Z 0-9 - . space $ / + %',
              _ => 'Printable ASCII',
            },
          ),
          _sp(18),
          if (barcode == null)
            Glass(
              radius: 18,
              padding: const EdgeInsets.all(20),
              child: Text(
                _error ?? tr('محتوى غير صالح', 'Invalid content'),
                textAlign: TextAlign.center,
              ),
            )
          else
            RepaintBoundary(
              key: _boundaryKey,
              child: Container(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  children: [
                    CustomPaint(
                      size: const Size(double.infinity, 130),
                      painter: _BarcodePainter(barcode.$1),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      barcode.$2,
                      style: const TextStyle(
                        color: Colors.black,
                        fontFamily: 'monospace',
                        fontSize: 17,
                        letterSpacing: 2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          _sp(18),
          _actions([
            PrimaryButton(
              label: tr('حفظ PNG', 'Save PNG'),
              icon: Icons.save,
              onTap: barcode == null ? null : () => _export(share: false),
            ),
            GhostButton(
              label: tr('مشاركة PNG', 'Share PNG'),
              icon: Icons.share,
              onTap: barcode == null ? null : () => _export(share: true),
            ),
          ]),
          _note(
            tr(
              'يُرسم الباركود محلياً بالكامل (Code 128-B / EAN-13 / UPC-A / Code 39 بدون رقم تحقق اختياري).',
              'Drawn fully on-device (Code 128-B / EAN-13 / UPC-A / Code 39 without the optional mod-43 check digit).',
            ),
          ),
        ],
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrImage image;
  const _QrPainter(this.image);
  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cell = size.width / n;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final paint = Paint()..color = Colors.black;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (image.isDark(r, c)) {
          canvas.drawRect(
            Rect.fromLTWH(c * cell, r * cell, cell + 0.5, cell + 0.5),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}

/// Shared QR display + export used by Wi-Fi / vCard tools.
Widget qrPreview({
  required BuildContext context,
  required String? payload,
  required String? error,
  required GlobalKey boundaryKey,
  required String fileName,
}) {
  QrImage? qr;
  if (payload != null && payload.isNotEmpty) {
    try {
      qr = QrImage(
        QrCode.fromData(
          data: payload,
          errorCorrectLevel: QrErrorCorrectLevel.M,
        ),
      );
    } catch (_) {
      qr = null;
    }
  }
  Future<void> export({required bool share}) async {
    final png = await capturePng(boundaryKey, pixelRatio: 4);
    if (png == null) return;
    if (share) {
      await shareBytes(png, fileName, mimeType: 'image/png');
    } else if (context.mounted) {
      await saveBytes(context, png, fileName, mimeType: 'image/png');
    }
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Center(
        child: qr == null
            ? Glass(
                radius: 18,
                padding: const EdgeInsets.all(24),
                child: Text(
                  error ??
                      tr(
                        'أدخل البيانات لعرض رمز QR',
                        'Enter the details to show a QR code',
                      ),
                  textAlign: TextAlign.center,
                ),
              )
            : RepaintBoundary(
                key: boundaryKey,
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: CustomPaint(
                    size: const Size(260, 260),
                    painter: _QrPainter(qr),
                  ),
                ),
              ),
      ),
      _sp(12),
      OutputBox(text: payload ?? '', maxLines: 8),
      _sp(16),
      _actions([
        PrimaryButton(
          label: tr('حفظ PNG', 'Save PNG'),
          icon: Icons.save,
          onTap: qr == null ? null : () => export(share: false),
        ),
        GhostButton(
          label: tr('مشاركة PNG', 'Share PNG'),
          icon: Icons.share,
          onTap: qr == null ? null : () => export(share: true),
        ),
        GhostButton(
          label: tr('نسخ المحتوى', 'Copy payload'),
          icon: Icons.copy,
          onTap: payload == null || payload.isEmpty
              ? null
              : () => copyText(context, payload),
        ),
      ]),
    ],
  );
}

class WifiQrScreen extends StatefulWidget {
  const WifiQrScreen({super.key});
  @override
  State<WifiQrScreen> createState() => _WifiQrScreenState();
}

class _WifiQrScreenState extends State<WifiQrScreen> {
  final _ssid = TextEditingController();
  final _password = TextEditingController();
  String _security = 'WPA';
  bool _hidden = false;
  final _boundaryKey = GlobalKey();

  @override
  void dispose() {
    _ssid.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String? payload;
    String? error;
    try {
      payload = wifiQrPayload(
        ssid: _ssid.text,
        password: _password.text,
        security: _security,
        hidden: _hidden,
      );
    } on FormatException catch (e) {
      error = e.message;
    }
    return ToolScaffold(
      title: tr('رمز QR للواي فاي', 'Wi-Fi QR Code'),
      child: ToolBody(
        children: [
          _textField(
            _ssid,
            tr('اسم الشبكة (SSID)', 'Network name (SSID)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          _label(tr('نوع الحماية', 'Security')),
          SegControl<String>(
            options: [
              ('WPA', 'WPA/WPA2'),
              ('WEP', 'WEP'),
              ('nopass', tr('مفتوحة', 'Open')),
            ],
            value: _security,
            onChanged: (v) => setState(() => _security = v),
          ),
          if (_security != 'nopass') ...[
            _sp(12),
            _textField(
              _password,
              tr('كلمة مرور الشبكة', 'Wi-Fi password'),
              onChanged: (_) => setState(() {}),
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('شبكة مخفية', 'Hidden network')),
            value: _hidden,
            onChanged: (v) => setState(() => _hidden = v),
          ),
          _sp(8),
          qrPreview(
            context: context,
            payload: payload,
            error: error,
            boundaryKey: _boundaryKey,
            fileName: 'wifi-qr.png',
          ),
        ],
      ),
    );
  }
}

class VcardQrScreen extends StatefulWidget {
  const VcardQrScreen({super.key});
  @override
  State<VcardQrScreen> createState() => _VcardQrScreenState();
}

class _VcardQrScreenState extends State<VcardQrScreen> {
  final _controllers = <String, TextEditingController>{
    for (final k in [
      'name',
      'phone',
      'email',
      'org',
      'title',
      'url',
      'address',
      'note',
    ])
      k: TextEditingController(),
  };
  final _boundaryKey = GlobalKey();

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _field(String key, String ar, String en, {TextInputType? keyboard}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _textField(
        _controllers[key]!,
        tr(ar, en),
        keyboard: keyboard,
        onChanged: (_) => setState(() {}),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    String c(String k) => _controllers[k]!.text;
    String? payload;
    String? error;
    try {
      payload = vcardPayload(
        name: c('name'),
        phone: c('phone'),
        email: c('email'),
        org: c('org'),
        title: c('title'),
        url: c('url'),
        address: c('address'),
        note: c('note'),
      );
    } on FormatException catch (e) {
      error = e.message;
    }
    return ToolScaffold(
      title: tr('رمز QR لجهة اتصال (vCard)', 'Contact QR Code (vCard)'),
      child: ToolBody(
        children: [
          _field('name', 'الاسم الكامل', 'Full name'),
          _field('phone', 'الهاتف', 'Phone', keyboard: TextInputType.phone),
          _field(
            'email',
            'البريد الإلكتروني',
            'Email',
            keyboard: TextInputType.emailAddress,
          ),
          _field('org', 'الشركة / المؤسسة', 'Company / organisation'),
          _field('title', 'المسمى الوظيفي', 'Job title'),
          _field('url', 'الموقع', 'Website', keyboard: TextInputType.url),
          _field('address', 'العنوان', 'Address'),
          _field('note', 'ملاحظة', 'Note'),
          _sp(6),
          qrPreview(
            context: context,
            payload: payload,
            error: error,
            boundaryKey: _boundaryKey,
            fileName: 'contact-qr.png',
          ),
        ],
      ),
    );
  }
}

class QrScannerScreen extends StatefulWidget {
  final PickedInput? input;
  const QrScannerScreen({super.key, this.input});
  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  String? _fileName;
  String? _result;
  String? _error;
  Uint8List? _preview;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _fileName = widget.input!.name;
      _decode(widget.input!.bytes);
    }
  }

  void _decode(Uint8List bytes) {
    _preview = bytes;
    try {
      _result = decodeQrImageBytes(bytes);
      _error = null;
    } on FormatException catch (e) {
      _result = null;
      _error = e.message;
    }
  }

  Future<void> _pick() async {
    final picked = await pickOne(
      extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
    );
    if (picked == null || !mounted) return;
    setState(() {
      _fileName = picked.name;
      _decode(picked.bytes);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('ماسح رموز QR', 'QR Code Scanner'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر صورة فيها رمز QR', 'Pick an image with a QR code'),
            fileName: _fileName,
            onPick: _pick,
          ),
          if (_preview != null) ...[
            _sp(16),
            Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: Image.memory(
                  _preview!,
                  height: 220,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
          ],
          _sp(16),
          _label(tr('المحتوى المفكوك', 'Decoded content')),
          OutputBox(
            text:
                _result ??
                _error ??
                tr('لم يتم فك أي رمز بعد', 'Nothing decoded yet'),
            maxLines: 12,
          ),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('نسخ المحتوى', 'Copy content'),
              icon: Icons.copy,
              onTap: _result == null ? null : () => copyText(context, _result!),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: _result == null ? null : () => shareText(_result!),
            ),
          ]),
          _note(
            tr(
              'يفك الرموز من صور نظيفة مستقيمة (لقطة شاشة أو PNG مُصدَّر) يملأ فيها الرمز معظم الإطار، مع تصحيح أخطاء Reed–Solomon. لا توجد كاميرا في التطبيق، والصور الملتقطة بزاوية غير مدعومة.',
              'Decodes clean, straight-on images (screenshots or exported PNGs) where the QR fills most of the frame, with Reed–Solomon error correction. There is no camera in the app, and angled photos are not supported.',
            ),
          ),
        ],
      ),
    );
  }
}

// ================= live clock / timer screens =================

class UnixTimestampScreen extends StatefulWidget {
  const UnixTimestampScreen({super.key});
  @override
  State<UnixTimestampScreen> createState() => _UnixTimestampScreenState();
}

class _UnixTimestampScreenState extends State<UnixTimestampScreen> {
  Timer? _timer;
  DateTime _now = DateTime.now();
  final _input = TextEditingController();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _input.dispose();
    super.dispose();
  }

  String get _converted {
    final t = _input.text.trim();
    if (t.isEmpty) return '';
    final v = int.tryParse(t);
    if (v == null) {
      // Maybe a date → epoch.
      try {
        final d = parseDateFlex(t);
        return '${tr('ثوانٍ', 'Seconds')}: ${d.millisecondsSinceEpoch ~/ 1000}\n'
            '${tr('ميلي ثانية', 'Milliseconds')}: ${d.millisecondsSinceEpoch}';
      } on FormatException catch (e) {
        return '⚠ ${e.message}';
      }
    }
    final digits = t.replaceAll('-', '').length;
    final ms = digits <= 10
        ? v * 1000
        : digits <= 13
        ? v
        : digits <= 16
        ? v ~/ 1000
        : v ~/ 1000000;
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${tr('محلي', 'Local')}: ${fmtDateTime(d)}\n'
        'UTC: ${fmtDateTime(d.toUtc())}\n'
        'ISO 8601: ${d.toUtc().toIso8601String()}\n'
        '${tr('نسبي', 'Relative')}: ${relativeTime(d, DateTime.now(), ar: AppState.isAr)}';
  }

  @override
  Widget build(BuildContext context) {
    final epochS = _now.millisecondsSinceEpoch ~/ 1000;
    final lines =
        '${tr('الآن (ثوانٍ)', 'Now (seconds)')}: $epochS\n'
        '${tr('الآن (ميلي ثانية)', 'Now (milliseconds)')}: ${_now.millisecondsSinceEpoch}\n'
        '${tr('محلي', 'Local')}: ${fmtDateTime(_now)}\n'
        'UTC: ${fmtDateTime(_now.toUtc())}\n'
        'ISO 8601: ${_now.toUtc().toIso8601String()}';
    return ToolScaffold(
      title: tr('الطابع الزمني يونكس', 'Unix Timestamp'),
      child: ToolBody(
        children: [
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(20),
            child: Text(
              '$epochS',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                fontFamily: 'monospace',
              ),
            ),
          ),
          _sp(14),
          OutputBox(text: lines, maxLines: 8),
          _sp(14),
          _actions([
            PrimaryButton(
              label: tr('نسخ الثواني', 'Copy seconds'),
              icon: Icons.copy,
              onTap: () => copyText(context, '$epochS'),
            ),
          ]),
          _sp(20),
          _label(tr('تحويل', 'Convert')),
          _textField(
            _input,
            tr('طابع زمني أو تاريخ', 'Timestamp or date'),
            hint: '1735689600  /  2026-01-01 12:00',
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          OutputBox(text: _converted, maxLines: 8),
          _note(
            tr(
              'يُكتشف تلقائياً: ثوانٍ (١٠ أرقام)، ميلي (١٣)، ميكرو (١٦)، نانو (١٩).',
              'Auto-detects seconds (10 digits), milliseconds (13), microseconds (16), nanoseconds (19).',
            ),
          ),
        ],
      ),
    );
  }
}

class CountdownScreen extends StatefulWidget {
  const CountdownScreen({super.key});
  @override
  State<CountdownScreen> createState() => _CountdownScreenState();
}

class _CountdownScreenState extends State<CountdownScreen> {
  final _target = TextEditingController(
    text: fmtDate(DateTime.now().add(const Duration(days: 30))),
  );
  final _labelController = TextEditingController();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _target.dispose();
    _labelController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    DateTime? target;
    String? error;
    try {
      target = parseDateFlex(_target.text);
    } on FormatException catch (e) {
      error = e.message;
    }
    final now = DateTime.now();
    final diff = target?.difference(now);
    final a = diff?.abs();
    final big = a == null
        ? '—'
        : '${a.inDays}d ${(a.inHours % 24).toString().padLeft(2, '0')}:'
              '${(a.inMinutes % 60).toString().padLeft(2, '0')}:'
              '${(a.inSeconds % 60).toString().padLeft(2, '0')}';
    final detail = (target == null || diff == null || a == null)
        ? (error ?? '')
        : '${_labelController.text.trim().isEmpty ? '' : '${_labelController.text.trim()}\n'}'
              '${diff.isNegative ? tr('مرّ منذ', 'Elapsed since') : tr('المتبقي حتى', 'Remaining until')} '
              '${fmtDateTime(target)} (${weekdayName(target, ar: AppState.isAr)})\n'
              '${fmtMoney(a.inDays.toDouble(), 0)} ${tr('يوم', 'days')} = '
              '${fmtMoney(a.inHours.toDouble(), 0)} ${tr('ساعة', 'hours')} = '
              '${fmtMoney(a.inMinutes.toDouble(), 0)} ${tr('دقيقة', 'minutes')} = '
              '${fmtMoney(a.inSeconds.toDouble(), 0)} ${tr('ثانية', 'seconds')}\n'
              '${tr('أيام عمل تقريباً', 'Business days (approx)')}: '
              '${businessDays(now, target)}';
    return ToolScaffold(
      title: tr('العد التنازلي', 'Countdown'),
      child: ToolBody(
        children: [
          _textField(
            _labelController,
            tr('اسم الحدث (اختياري)', 'Event name (optional)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          _textField(
            _target,
            tr('التاريخ والوقت المستهدف', 'Target date & time'),
            hint: 'YYYY-MM-DD HH:MM',
            onChanged: (_) => setState(() {}),
          ),
          _sp(18),
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                Text(
                  big,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 36,
                    fontWeight: FontWeight.w800,
                    fontFamily: 'monospace',
                  ),
                ),
                if (diff != null)
                  Text(
                    diff.isNegative
                        ? tr('انتهى — يعدّ للأعلى الآن', 'Passed — counting up')
                        : tr('متبقٍ', 'remaining'),
                    style: const TextStyle(color: Colors.grey),
                  ),
              ],
            ),
          ),
          _sp(16),
          OutputBox(text: detail, maxLines: 10),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: () => copyText(context, '$big\n$detail'),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: () => shareText('$big\n$detail'),
            ),
          ]),
        ],
      ),
    );
  }
}

class CountdownTimerScreen extends StatefulWidget {
  const CountdownTimerScreen({super.key});
  @override
  State<CountdownTimerScreen> createState() => _CountdownTimerScreenState();
}

class _CountdownTimerScreenState extends State<CountdownTimerScreen> {
  final _hours = TextEditingController(text: '0');
  final _minutes = TextEditingController(text: '5');
  final _seconds = TextEditingController(text: '0');
  Timer? _timer;
  Duration _total = const Duration(minutes: 5);
  Duration _remaining = const Duration(minutes: 5);
  DateTime? _endsAt;
  bool _running = false;
  bool _finished = false;

  @override
  void dispose() {
    _timer?.cancel();
    _hours.dispose();
    _minutes.dispose();
    _seconds.dispose();
    super.dispose();
  }

  Duration get _entered => Duration(
    hours: int.tryParse(_hours.text) ?? 0,
    minutes: int.tryParse(_minutes.text) ?? 0,
    seconds: int.tryParse(_seconds.text) ?? 0,
  );

  void _startPause() {
    if (_running) {
      _timer?.cancel();
      setState(() {
        _running = false;
        _remaining = _endsAt!.difference(DateTime.now());
        if (_remaining.isNegative) _remaining = Duration.zero;
      });
      return;
    }
    if (_finished || _remaining == Duration.zero) {
      _total = _entered;
      _remaining = _total;
      _finished = false;
    }
    if (_remaining == Duration.zero) return;
    _endsAt = DateTime.now().add(_remaining);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      final left = _endsAt!.difference(DateTime.now());
      if (left <= Duration.zero) {
        _timer?.cancel();
        SystemSound.play(SystemSoundType.alert);
        HapticFeedback.heavyImpact();
        setState(() {
          _remaining = Duration.zero;
          _running = false;
          _finished = true;
        });
      } else {
        setState(() => _remaining = left);
      }
    });
    setState(() => _running = true);
  }

  void _reset() {
    _timer?.cancel();
    setState(() {
      _running = false;
      _finished = false;
      _total = _entered;
      _remaining = _total;
    });
  }

  @override
  Widget build(BuildContext context) {
    final progress = _total.inMilliseconds == 0
        ? 0.0
        : 1 - _remaining.inMilliseconds / _total.inMilliseconds;
    final tenths = (_remaining.inMilliseconds % 1000) ~/ 100;
    return ToolScaffold(
      title: tr('مؤقّت العد التنازلي', 'Countdown Timer'),
      child: ToolBody(
        children: [
          Row(
            children: [
              Expanded(
                child: _textField(
                  _hours,
                  tr('ساعات', 'Hours'),
                  keyboard: TextInputType.number,
                  onChanged: (_) {
                    if (!_running) _reset();
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _textField(
                  _minutes,
                  tr('دقائق', 'Minutes'),
                  keyboard: TextInputType.number,
                  onChanged: (_) {
                    if (!_running) _reset();
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _textField(
                  _seconds,
                  tr('ثوانٍ', 'Seconds'),
                  keyboard: TextInputType.number,
                  onChanged: (_) {
                    if (!_running) _reset();
                  },
                ),
              ),
            ],
          ),
          _sp(18),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in const [
                (1, '1m'),
                (5, '5m'),
                (10, '10m'),
                (25, '25m 🍅'),
                (45, '45m'),
                (60, '1h'),
              ])
                ChoiceChip(
                  label: Text(preset.$2),
                  selected: false,
                  onSelected: (_) {
                    _hours.text = '${preset.$1 ~/ 60}';
                    _minutes.text = '${preset.$1 % 60}';
                    _seconds.text = '0';
                    _reset();
                  },
                ),
            ],
          ),
          _sp(22),
          Center(
            child: SizedBox(
              width: 230,
              height: 230,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.expand(
                    child: CircularProgressIndicator(
                      value: progress.clamp(0, 1),
                      strokeWidth: 12,
                      color: _finished ? kAccent2 : kAccent,
                      backgroundColor: Colors.grey.withValues(alpha: 0.2),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${fmtDurationHms(_remaining)}.$tenths',
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          fontFamily: 'monospace',
                        ),
                      ),
                      Text(
                        _finished
                            ? tr('انتهى الوقت!', 'Time up!')
                            : _running
                            ? tr('يعمل…', 'Running…')
                            : tr('جاهز', 'Ready'),
                        style: const TextStyle(color: Colors.grey),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          _sp(22),
          _actions([
            PrimaryButton(
              label: _running ? tr('إيقاف مؤقت', 'Pause') : tr('بدء', 'Start'),
              icon: _running ? Icons.pause : Icons.play_arrow,
              onTap: _startPause,
            ),
            GhostButton(
              label: tr('تصفير', 'Reset'),
              icon: Icons.restart_alt,
              onTap: _reset,
            ),
          ]),
          _note(
            tr(
              'عند الانتهاء يُشغَّل صوت النظام مع اهتزاز. أبقِ التطبيق مفتوحاً؛ المؤقّت لا يعمل في الخلفية بعد إغلاق التطبيق.',
              'On finish the system alert sound plays with haptics. Keep the app open; the timer does not run after the app is closed.',
            ),
          ),
        ],
      ),
    );
  }
}

class StopwatchScreen extends StatefulWidget {
  const StopwatchScreen({super.key});
  @override
  State<StopwatchScreen> createState() => _StopwatchScreenState();
}

class _StopwatchScreenState extends State<StopwatchScreen> {
  final _stopwatch = Stopwatch();
  Timer? _timer;
  final _laps = <Duration>[];

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _toggle() {
    if (_stopwatch.isRunning) {
      _stopwatch.stop();
      _timer?.cancel();
    } else {
      _stopwatch.start();
      _timer = Timer.periodic(const Duration(milliseconds: 31), (_) {
        if (mounted) setState(() {});
      });
    }
    setState(() {});
  }

  void _reset() {
    _stopwatch
      ..stop()
      ..reset();
    _timer?.cancel();
    setState(_laps.clear);
  }

  String _fmt(Duration d) {
    final cs = (d.inMilliseconds % 1000) ~/ 10;
    return '${fmtDurationHms(d)}.${cs.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = _stopwatch.elapsed;
    final lapLines = <String>[];
    for (var i = 0; i < _laps.length; i++) {
      final split = i == 0 ? _laps[i] : _laps[i] - _laps[i - 1];
      lapLines.add(
        '${tr('لفة', 'Lap')} ${i + 1}: ${_fmt(split)}  '
        '(${tr('المجموع', 'total')} ${_fmt(_laps[i])})',
      );
    }
    if (_laps.length >= 2) {
      final splits = [
        for (var i = 0; i < _laps.length; i++)
          i == 0 ? _laps[i] : _laps[i] - _laps[i - 1],
      ];
      final fastest = splits.reduce((a, b) => a < b ? a : b);
      final slowest = splits.reduce((a, b) => a > b ? a : b);
      lapLines.add(
        '${tr('الأسرع', 'Fastest')}: ${_fmt(fastest)} · '
        '${tr('الأبطأ', 'Slowest')}: ${_fmt(slowest)}',
      );
    }
    return ToolScaffold(
      title: tr('ساعة الإيقاف', 'Stopwatch'),
      child: ToolBody(
        children: [
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(26),
            child: Text(
              _fmt(elapsed),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 40,
                fontWeight: FontWeight.w800,
                fontFamily: 'monospace',
              ),
            ),
          ),
          _sp(18),
          _actions([
            PrimaryButton(
              label: _stopwatch.isRunning
                  ? tr('إيقاف', 'Stop')
                  : tr('بدء', 'Start'),
              icon: _stopwatch.isRunning ? Icons.pause : Icons.play_arrow,
              onTap: _toggle,
            ),
            GhostButton(
              label: tr('لفة', 'Lap'),
              icon: Icons.flag,
              onTap: _stopwatch.isRunning
                  ? () => setState(() => _laps.add(_stopwatch.elapsed))
                  : null,
            ),
            GhostButton(
              label: tr('تصفير', 'Reset'),
              icon: Icons.restart_alt,
              onTap: _reset,
            ),
          ]),
          _sp(18),
          _label(tr('اللفات', 'Laps')),
          OutputBox(text: lapLines.reversed.join('\n'), maxLines: 30),
          _sp(14),
          _actions([
            GhostButton(
              label: tr('نسخ اللفات', 'Copy laps'),
              icon: Icons.copy,
              onTap: _laps.isEmpty
                  ? null
                  : () => copyText(context, lapLines.join('\n')),
            ),
          ]),
        ],
      ),
    );
  }
}

// ================= random generators =================

final _secureRandom = math.Random.secure();

class DiceCoinScreen extends StatefulWidget {
  const DiceCoinScreen({super.key});
  @override
  State<DiceCoinScreen> createState() => _DiceCoinScreenState();
}

class _DiceCoinScreenState extends State<DiceCoinScreen> {
  int _sides = 6;
  int _count = 2;
  List<int> _rolls = [];
  String _coin = '';
  int _heads = 0;
  int _tails = 0;
  final _history = <String>[];

  void _roll() {
    setState(() {
      _rolls = [
        for (var i = 0; i < _count; i++) _secureRandom.nextInt(_sides) + 1,
      ];
      _history.insert(
        0,
        '${_count}d$_sides: ${_rolls.join(', ')} = ${_rolls.fold(0, (a, b) => a + b)}',
      );
    });
    HapticFeedback.selectionClick();
  }

  void _flip() {
    setState(() {
      final heads = _secureRandom.nextBool();
      _coin = heads ? tr('صورة (وجه)', 'Heads') : tr('كتابة (ظهر)', 'Tails');
      if (heads) {
        _heads++;
      } else {
        _tails++;
      }
      _history.insert(0, '${tr('عملة', 'Coin')}: $_coin');
    });
    HapticFeedback.selectionClick();
  }

  @override
  Widget build(BuildContext context) {
    final sum = _rolls.fold(0, (a, b) => a + b);
    return ToolScaffold(
      title: tr('رمي النرد والعملة', 'Dice Roller & Coin Flip'),
      child: ToolBody(
        children: [
          _label(tr('النرد', 'Die')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in const [4, 6, 8, 10, 12, 20, 100])
                ChoiceChip(
                  label: Text('d$s'),
                  selected: _sides == s,
                  onSelected: (_) => setState(() => _sides = s),
                ),
            ],
          ),
          _sp(14),
          _label(tr('عدد النردات', 'Number of dice')),
          SegControl<int>(
            options: const [(1, '1'), (2, '2'), (3, '3'), (5, '5')],
            value: _count,
            onChanged: (v) => setState(() => _count = v),
          ),
          _sp(18),
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(22),
            child: Column(
              children: [
                Text(
                  _rolls.isEmpty ? '🎲' : _rolls.join('  ·  '),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (_rolls.isNotEmpty)
                  Text(
                    '${tr('المجموع', 'Sum')}: $sum'
                    '${_rolls.length > 1 ? ' · ${tr('المتوسط', 'avg')} ${fmtN(sum / _rolls.length, 2)}' : ''}',
                    style: const TextStyle(color: Colors.grey),
                  ),
                if (_coin.isNotEmpty) ...[
                  _sp(10),
                  Text(
                    '🪙 $_coin',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${tr('صورة', 'Heads')} $_heads · ${tr('كتابة', 'Tails')} $_tails',
                    style: const TextStyle(color: Colors.grey),
                  ),
                ],
              ],
            ),
          ),
          _sp(18),
          _actions([
            PrimaryButton(
              label: tr('ارمِ النرد', 'Roll dice'),
              icon: Icons.casino,
              onTap: _roll,
            ),
            GhostButton(
              label: tr('اقلب العملة', 'Flip coin'),
              icon: Icons.monetization_on,
              onTap: _flip,
            ),
          ]),
          _sp(18),
          _label(tr('السجل', 'History')),
          OutputBox(text: _history.take(20).join('\n'), maxLines: 20),
        ],
      ),
    );
  }
}

class RandomColorScreen extends StatefulWidget {
  const RandomColorScreen({super.key});
  @override
  State<RandomColorScreen> createState() => _RandomColorScreenState();
}

class _RandomColorScreenState extends State<RandomColorScreen> {
  List<Color> _colors = [];
  final _locked = <int>{};
  String _harmony = 'random';

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Color _randomColor() => Color.fromARGB(
    255,
    _secureRandom.nextInt(256),
    _secureRandom.nextInt(256),
    _secureRandom.nextInt(256),
  );

  void _generate() {
    final base = _randomColor();
    final hsl = HSLColor.fromColor(base);
    List<Color> palette;
    switch (_harmony) {
      case 'analogous':
        palette = [
          for (var i = 0; i < 5; i++)
            hsl.withHue((hsl.hue + i * 30) % 360).toColor(),
        ];
      case 'complementary':
        palette = [
          base,
          hsl.withHue((hsl.hue + 180) % 360).toColor(),
          hsl.withLightness((hsl.lightness + 0.2).clamp(0, 1)).toColor(),
          hsl
              .withHue((hsl.hue + 180) % 360)
              .withLightness((hsl.lightness - 0.15).clamp(0, 1))
              .toColor(),
          hsl.withSaturation((hsl.saturation * 0.5).clamp(0, 1)).toColor(),
        ];
      case 'triadic':
        palette = [
          for (final shift in [0, 120, 240, 60, 180])
            hsl.withHue((hsl.hue + shift) % 360).toColor(),
        ];
      case 'mono':
        palette = [
          for (var i = 0; i < 5; i++)
            hsl.withLightness(0.15 + i * 0.17).toColor(),
        ];
      default:
        palette = [for (var i = 0; i < 5; i++) _randomColor()];
    }
    setState(() {
      _colors = [
        for (var i = 0; i < 5; i++)
          _locked.contains(i) && i < _colors.length ? _colors[i] : palette[i],
      ];
    });
  }

  String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  @override
  Widget build(BuildContext context) {
    final hexes = _colors.map(_hex).join(', ');
    return ToolScaffold(
      title: tr('مولّد ألوان عشوائية', 'Random Color Generator'),
      child: ToolBody(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final h in const [
                ('random', 'عشوائي', 'Random'),
                ('analogous', 'متجاورة', 'Analogous'),
                ('complementary', 'متكاملة', 'Complementary'),
                ('triadic', 'ثلاثية', 'Triadic'),
                ('mono', 'أحادية', 'Monochrome'),
              ])
                ChoiceChip(
                  label: Text(tr(h.$2, h.$3)),
                  selected: _harmony == h.$1,
                  onSelected: (_) {
                    _harmony = h.$1;
                    _generate();
                  },
                ),
            ],
          ),
          _sp(16),
          for (var i = 0; i < _colors.length; i++) ...[
            PressScale(
              onTap: () => copyText(context, _hex(_colors[i])),
              child: Container(
                height: 74,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: _colors[i],
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${_hex(_colors[i])}  ·  '
                        'rgb(${(_colors[i].r * 255).round()}, ${(_colors[i].g * 255).round()}, ${(_colors[i].b * 255).round()})',
                        style: TextStyle(
                          color: _colors[i].computeLuminance() > 0.5
                              ? Colors.black
                              : Colors.white,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        _locked.contains(i) ? Icons.lock : Icons.lock_open,
                        color: _colors[i].computeLuminance() > 0.5
                            ? Colors.black
                            : Colors.white,
                      ),
                      tooltip: tr('قفل', 'Lock'),
                      onPressed: () => setState(() {
                        if (!_locked.remove(i)) _locked.add(i);
                      }),
                    ),
                  ],
                ),
              ),
            ),
            _sp(10),
          ],
          _actions([
            PrimaryButton(
              label: tr('ألوان جديدة', 'Generate'),
              icon: Icons.palette,
              onTap: _generate,
            ),
            GhostButton(
              label: tr('نسخ الكل', 'Copy all'),
              icon: Icons.copy,
              onTap: () => copyText(context, hexes),
            ),
          ]),
          _note(
            tr(
              'اضغط أي لون لنسخ رمزه. القفل يبقي اللون عند التوليد التالي.',
              'Tap a colour to copy its hex. Lock keeps it on the next generate.',
            ),
          ),
        ],
      ),
    );
  }
}

const _firstNamesEn = [
  'James',
  'Mary',
  'John',
  'Patricia',
  'Robert',
  'Jennifer',
  'Michael',
  'Linda',
  'William',
  'Elizabeth',
  'David',
  'Barbara',
  'Richard',
  'Susan',
  'Joseph',
  'Jessica',
  'Thomas',
  'Sarah',
  'Charles',
  'Karen',
  'Emma',
  'Liam',
  'Olivia',
  'Noah',
  'Ava',
  'Sophia',
  'Lucas',
  'Mia',
  'Ethan',
  'Isabella',
];
const _lastNamesEn = [
  'Smith',
  'Johnson',
  'Williams',
  'Brown',
  'Jones',
  'Garcia',
  'Miller',
  'Davis',
  'Rodriguez',
  'Martinez',
  'Hernandez',
  'Lopez',
  'Gonzalez',
  'Wilson',
  'Anderson',
  'Taylor',
  'Thomas',
  'Moore',
  'Jackson',
  'Martin',
  'Lee',
  'Walker',
  'Hall',
  'Allen',
  'Young',
  'King',
  'Wright',
  'Scott',
];
const _firstNamesAr = [
  'أحمد',
  'محمد',
  'فاطمة',
  'مريم',
  'علي',
  'خالد',
  'سارة',
  'نور',
  'يوسف',
  'حسن',
  'ليلى',
  'عمر',
  'ريم',
  'كريم',
  'هدى',
  'طارق',
  'دينا',
  'سامي',
  'منى',
  'إبراهيم',
  'هبة',
  'زياد',
  'رانيا',
  'عمرو',
  'شيماء',
];
const _lastNamesAr = [
  'حسن',
  'إبراهيم',
  'محمود',
  'عبد الله',
  'السيد',
  'حسين',
  'علي',
  'خليل',
  'الشاذلي',
  'عثمان',
  'فرحات',
  'سالم',
  'نجار',
  'حداد',
  'عزيز',
  'منصور',
  'راشد',
  'القاضي',
  'الخطيب',
  'نصر',
];
const _companyWords = [
  'Nova',
  'Vertex',
  'Lumen',
  'Atlas',
  'Orion',
  'Pulse',
  'Echo',
  'Summit',
  'Harbor',
  'Cinder',
  'Willow',
  'Quantum',
  'Apex',
  'Drift',
  'Ember',
  'Forge',
];
const _companySuffix = [
  'Labs',
  'Studio',
  'Works',
  'Systems',
  'Digital',
  'Group',
  'Soft',
  'Hub',
];

class RandomNameScreen extends StatefulWidget {
  const RandomNameScreen({super.key});
  @override
  State<RandomNameScreen> createState() => _RandomNameScreenState();
}

class _RandomNameScreenState extends State<RandomNameScreen> {
  String _type = 'en';
  int _count = 10;
  List<String> _names = [];

  String _pick(List<String> list) => list[_secureRandom.nextInt(list.length)];

  void _generate() {
    setState(() {
      _names = [
        for (var i = 0; i < _count; i++)
          switch (_type) {
            'ar' => '${_pick(_firstNamesAr)} ${_pick(_lastNamesAr)}',
            'username' =>
              '${_pick(_firstNamesEn).toLowerCase()}${_pick(['.', '_', ''])}'
                  '${_pick(_lastNamesEn).toLowerCase()}${_secureRandom.nextInt(100)}',
            'company' => '${_pick(_companyWords)} ${_pick(_companySuffix)}',
            _ => '${_pick(_firstNamesEn)} ${_pick(_lastNamesEn)}',
          },
      ];
    });
  }

  @override
  void initState() {
    super.initState();
    _generate();
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('مولّد أسماء عشوائية', 'Random Name Generator'),
      child: ToolBody(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in const [
                ('en', 'أسماء إنجليزية', 'English names'),
                ('ar', 'أسماء عربية', 'Arabic names'),
                ('username', 'أسماء مستخدمين', 'Usernames'),
                ('company', 'أسماء شركات', 'Company names'),
              ])
                ChoiceChip(
                  label: Text(tr(t.$2, t.$3)),
                  selected: _type == t.$1,
                  onSelected: (_) {
                    _type = t.$1;
                    _generate();
                  },
                ),
            ],
          ),
          _sp(14),
          _label(tr('العدد', 'Count')),
          SegControl<int>(
            options: const [(5, '5'), (10, '10'), (20, '20'), (50, '50')],
            value: _count,
            onChanged: (v) {
              _count = v;
              _generate();
            },
          ),
          _sp(16),
          OutputBox(text: _names.join('\n'), maxLines: 50),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('توليد جديد', 'Generate'),
              icon: Icons.refresh,
              onTap: _generate,
            ),
            GhostButton(
              label: tr('نسخ الكل', 'Copy all'),
              icon: Icons.copy,
              onTap: () => copyText(context, _names.join('\n')),
            ),
          ]),
          _note(
            tr(
              'أسماء وهمية للاختبار والتصميم، مولّدة محلياً.',
              'Fake names for testing and mockups, generated on-device.',
            ),
          ),
        ],
      ),
    );
  }
}

class RandomNumberScreen extends StatefulWidget {
  const RandomNumberScreen({super.key});
  @override
  State<RandomNumberScreen> createState() => _RandomNumberScreenState();
}

class _RandomNumberScreenState extends State<RandomNumberScreen> {
  final _min = TextEditingController(text: '1');
  final _max = TextEditingController(text: '100');
  final _count = TextEditingController(text: '5');
  bool _integers = true;
  bool _unique = false;
  bool _sorted = false;
  String _result = '';
  String? _error;

  @override
  void dispose() {
    _min.dispose();
    _max.dispose();
    _count.dispose();
    super.dispose();
  }

  void _generate() {
    final min = double.tryParse(_min.text);
    final max = double.tryParse(_max.text);
    final count = int.tryParse(_count.text) ?? 0;
    setState(() {
      _error = null;
      if (min == null || max == null || max < min) {
        _error = tr('نطاق غير صالح', 'Invalid range');
        return;
      }
      if (count < 1 || count > 1000) {
        _error = tr('العدد ١–١٠٠٠', 'Count must be 1–1000');
        return;
      }
      final values = <num>[];
      if (_integers) {
        final lo = min.ceil();
        final hi = max.floor();
        if (hi < lo) {
          _error = tr('لا أعداد صحيحة في النطاق', 'No integers in range');
          return;
        }
        final range = hi - lo + 1;
        if (_unique && count > range) {
          _error = tr(
            'العدد أكبر من حجم النطاق للقيم الفريدة',
            'Count exceeds range size for unique values',
          );
          return;
        }
        if (_unique && range <= 100000) {
          final pool = [for (var i = lo; i <= hi; i++) i]
            ..shuffle(_secureRandom);
          values.addAll(pool.take(count));
        } else {
          final seen = <int>{};
          while (values.length < count) {
            final v = lo + _secureRandom.nextInt(range);
            if (_unique && !seen.add(v)) continue;
            values.add(v);
          }
        }
      } else {
        while (values.length < count) {
          final v = min + _secureRandom.nextDouble() * (max - min);
          values.add(double.parse(v.toStringAsFixed(6)));
        }
      }
      if (_sorted) values.sort();
      final sum = values.fold<double>(0, (a, b) => a + b.toDouble());
      _result =
          '${values.join(', ')}\n\n'
          '${tr('العدد', 'Count')}: ${values.length} · '
          '${tr('المجموع', 'Sum')}: ${fmtN(sum)} · '
          '${tr('المتوسط', 'Mean')}: ${fmtN(sum / values.length)}';
    });
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('مولّد أرقام عشوائية', 'Random Number Generator'),
      child: ToolBody(
        children: [
          Row(
            children: [
              Expanded(
                child: _textField(
                  _min,
                  tr('الحد الأدنى', 'Minimum'),
                  keyboard: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _textField(
                  _max,
                  tr('الحد الأقصى', 'Maximum'),
                  keyboard: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _textField(
                  _count,
                  tr('العدد', 'Count'),
                  keyboard: TextInputType.number,
                ),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('أعداد صحيحة', 'Integers only')),
            value: _integers,
            onChanged: (v) => setState(() => _integers = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('قيم فريدة بدون تكرار', 'Unique values')),
            value: _unique,
            onChanged: (v) => setState(() => _unique = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('مرتبة تصاعدياً', 'Sorted ascending')),
            value: _sorted,
            onChanged: (v) => setState(() => _sorted = v),
          ),
          _sp(8),
          _actions([
            PrimaryButton(
              label: tr('توليد', 'Generate'),
              icon: Icons.casino,
              onTap: _generate,
            ),
            GhostButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: _result.isEmpty ? null : () => copyText(context, _result),
            ),
          ]),
          _sp(16),
          OutputBox(text: _error ?? _result, maxLines: 20),
          _note(
            tr(
              'يستخدم مولّداً آمناً تشفيرياً (Random.secure).',
              'Uses a cryptographically secure generator (Random.secure).',
            ),
          ),
        ],
      ),
    );
  }
}

class RandomPickerScreen extends StatefulWidget {
  const RandomPickerScreen({super.key});
  @override
  State<RandomPickerScreen> createState() => _RandomPickerScreenState();
}

class _RandomPickerScreenState extends State<RandomPickerScreen> {
  final _input = TextEditingController(
    text: 'Pizza\nSushi\nBurger\nPasta\nSalad',
  );
  final _pickCount = TextEditingController(text: '1');
  String _result = '';
  final _history = <String>[];

  @override
  void dispose() {
    _input.dispose();
    _pickCount.dispose();
    super.dispose();
  }

  List<String> get _items => _input.text
      .split(RegExp(r'[\n,]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  void _pick({required bool shuffle}) {
    final items = _items;
    if (items.isEmpty) {
      setState(
        () => _result = tr('أدخل عناصر أولاً', 'Enter some items first'),
      );
      return;
    }
    final shuffled = [...items]..shuffle(_secureRandom);
    setState(() {
      if (shuffle) {
        _result = shuffled
            .asMap()
            .entries
            .map((e) => '${e.key + 1}. ${e.value}')
            .join('\n');
      } else {
        final n = (int.tryParse(_pickCount.text) ?? 1).clamp(1, items.length);
        final picked = shuffled.take(n).join(', ');
        _result = '🎯 $picked';
        _history.insert(0, picked);
      }
    });
    HapticFeedback.selectionClick();
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('الاختيار العشوائي', 'Random Picker'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('العناصر (سطر لكل عنصر)', 'Items (one per line)'),
            maxLines: 7,
            keyboard: TextInputType.multiline,
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          _textField(
            _pickCount,
            tr('عدد العناصر المختارة', 'How many to pick'),
            keyboard: TextInputType.number,
          ),
          _sp(16),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(20),
            child: Text(
              _result.isEmpty ? tr('اضغط اختيار', 'Tap Pick') : _result,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
          ),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('اختيار', 'Pick'),
              icon: Icons.casino,
              onTap: () => _pick(shuffle: false),
            ),
            GhostButton(
              label: tr('خلط القائمة', 'Shuffle list'),
              icon: Icons.shuffle,
              onTap: () => _pick(shuffle: true),
            ),
            GhostButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: _result.isEmpty ? null : () => copyText(context, _result),
            ),
          ]),
          _sp(18),
          _label(tr('الاختيارات السابقة', 'Previous picks')),
          OutputBox(text: _history.take(15).join('\n'), maxLines: 15),
        ],
      ),
    );
  }
}

// ================= scientific calculators =================

class ScientificCalcScreen extends StatefulWidget {
  final bool pro;
  const ScientificCalcScreen({super.key, this.pro = false});
  @override
  State<ScientificCalcScreen> createState() => _ScientificCalcScreenState();
}

class _ScientificCalcScreenState extends State<ScientificCalcScreen> {
  String _expr = '';
  bool _degrees = true;
  bool _inverse = false;
  double _memory = 0;
  final _history = <String>[];

  String get _preview {
    if (_expr.trim().isEmpty) return '';
    try {
      return '= ${fmtN(evalExpression(_expr, degrees: _degrees), 12)}';
    } catch (_) {
      return '';
    }
  }

  void _press(String key) {
    setState(() {
      switch (key) {
        case 'C':
          _expr = '';
        case '⌫':
          if (_expr.isNotEmpty) _expr = _expr.substring(0, _expr.length - 1);
        case '=':
          try {
            final v = evalExpression(_expr, degrees: _degrees);
            _history.insert(0, '$_expr = ${fmtN(v, 12)}');
            _expr = fmtN(v, 12);
          } on FormatException catch (e) {
            _history.insert(0, '$_expr → ⚠ ${e.message}');
          }
        case 'DEG':
          _degrees = !_degrees;
        case 'INV':
          _inverse = !_inverse;
        case 'MC':
          _memory = 0;
        case 'MR':
          _expr += fmtN(_memory, 12);
        case 'M+':
          try {
            _memory += evalExpression(_expr, degrees: _degrees);
          } catch (_) {}
        case 'M-':
          try {
            _memory -= evalExpression(_expr, degrees: _degrees);
          } catch (_) {}
        case 'x²':
          _expr = '($_expr)^2';
        case '1/x':
          _expr = '1/($_expr)';
        case '±':
          _expr = '-($_expr)';
        default:
          _expr += key;
      }
    });
  }

  Widget _key(String label, {String? insert, bool accent = false}) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: PressScale(
          onTap: () => _press(insert ?? label),
          child: Glass(
            radius: 14,
            padding: const EdgeInsets.symmetric(vertical: 13),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: accent ? kAccent : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final trig = _inverse
        ? [('asin(', 'sin⁻¹'), ('acos(', 'cos⁻¹'), ('atan(', 'tan⁻¹')]
        : [('sin(', 'sin'), ('cos(', 'cos'), ('tan(', 'tan')];
    return ToolScaffold(
      title: widget.pro
          ? tr('الآلة العلمية برو', 'Scientific Calculator Pro')
          : tr('الآلة الحاسبة العلمية', 'Scientific Calculator'),
      child: ToolBody(
        children: [
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _expr.isEmpty ? '0' : _expr,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'monospace',
                  ),
                ),
                Text(
                  _preview,
                  textAlign: TextAlign.end,
                  style: const TextStyle(color: Colors.grey, fontSize: 17),
                ),
                Text(
                  '${_degrees ? 'DEG' : 'RAD'}'
                  '${widget.pro ? ' · M=${fmtN(_memory)}' : ''}',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
              ],
            ),
          ),
          _sp(12),
          Row(
            children: [
              _key(_degrees ? 'DEG' : 'RAD', insert: 'DEG', accent: true),
              if (widget.pro) _key('INV', accent: _inverse),
              _key(trig[0].$2, insert: trig[0].$1),
              _key(trig[1].$2, insert: trig[1].$1),
              _key(trig[2].$2, insert: trig[2].$1),
            ],
          ),
          Row(
            children: [
              _key('ln', insert: 'ln('),
              _key('log', insert: 'log('),
              if (widget.pro) _key('log₂', insert: 'log2('),
              _key('√', insert: 'sqrt('),
              _key('xʸ', insert: '^'),
              _key('π', insert: 'pi'),
            ],
          ),
          if (widget.pro)
            Row(
              children: [
                _key('MC', accent: true),
                _key('MR', accent: true),
                _key('M+', accent: true),
                _key('M-', accent: true),
                _key('eˣ', insert: 'exp('),
                _key('∛', insert: 'cbrt('),
              ],
            ),
          Row(
            children: [
              _key('C', accent: true),
              _key('⌫', accent: true),
              _key('%'),
              _key('÷', insert: '/'),
              if (widget.pro) _key('x!'),
            ],
          ),
          Row(
            children: [
              _key('7'),
              _key('8'),
              _key('9'),
              _key('×', insert: '*'),
              if (widget.pro) _key('x²'),
            ],
          ),
          Row(
            children: [
              _key('4'),
              _key('5'),
              _key('6'),
              _key('-'),
              if (widget.pro) _key('1/x'),
            ],
          ),
          Row(
            children: [
              _key('1'),
              _key('2'),
              _key('3'),
              _key('+'),
              if (widget.pro) _key('±'),
            ],
          ),
          Row(
            children: [
              _key('('),
              _key('0'),
              _key('.'),
              _key(')'),
              _key('=', accent: true),
            ],
          ),
          if (!widget.pro)
            Row(children: [_key('e'), _key('x!'), _key('x²'), _key('1/x')]),
          _sp(14),
          _label(tr('السجل', 'History')),
          OutputBox(text: _history.take(20).join('\n'), maxLines: 20),
          _sp(12),
          _actions([
            GhostButton(
              label: tr('نسخ النتيجة', 'Copy result'),
              icon: Icons.copy,
              onTap: _expr.isEmpty ? null : () => copyText(context, _expr),
            ),
          ]),
          _note(
            tr(
              'يدعم الضرب الضمني (2π، 3(1+2)) والمضروب والدوال المثلثية واللوغاريتمات.',
              'Supports implicit multiplication (2pi, 3(1+2)), factorial, trig and logs.',
            ),
          ),
        ],
      ),
    );
  }
}

// ================= world clock / time zone converter =================

class WorldClockScreen extends StatefulWidget {
  const WorldClockScreen({super.key});
  @override
  State<WorldClockScreen> createState() => _WorldClockScreenState();
}

class _WorldClockScreenState extends State<WorldClockScreen> {
  Timer? _timer;
  DateTime _nowUtc = DateTime.now().toUtc();
  final _selected = <String>{
    'cairo',
    'london',
    'newyork',
    'dubai',
    'tokyo',
    'sydney',
  };

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _nowUtc = DateTime.now().toUtc());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final local = DateTime.now();
    return ToolScaffold(
      title: tr('الساعة العالمية', 'World Clock'),
      child: ToolBody(
        children: [
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(18),
            child: Text(
              '${tr('وقتك المحلي', 'Your local time')}: ${fmtDateTime(local)} '
              '(${weekdayName(local, ar: AppState.isAr)})',
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
          ),
          _sp(14),
          for (final zone in zoneDefs.where((z) => _selected.contains(z.id)))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Glass(
                radius: 16,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 13,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            zone.city,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                          Text(
                            '${fmtOffset(zoneOffsetMinutes(zone, _nowUtc))} · '
                            '${fmtDate(zoneWallTime(zone, _nowUtc))} · '
                            '${weekdayName(zoneWallTime(zone, _nowUtc), ar: AppState.isAr)}',
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      fmtDateTime(zoneWallTime(zone, _nowUtc)).substring(11),
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          _sp(8),
          _label(tr('المدن المعروضة', 'Shown cities')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final zone in zoneDefs)
                FilterChip(
                  label: Text(zone.city),
                  selected: _selected.contains(zone.id),
                  onSelected: (v) => setState(() {
                    if (v) {
                      _selected.add(zone.id);
                    } else {
                      _selected.remove(zone.id);
                    }
                  }),
                ),
            ],
          ),
          _note(
            tr(
              'تُحسب قواعد التوقيت الصيفي لأمريكا وأوروبا ومصر وأستراليا ونيوزيلندا؛ بقية المدن بإزاحة ثابتة.',
              'DST rules are computed for US/EU/Egypt/Australia/New Zealand; other cities use fixed offsets.',
            ),
          ),
        ],
      ),
    );
  }
}

class TimeZoneConverterScreen extends StatefulWidget {
  const TimeZoneConverterScreen({super.key});
  @override
  State<TimeZoneConverterScreen> createState() =>
      _TimeZoneConverterScreenState();
}

class _TimeZoneConverterScreenState extends State<TimeZoneConverterScreen> {
  final _input = TextEditingController(text: _nowText());
  String _from = 'cairo';
  String _to = 'newyork';

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Widget _zoneDropdown(String value, ValueChanged<String> onChanged) {
    return DropdownButtonFormField<String>(
      initialValue: value,
      decoration: fieldDeco(tr('المنطقة الزمنية', 'Time zone')),
      items: [
        for (final z in zoneDefs)
          DropdownMenuItem(value: z.id, child: Text(z.city)),
      ],
      onChanged: (v) {
        if (v != null) onChanged(v);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    String result;
    try {
      final wall = parseDateFlex(_input.text);
      final from = zoneById(_from);
      final to = zoneById(_to);
      final utc = zoneWallToUtc(from, wall);
      final converted = zoneWallTime(to, utc);
      final diffMin = zoneOffsetMinutes(to, utc) - zoneOffsetMinutes(from, utc);
      result =
          '${from.city}: ${fmtDateTime(wall)} (${fmtOffset(zoneOffsetMinutes(from, utc))})\n'
          'UTC: ${fmtDateTime(utc)}\n'
          '${to.city}: ${fmtDateTime(converted)} (${fmtOffset(zoneOffsetMinutes(to, utc))}) '
          '${weekdayName(converted, ar: AppState.isAr)}\n'
          '${tr('الفرق', 'Difference')}: ${diffMin >= 0 ? '+' : ''}${fmtN(diffMin / 60, 2)} ${tr('ساعة', 'hours')}\n\n'
          '${tr('نفس اللحظة في كل المدن', 'Same moment everywhere')}:\n'
          '${zoneDefs.map((z) => '${z.city}: ${fmtDateTime(zoneWallTime(z, utc))}').join('\n')}';
    } on FormatException catch (e) {
      result = '⚠ ${e.message}';
    }
    return ToolScaffold(
      title: tr('محول المناطق الزمنية', 'Time Zone Converter'),
      child: ToolBody(
        children: [
          _textField(
            _input,
            tr('التاريخ والوقت', 'Date & time'),
            hint: 'YYYY-MM-DD HH:MM',
            onChanged: (_) => setState(() {}),
          ),
          _sp(14),
          _label(tr('من', 'From')),
          _zoneDropdown(_from, (v) => setState(() => _from = v)),
          _sp(12),
          Center(
            child: IconButton(
              icon: const Icon(Icons.swap_vert),
              tooltip: tr('تبديل', 'Swap'),
              onPressed: () => setState(() {
                final t = _from;
                _from = _to;
                _to = t;
              }),
            ),
          ),
          _label(tr('إلى', 'To')),
          _zoneDropdown(_to, (v) => setState(() => _to = v)),
          _sp(18),
          OutputBox(text: result, maxLines: 40),
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: () => copyText(context, result),
            ),
            GhostButton(
              label: tr('الآن', 'Now'),
              icon: Icons.schedule,
              onTap: () => setState(() => _input.text = _nowText()),
            ),
          ]),
          _note(
            tr(
              'تُحسب قواعد التوقيت الصيفي لأمريكا وأوروبا ومصر وأستراليا ونيوزيلندا.',
              'DST rules are computed for US/EU/Egypt/Australia/New Zealand.',
            ),
          ),
        ],
      ),
    );
  }
}

// ================= calculator tool definitions =================

Widget numberBaseTool() => CalcScreen(
  titleAr: 'محول أنظمة الأعداد',
  titleEn: 'Number Base Converter',
  fields: [
    _txt('value', 'العدد', 'Number', '255'),
    _num('from', 'من أساس (2–36)', 'From base (2–36)', '10'),
    _num('to', 'إلى أساس (2–36)', 'To base (2–36)', '16'),
  ],
  compute: (v, raw, opts) {
    final value = parseInBase(raw['value']!, v['from']!.round());
    final to = v['to']!.round();
    return '${tr('النتيجة', 'Result')} (base $to): ${toBase(value, to)}\n'
        '${tr('ثنائي', 'Binary')} (2): ${toBase(value, 2)}\n'
        '${tr('ثماني', 'Octal')} (8): ${toBase(value, 8)}\n'
        '${tr('عشري', 'Decimal')} (10): ${fmtBig(value)}\n'
        '${tr('ست عشري', 'Hex')} (16): ${toBase(value, 16)}\n'
        '${tr('عدد البتات', 'Bit length')}: ${value.abs().bitLength}';
  },
  noteAr: 'يدعم أعداداً صحيحة بأي حجم (BigInt) وأساسات 2–36.',
  noteEn: 'Arbitrary-size integers (BigInt), bases 2–36.',
);

Widget timestampTool() => CalcScreen(
  titleAr: 'محول الطابع الزمني',
  titleEn: 'Timestamp Converter',
  fields: [
    _txt('value', 'طابع زمني أو تاريخ', 'Timestamp or date', '1735689600'),
    _num(
      'offset',
      'إزاحة المنطقة (ساعات عن UTC)',
      'Zone offset (hours from UTC)',
      '2',
    ),
  ],
  options: [
    CalcOption('unit', 'وحدة الطابع', 'Timestamp unit', [
      ('auto', 'تلقائي', 'Auto'),
      ('s', 'ثوانٍ', 'Seconds'),
      ('ms', 'ميلي', 'Millis'),
      ('us', 'ميكرو', 'Micros'),
      ('ns', 'نانو', 'Nanos'),
    ]),
  ],
  compute: (v, raw, opts) {
    final text = raw['value']!.trim();
    final asInt = int.tryParse(text);
    if (asInt == null) {
      final d = parseDateFlex(text);
      return '${tr('ثوانٍ', 'Seconds')}: ${d.millisecondsSinceEpoch ~/ 1000}\n'
          '${tr('ميلي ثانية', 'Milliseconds')}: ${d.millisecondsSinceEpoch}\n'
          '${tr('ميكرو ثانية', 'Microseconds')}: ${d.microsecondsSinceEpoch}\n'
          'ISO 8601: ${d.toUtc().toIso8601String()}';
    }
    final unit = opts['unit'] == 'auto'
        ? switch (text.replaceAll('-', '').length) {
            <= 10 => 's',
            <= 13 => 'ms',
            <= 16 => 'us',
            _ => 'ns',
          }
        : opts['unit']!;
    final ms = switch (unit) {
      's' => asInt * 1000,
      'ms' => asInt,
      'us' => asInt ~/ 1000,
      _ => asInt ~/ 1000000,
    };
    final utc = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    final shifted = utc.add(Duration(minutes: (v['offset']! * 60).round()));
    return 'UTC: ${fmtDateTime(utc)} (${weekdayName(utc, ar: AppState.isAr)})\n'
        'UTC${v['offset']! >= 0 ? '+' : ''}${fmtN(v['offset']!)}: ${fmtDateTime(shifted)}\n'
        '${tr('محلي', 'Local')}: ${fmtDateTime(utc.toLocal())}\n'
        'ISO 8601: ${utc.toIso8601String()}\n'
        '${tr('نسبي', 'Relative')}: ${relativeTime(utc.toLocal(), DateTime.now(), ar: AppState.isAr)}';
  },
);

Widget addSubtractDaysTool() => CalcScreen(
  titleAr: 'إضافة / طرح أيام',
  titleEn: 'Add / Subtract Days',
  fields: [
    _txt('date', 'التاريخ', 'Date', _today()),
    _num('days', 'أيام (سالب للطرح)', 'Days (negative to subtract)', '30'),
    _num('weeks', 'أسابيع', 'Weeks', '0'),
    _num('months', 'أشهر', 'Months', '0'),
    _num('years', 'سنوات', 'Years', '0'),
  ],
  compute: (v, raw, opts) {
    final d = parseDateFlex(raw['date']!);
    var result = DateTime(
      d.year + v['years']!.round(),
      d.month + v['months']!.round(),
      d.day,
      d.hour,
      d.minute,
      d.second,
    );
    result = result.add(
      Duration(days: v['days']!.round() + 7 * v['weeks']!.round()),
    );
    final diff = result.difference(d).inDays;
    return '${tr('النتيجة', 'Result')}: ${fmtDate(result)} '
        '(${weekdayName(result, ar: AppState.isAr)})\n'
        '${tr('الفرق الكلي', 'Total shift')}: $diff ${tr('يوم', 'days')}\n'
        'ISO ${isoWeekDate(result).$1}-W${isoWeekDate(result).$2.toString().padLeft(2, '0')}-${isoWeekDate(result).$3}';
  },
);

Widget ageTool() => CalcScreen(
  titleAr: 'حاسبة العمر',
  titleEn: 'Age Calculator',
  fields: [
    _txt('birth', 'تاريخ الميلاد', 'Date of birth', '2000-01-15'),
    _txt('at', 'حتى تاريخ', 'As of', _today()),
  ],
  compute: (v, raw, opts) {
    final birth = parseDateFlex(raw['birth']!);
    final at = parseDateFlex(raw['at']!);
    final age = ageBreakdown(birth, at);
    final next = nextBirthday(birth, at);
    final daysToNext = next
        .difference(DateTime.utc(at.year, at.month, at.day))
        .inDays;
    return '${tr('العمر', 'Age')}: ${age.years} ${tr('سنة', 'years')}, '
        '${age.months} ${tr('شهر', 'months')}, ${age.days} ${tr('يوم', 'days')}\n'
        '${tr('إجمالي الأيام', 'Total days')}: ${fmtMoney(age.totalDays.toDouble(), 0)}\n'
        '${tr('إجمالي الأسابيع', 'Total weeks')}: ${fmtMoney(age.totalDays / 7, 1)}\n'
        '${tr('إجمالي الساعات تقريباً', 'Total hours (approx)')}: ${fmtMoney(age.totalDays * 24.0, 0)}\n'
        '${tr('وُلد يوم', 'Born on')}: ${weekdayName(birth, ar: AppState.isAr)}\n'
        '${tr('عيد الميلاد القادم', 'Next birthday')}: ${fmtDate(next)} '
        '(${tr('بعد', 'in')} $daysToNext ${tr('يوم', 'days')}, '
        '${tr('يتم', 'turns')} ${next.year - birth.year})';
  },
);

Widget amountInWordsTool() => CalcScreen(
  titleAr: 'المبلغ بالحروف (الشيكات)',
  titleEn: 'Amount in Words (Cheque Writer)',
  fields: [
    _num('amount', 'المبلغ', 'Amount', '1234.56'),
    _txt('unit', 'العملة', 'Currency unit', 'dollars'),
    _txt('subunit', 'الوحدة الفرعية', 'Subunit', 'cents'),
  ],
  compute: (v, raw, opts) {
    final words = amountInWords(
      v['amount']!,
      unit: raw['unit']!.isEmpty ? 'dollars' : raw['unit']!,
      subunit: raw['subunit']!.isEmpty ? 'cents' : raw['subunit']!,
    );
    return '$words\n\n${fmtMoney(v['amount']!)}';
  },
);

Widget averageTool() => CalcScreen(
  titleAr: 'حاسبة المتوسط',
  titleEn: 'Average Calculator',
  fields: [
    _txt(
      'list',
      'الأعداد (مفصولة بمسافة أو فاصلة)',
      'Numbers (space/comma separated)',
      '12 18 25 25 40',
      multiline: true,
    ),
  ],
  compute: (v, raw, opts) {
    final nums = parseNumList(raw['list']!);
    if (nums.isEmpty) throw const FormatException('Enter at least one number');
    final sorted = [...nums]..sort();
    final sum = nums.fold(0.0, (a, b) => a + b);
    final mean = sum / nums.length;
    final median = nums.length.isOdd
        ? sorted[nums.length ~/ 2]
        : (sorted[nums.length ~/ 2 - 1] + sorted[nums.length ~/ 2]) / 2;
    final freq = <double, int>{};
    for (final n in nums) {
      freq[n] = (freq[n] ?? 0) + 1;
    }
    final maxFreq = freq.values.reduce(math.max);
    final modes = freq.entries
        .where((e) => e.value == maxFreq && maxFreq > 1)
        .map((e) => fmtN(e.key))
        .join(', ');
    final variance =
        nums.map((n) => (n - mean) * (n - mean)).fold(0.0, (a, b) => a + b) /
        nums.length;
    final sampleVariance = nums.length > 1
        ? variance * nums.length / (nums.length - 1)
        : 0.0;
    return '${tr('العدد', 'Count')}: ${nums.length}\n'
        '${tr('المجموع', 'Sum')}: ${fmtN(sum)}\n'
        '${tr('المتوسط', 'Mean')}: ${fmtN(mean)}\n'
        '${tr('الوسيط', 'Median')}: ${fmtN(median)}\n'
        '${tr('المنوال', 'Mode')}: ${modes.isEmpty ? tr('لا يوجد', 'none') : modes}\n'
        '${tr('الأصغر / الأكبر', 'Min / Max')}: ${fmtN(sorted.first)} / ${fmtN(sorted.last)}\n'
        '${tr('المدى', 'Range')}: ${fmtN(sorted.last - sorted.first)}\n'
        '${tr('الانحراف المعياري (مجتمع)', 'Std dev (population)')}: ${fmtN(math.sqrt(variance))}\n'
        '${tr('الانحراف المعياري (عينة)', 'Std dev (sample)')}: ${fmtN(math.sqrt(sampleVariance))}';
  },
);

Widget bmiTool() => CalcScreen(
  titleAr: 'حاسبة مؤشر كتلة الجسم',
  titleEn: 'BMI Calculator',
  fields: [
    _num('weight', 'الوزن', 'Weight', '70'),
    _num('height', 'الطول', 'Height', '175'),
  ],
  options: [
    CalcOption('units', 'الوحدات', 'Units', [
      ('metric', 'كجم / سم', 'kg / cm'),
      ('imperial', 'رطل / بوصة', 'lb / in'),
    ]),
  ],
  compute: (v, raw, opts) {
    final metric = opts['units'] == 'metric';
    final kg = metric ? v['weight']! : v['weight']! * 0.45359237;
    final m = metric ? v['height']! / 100 : v['height']! * 0.0254;
    if (kg <= 0 || m <= 0) {
      throw const FormatException('Weight and height must be positive');
    }
    final bmi = bmiValue(kg, m);
    final lowKg = 18.5 * m * m;
    final highKg = 24.9 * m * m;
    String w(double kgValue) => metric
        ? '${fmtN(kgValue, 1)} kg'
        : '${fmtN(kgValue / 0.45359237, 1)} lb';
    return 'BMI: ${fmtN(bmi, 1)} — ${bmiCategory(bmi, ar: AppState.isAr)}\n'
        '${tr('نطاق الوزن الصحي', 'Healthy weight range')}: ${w(lowKg)} – ${w(highKg)}\n'
        '${kg < lowKg
            ? '${tr('تحتاج زيادة', 'Gain')} ${w(lowKg - kg)}'
            : kg > highKg
            ? '${tr('تحتاج إنقاص', 'Lose')} ${w(kg - highKg)}'
            : tr('داخل النطاق الصحي', 'Within the healthy range')}\n'
        '${tr('مؤشر بوندرال', 'Ponderal index')}: ${fmtN(kg / (m * m * m), 1)} kg/m³';
  },
  noteAr: 'مؤشر تقريبي للبالغين؛ لا يميّز العضلات من الدهون.',
  noteEn:
      'Rough adult screening index; it does not distinguish muscle from fat.',
);

Widget cagrTool() => CalcScreen(
  titleAr: 'حاسبة معدل النمو السنوي المركب',
  titleEn: 'CAGR Calculator',
  fields: [
    _num('begin', 'القيمة الابتدائية', 'Beginning value', '10000'),
    _num('end', 'القيمة النهائية', 'Ending value', '25000'),
    _num('years', 'السنوات', 'Years', '5'),
  ],
  compute: (v, raw, opts) {
    final cagr = cagrPct(v['begin']!, v['end']!, v['years']!);
    final total = (v['end']! / v['begin']! - 1) * 100;
    return 'CAGR: ${fmtN(cagr, 2)}% ${tr('سنوياً', 'per year')}\n'
        '${tr('النمو الكلي', 'Total growth')}: ${fmtN(total, 2)}%\n'
        '${tr('مضاعف النمو', 'Growth multiple')}: ${fmtN(v['end']! / v['begin']!, 3)}×\n'
        '${tr('النمو الشهري المكافئ', 'Equivalent monthly')}: ${fmtN((math.pow(1 + cagr / 100, 1 / 12) - 1) * 100, 3)}%';
  },
);

Widget calorieTool() => CalcScreen(
  titleAr: 'حاسبة السعرات (TDEE)',
  titleEn: 'Calorie Calculator (TDEE)',
  fields: [
    _num('age', 'العمر (سنوات)', 'Age (years)', '25'),
    _num('weight', 'الوزن (كجم)', 'Weight (kg)', '70'),
    _num('height', 'الطول (سم)', 'Height (cm)', '175'),
    _num(
      'neck',
      'محيط الرقبة (سم، 0 لتخطي دهون الجسم)',
      'Neck (cm, 0 to skip body fat)',
      '0',
    ),
    _num('waist', 'محيط الخصر (سم)', 'Waist (cm)', '0'),
    _num('hip', 'محيط الورك (سم، للنساء)', 'Hip (cm, women)', '0'),
  ],
  options: [
    CalcOption('sex', 'الجنس', 'Sex', [
      ('male', 'ذكر', 'Male'),
      ('female', 'أنثى', 'Female'),
    ]),
    CalcOption('activity', 'النشاط', 'Activity level', [
      ('sedentary', 'خامل', 'Sedentary'),
      ('light', 'خفيف', 'Light'),
      ('moderate', 'متوسط', 'Moderate'),
      ('active', 'نشط', 'Active'),
      ('athlete', 'رياضي', 'Athlete'),
    ], initial: 'moderate'),
  ],
  compute: (v, raw, opts) {
    final male = opts['sex'] == 'male';
    final bmr = bmrMifflin(
      male: male,
      weightKg: v['weight']!,
      heightCm: v['height']!,
      ageYears: v['age']!,
    );
    final tdee = bmr * activityFactors[opts['activity']]!;
    String macros(double kcal) =>
        '${tr('بروتين', 'Protein')} ${fmtN(kcal * 0.3 / 4, 0)}g · '
        '${tr('كربوهيدرات', 'Carbs')} ${fmtN(kcal * 0.4 / 4, 0)}g · '
        '${tr('دهون', 'Fat')} ${fmtN(kcal * 0.3 / 9, 0)}g';
    final buf = StringBuffer()
      ..writeln('BMR: ${fmtN(bmr, 0)} kcal/${tr('يوم', 'day')}')
      ..writeln('TDEE: ${fmtN(tdee, 0)} kcal/${tr('يوم', 'day')}')
      ..writeln(
        '${tr('إنقاص 0.5 كجم/أسبوع', 'Lose 0.5 kg/week')}: ${fmtN(tdee - 550, 0)} kcal',
      )
      ..writeln(
        '${tr('إنقاص 1 كجم/أسبوع', 'Lose 1 kg/week')}: ${fmtN(tdee - 1100, 0)} kcal',
      )
      ..writeln(
        '${tr('زيادة 0.5 كجم/أسبوع', 'Gain 0.5 kg/week')}: ${fmtN(tdee + 550, 0)} kcal',
      )
      ..writeln(
        '${tr('ماكروز الثبات (30/40/30)', 'Maintenance macros (30/40/30)')}: ${macros(tdee)}',
      )
      ..write('BMI: ${fmtN(bmiValue(v['weight']!, v['height']! / 100), 1)}');
    if (v['neck']! > 0 && v['waist']! > v['neck']!) {
      try {
        final bf = navyBodyFat(
          male: male,
          heightCm: v['height']!,
          neckCm: v['neck']!,
          waistCm: v['waist']!,
          hipCm: v['hip']!,
        );
        buf.write(
          '\n${tr('دهون الجسم (البحرية الأمريكية)', 'Body fat (US Navy)')}: ${fmtN(bf, 1)}% · '
          '${tr('كتلة خالية من الدهون', 'Lean mass')} ${fmtN(v['weight']! * (1 - bf / 100), 1)} kg',
        );
      } catch (_) {
        // Measurements out of formula range; skip silently.
      }
    }
    return buf.toString();
  },
  noteAr: 'معادلة Mifflin–St Jeor؛ تقديرات تقريبية وليست نصيحة طبية.',
  noteEn: 'Mifflin–St Jeor equation; rough estimates, not medical advice.',
);

Widget compoundInterestTool() => CalcScreen(
  titleAr: 'الفائدة المركبة',
  titleEn: 'Compound Interest',
  fields: [
    _num('principal', 'رأس المال', 'Principal', '10000'),
    _num('rate', 'الفائدة السنوية %', 'Annual rate %', '8'),
    _num('years', 'السنوات', 'Years', '10'),
    _num('monthly', 'إضافة شهرية', 'Monthly contribution', '200'),
  ],
  options: [
    CalcOption('freq', 'مرات التركيب سنوياً', 'Compounding', [
      ('1', 'سنوي', 'Yearly'),
      ('4', 'ربع سنوي', 'Quarterly'),
      ('12', 'شهري', 'Monthly'),
      ('365', 'يومي', 'Daily'),
    ], initial: '12'),
  ],
  compute: (v, raw, opts) {
    final freq = int.parse(opts['freq']!);
    final fv = compoundFutureValue(
      v['principal']!,
      v['rate']!,
      v['years']!,
      compoundsPerYear: freq,
      monthlyContribution: v['monthly']!,
    );
    final contributed =
        v['principal']! + v['monthly']! * (v['years']! * 12).round();
    final lines = <String>[
      '${tr('القيمة المستقبلية', 'Future value')}: ${fmtMoney(fv)}',
      '${tr('إجمالي المدفوع', 'Total contributed')}: ${fmtMoney(contributed)}',
      '${tr('الفائدة المكتسبة', 'Interest earned')}: ${fmtMoney(fv - contributed)}',
      '',
      '${tr('سنة', 'Year')} → ${tr('الرصيد', 'balance')}',
    ];
    final wholeYears = v['years']!.floor();
    for (var y = 1; y <= wholeYears; y++) {
      if (wholeYears > 15 && y % 5 != 0 && y != wholeYears) continue;
      lines.add(
        '$y → ${fmtMoney(compoundFutureValue(v['principal']!, v['rate']!, y.toDouble(), compoundsPerYear: freq, monthlyContribution: v['monthly']!))}',
      );
    }
    return lines.join('\n');
  },
);

Widget dateDifferenceTool() => CalcScreen(
  titleAr: 'الفرق بين تاريخين',
  titleEn: 'Date Difference',
  fields: [
    _txt('start', 'تاريخ البدء', 'Start date', '2026-01-01'),
    _txt('end', 'تاريخ الانتهاء', 'End date', _today()),
  ],
  compute: (v, raw, opts) {
    final start = parseDateFlex(raw['start']!);
    final end = parseDateFlex(raw['end']!);
    final a = DateTime.utc(start.year, start.month, start.day);
    final b = DateTime.utc(end.year, end.month, end.day);
    final days = b.difference(a).inDays;
    final breakdown = days >= 0
        ? ageBreakdown(start, end)
        : ageBreakdown(end, start);
    return '${tr('الفرق', 'Difference')}: $days ${tr('يوم', 'days')}\n'
        '${tr('بالسنوات والأشهر', 'In years/months')}: ${breakdown.years}y '
        '${breakdown.months}m ${breakdown.days}d\n'
        '${tr('أسابيع', 'Weeks')}: ${fmtN(days / 7, 2)} '
        '(${days ~/ 7} ${tr('أسبوع و', 'weeks +')} ${days % 7} ${tr('يوم', 'days')})\n'
        '${tr('أيام عمل (السبت/الأحد عطلة)', 'Business days (Sat/Sun weekend)')}: '
        '${businessDays(start, end)}\n'
        '${tr('شاملاً الطرفين', 'Inclusive count')}: ${days.abs() + 1} ${tr('يوم', 'days')}\n'
        '${tr('ساعات', 'Hours')}: ${fmtMoney(days * 24.0, 0)}';
  },
);

Widget discountTool() => CalcScreen(
  titleAr: 'حاسبة الخصم',
  titleEn: 'Discount Calculator',
  fields: [
    _num('price', 'السعر الأصلي', 'Original price', '200'),
    _num('discount', 'الخصم %', 'Discount %', '25'),
    _num('extra', 'خصم إضافي %', 'Extra discount %', '0'),
    _num('tax', 'ضريبة بعد الخصم %', 'Tax after discount %', '0'),
  ],
  compute: (v, raw, opts) {
    var price = v['price']! * (1 - v['discount']! / 100);
    final afterFirst = price;
    price *= 1 - v['extra']! / 100;
    final taxAmount = price * v['tax']! / 100;
    final total = price + taxAmount;
    final effective = v['price']! == 0 ? 0.0 : (1 - price / v['price']!) * 100;
    return '${tr('بعد الخصم الأول', 'After first discount')}: ${fmtMoney(afterFirst)}\n'
        '${tr('سعر البيع', 'Sale price')}: ${fmtMoney(price)}\n'
        '${tr('التوفير', 'You save')}: ${fmtMoney(v['price']! - price)} '
        '(${fmtN(effective, 2)}% ${tr('فعلياً', 'effective')})\n'
        '${tr('الضريبة', 'Tax')}: ${fmtMoney(taxAmount)}\n'
        '${tr('الإجمالي للدفع', 'Total to pay')}: ${fmtMoney(total)}';
  },
);

Widget durationTool() => CalcScreen(
  titleAr: 'حاسبة المدة',
  titleEn: 'Duration Calculator',
  fields: [
    _txt('a', 'المدة الأولى', 'First duration', '1h 30m'),
    _txt('b', 'المدة الثانية', 'Second duration', '45m'),
  ],
  options: [
    CalcOption('op', 'العملية', 'Operation', [
      ('add', 'جمع', 'Add'),
      ('sub', 'طرح', 'Subtract'),
    ]),
  ],
  compute: (v, raw, opts) {
    final a = parseDurationFlex(raw['a']!);
    final b = parseDurationFlex(raw['b']!);
    final r = opts['op'] == 'add' ? a + b : a - b;
    return '${tr('النتيجة', 'Result')}: ${fmtDurationHms(r)}\n'
        '${tr('أيام', 'Days')}: ${fmtN(r.inMinutes / 1440, 4)} · '
        '${tr('ساعات', 'Hours')}: ${fmtN(r.inMinutes / 60, 4)} · '
        '${tr('دقائق', 'Minutes')}: ${r.inMinutes} · '
        '${tr('ثوانٍ', 'Seconds')}: ${r.inSeconds}\n'
        'ISO 8601: ${iso8601Duration(r)}\n'
        '${tr('الأولى ISO', 'First as ISO')}: ${iso8601Duration(a)} · '
        '${tr('الثانية', 'second')}: ${iso8601Duration(b)}';
  },
  noteAr: 'الصيغ المقبولة: 1h 30m، 2d 4h، 90s، 1:30:00، PT1H30M.',
  noteEn: 'Accepted: 1h 30m, 2d 4h, 90s, 1:30:00, PT1H30M.',
);

Widget electricityTool() => CalcScreen(
  titleAr: 'حاسبة تكلفة الكهرباء',
  titleEn: 'Electricity Cost Calculator',
  fields: [
    _num('watts', 'قدرة الجهاز (واط)', 'Device power (watts)', '1500'),
    _num('hours', 'ساعات التشغيل يومياً', 'Hours per day', '4'),
    _num('days', 'أيام شهرياً', 'Days per month', '30'),
    _num('price', 'سعر الكيلوواط/ساعة', 'Price per kWh', '1.5'),
  ],
  compute: (v, raw, opts) {
    final kwhDay = v['watts']! / 1000 * v['hours']!;
    final kwhMonth = kwhDay * v['days']!;
    return '${tr('الاستهلاك اليومي', 'Daily use')}: ${fmtN(kwhDay, 3)} kWh '
        '→ ${fmtMoney(kwhDay * v['price']!)}\n'
        '${tr('الاستهلاك الشهري', 'Monthly use')}: ${fmtN(kwhMonth, 2)} kWh '
        '→ ${fmtMoney(kwhMonth * v['price']!)}\n'
        '${tr('السنوي', 'Yearly')}: ${fmtN(kwhMonth * 12, 1)} kWh '
        '→ ${fmtMoney(kwhMonth * 12 * v['price']!)}\n'
        'CO₂ ${tr('تقريباً (0.4 كجم/كيلوواط ساعة)', 'approx (0.4 kg/kWh)')}: '
        '${fmtN(kwhMonth * 0.4, 1)} kg/${tr('شهر', 'month')}';
  },
);

Widget emiTool() => CalcScreen(
  titleAr: 'حاسبة القسط الشهري (EMI)',
  titleEn: 'EMI Calculator',
  fields: [
    _num('principal', 'مبلغ القرض', 'Loan amount', '100000'),
    _num('rate', 'الفائدة السنوية %', 'Annual rate %', '10'),
    _num('years', 'المدة (سنوات)', 'Term (years)', '5'),
  ],
  compute: (v, raw, opts) {
    final months = (v['years']! * 12).round();
    final emi = loanPayment(v['principal']!, v['rate']!, months);
    final total = emi * months;
    return 'EMI: ${fmtMoney(emi)} / ${tr('شهر', 'month')}\n'
        '${tr('عدد الأقساط', 'Payments')}: $months\n'
        '${tr('إجمالي الفائدة', 'Total interest')}: ${fmtMoney(total - v['principal']!)}\n'
        '${tr('الإجمالي المدفوع', 'Total payable')}: ${fmtMoney(total)}';
  },
);

Widget exponentRootTool() => CalcScreen(
  titleAr: 'حاسبة الأسس والجذور',
  titleEn: 'Exponent & Root Calculator',
  fields: [
    _num('base', 'الأساس', 'Base', '16'),
    _num('exp', 'الأس', 'Exponent', '0.5'),
    _num('root', 'درجة الجذر', 'Root degree', '2'),
  ],
  compute: (v, raw, opts) {
    final base = v['base']!;
    final power = math.pow(base, v['exp']!);
    double nthRoot;
    if (base < 0 &&
        v['root']! == v['root']!.roundToDouble() &&
        v['root']!.round().isOdd) {
      nthRoot = -math.pow(-base, 1 / v['root']!).toDouble();
    } else {
      nthRoot = math.pow(base, 1 / v['root']!).toDouble();
    }
    return '${fmtN(base)} ^ ${fmtN(v['exp']!)} = ${fmtN(power.toDouble(), 10)}\n'
        '${tr('الجذر', 'Root')} ${fmtN(v['root']!)} ${tr('لـ', 'of')} ${fmtN(base)} = ${fmtN(nthRoot, 10)}\n'
        '${tr('المربع', 'Square')}: ${fmtN(base * base)} · '
        '${tr('المكعب', 'Cube')}: ${fmtN(base * base * base)}\n'
        '${tr('الجذر التربيعي', 'Square root')}: ${base < 0 ? tr('غير حقيقي', 'not real') : fmtN(math.sqrt(base), 10)} · '
        '${tr('التكعيبي', 'Cube root')}: ${fmtN(base < 0 ? -math.pow(-base, 1 / 3).toDouble() : math.pow(base, 1 / 3).toDouble(), 10)}\n'
        '${tr('المقلوب', 'Reciprocal')}: ${base == 0 ? '∞' : fmtN(1 / base, 10)}';
  },
);

Widget factorialTool() => CalcScreen(
  titleAr: 'حاسبة المضروب',
  titleEn: 'Factorial Calculator',
  fields: [_num('n', 'العدد n', 'Number n', '20')],
  compute: (v, raw, opts) {
    final n = v['n']!;
    if (n == n.roundToDouble() && n >= 0 && n <= 1000) {
      final f = factorialBig(n.toInt());
      final s = f.toString();
      return '${n.toInt()}! = ${fmtBig(f)}\n'
          '${tr('عدد الأرقام', 'Digits')}: ${s.length}\n'
          '${tr('أصفار أخيرة', 'Trailing zeros')}: ${factorialTrailingZeros(n.toInt())}';
    }
    if (n > 1000 && n == n.roundToDouble()) {
      throw const FormatException('Exact factorial is capped at 1000!');
    }
    final g = gammaLanczos(n + 1);
    return '${fmtN(n)}! = Γ(${fmtN(n + 1)}) ≈ ${fmtN(g, 10)}';
  },
  noteAr: 'قيم دقيقة حتى 1000! بأعداد كبيرة؛ الكسور عبر دالة غاما.',
  noteEn:
      'Exact up to 1000! with big integers; fractions via the Gamma function.',
);

Widget fractionTool() => CalcScreen(
  titleAr: 'حاسبة الكسور',
  titleEn: 'Fraction Calculator',
  fields: [
    _num('n1', 'بسط الأول', 'Numerator 1', '3'),
    _num('d1', 'مقام الأول', 'Denominator 1', '4'),
    _num('n2', 'بسط الثاني', 'Numerator 2', '2'),
    _num('d2', 'مقام الثاني', 'Denominator 2', '5'),
  ],
  options: [
    CalcOption('op', 'العملية', 'Operation', [
      ('+', '+', '+'),
      ('-', '−', '−'),
      ('*', '×', '×'),
      ('/', '÷', '÷'),
    ]),
  ],
  compute: (v, raw, opts) {
    final a = Fraction.fromInts(v['n1']!.round(), v['d1']!.round());
    final b = Fraction.fromInts(v['n2']!.round(), v['d2']!.round());
    final r = switch (opts['op']) {
      '+' => a + b,
      '-' => a - b,
      '*' => a * b,
      _ => a / b,
    };
    return '$a ${opts['op']} $b = $r\n'
        '${tr('عدد كسري', 'Mixed number')}: ${r.mixed}\n'
        '${tr('عشري', 'Decimal')}: ${fmtN(r.value, 10)}\n'
        '${tr('نسبة مئوية', 'Percent')}: ${fmtN(r.value * 100, 4)}%\n'
        '${tr('الأول مبسطاً', 'First simplified')}: $a · '
        '${tr('الثاني', 'second')}: $b';
  },
);

Widget freelanceRateTool() => CalcScreen(
  titleAr: 'حاسبة أجر العمل الحر',
  titleEn: 'Freelance Rate Calculator',
  fields: [
    _num(
      'income',
      'الدخل السنوي المستهدف (صافي)',
      'Target annual income (net)',
      '30000',
    ),
    _num(
      'hours',
      'ساعات قابلة للفوترة أسبوعياً',
      'Billable hours / week',
      '25',
    ),
    _num('weeks', 'أسابيع عمل سنوياً', 'Working weeks / year', '48'),
    _num('expenses', 'مصروفات % من الإجمالي', 'Expenses % of gross', '10'),
    _num('tax', 'ضرائب % من الإجمالي', 'Tax % of gross', '15'),
  ],
  compute: (v, raw, opts) {
    final keep = 1 - (v['expenses']! + v['tax']!) / 100;
    if (keep <= 0) {
      throw const FormatException('Expenses + tax must be under 100%');
    }
    final grossNeeded = v['income']! / keep;
    final billableHours = v['hours']! * v['weeks']!;
    final hourly = grossNeeded / billableHours;
    return '${tr('الإجمالي المطلوب سنوياً', 'Gross needed / year')}: ${fmtMoney(grossNeeded)}\n'
        '${tr('ساعات قابلة للفوترة سنوياً', 'Billable hours / year')}: ${fmtN(billableHours, 0)}\n'
        '${tr('أجر الساعة', 'Hourly rate')}: ${fmtMoney(hourly)}\n'
        '${tr('أجر اليوم (8 ساعات)', 'Day rate (8h)')}: ${fmtMoney(hourly * 8)}\n'
        '${tr('أجر الأسبوع', 'Weekly rate')}: ${fmtMoney(hourly * v['hours']!)}\n'
        '${tr('أجر الشهر تقريباً', 'Monthly approx')}: ${fmtMoney(grossNeeded / 12)}';
  },
);

Widget fuelCostTool() => CalcScreen(
  titleAr: 'حاسبة تكلفة الوقود',
  titleEn: 'Fuel Cost Calculator',
  fields: [
    _num('distance', 'المسافة (كم)', 'Distance (km)', '300'),
    _num('consumption', 'الاستهلاك', 'Consumption', '8'),
    _num('price', 'سعر اللتر', 'Price per litre', '15'),
    _num('people', 'عدد الركاب للمشاركة', 'People sharing', '1'),
  ],
  options: [
    CalcOption('unit', 'وحدة الاستهلاك', 'Consumption unit', [
      ('l100', 'لتر/100كم', 'L/100km'),
      ('kml', 'كم/لتر', 'km/L'),
      ('mpg', 'ميل/غالون', 'mpg (US)'),
    ]),
  ],
  compute: (v, raw, opts) {
    final litresPer100 = switch (opts['unit']) {
      'kml' => 100 / v['consumption']!,
      'mpg' => 235.214583 / v['consumption']!,
      _ => v['consumption']!,
    };
    final litres = v['distance']! * litresPer100 / 100;
    final cost = litres * v['price']!;
    final people = math.max(1, v['people']!.round());
    return '${tr('الوقود المطلوب', 'Fuel needed')}: ${fmtN(litres, 2)} L '
        '(${fmtN(litresPer100, 2)} L/100km)\n'
        '${tr('تكلفة الرحلة', 'Trip cost')}: ${fmtMoney(cost)}\n'
        '${tr('ذهاب وعودة', 'Round trip')}: ${fmtMoney(cost * 2)}\n'
        '${tr('لكل شخص', 'Per person')}: ${fmtMoney(cost / people)}\n'
        '${tr('التكلفة لكل كم', 'Cost per km')}: ${fmtMoney(cost / v['distance']!, 3)}';
  },
);

Widget gcdLcmTool() => CalcScreen(
  titleAr: 'حاسبة القاسم والمضاعف المشترك',
  titleEn: 'GCD & LCM Calculator',
  fields: [
    _txt('list', 'أعداد صحيحة', 'Integers', '48 180 72', multiline: true),
  ],
  compute: (v, raw, opts) {
    final nums = raw['list']!
        .split(RegExp(r'[\s,;]+'))
        .where((e) => e.trim().isNotEmpty)
        .map((e) {
          final parsed = BigInt.tryParse(e.trim());
          if (parsed == null) throw FormatException('Not an integer: $e');
          return parsed;
        })
        .toList();
    if (nums.length < 2) {
      throw const FormatException('Enter at least two integers');
    }
    var gcd = nums.first.abs();
    var lcm = nums.first.abs();
    for (final n in nums.skip(1)) {
      gcd = gcd.gcd(n.abs());
      lcm = lcmBig(lcm, n);
    }
    return '${tr('القاسم المشترك الأكبر', 'GCD')}: ${fmtBig(gcd)}\n'
        '${tr('المضاعف المشترك الأصغر', 'LCM')}: ${fmtBig(lcm)}\n'
        '${tr('الأعداد', 'Numbers')}: ${nums.join(', ')}';
  },
);

Widget salaryTool() => CalcScreen(
  titleAr: 'محول الراتب بالساعة ↔ السنوي',
  titleEn: 'Hourly ↔ Annual Salary',
  fields: [
    _num('amount', 'المبلغ', 'Amount', '25'),
    _num('hours', 'ساعات أسبوعياً', 'Hours per week', '40'),
    _num('weeks', 'أسابيع سنوياً', 'Weeks per year', '52'),
  ],
  options: [
    CalcOption('mode', 'المبلغ المدخل هو', 'Amount is', [
      ('hourly', 'أجر ساعة', 'Hourly'),
      ('annual', 'راتب سنوي', 'Annual'),
      ('monthly', 'راتب شهري', 'Monthly'),
    ]),
  ],
  compute: (v, raw, opts) {
    final hoursYear = v['hours']! * v['weeks']!;
    final annual = switch (opts['mode']) {
      'annual' => v['amount']!,
      'monthly' => v['amount']! * 12,
      _ => v['amount']! * hoursYear,
    };
    final hourly = annual / hoursYear;
    return '${tr('بالساعة', 'Hourly')}: ${fmtMoney(hourly)}\n'
        '${tr('يومياً (8 ساعات)', 'Daily (8h)')}: ${fmtMoney(hourly * 8)}\n'
        '${tr('أسبوعياً', 'Weekly')}: ${fmtMoney(hourly * v['hours']!)}\n'
        '${tr('كل أسبوعين', 'Biweekly')}: ${fmtMoney(hourly * v['hours']! * 2)}\n'
        '${tr('شهرياً', 'Monthly')}: ${fmtMoney(annual / 12)}\n'
        '${tr('سنوياً', 'Annual')}: ${fmtMoney(annual)}';
  },
);

Widget inflationTool() => CalcScreen(
  titleAr: 'حاسبة التضخم',
  titleEn: 'Inflation Calculator',
  fields: [
    _num('amount', 'المبلغ اليوم', 'Amount today', '1000'),
    _num('rate', 'التضخم السنوي %', 'Annual inflation %', '10'),
    _num('years', 'السنوات', 'Years', '10'),
  ],
  compute: (v, raw, opts) {
    final factor = math.pow(1 + v['rate']! / 100, v['years']!);
    final futureCost = v['amount']! * factor;
    final purchasingPower = v['amount']! / factor;
    return '${tr('ما يكلفه اليوم', 'What costs today')} ${fmtMoney(v['amount']!)} '
        '${tr('سيكلف بعد', 'will cost in')} ${fmtN(v['years']!)} ${tr('سنة', 'years')}: '
        '${fmtMoney(futureCost)}\n'
        '${tr('القوة الشرائية لـ', 'Purchasing power of')} ${fmtMoney(v['amount']!)} '
        '${tr('بعدها بقيمة اليوم', 'then, in today\'s money')}: ${fmtMoney(purchasingPower)}\n'
        '${tr('التضخم التراكمي', 'Cumulative inflation')}: ${fmtN((factor - 1) * 100, 2)}%\n'
        '${tr('سنوات مضاعفة الأسعار', 'Prices double every')}: '
        '${v['rate']! <= 0 ? '∞' : fmtN(math.log(2) / math.log(1 + v['rate']! / 100), 1)} ${tr('سنة', 'years')}';
  },
);

Widget iso8601Tool() => CalcScreen(
  titleAr: 'منسّق ISO 8601',
  titleEn: 'ISO 8601 Formatter',
  fields: [
    _txt(
      'datetime',
      'التاريخ والوقت (محلي)',
      'Date & time (local)',
      _nowText(),
    ),
  ],
  compute: (v, raw, opts) {
    final local = parseDateFlex(raw['datetime']!);
    final utc = local.toUtc();
    final offset = local.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final oh = offset.inHours.abs().toString().padLeft(2, '0');
    final om = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
    final iso = isoWeekDate(local);
    String pad(int x, [int w = 2]) => x.toString().padLeft(w, '0');
    return 'ISO 8601 (UTC): ${utc.toIso8601String()}\n'
        '${tr('مع الإزاحة', 'With offset')}: ${fmtDate(local)}T${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}$sign$oh:$om\n'
        '${tr('الأساسي', 'Basic')}: ${local.year}${pad(local.month)}${pad(local.day)}T${pad(local.hour)}${pad(local.minute)}${pad(local.second)}\n'
        '${tr('التاريخ فقط', 'Date only')}: ${fmtDate(local)}\n'
        '${tr('تاريخ الأسبوع', 'Week date')}: ${iso.$1}-W${pad(iso.$2)}-${iso.$3}\n'
        '${tr('التاريخ الترتيبي', 'Ordinal date')}: ${local.year}-${dayOfYear(local).toString().padLeft(3, '0')}\n'
        '${tr('الطابع الزمني', 'Epoch seconds')}: ${local.millisecondsSinceEpoch ~/ 1000}';
  },
);

Widget loanTool() => CalcScreen(
  titleAr: 'حاسبة القرض',
  titleEn: 'Loan Calculator',
  fields: [
    _num('principal', 'مبلغ القرض', 'Loan amount', '200000'),
    _num('rate', 'الفائدة السنوية %', 'Annual rate %', '12'),
    _num('years', 'المدة (سنوات)', 'Term (years)', '10'),
    _num('extra', 'دفعة إضافية شهرية', 'Extra monthly payment', '0'),
  ],
  compute: (v, raw, opts) {
    final months = (v['years']! * 12).round();
    final payment = loanPayment(v['principal']!, v['rate']!, months);
    final totalInterest = payment * months - v['principal']!;
    final lines = <String>[
      '${tr('الدفعة الشهرية', 'Monthly payment')}: ${fmtMoney(payment)}',
      '${tr('إجمالي الفائدة', 'Total interest')}: ${fmtMoney(totalInterest)}',
      '${tr('الإجمالي المدفوع', 'Total payable')}: ${fmtMoney(payment * months)}',
      '${tr('تاريخ الانتهاء', 'Payoff date')}: ${fmtDate(DateTime.now().add(Duration(days: (months * 30.44).round())))}',
    ];
    if (v['extra']! > 0) {
      final payoff = loanPayoffMonths(
        v['principal']!,
        v['rate']!,
        payment + v['extra']!,
      );
      if (payoff > 0) {
        // Interest with extra payments, simulated exactly.
        final r = v['rate']! / 100 / 12;
        var bal = v['principal']!;
        var interest = 0.0;
        var m = 0;
        while (bal > 0.005 && m < 12000) {
          final i = bal * r;
          interest += i;
          bal = bal + i - (payment + v['extra']!);
          m++;
        }
        lines.add(
          '${tr('مع الدفعة الإضافية', 'With extra payment')}: '
          '${tr('ينتهي بعد', 'done in')} $payoff ${tr('شهر', 'months')} '
          '(${tr('توفير', 'saves')} ${months - payoff} ${tr('شهر و', 'months and')} '
          '${fmtMoney(totalInterest - interest)} ${tr('فائدة', 'interest')})',
        );
      }
    }
    lines.add('');
    lines.add('${tr('الرصيد بعد', 'Balance after')}:');
    for (final m in [12, 36, 60, months]) {
      if (m <= months) {
        lines.add(
          '  $m ${tr('شهر', 'months')}: ${fmtMoney(loanBalance(v['principal']!, v['rate']!, payment, m))}',
        );
      }
    }
    return lines.join('\n');
  },
);

Widget logarithmTool() => CalcScreen(
  titleAr: 'حاسبة اللوغاريتمات',
  titleEn: 'Logarithm Calculator',
  fields: [
    _num('value', 'القيمة', 'Value', '1000'),
    _num('base', 'الأساس', 'Base', '10'),
  ],
  compute: (v, raw, opts) {
    final x = v['value']!;
    final b = v['base']!;
    if (x <= 0) throw const FormatException('Value must be positive');
    if (b <= 0 || b == 1) {
      throw const FormatException('Base must be positive and ≠ 1');
    }
    return 'log${fmtN(b)}(${fmtN(x)}) = ${fmtN(math.log(x) / math.log(b), 10)}\n'
        'ln(${fmtN(x)}) = ${fmtN(math.log(x), 10)}\n'
        'log₁₀(${fmtN(x)}) = ${fmtN(math.log(x) / math.ln10, 10)}\n'
        'log₂(${fmtN(x)}) = ${fmtN(math.log(x) / math.ln2, 10)}\n'
        '${tr('مضاد اللوغاريتم', 'Antilog')} ${fmtN(b)}^${fmtN(x)} = ${fmtN(math.pow(b, x).toDouble(), 6)}';
  },
);

Widget moduloTool() => CalcScreen(
  titleAr: 'حاسبة باقي القسمة',
  titleEn: 'Modulo Calculator',
  fields: [
    _num('a', 'العدد a', 'Number a', '-17'),
    _num('b', 'المقسوم عليه b', 'Divisor b', '5'),
  ],
  compute: (v, raw, opts) {
    final a = v['a']!;
    final b = v['b']!;
    if (b == 0) throw const FormatException('Divisor must not be zero');
    final euclidean =
        a % b; // Dart % is Euclidean for positive divisor sign of b
    final truncated = a.remainder(b);
    final qFloor = ((a - euclidean) / b).round();
    final qTrunc = (a / b).truncate();
    return '${fmtN(a)} mod ${fmtN(b)} = ${fmtN(euclidean)} '
        '(${tr('إقليدي', 'Euclidean')})\n'
        '${tr('باقي القسمة المقتطعة', 'Truncated remainder')}: ${fmtN(truncated)}\n'
        '${tr('خارج القسمة الأرضي', 'Floor quotient')}: $qFloor '
        '($qFloor × ${fmtN(b)} + ${fmtN(euclidean)} = ${fmtN(a)})\n'
        '${tr('خارج القسمة المقتطع', 'Truncated quotient')}: $qTrunc\n'
        '${tr('يقبل القسمة؟', 'Divisible?')} ${euclidean == 0 ? tr('نعم', 'yes') : tr('لا', 'no')}';
  },
);

Widget mortgageTool() => CalcScreen(
  titleAr: 'حاسبة الرهن العقاري',
  titleEn: 'Mortgage Calculator',
  fields: [
    _num('price', 'سعر المنزل', 'Home price', '500000'),
    _num('downPct', 'الدفعة المقدمة %', 'Down payment %', '20'),
    _num('rate', 'الفائدة السنوية %', 'Annual rate %', '6'),
    _num('years', 'المدة (سنوات)', 'Term (years)', '30'),
    _num('taxYear', 'ضريبة عقارية سنوياً', 'Property tax / year', '4000'),
    _num('insuranceYear', 'تأمين سنوياً', 'Insurance / year', '1200'),
    _num('hoa', 'رسوم اتحاد ملاك شهرياً', 'HOA / month', '0'),
  ],
  compute: (v, raw, opts) {
    final down = v['price']! * v['downPct']! / 100;
    final loan = v['price']! - down;
    final months = (v['years']! * 12).round();
    final pi = loanPayment(loan, v['rate']!, months);
    final taxM = v['taxYear']! / 12;
    final insM = v['insuranceYear']! / 12;
    final totalMonthly = pi + taxM + insM + v['hoa']!;
    return '${tr('الدفعة المقدمة', 'Down payment')}: ${fmtMoney(down)}\n'
        '${tr('مبلغ القرض', 'Loan amount')}: ${fmtMoney(loan)} '
        '(LTV ${fmtN(100 - v['downPct']!, 1)}%)\n'
        '${tr('أصل + فائدة شهرياً', 'Principal & interest / month')}: ${fmtMoney(pi)}\n'
        '${tr('ضريبة شهرياً', 'Tax / month')}: ${fmtMoney(taxM)} · '
        '${tr('تأمين', 'Insurance')}: ${fmtMoney(insM)} · HOA: ${fmtMoney(v['hoa']!)}\n'
        '${tr('الإجمالي الشهري', 'Total monthly')}: ${fmtMoney(totalMonthly)}\n'
        '${tr('إجمالي الفائدة', 'Total interest')}: ${fmtMoney(pi * months - loan)}\n'
        '${tr('إجمالي تكلفة القرض', 'Total loan cost')}: ${fmtMoney(pi * months)}';
  },
);

Widget numberToWordsTool() => CalcScreen(
  titleAr: 'تحويل الأعداد إلى حروف',
  titleEn: 'Number to Words',
  fields: [_txt('value', 'العدد', 'Number', '1234567')],
  compute: (v, raw, opts) {
    final text = raw['value']!.replaceAll(',', '').trim();
    final asDouble = double.tryParse(text);
    if (asDouble == null) throw const FormatException('Enter a number');
    final whole = BigInt.from(asDouble.truncate());
    var words = numberToWords(whole);
    final frac = (asDouble.abs() - asDouble.abs().truncate());
    if (frac > 0) {
      final fracText = text.split('.').length > 1 ? text.split('.')[1] : '';
      final digits = fracText
          .split('')
          .map((d) => _ones[int.parse(d)])
          .join(' ');
      words += ' point $digits';
    }
    return '${words[0].toUpperCase()}${words.substring(1)}\n\n${fmtMoney(asDouble, frac > 0 ? 2 : 0)}';
  },
  noteAr: 'حروف إنجليزية حتى الكوينتيليونات.',
  noteEn: 'English words up to quintillions.',
);

Widget percentageTool() => CalcScreen(
  titleAr: 'حاسبة النسب المئوية',
  titleEn: 'Percentage Calculator',
  fields: [
    _num('x', 'القيمة الأولى (x)', 'First value (x)', '15'),
    _num('y', 'القيمة الثانية (y)', 'Second value (y)', '200'),
  ],
  compute: (v, raw, opts) {
    final x = v['x']!;
    final y = v['y']!;
    return '${fmtN(x)}% ${tr('من', 'of')} ${fmtN(y)} = ${fmtN(x / 100 * y)}\n'
        '${fmtN(x)} ${tr('هي', 'is')} ${y == 0 ? '∞' : fmtN(x / y * 100)}% ${tr('من', 'of')} ${fmtN(y)}\n'
        '${fmtN(y)} ${tr('زائدة', 'increased by')} ${fmtN(x)}% = ${fmtN(y * (1 + x / 100))}\n'
        '${fmtN(y)} ${tr('ناقصة', 'decreased by')} ${fmtN(x)}% = ${fmtN(y * (1 - x / 100))}\n'
        '${tr('إذا كان', 'If')} ${fmtN(x)}% = ${fmtN(y)} ${tr('فالكل', 'then the whole is')} '
        '${x == 0 ? '∞' : fmtN(y / (x / 100))}';
  },
);

Widget percentageChangeTool() => CalcScreen(
  titleAr: 'حاسبة التغير المئوي',
  titleEn: 'Percentage Change',
  fields: [
    _num('old', 'القيمة القديمة', 'Old value', '80'),
    _num('new', 'القيمة الجديدة', 'New value', '100'),
  ],
  compute: (v, raw, opts) {
    final oldV = v['old']!;
    final newV = v['new']!;
    if (oldV == 0) {
      throw const FormatException('Old value must not be zero');
    }
    final change = newV - oldV;
    final pct = change / oldV.abs() * 100;
    return '${tr('التغير', 'Change')}: ${change >= 0 ? '+' : ''}${fmtN(change)} '
        '(${pct >= 0 ? '+' : ''}${fmtN(pct, 4)}%)\n'
        '${tr('الاتجاه', 'Direction')}: ${change > 0
            ? tr('زيادة', 'increase')
            : change < 0
            ? tr('نقصان', 'decrease')
            : tr('بدون تغيير', 'no change')}\n'
        '${tr('النسبة جديد/قديم', 'Ratio new/old')}: ${fmtN(newV / oldV, 6)}×\n'
        '${tr('الفرق المئوي (المتماثل)', 'Percentage difference (symmetric)')}: '
        '${fmtN(change.abs() / ((oldV.abs() + newV.abs()) / 2) * 100, 4)}%';
  },
);

Widget primeTool() => CalcScreen(
  titleAr: 'فاحص الأعداد الأولية',
  titleEn: 'Prime Number Checker',
  fields: [_txt('n', 'العدد الصحيح', 'Integer', '982451653')],
  compute: (v, raw, opts) {
    final n = BigInt.tryParse(raw['n']!.replaceAll(',', '').trim());
    if (n == null) throw const FormatException('Enter an integer');
    if (n < BigInt.two) {
      return '${fmtBig(n)} ${tr('ليس أولياً', 'is not prime')}\n'
          '${tr('الأولي التالي', 'Next prime')}: 2';
    }
    final prime = isPrimeBig(n);
    final lines = <String>[
      '${fmtBig(n)} ${prime ? tr('عدد أولي ✓', 'is prime ✓') : tr('ليس أولياً', 'is composite')}',
    ];
    if (!prime) {
      final factors = primeFactors(n);
      lines.add(
        '${tr('التحليل', 'Factorisation')}: ${factors.entries.map((e) => e.value == 1 ? '${e.key}' : '${e.key}^${e.value}').join(' × ')}',
      );
      final divisorCount = factors.values.fold(1, (a, e) => a * (e + 1));
      lines.add('${tr('عدد القواسم', 'Divisor count')}: $divisorCount');
    }
    lines.add('${tr('الأولي التالي', 'Next prime')}: ${fmtBig(nextPrime(n))}');
    if (n > BigInt.two) {
      lines.add(
        '${tr('الأولي السابق', 'Previous prime')}: ${fmtBig(prevPrime(n))}',
      );
    }
    return lines.join('\n');
  },
  noteAr: 'اختبار Miller–Rabin وتحليل Pollard-rho؛ يدعم أعداداً كبيرة.',
  noteEn:
      'Miller–Rabin test + Pollard-rho factorisation; big integers supported.',
);

Widget proportionTool() => CalcScreen(
  titleAr: 'حاسبة التناسب',
  titleEn: 'Proportion Calculator',
  fields: [
    _num('a', 'a', 'a', '3'),
    _num('b', 'b', 'b', '4'),
    _num('c', 'c', 'c', '12'),
  ],
  options: [
    CalcOption('kind', 'النوع', 'Kind', [
      ('direct', 'طردي a/b = c/x', 'Direct a/b = c/x'),
      ('inverse', 'عكسي a×b = c×x', 'Inverse a×b = c×x'),
    ]),
  ],
  compute: (v, raw, opts) {
    final a = v['a']!, b = v['b']!, c = v['c']!;
    final double x;
    if (opts['kind'] == 'direct') {
      if (a == 0) throw const FormatException('a must not be zero');
      x = b * c / a;
      return '$a / $b = $c / x\nx = ${fmtN(x, 10)}\n'
          '${tr('تحقق', 'Check')}: ${fmtN(a / b, 10)} = ${fmtN(c / x, 10)}';
    }
    if (c == 0) throw const FormatException('c must not be zero');
    x = a * b / c;
    return '$a × $b = $c × x\nx = ${fmtN(x, 10)}\n'
        '${tr('تحقق', 'Check')}: ${fmtN(a * b)} = ${fmtN(c * x)}';
  },
);

Widget quadraticTool() => CalcScreen(
  titleAr: 'حل المعادلات التربيعية',
  titleEn: 'Quadratic Equation Solver',
  fields: [
    _num('a', 'a (معامل x²)', 'a (x² coefficient)', '1'),
    _num('b', 'b (معامل x)', 'b (x coefficient)', '-5'),
    _num('c', 'c (الحد الثابت)', 'c (constant)', '6'),
  ],
  compute: (v, raw, opts) {
    final a = v['a']!, b = v['b']!, c = v['c']!;
    final r = quadraticRoots(a, b, c);
    final vertexX = -b / (2 * a);
    final vertexY = a * vertexX * vertexX + b * vertexX + c;
    final lines = <String>[
      '${fmtN(a)}x² ${b >= 0 ? '+' : '−'} ${fmtN(b.abs())}x '
          '${c >= 0 ? '+' : '−'} ${fmtN(c.abs())} = 0',
      '${tr('المميز', 'Discriminant')} Δ = ${fmtN(r.disc)}',
    ];
    if (r.r1 != null) {
      lines.add('x₁ = ${fmtN(r.r1!, 10)}');
      lines.add('x₂ = ${fmtN(r.r2!, 10)}');
      if (r.disc == 0) {
        lines.add(tr('(جذر مكرر)', '(repeated root)'));
      }
    } else {
      lines.add('x₁ = ${fmtN(r.real, 10)} + ${fmtN(r.imag, 10)}i');
      lines.add('x₂ = ${fmtN(r.real, 10)} − ${fmtN(r.imag, 10)}i');
      lines.add(tr('(جذور مركبة)', '(complex roots)'));
    }
    lines.add(
      '${tr('رأس القطع', 'Vertex')}: (${fmtN(vertexX)}, ${fmtN(vertexY)}) '
      '${a > 0 ? tr('قيمة صغرى', 'minimum') : tr('قيمة عظمى', 'maximum')}',
    );
    lines.add(
      '${tr('مجموع الجذرين', 'Sum of roots')}: ${fmtN(-b / a)} · '
      '${tr('حاصل ضربهما', 'product')}: ${fmtN(c / a)}',
    );
    return lines.join('\n');
  },
);

Widget ratioTool() => CalcScreen(
  titleAr: 'حاسبة النسب',
  titleEn: 'Ratio Calculator',
  fields: [
    _num('a', 'الجزء الأول a', 'Part a', '6'),
    _num('b', 'الجزء الثاني b', 'Part b', '8'),
    _num(
      'total',
      'الإجمالي للتوزيع (0 لتخطي)',
      'Total to split (0 to skip)',
      '140',
    ),
    _num(
      'c',
      'حل a:b = c:x — قيمة c (0 لتخطي)',
      'Solve a:b = c:x — c (0 to skip)',
      '0',
    ),
  ],
  compute: (v, raw, opts) {
    final a = v['a']!, b = v['b']!;
    if (a == 0 || b == 0) {
      throw const FormatException('Ratio parts must not be zero');
    }
    final lines = <String>[];
    if (a == a.roundToDouble() && b == b.roundToDouble()) {
      final g = BigInt.from(a.round()).abs().gcd(BigInt.from(b.round()).abs());
      lines.add(
        '${tr('مبسطة', 'Simplified')}: ${a.round() ~/ g.toInt()} : ${b.round() ~/ g.toInt()}',
      );
    }
    lines.add(
      '${tr('كنسبة', 'As a fraction')}: ${fmtN(a / b, 6)} · '
      'a = ${fmtN(a / (a + b) * 100, 2)}% · b = ${fmtN(b / (a + b) * 100, 2)}%',
    );
    if (v['total']! != 0) {
      lines.add(
        '${tr('توزيع', 'Split')} ${fmtN(v['total']!)}: '
        'a = ${fmtN(v['total']! * a / (a + b))} · '
        'b = ${fmtN(v['total']! * b / (a + b))}',
      );
    }
    if (v['c']! != 0) {
      lines.add('x = ${fmtN(b * v['c']! / a, 10)}');
    }
    return lines.join('\n');
  },
);

Widget relativeTimeTool() => CalcScreen(
  titleAr: 'الوقت النسبي',
  titleEn: 'Relative Time',
  fields: [_txt('when', 'التاريخ والوقت', 'Date & time', _nowText())],
  compute: (v, raw, opts) {
    final when = parseDateFlex(raw['when']!);
    final now = DateTime.now();
    final diff = when.difference(now);
    return '${relativeTime(when, now, ar: AppState.isAr)}\n\n'
        '${fmtDateTime(when)} (${weekdayName(when, ar: AppState.isAr)})\n'
        '${tr('الفرق', 'Difference')}: ${fmtDurationHms(diff)} '
        '(${fmtMoney(diff.inDays.toDouble(), 0)} ${tr('يوم', 'days')})\n'
        '${tr('الطابع الزمني', 'Epoch')}: ${when.millisecondsSinceEpoch ~/ 1000}';
  },
);

Widget resolutionTool() => CalcScreen(
  titleAr: 'حاسبة دقة الشاشة',
  titleEn: 'Resolution Calculator',
  fields: [
    _num('width', 'العرض (بكسل)', 'Width (px)', '1920'),
    _num('height', 'الارتفاع (بكسل)', 'Height (px)', '1080'),
    _num(
      'diagonal',
      'القطر (بوصة، 0 لتخطي PPI)',
      'Diagonal (inches, 0 to skip PPI)',
      '24',
    ),
  ],
  compute: (v, raw, opts) {
    final w = v['width']!.round();
    final h = v['height']!.round();
    if (w <= 0 || h <= 0) {
      throw const FormatException('Width and height must be positive');
    }
    final g = BigInt.from(w).gcd(BigInt.from(h)).toInt();
    final pixels = w * h;
    const names = {
      '1280x720': 'HD 720p',
      '1920x1080': 'Full HD 1080p',
      '2560x1440': 'QHD 1440p',
      '3840x2160': '4K UHD',
      '7680x4320': '8K UHD',
      '1366x768': 'HD (laptop)',
      '2560x1080': 'Ultrawide FHD',
      '3440x1440': 'Ultrawide QHD',
    };
    final lines = <String>[
      '$w×$h${names.containsKey('${w}x$h') ? ' — ${names['${w}x$h']}' : ''}',
      '${tr('ميغابكسل', 'Megapixels')}: ${fmtN(pixels / 1e6, 2)} MP '
          '(${fmtMoney(pixels.toDouble(), 0)} ${tr('بكسل', 'pixels')})',
      '${tr('نسبة العرض', 'Aspect ratio')}: ${w ~/ g}:${h ~/ g} '
          '(${fmtN(w / h, 4)})',
    ];
    if (v['diagonal']! > 0) {
      final ppi = math.sqrt(w * w + h * h) / v['diagonal']!;
      lines.add('${tr('الكثافة', 'Density')}: ${fmtN(ppi, 1)} PPI');
      lines.add(
        '${tr('حجم البكسل', 'Pixel pitch')}: ${fmtN(25.4 / ppi, 3)} mm',
      );
    }
    lines.add(
      '${tr('ذاكرة إطار RGBA', 'RGBA framebuffer')}: ${fmtN(pixels * 4 / 1048576, 2)} MiB',
    );
    return lines.join('\n');
  },
);

Widget roiTool() => CalcScreen(
  titleAr: 'حاسبة العائد على الاستثمار',
  titleEn: 'ROI Calculator',
  fields: [
    _num('initial', 'الاستثمار الأولي', 'Initial investment', '10000'),
    _num('final', 'القيمة النهائية', 'Final value', '15000'),
    _num('years', 'السنوات', 'Years', '3'),
  ],
  compute: (v, raw, opts) {
    if (v['initial']! <= 0) {
      throw const FormatException('Initial investment must be positive');
    }
    final profit = v['final']! - v['initial']!;
    final roi = profit / v['initial']! * 100;
    final lines = <String>[
      'ROI: ${fmtN(roi, 2)}%',
      '${tr('الربح', 'Profit')}: ${fmtMoney(profit)}',
      '${tr('المضاعف', 'Multiple')}: ${fmtN(v['final']! / v['initial']!, 3)}×',
    ];
    if (v['years']! > 0 && v['final']! > 0) {
      lines.add(
        '${tr('العائد السنوي المركب', 'Annualised (CAGR)')}: '
        '${fmtN(cagrPct(v['initial']!, v['final']!, v['years']!), 2)}%',
      );
    }
    return lines.join('\n');
  },
);

Widget romanTool() => CalcScreen(
  titleAr: 'محول الأرقام الرومانية',
  titleEn: 'Roman Numeral Converter',
  fields: [
    _txt(
      'value',
      'عدد (1–3999) أو رقم روماني',
      'Number (1–3999) or Roman numeral',
      '2026',
    ),
  ],
  compute: (v, raw, opts) {
    final text = raw['value']!.trim();
    final asInt = int.tryParse(text);
    if (asInt != null) {
      return '$asInt = ${intToRoman(asInt)}';
    }
    final value = romanToInt(text);
    return '${text.toUpperCase()} = $value';
  },
);

Widget rule72Tool() => CalcScreen(
  titleAr: 'قاعدة 72',
  titleEn: 'Rule of 72',
  fields: [
    _num('rate', 'العائد السنوي %', 'Annual return %', '8'),
    _num(
      'years',
      'أو: سنوات المضاعفة المستهدفة',
      'Or: target doubling years',
      '9',
    ),
  ],
  compute: (v, raw, opts) {
    final rate = v['rate']!;
    if (rate <= 0) throw const FormatException('Rate must be positive');
    final exact = math.log(2) / math.log(1 + rate / 100);
    final neededRate = v['years']! > 0
        ? (math.pow(2, 1 / v['years']!) - 1) * 100
        : 0.0;
    return '${tr('عند', 'At')} ${fmtN(rate)}%: '
        '${tr('يتضاعف المال كل', 'money doubles every')} ${fmtN(exact, 2)} ${tr('سنة', 'years')} '
        '(${tr('دقيق', 'exact')})\n'
        '${tr('قاعدة 72', 'Rule of 72')}: ${fmtN(72 / rate, 2)} · '
        '${tr('قاعدة 70', 'Rule of 70')}: ${fmtN(70 / rate, 2)} · '
        '69.3: ${fmtN(69.3 / rate, 2)}\n'
        '${tr('للمضاعفة في', 'To double in')} ${fmtN(v['years']!)} ${tr('سنة تحتاج', 'years you need')} '
        '${fmtN(neededRate.toDouble(), 2)}% ${tr('سنوياً', 'per year')} '
        '(${tr('تقريب 72', '72 approx')}: ${fmtN(72 / v['years']!, 2)}%)';
  },
);

Widget runningPaceTool() => CalcScreen(
  titleAr: 'حاسبة إيقاع الجري',
  titleEn: 'Running Pace Calculator',
  fields: [
    _num('distance', 'المسافة (كم)', 'Distance (km)', '10'),
    _num('hours', 'الزمن — ساعات', 'Time — hours', '0'),
    _num('minutes', 'الزمن — دقائق', 'Time — minutes', '50'),
    _num('seconds', 'الزمن — ثوانٍ', 'Time — seconds', '0'),
  ],
  compute: (v, raw, opts) {
    final dist = v['distance']!;
    final totalSec = v['hours']! * 3600 + v['minutes']! * 60 + v['seconds']!;
    if (dist <= 0 || totalSec <= 0) {
      throw const FormatException('Distance and time must be positive');
    }
    String pace(double secPerKm) {
      final m = secPerKm ~/ 60;
      final s = (secPerKm % 60).round();
      return '$m:${s.toString().padLeft(2, '0')}';
    }

    String raceTime(double km) {
      // Riegel: T2 = T1 × (D2/D1)^1.06
      final t = totalSec * math.pow(km / dist, 1.06);
      return fmtDurationHms(Duration(seconds: t.round()));
    }

    final secPerKm = totalSec / dist;
    return '${tr('الإيقاع', 'Pace')}: ${pace(secPerKm)} /km · '
        '${pace(secPerKm * 1.609344)} /mi\n'
        '${tr('السرعة', 'Speed')}: ${fmtN(dist / (totalSec / 3600), 2)} km/h · '
        '${fmtN(dist / 1.609344 / (totalSec / 3600), 2)} mph\n'
        '${tr('توقعات سباقات (Riegel)', 'Race predictions (Riegel)')}:\n'
        '  5K: ${raceTime(5)}\n'
        '  10K: ${raceTime(10)}\n'
        '  ${tr('نصف ماراثون', 'Half marathon')}: ${raceTime(21.0975)}\n'
        '  ${tr('ماراثون', 'Marathon')}: ${raceTime(42.195)}';
  },
);

Widget savingsGoalTool() => CalcScreen(
  titleAr: 'حاسبة هدف الادخار',
  titleEn: 'Savings Goal Calculator',
  fields: [
    _num('goal', 'المبلغ المستهدف', 'Goal amount', '50000'),
    _num('current', 'المدخرات الحالية', 'Current savings', '5000'),
    _num('monthly', 'الادخار الشهري', 'Monthly saving', '1000'),
    _num('rate', 'العائد السنوي %', 'Annual return %', '5'),
    _num('targetYears', 'أو: سنوات للوصول', 'Or: years to reach it', '3'),
  ],
  compute: (v, raw, opts) {
    final rm = v['rate']! / 100 / 12;
    var balance = v['current']!;
    var months = 0;
    while (balance < v['goal']! && months < 12000) {
      balance = balance * (1 + rm) + v['monthly']!;
      months++;
    }
    final lines = <String>[];
    if (v['current']! >= v['goal']!) {
      lines.add(tr('وصلت للهدف بالفعل 🎉', 'Goal already reached 🎉'));
    } else if (months >= 12000) {
      lines.add(
        tr(
          'لن تصل بهذا المعدل — زِد الادخار الشهري',
          'Never reaches at this rate — increase monthly saving',
        ),
      );
    } else {
      lines.add(
        '${tr('ستصل بعد', 'You reach it in')} $months ${tr('شهر', 'months')} '
        '(${fmtN(months / 12, 1)} ${tr('سنة', 'years')}, '
        '${fmtDate(DateTime.now().add(Duration(days: (months * 30.44).round())))})',
      );
      lines.add(
        '${tr('إجمالي المدخر', 'Total saved by you')}: '
        '${fmtMoney(v['current']! + v['monthly']! * months)} · '
        '${tr('الفائدة', 'interest')}: '
        '${fmtMoney(balance - v['current']! - v['monthly']! * months)}',
      );
    }
    if (v['targetYears']! > 0) {
      final n = (v['targetYears']! * 12).round();
      final futureCurrent = v['current']! * math.pow(1 + rm, n);
      final needed = rm == 0
          ? (v['goal']! - futureCurrent) / n
          : (v['goal']! - futureCurrent) * rm / (math.pow(1 + rm, n) - 1);
      lines.add(
        '${tr('للوصول في', 'To reach it in')} ${fmtN(v['targetYears']!)} '
        '${tr('سنة ادّخر', 'years save')} ${fmtMoney(math.max(0, needed.toDouble()))}/${tr('شهر', 'month')}',
      );
    }
    return lines.join('\n');
  },
);

Widget simpleInterestTool() => CalcScreen(
  titleAr: 'الفائدة البسيطة',
  titleEn: 'Simple Interest',
  fields: [
    _num('principal', 'رأس المال', 'Principal', '10000'),
    _num('rate', 'الفائدة السنوية %', 'Annual rate %', '10'),
    _num('time', 'المدة', 'Time', '2'),
  ],
  options: [
    CalcOption('unit', 'وحدة المدة', 'Time unit', [
      ('years', 'سنوات', 'Years'),
      ('months', 'أشهر', 'Months'),
      ('days', 'أيام', 'Days'),
    ]),
  ],
  compute: (v, raw, opts) {
    final years = switch (opts['unit']) {
      'months' => v['time']! / 12,
      'days' => v['time']! / 365,
      _ => v['time']!,
    };
    final interest = v['principal']! * v['rate']! / 100 * years;
    return '${tr('الفائدة', 'Interest')}: ${fmtMoney(interest)}\n'
        '${tr('الإجمالي', 'Total')}: ${fmtMoney(v['principal']! + interest)}\n'
        '${tr('فائدة كل سنة', 'Interest per year')}: '
        '${fmtMoney(v['principal']! * v['rate']! / 100)}';
  },
);

Widget sipTool() => CalcScreen(
  titleAr: 'حاسبة الاستثمار الشهري (SIP)',
  titleEn: 'SIP Calculator',
  fields: [
    _num('monthly', 'الاستثمار الشهري', 'Monthly investment', '500'),
    _num('rate', 'العائد السنوي المتوقع %', 'Expected annual return %', '12'),
    _num('years', 'السنوات', 'Years', '10'),
    _num('stepUp', 'زيادة سنوية في المبلغ %', 'Annual step-up %', '0'),
  ],
  compute: (v, raw, opts) {
    final fv = sipFutureValue(
      v['monthly']!,
      v['rate']!,
      v['years']!,
      annualStepUpPct: v['stepUp']!,
    );
    var invested = 0.0;
    var amount = v['monthly']!;
    for (var m = 0; m < (v['years']! * 12).round(); m++) {
      if (m > 0 && m % 12 == 0) amount *= 1 + v['stepUp']! / 100;
      invested += amount;
    }
    return '${tr('القيمة المستقبلية', 'Future value')}: ${fmtMoney(fv)}\n'
        '${tr('إجمالي المستثمر', 'Total invested')}: ${fmtMoney(invested)}\n'
        '${tr('المكاسب', 'Gains')}: ${fmtMoney(fv - invested)} '
        '(${fmtN((fv / invested - 1) * 100, 1)}%)';
  },
  noteAr: 'افتراض الاستثمار أول كل شهر وعائد ثابت؛ ليس ضماناً.',
  noteEn:
      'Assumes start-of-month investing at a fixed return; not a guarantee.',
);

Widget splitBillTool() => CalcScreen(
  titleAr: 'حاسبة تقسيم الفاتورة',
  titleEn: 'Split Bill Calculator',
  fields: [
    _num('bill', 'مبلغ الفاتورة', 'Bill amount', '450'),
    _num('tip', 'الإكرامية %', 'Tip %', '10'),
    _num('tax', 'الضريبة %', 'Tax %', '14'),
    _num('people', 'عدد الأشخاص', 'People', '3'),
  ],
  compute: (v, raw, opts) {
    final people = math.max(1, v['people']!.round());
    final taxAmount = v['bill']! * v['tax']! / 100;
    final tipAmount = v['bill']! * v['tip']! / 100;
    final total = v['bill']! + taxAmount + tipAmount;
    return '${tr('الفاتورة', 'Bill')}: ${fmtMoney(v['bill']!)}\n'
        '${tr('الضريبة', 'Tax')}: ${fmtMoney(taxAmount)} · '
        '${tr('الإكرامية', 'Tip')}: ${fmtMoney(tipAmount)}\n'
        '${tr('الإجمالي', 'Total')}: ${fmtMoney(total)}\n'
        '${tr('لكل شخص', 'Per person')} ($people): ${fmtMoney(total / people)}';
  },
);

Widget timeCalculatorTool() => CalcScreen(
  titleAr: 'حاسبة الوقت',
  titleEn: 'Time Calculator',
  fields: [
    _txt('start', 'وقت البدء (HH:MM)', 'Start time (HH:MM)', '09:30'),
    _num('hours', 'ساعات للإضافة/الطرح', 'Hours to add/subtract', '2'),
    _num('minutes', 'دقائق', 'Minutes', '45'),
    _txt(
      'end',
      'أو وقت انتهاء للفرق (اختياري)',
      'Or end time for difference (optional)',
      '',
    ),
  ],
  options: [
    CalcOption('op', 'العملية', 'Operation', [
      ('add', 'إضافة', 'Add'),
      ('sub', 'طرح', 'Subtract'),
    ]),
  ],
  compute: (v, raw, opts) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$')
        .firstMatch(raw['start']!.trim());
    if (m == null) throw const FormatException('Use HH:MM for start time');
    final startMin =
        int.parse(m[1]!) * 60 + int.parse(m[2]!) + int.parse(m[3] ?? '0') / 60;
    final delta = v['hours']! * 60 + v['minutes']!;
    var resultMin = opts['op'] == 'add' ? startMin + delta : startMin - delta;
    final dayShift = (resultMin / 1440).floor();
    resultMin = resultMin % 1440;
    String hhmm(double mins) {
      final total = mins.round();
      return '${(total ~/ 60).toString().padLeft(2, '0')}:${(total % 60).toString().padLeft(2, '0')}';
    }

    final lines = <String>[
      '${tr('النتيجة', 'Result')}: ${hhmm(resultMin)}'
          '${dayShift != 0 ? ' (${dayShift > 0 ? '+' : ''}$dayShift ${tr('يوم', 'day(s)')})' : ''}',
      '${tr('المدة', 'Duration')}: ${fmtDurationHms(Duration(minutes: delta.round()))} '
          '= ${fmtN(delta / 60, 2)} ${tr('ساعة', 'hours')}',
    ];
    final endText = raw['end']!.trim();
    if (endText.isNotEmpty) {
      final em = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(endText);
      if (em == null) throw const FormatException('Use HH:MM for end time');
      var endMin = int.parse(em[1]!) * 60 + int.parse(em[2]!);
      var diff = endMin - startMin.round();
      if (diff < 0) diff += 1440;
      lines.add(
        '${tr('الفرق حتى', 'Difference to')} $endText: '
        '${fmtDurationHms(Duration(minutes: diff))} (${fmtN(diff / 60, 2)} ${tr('ساعة', 'hours')})',
      );
    }
    return lines.join('\n');
  },
);

Widget tipTool() => CalcScreen(
  titleAr: 'حاسبة الإكرامية',
  titleEn: 'Tip Calculator',
  fields: [
    _num('bill', 'مبلغ الفاتورة', 'Bill amount', '250'),
    _num('tip', 'الإكرامية %', 'Tip %', '15'),
    _num('people', 'عدد الأشخاص', 'People', '2'),
  ],
  compute: (v, raw, opts) {
    final people = math.max(1, v['people']!.round());
    final tip = v['bill']! * v['tip']! / 100;
    final total = v['bill']! + tip;
    final perPerson = total / people;
    final roundedUp = perPerson.ceilToDouble();
    final lines = <String>[
      '${tr('الإكرامية', 'Tip')}: ${fmtMoney(tip)}',
      '${tr('الإجمالي', 'Total')}: ${fmtMoney(total)}',
      '${tr('لكل شخص', 'Per person')}: ${fmtMoney(perPerson)}',
      '${tr('تقريب لأعلى لكل شخص', 'Rounded up per person')}: '
          '${fmtMoney(roundedUp, 0)} (${tr('إجمالي', 'total')} ${fmtMoney(roundedUp * people, 0)})',
      '',
      '${tr('نسب شائعة', 'Common tips')}:',
      for (final pct in [10.0, 12.5, 15.0, 18.0, 20.0])
        '  ${fmtN(pct)}%: ${fmtMoney(v['bill']! * pct / 100)} '
            '(${tr('إجمالي', 'total')} ${fmtMoney(v['bill']! * (1 + pct / 100))})',
    ];
    return lines.join('\n');
  },
);

Widget unitPriceTool() => CalcScreen(
  titleAr: 'مقارنة سعر الوحدة',
  titleEn: 'Unit Price Comparison',
  fields: [
    _num('priceA', 'سعر المنتج A', 'Price of A', '45'),
    _num('qtyA', 'كمية A', 'Quantity of A', '500'),
    _num('priceB', 'سعر المنتج B', 'Price of B', '70'),
    _num('qtyB', 'كمية B', 'Quantity of B', '1000'),
    _txt('unit', 'وحدة الكمية', 'Quantity unit', 'g'),
  ],
  compute: (v, raw, opts) {
    if (v['qtyA']! <= 0 || v['qtyB']! <= 0) {
      throw const FormatException('Quantities must be positive');
    }
    final unit = raw['unit']!.isEmpty ? 'unit' : raw['unit']!;
    final perA = v['priceA']! / v['qtyA']!;
    final perB = v['priceB']! / v['qtyB']!;
    final cheaper = perA < perB
        ? 'A'
        : perB < perA
        ? 'B'
        : '=';
    final savingPct = (1 - math.min(perA, perB) / math.max(perA, perB)) * 100;
    return 'A: ${fmtMoney(perA, 4)} / $unit '
        '(${fmtMoney(perA * 100)} / 100$unit)\n'
        'B: ${fmtMoney(perB, 4)} / $unit '
        '(${fmtMoney(perB * 100)} / 100$unit)\n'
        '${cheaper == '=' ? tr('متساويان في القيمة', 'Equal value') : '${tr('الأرخص', 'Cheaper')}: $cheaper (${tr('توفير', 'saves')} ${fmtN(savingPct, 1)}%)'}';
  },
);

Widget vatTool() => CalcScreen(
  titleAr: 'حاسبة ضريبة القيمة المضافة',
  titleEn: 'VAT / GST / Sales Tax',
  fields: [
    _num('amount', 'المبلغ', 'Amount', '1000'),
    _num('rate', 'نسبة الضريبة %', 'Tax rate %', '14'),
  ],
  options: [
    CalcOption('mode', 'الوضع', 'Mode', [
      ('add', 'إضافة ضريبة (صافي ← إجمالي)', 'Add tax (net → gross)'),
      ('remove', 'استخراج ضريبة (إجمالي ← صافي)', 'Remove tax (gross → net)'),
    ]),
  ],
  compute: (v, raw, opts) {
    final rate = v['rate']! / 100;
    final double net;
    final double gross;
    if (opts['mode'] == 'add') {
      net = v['amount']!;
      gross = net * (1 + rate);
    } else {
      gross = v['amount']!;
      net = gross / (1 + rate);
    }
    return '${tr('الصافي (بدون ضريبة)', 'Net (excl. tax)')}: ${fmtMoney(net)}\n'
        '${tr('الضريبة', 'Tax')} (${fmtN(v['rate']!)}%): ${fmtMoney(gross - net)}\n'
        '${tr('الإجمالي (شامل الضريبة)', 'Gross (incl. tax)')}: ${fmtMoney(gross)}';
  },
  noteAr: 'نسب شائعة: مصر 14%، السعودية 15%، الإمارات 5%، بريطانيا 20%.',
  noteEn: 'Common rates: Egypt 14%, Saudi 15%, UAE 5%, UK 20%.',
);

Widget weekNumberTool() => CalcScreen(
  titleAr: 'رقم الأسبوع',
  titleEn: 'Week Number',
  fields: [_txt('date', 'التاريخ', 'Date', _today())],
  compute: (v, raw, opts) {
    final d = parseDateFlex(raw['date']!);
    final iso = isoWeekDate(d);
    final doy = dayOfYear(d);
    final daysInYear = isLeapYear(d.year) ? 366 : 365;
    final quarter = (d.month - 1) ~/ 3 + 1;
    // Monday of this ISO week.
    final monday = DateTime.utc(
      d.year,
      d.month,
      d.day,
    ).subtract(Duration(days: d.weekday - 1));
    return '${fmtDate(d)} (${weekdayName(d, ar: AppState.isAr)})\n'
        '${tr('أسبوع ISO', 'ISO week')}: ${iso.$1}-W${iso.$2.toString().padLeft(2, '0')}-${iso.$3}\n'
        '${tr('يوم السنة', 'Day of year')}: $doy / $daysInYear '
        '(${daysInYear - doy} ${tr('يوم متبقٍ', 'days left')})\n'
        '${tr('الربع', 'Quarter')}: Q$quarter\n'
        '${tr('اثنين هذا الأسبوع', 'Monday of this week')}: ${fmtDate(monday)} · '
        '${tr('الأحد', 'Sunday')}: ${fmtDate(monday.add(const Duration(days: 6)))}';
  },
);

Widget weightedAverageTool() => CalcScreen(
  titleAr: 'المتوسط المرجح',
  titleEn: 'Weighted Average',
  fields: [
    _txt(
      'pairs',
      'أزواج: قيمة وزن (سطر لكل زوج)',
      'Pairs: value weight (one per line)',
      '90 3\n80 2\n70 1',
      multiline: true,
    ),
  ],
  compute: (v, raw, opts) {
    var weightedSum = 0.0;
    var totalWeight = 0.0;
    var count = 0;
    for (final line in raw['pairs']!.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final parts = t
          .split(RegExp(r'[\s,;x×]+'))
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.length != 2) {
        throw FormatException('Each line needs "value weight": "$t"');
      }
      final value = double.tryParse(parts[0]);
      final weight = double.tryParse(parts[1]);
      if (value == null || weight == null) {
        throw FormatException('Not numbers: "$t"');
      }
      weightedSum += value * weight;
      totalWeight += weight;
      count++;
    }
    if (count == 0 || totalWeight == 0) {
      throw const FormatException('Enter pairs with non-zero total weight');
    }
    return '${tr('المتوسط المرجح', 'Weighted average')}: '
        '${fmtN(weightedSum / totalWeight, 6)}\n'
        '${tr('إجمالي الأوزان', 'Total weight')}: ${fmtN(totalWeight)}\n'
        '${tr('عدد العناصر', 'Items')}: $count';
  },
);

Widget workingDaysTool() => CalcScreen(
  titleAr: 'حاسبة أيام العمل',
  titleEn: 'Working Days Calculator',
  fields: [
    _txt('start', 'تاريخ البدء', 'Start date', _today()),
    _txt(
      'end',
      'تاريخ الانتهاء',
      'End date',
      fmtDate(DateTime.now().add(const Duration(days: 30))),
    ),
    _txt(
      'holidays',
      'إجازات رسمية (YYYY-MM-DD، سطر لكل واحدة)',
      'Holidays (YYYY-MM-DD, one per line)',
      '',
      multiline: true,
    ),
  ],
  options: [
    CalcOption('weekend', 'العطلة الأسبوعية', 'Weekend', [
      ('sat-sun', 'السبت والأحد', 'Sat + Sun'),
      ('fri-sat', 'الجمعة والسبت', 'Fri + Sat'),
      ('fri', 'الجمعة فقط', 'Friday only'),
      ('sun', 'الأحد فقط', 'Sunday only'),
    ]),
  ],
  compute: (v, raw, opts) {
    final start = parseDateFlex(raw['start']!);
    final end = parseDateFlex(raw['end']!);
    final holidays = raw['holidays']!
        .split(RegExp(r'[\s,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .map((e) => fmtDate(parseDateFlex(e)))
        .toSet();
    final weekend = switch (opts['weekend']) {
      'fri-sat' => {5, 6},
      'fri' => {5},
      'sun' => {7},
      _ => {6, 7},
    };
    final a = DateTime.utc(start.year, start.month, start.day);
    final b = DateTime.utc(end.year, end.month, end.day);
    final calendarDays = b.difference(a).inDays.abs() + 1;
    final work = businessDays(start, end, weekend: weekend, holidays: holidays);
    return '${tr('أيام العمل', 'Working days')}: $work\n'
        '${tr('أيام تقويمية (شاملة الطرفين)', 'Calendar days (inclusive)')}: $calendarDays\n'
        '${tr('أيام العطل', 'Days off')}: ${calendarDays - work}\n'
        '${tr('أسابيع عمل تقريباً', 'Working weeks approx')}: ${fmtN(work / 5, 1)}';
  },
);
