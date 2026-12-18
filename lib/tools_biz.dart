// Business, security and file tools (batches 11-12): 52 tools.
// Pure logic lives in the public classes below (unit-tested in
// test/biz_test.dart); screens are thin glass-UI shells over them.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pointycastle/api.dart'
    show
        AEADParameters,
        KeyParameter,
        ParametersWithRandom,
        ParametersWithSaltConfiguration,
        PrivateKeyParameter,
        PublicKeyParameter;
import 'package:pointycastle/asymmetric/api.dart'
    show RSAPrivateKey, RSAPublicKey, RSASignature;
import 'package:pointycastle/asymmetric/rsa.dart' show RSAEngine;
import 'package:pointycastle/block/aes.dart' show AESEngine;
import 'package:pointycastle/block/modes/gcm.dart' show GCMBlockCipher;
import 'package:pointycastle/digests/sha256.dart' show SHA256Digest;
import 'package:pointycastle/ecc/api.dart' show ECPrivateKey, ECSignature;
import 'package:pointycastle/ecc/curves/prime256v1.dart'
    show ECCurve_prime256v1;
import 'package:pointycastle/ecc/curves/secp256k1.dart' show ECCurve_secp256k1;
import 'package:pointycastle/ecc/curves/secp384r1.dart' show ECCurve_secp384r1;
import 'package:pointycastle/key_generators/api.dart'
    show ECKeyGeneratorParameters, RSAKeyGeneratorParameters;
import 'package:pointycastle/key_generators/ec_key_generator.dart'
    show ECKeyGenerator;
import 'package:pointycastle/key_generators/rsa_key_generator.dart'
    show RSAKeyGenerator;
import 'package:pointycastle/random/fortuna_random.dart' show FortunaRandom;
import 'package:pointycastle/signers/ecdsa_signer.dart' show ECDSASigner;
import 'package:pointycastle/signers/pss_signer.dart' show PSSSigner;
import 'package:pointycastle/signers/rsa_signer.dart' show RSASigner;

import 'core.dart';
import 'engines.dart';

// ---------- shared small helpers ----------
Widget _sp([double h = 14]) => SizedBox(height: h);

Widget _title(String s) => Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: Text(
    s,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
  ),
);

Widget _field(
  TextEditingController c,
  String label, {
  String? hint,
  TextInputType? keyboard,
  int maxLines = 1,
  bool obscure = false,
  ValueChanged<String>? onChanged,
}) => TextField(
  controller: c,
  keyboardType: keyboard,
  maxLines: maxLines,
  obscureText: obscure,
  onChanged: onChanged,
  decoration: fieldDeco(label, hint: hint),
);

const _numKb = TextInputType.numberWithOptions(decimal: true, signed: true);

Widget _actions(List<Widget> children) =>
    Wrap(spacing: 10, runSpacing: 10, children: children);

String fmtNum(double v) {
  if (!v.isFinite) return '—';
  if (v == v.roundToDouble() && v.abs() < 1e15) return _group(v.toInt());
  var s = v.abs() >= 1000
      ? v.toStringAsFixed(2)
      : v.toStringAsFixed(v.abs() < 0.01 && v != 0 ? 6 : 4);
  if (s.contains('.')) {
    s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  final neg = s.startsWith('-');
  final parts = (neg ? s.substring(1) : s).split('.');
  final whole = _group(int.tryParse(parts[0]) ?? 0);
  return '${neg ? '-' : ''}$whole${parts.length > 1 ? '.${parts[1]}' : ''}';
}

String _group(int n) {
  final neg = n < 0;
  var s = n.abs().toString();
  final out = StringBuffer();
  while (s.length > 3) {
    out.write(',${s.substring(s.length - 3)}');
    s = s.substring(0, s.length - 3);
  }
  return '${neg ? '-' : ''}$s$out';
}

double numOf(String s) =>
    double.tryParse(s.trim().replaceAll(',', '').replaceAll('%', '')) ?? 0;

Widget _stat(String label, String value) => Glass(
  radius: 16,
  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        value,
        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 2),
      Text(label, style: const TextStyle(fontSize: 12.5)),
    ],
  ),
);

Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) => Glass(
  radius: 14,
  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
  child: Row(
    children: [
      Expanded(child: Text(label, style: const TextStyle(fontSize: 15))),
      Switch(value: value, onChanged: onChanged),
    ],
  ),
);

Widget _copyShare(BuildContext context, String text, {String? fileName}) =>
    _actions([
      GhostButton(
        label: tr('نسخ', 'Copy'),
        icon: Icons.copy,
        onTap: text.isEmpty ? null : () => copyText(context, text),
      ),
      GhostButton(
        label: tr('مشاركة', 'Share'),
        icon: Icons.share,
        onTap: text.isEmpty ? null : () => shareText(text),
      ),
      if (fileName != null)
        GhostButton(
          label: tr('حفظ ملف', 'Save file'),
          icon: Icons.save_alt,
          onTap: text.isEmpty
              ? null
              : () => saveBytes(
                  context,
                  Uint8List.fromList(utf8.encode(text)),
                  fileName,
                  mimeType: 'text/plain',
                ),
        ),
    ]);

Uint8List randBytes(int n) {
  final r = math.Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

String hexOf(List<int> b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Uint8List? unhex(String s) {
  final t = s.replaceAll(RegExp(r'[\s:]'), '').toLowerCase();
  if (t.length.isOdd || !RegExp(r'^[0-9a-f]*$').hasMatch(t)) return null;
  return Uint8List.fromList([
    for (var i = 0; i < t.length; i += 2)
      int.parse(t.substring(i, i + 2), radix: 16),
  ]);
}

String b64url(List<int> b) => base64Url.encode(b).replaceAll('=', '');

Uint8List b64urlDecode(String s) {
  var t = s.trim().replaceAll('-', '+').replaceAll('_', '/');
  while (t.length % 4 != 0) {
    t += '=';
  }
  return base64.decode(t);
}

// ================= pure logic: business calculators =================
class BizCalc {
  static Map<String, double> breakEven({
    required double fixedCosts,
    required double price,
    required double variableCost,
    double targetProfit = 0,
  }) {
    final contrib = price - variableCost;
    final units = contrib > 0 ? fixedCosts / contrib : double.infinity;
    final targetUnits = contrib > 0
        ? (fixedCosts + targetProfit) / contrib
        : double.infinity;
    return {
      'contribution': contrib,
      'marginPct': price == 0 ? 0 : contrib / price * 100,
      'units': units,
      'unitsCeil': units.isFinite ? units.ceilToDouble() : units,
      'revenue': units * price,
      'targetUnits': targetUnits,
      'targetRevenue': targetUnits * price,
    };
  }

  static Map<String, double> commission({
    required double sales,
    required double ratePct,
    double baseSalary = 0,
    double quota = 0,
    double bonusRatePct = 0,
  }) {
    final over = quota > 0 ? math.max(0.0, sales - quota) : 0.0;
    final base = (sales - over) * ratePct / 100;
    final bonus = over * (bonusRatePct > 0 ? bonusRatePct : ratePct) / 100;
    return {
      'commission': base + bonus,
      'baseCommission': base,
      'bonus': bonus,
      'totalPay': baseSalary + base + bonus,
      'quotaPct': quota == 0 ? 0 : sales / quota * 100,
      'effectiveRate': sales == 0 ? 0 : (base + bonus) / sales * 100,
    };
  }

  static Map<String, double> conversion({
    required double visitors,
    required double conversions,
    double valuePerConversion = 0,
    double targetRatePct = 0,
  }) {
    final rate = visitors == 0 ? 0.0 : conversions / visitors * 100;
    return {
      'ratePct': rate,
      'nonConverting': visitors - conversions,
      'revenue': conversions * valuePerConversion,
      'revenuePerVisitor': visitors == 0
          ? 0
          : conversions * valuePerConversion / visitors,
      'neededForTarget': visitors * targetRatePct / 100,
      'extraNeeded': math.max(
        0.0,
        visitors * targetRatePct / 100 - conversions,
      ),
    };
  }

  static Map<String, double> cpc({
    required double spend,
    required double clicks,
    double impressions = 0,
    double conversions = 0,
  }) => {
    'cpc': clicks == 0 ? 0 : spend / clicks,
    'ctrPct': impressions == 0 ? 0 : clicks / impressions * 100,
    'cpm': impressions == 0 ? 0 : spend / impressions * 1000,
    'costPerConversion': conversions == 0 ? 0 : spend / conversions,
    'conversionPct': clicks == 0 ? 0 : conversions / clicks * 100,
  };

  static Map<String, double> cpm({
    required double spend,
    required double impressions,
    double clicks = 0,
    double budget = 0,
  }) {
    final c = impressions == 0 ? 0.0 : spend / impressions * 1000;
    return {
      'cpm': c,
      'impressionsPerUnit': c == 0 ? 0 : 1000 / c,
      'ctrPct': impressions == 0 ? 0 : clicks / impressions * 100,
      'cpc': clicks == 0 ? 0 : spend / clicks,
      'budgetImpressions': c == 0 ? 0 : budget / c * 1000,
    };
  }

  static Map<String, double> ctr({
    required double impressions,
    required double clicks,
    double targetCtrPct = 0,
  }) => {
    'ctrPct': impressions == 0 ? 0 : clicks / impressions * 100,
    'clicksPerThousand': impressions == 0 ? 0 : clicks / impressions * 1000,
    'nonClicks': impressions - clicks,
    'neededClicks': impressions * targetCtrPct / 100,
    'extraClicks': math.max(0.0, impressions * targetCtrPct / 100 - clicks),
  };

  static Map<String, double> markup({
    required double cost,
    required double markupPct,
    double quantity = 1,
    double taxPct = 0,
  }) {
    final price = cost * (1 + markupPct / 100);
    return {
      'price': price,
      'profitPerUnit': price - cost,
      'marginPct': price == 0 ? 0 : (price - cost) / price * 100,
      'priceWithTax': price * (1 + taxPct / 100),
      'totalRevenue': price * quantity,
      'totalProfit': (price - cost) * quantity,
    };
  }

  static Map<String, double> margin({
    required double cost,
    required double price,
    double quantity = 1,
  }) {
    final profit = price - cost;
    return {
      'profit': profit,
      'marginPct': price == 0 ? 0 : profit / price * 100,
      'markupPct': cost == 0 ? 0 : profit / cost * 100,
      'totalRevenue': price * quantity,
      'totalCost': cost * quantity,
      'totalProfit': profit * quantity,
      'priceFor50Margin': cost * 2,
    };
  }

  static Map<String, double> revenue({
    required double units,
    required double price,
    double growthPct = 0,
    double months = 12,
    double costs = 0,
  }) {
    final monthly = units * price;
    var projected = 0.0;
    var m = monthly;
    for (var i = 0; i < months.round(); i++) {
      projected += m;
      m *= 1 + growthPct / 100;
    }
    return {
      'monthly': monthly,
      'annualFlat': monthly * 12,
      'projected': projected,
      'finalMonth': months <= 0
          ? monthly
          : monthly * math.pow(1 + growthPct / 100, months - 1),
      'profit': monthly - costs,
      'profitMarginPct': monthly == 0 ? 0 : (monthly - costs) / monthly * 100,
      'arr': monthly * 12,
    };
  }

  static Map<String, double> roas({
    required double adSpend,
    required double revenue,
    double cogsPct = 0,
    double otherCosts = 0,
  }) {
    final gross = revenue * (1 - cogsPct / 100);
    return {
      'roas': adSpend == 0 ? 0 : revenue / adSpend,
      'roiPct': adSpend == 0 ? 0 : (revenue - adSpend) / adSpend * 100,
      'grossProfit': gross,
      'netProfit': gross - adSpend - otherCosts,
      'breakEvenRoas': cogsPct >= 100 ? double.infinity : 100 / (100 - cogsPct),
      'profitPerUnitSpend': adSpend == 0
          ? 0
          : (gross - adSpend - otherCosts) / adSpend,
    };
  }
}

// ================= pure logic: business documents =================
class BizLine {
  String desc;
  double qty;
  double price;
  BizLine(this.desc, this.qty, this.price);
  double get total => qty * price;
}

class BizDocMath {
  static ({double subtotal, double discount, double tax, double total}) totals(
    List<BizLine> lines, {
    double discountPct = 0,
    double taxPct = 0,
    bool credit = false,
  }) {
    final sub = lines.fold(0.0, (a, l) => a + l.total);
    final disc = sub * discountPct / 100;
    final tax = (sub - disc) * taxPct / 100;
    var total = sub - disc + tax;
    if (credit) total = -total.abs();
    return (subtotal: sub, discount: disc, tax: tax, total: total);
  }
}

// ================= pure logic: TOTP / base32 =================
class Totp {
  static const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static String base32Encode(List<int> bytes) {
    final out = StringBuffer();
    var bits = 0, value = 0;
    for (final b in bytes) {
      value = (value << 8) | b;
      bits += 8;
      while (bits >= 5) {
        out.write(_alphabet[(value >> (bits - 5)) & 31]);
        bits -= 5;
      }
    }
    if (bits > 0) out.write(_alphabet[(value << (5 - bits)) & 31]);
    return out.toString();
  }

  static Uint8List base32Decode(String s) {
    final t = s.toUpperCase().replaceAll(RegExp(r'[\s\-=]'), '');
    final out = <int>[];
    var bits = 0, value = 0;
    for (final ch in t.split('')) {
      final idx = _alphabet.indexOf(ch);
      if (idx < 0) throw FormatException('Invalid base32 character: $ch');
      value = (value << 5) | idx;
      bits += 5;
      if (bits >= 8) {
        out.add((value >> (bits - 8)) & 0xFF);
        bits -= 8;
      }
    }
    return Uint8List.fromList(out);
  }

  static String code(
    List<int> secret, {
    required int epochSeconds,
    int digits = 6,
    int period = 30,
    String algo = 'SHA1',
  }) {
    final counter = epochSeconds ~/ period;
    final msg = ByteData(8)..setUint64(0, counter);
    final hash = switch (algo) {
      'SHA256' => Hmac(sha256, secret),
      'SHA512' => Hmac(sha512, secret),
      _ => Hmac(sha1, secret),
    };
    final digest = hash.convert(msg.buffer.asUint8List()).bytes;
    final offset = digest.last & 0x0F;
    final binary =
        ((digest[offset] & 0x7F) << 24) |
        ((digest[offset + 1] & 0xFF) << 16) |
        ((digest[offset + 2] & 0xFF) << 8) |
        (digest[offset + 3] & 0xFF);
    final mod = math.pow(10, digits).toInt();
    return (binary % mod).toString().padLeft(digits, '0');
  }

  static String otpauthUri({
    required String secretBase32,
    required String account,
    required String issuer,
    int digits = 6,
    int period = 30,
    String algo = 'SHA1',
  }) {
    final label = Uri.encodeComponent(
      issuer.isEmpty ? account : '$issuer:$account',
    );
    final q = {
      'secret': secretBase32.replaceAll(' ', ''),
      if (issuer.isNotEmpty) 'issuer': issuer,
      'algorithm': algo,
      'digits': '$digits',
      'period': '$period',
    };
    return 'otpauth://totp/$label?${Uri(queryParameters: q).query}';
  }
}

// ================= pure logic: hashes / JWT =================
Map<String, String> hashAll(List<int> bytes, {String hmacKey = ''}) {
  final out = <String, String>{
    'MD5': md5.convert(bytes).toString(),
    'SHA-1': sha1.convert(bytes).toString(),
    'SHA-256': sha256.convert(bytes).toString(),
    'SHA-384': sha384.convert(bytes).toString(),
    'SHA-512': sha512.convert(bytes).toString(),
  };
  if (hmacKey.isNotEmpty) {
    final k = utf8.encode(hmacKey);
    out['HMAC-SHA256'] = Hmac(sha256, k).convert(bytes).toString();
    out['HMAC-SHA512'] = Hmac(sha512, k).convert(bytes).toString();
  }
  return out;
}

class JwtTools {
  static ({
    Map<String, dynamic> header,
    Map<String, dynamic> payload,
    String signingInput,
    Uint8List signature,
  })
  decode(String token) {
    final parts = token.trim().split('.');
    if (parts.length != 3) {
      throw const FormatException('A JWT has exactly 3 dot-separated parts');
    }
    Map<String, dynamic> json(String p) {
      final v = jsonDecode(utf8.decode(b64urlDecode(p)));
      if (v is! Map<String, dynamic>) {
        throw const FormatException('JWT part is not a JSON object');
      }
      return v;
    }

    return (
      header: json(parts[0]),
      payload: json(parts[1]),
      signingInput: '${parts[0]}.${parts[1]}',
      signature: b64urlDecode(parts[2]),
    );
  }

  static Hash _hashFor(String alg) => switch (alg) {
    'HS384' => sha384,
    'HS512' => sha512,
    _ => sha256,
  };

  static String signHs(
    Map<String, dynamic> payload,
    String secret, {
    String alg = 'HS256',
    Map<String, dynamic> extraHeader = const {},
  }) {
    final header = {'alg': alg, 'typ': 'JWT', ...extraHeader};
    final input =
        '${b64url(utf8.encode(jsonEncode(header)))}.${b64url(utf8.encode(jsonEncode(payload)))}';
    final sig = Hmac(
      _hashFor(alg),
      utf8.encode(secret),
    ).convert(utf8.encode(input)).bytes;
    return '$input.${b64url(sig)}';
  }

  static bool verifyHs(String token, String secret) {
    try {
      final d = decode(token);
      final alg = '${d.header['alg']}';
      if (!alg.startsWith('HS')) return false;
      final expected = Hmac(
        _hashFor(alg),
        utf8.encode(secret),
      ).convert(utf8.encode(d.signingInput)).bytes;
      if (expected.length != d.signature.length) return false;
      var diff = 0;
      for (var i = 0; i < expected.length; i++) {
        diff |= expected[i] ^ d.signature[i];
      }
      return diff == 0;
    } catch (_) {
      return false;
    }
  }

  /// Human status for exp/nbf/iat claims. [nowSeconds] injectable for tests.
  static String timeStatus(Map<String, dynamic> payload, int nowSeconds) {
    final exp = payload['exp'];
    final nbf = payload['nbf'];
    if (nbf is num && nowSeconds < nbf) return 'not-yet-valid';
    if (exp is num) return nowSeconds >= exp ? 'expired' : 'valid';
    return 'no-expiry';
  }
}

// ================= pure logic: AES-256-GCM password box =================
/// Envelope: "TBX1" | iterations u32be | salt16 | nonce12 | nameLen u16be |
/// name utf8 | AES-256-GCM ciphertext+tag. Key = PBKDF2-HMAC-SHA256.
/// The whole header is the GCM associated data, so tampering is detected.
class CryptoBox {
  static const defaultIterations = 150000;

  static Uint8List deriveKey(
    String password,
    List<int> salt,
    int iterations, {
    int length = 32,
  }) {
    final pw = utf8.encode(password);
    final out = <int>[];
    var block = 1;
    while (out.length < length) {
      final mac = Hmac(sha256, pw);
      var u = mac.convert([
        ...salt,
        (block >> 24) & 255,
        (block >> 16) & 255,
        (block >> 8) & 255,
        block & 255,
      ]).bytes;
      final t = List<int>.from(u);
      for (var i = 1; i < iterations; i++) {
        u = Hmac(sha256, pw).convert(u).bytes;
        for (var j = 0; j < t.length; j++) {
          t[j] ^= u[j];
        }
      }
      out.addAll(t);
      block++;
    }
    return Uint8List.fromList(out.sublist(0, length));
  }

  static Uint8List _gcm(
    bool encrypt,
    Uint8List key,
    Uint8List nonce,
    Uint8List aad,
    Uint8List data,
  ) {
    final cipher = GCMBlockCipher(AESEngine())
      ..init(encrypt, AEADParameters(KeyParameter(key), 128, nonce, aad));
    return cipher.process(data);
  }

  static Uint8List encryptBytes(
    List<int> plain,
    String password, {
    String name = '',
    int iterations = defaultIterations,
  }) {
    final salt = randBytes(16);
    final nonce = randBytes(12);
    final nameBytes = utf8.encode(name);
    final header = BytesBuilder()
      ..add(utf8.encode('TBX1'))
      ..add((ByteData(4)..setUint32(0, iterations)).buffer.asUint8List())
      ..add(salt)
      ..add(nonce)
      ..add((ByteData(2)..setUint16(0, nameBytes.length)).buffer.asUint8List())
      ..add(nameBytes);
    final head = header.toBytes();
    final key = deriveKey(password, salt, iterations);
    final ct = _gcm(true, key, nonce, head, Uint8List.fromList(plain));
    return Uint8List.fromList([...head, ...ct]);
  }

  static ({String name, Uint8List plain}) decryptBytes(
    List<int> data,
    String password,
  ) {
    if (data.length < 4 + 4 + 16 + 12 + 2 + 16 ||
        utf8.decode(data.sublist(0, 4), allowMalformed: true) != 'TBX1') {
      throw const FormatException('Not a Toolbox .enc file (bad header)');
    }
    final bd = ByteData.sublistView(Uint8List.fromList(data));
    final iterations = bd.getUint32(4);
    if (iterations < 1 || iterations > 5000000) {
      throw const FormatException('Unreasonable iteration count in header');
    }
    final salt = data.sublist(8, 24);
    final nonce = Uint8List.fromList(data.sublist(24, 36));
    final nameLen = bd.getUint16(36);
    final headLen = 38 + nameLen;
    if (data.length < headLen + 16) {
      throw const FormatException('Truncated encrypted file');
    }
    final name = utf8.decode(data.sublist(38, headLen), allowMalformed: true);
    final head = Uint8List.fromList(data.sublist(0, headLen));
    final key = deriveKey(password, salt, iterations);
    try {
      final plain = _gcm(
        false,
        key,
        nonce,
        head,
        Uint8List.fromList(data.sublist(headLen)),
      );
      return (name: name, plain: plain);
    } catch (_) {
      throw const FormatException('Wrong password or corrupted/tampered data');
    }
  }

  static String encryptText(String text, String password) =>
      base64.encode(encryptBytes(utf8.encode(text), password));

  static String decryptText(String encoded, String password) {
    final bytes = base64.decode(encoded.replaceAll(RegExp(r'\s'), ''));
    return utf8.decode(decryptBytes(bytes, password).plain);
  }
}

// ================= pure logic: Ed25519 (RFC 8032) =================
/// Straightforward BigInt implementation for key generation and signing
/// one's own tokens/keys. Not constant-time; do not use as a server HSM.
class Ed25519 {
  static final _q = (BigInt.one << 255) - BigInt.from(19);
  static final _l =
      (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final _d =
      (-BigInt.from(121665) * BigInt.from(121666).modInverse(_q)) % _q;
  static final _i = BigInt.two.modPow((_q - BigInt.one) ~/ BigInt.from(4), _q);

  static BigInt _xRecover(BigInt y) {
    final xx =
        (y * y - BigInt.one) * (_d * y * y + BigInt.one).modInverse(_q) % _q;
    var x = xx.modPow((_q + BigInt.from(3)) ~/ BigInt.from(8), _q);
    if ((x * x - xx) % _q != BigInt.zero) x = (x * _i) % _q;
    if (x.isOdd) x = _q - x;
    return x;
  }

  static final _by = BigInt.from(4) * BigInt.from(5).modInverse(_q) % _q;
  static final _b = (_xRecover(_by), _by);

  static (BigInt, BigInt) _add((BigInt, BigInt) p, (BigInt, BigInt) r) {
    final t = _d * p.$1 * r.$1 * p.$2 * r.$2 % _q;
    final x =
        (p.$1 * r.$2 + r.$1 * p.$2) * (BigInt.one + t).modInverse(_q) % _q;
    final y =
        (p.$2 * r.$2 + p.$1 * r.$1) * (BigInt.one - t).modInverse(_q) % _q;
    return (x, y);
  }

  static (BigInt, BigInt) _mul((BigInt, BigInt) p, BigInt e) {
    var result = (BigInt.zero, BigInt.one);
    var addend = p;
    var k = e;
    while (k > BigInt.zero) {
      if (k.isOdd) result = _add(result, addend);
      addend = _add(addend, addend);
      k = k >> 1;
    }
    return result;
  }

  static Uint8List _encodePoint((BigInt, BigInt) p) {
    final bytes = _leBytes(p.$2, 32);
    if (p.$1.isOdd) bytes[31] |= 0x80;
    return bytes;
  }

  static (BigInt, BigInt) _decodePoint(List<int> s) {
    final yBytes = List<int>.from(s);
    final sign = (yBytes[31] & 0x80) != 0;
    yBytes[31] &= 0x7F;
    final y = _leInt(yBytes);
    var x = _xRecover(y);
    if (x.isOdd != sign) x = _q - x;
    return (x, y);
  }

  static Uint8List _leBytes(BigInt v, int len) {
    final out = Uint8List(len);
    var x = v;
    for (var i = 0; i < len; i++) {
      out[i] = (x & BigInt.from(255)).toInt();
      x = x >> 8;
    }
    return out;
  }

  static BigInt _leInt(List<int> b) {
    var v = BigInt.zero;
    for (var i = b.length - 1; i >= 0; i--) {
      v = (v << 8) | BigInt.from(b[i]);
    }
    return v;
  }

  static ({Uint8List seed, Uint8List publicKey, BigInt a, Uint8List prefix})
  _expand(List<int> seed) {
    final h = sha512.convert(seed).bytes;
    final aBytes = List<int>.from(h.sublist(0, 32));
    aBytes[0] &= 248;
    aBytes[31] &= 63;
    aBytes[31] |= 64;
    final a = _leInt(aBytes);
    return (
      seed: Uint8List.fromList(seed),
      publicKey: _encodePoint(_mul(_b, a)),
      a: a,
      prefix: Uint8List.fromList(h.sublist(32)),
    );
  }

  static Uint8List publicKeyFromSeed(List<int> seed) => _expand(seed).publicKey;

  static Uint8List sign(List<int> seed, List<int> message) {
    final k = _expand(seed);
    final r = _leInt(sha512.convert([...k.prefix, ...message]).bytes) % _l;
    final rEnc = _encodePoint(_mul(_b, r));
    final h =
        _leInt(sha512.convert([...rEnc, ...k.publicKey, ...message]).bytes) %
        _l;
    final s = (r + h * k.a) % _l;
    return Uint8List.fromList([...rEnc, ..._leBytes(s, 32)]);
  }

  static bool verify(List<int> publicKey, List<int> message, List<int> sig) {
    if (publicKey.length != 32 || sig.length != 64) return false;
    try {
      final rPoint = _decodePoint(sig.sublist(0, 32));
      final aPoint = _decodePoint(publicKey);
      final s = _leInt(sig.sublist(32));
      if (s >= _l) return false;
      final h =
          _leInt(
            sha512.convert([
              ...sig.sublist(0, 32),
              ...publicKey,
              ...message,
            ]).bytes,
          ) %
          _l;
      final left = _mul(_b, s);
      final right = _add(rPoint, _mul(aPoint, h));
      return left.$1 == right.$1 && left.$2 == right.$2;
    } catch (_) {
      return false;
    }
  }
}

// ================= pure logic: DER / PEM / OpenSSH keys =================
Uint8List _derLen(int len) {
  if (len < 128) return Uint8List.fromList([len]);
  final bytes = <int>[];
  var v = len;
  while (v > 0) {
    bytes.insert(0, v & 255);
    v >>= 8;
  }
  return Uint8List.fromList([0x80 | bytes.length, ...bytes]);
}

Uint8List _der(int tag, List<int> content) =>
    Uint8List.fromList([tag, ..._derLen(content.length), ...content]);

Uint8List _derInt(BigInt v) {
  var bytes = <int>[];
  var x = v;
  if (x == BigInt.zero) bytes = [0];
  while (x > BigInt.zero) {
    bytes.insert(0, (x & BigInt.from(255)).toInt());
    x = x >> 8;
  }
  if (bytes.first & 0x80 != 0) bytes.insert(0, 0);
  return _der(0x02, bytes);
}

Uint8List _derSeq(List<List<int>> parts) =>
    _der(0x30, [for (final p in parts) ...p]);

Uint8List _derOid(List<int> arcs) {
  final out = <int>[arcs[0] * 40 + arcs[1]];
  for (final arc in arcs.skip(2)) {
    final stack = <int>[arc & 0x7F];
    var v = arc >> 7;
    while (v > 0) {
      stack.insert(0, 0x80 | (v & 0x7F));
      v >>= 7;
    }
    out.addAll(stack);
  }
  return _der(0x06, out);
}

String pemEncode(String label, List<int> der) {
  final b64 = base64.encode(der);
  final lines = [
    for (var i = 0; i < b64.length; i += 64)
      b64.substring(i, math.min(i + 64, b64.length)),
  ];
  return '-----BEGIN $label-----\n${lines.join('\n')}\n-----END $label-----';
}

FortunaRandom _secureRandom() {
  final r = FortunaRandom()..seed(KeyParameter(randBytes(32)));
  return r;
}

Uint8List _bigBytes(BigInt v, [int? len]) {
  var bytes = <int>[];
  var x = v;
  if (x == BigInt.zero) bytes = [0];
  while (x > BigInt.zero) {
    bytes.insert(0, (x & BigInt.from(255)).toInt());
    x = x >> 8;
  }
  if (len != null) {
    if (bytes.length > len) bytes = bytes.sublist(bytes.length - len);
    while (bytes.length < len) {
      bytes.insert(0, 0);
    }
  }
  return Uint8List.fromList(bytes);
}

Uint8List _sshString(List<int> b) => Uint8List.fromList([
  ...((ByteData(4)..setUint32(0, b.length)).buffer.asUint8List()),
  ...b,
]);

Uint8List _sshMpint(BigInt v) {
  var bytes = _bigBytes(v).toList();
  if (bytes.first & 0x80 != 0) bytes.insert(0, 0);
  if (v == BigInt.zero) bytes = [];
  return _sshString(bytes);
}

/// OpenSSH private key file (unencrypted, cipher "none") for one key.
/// [publicBlob] is the full authorized_keys blob; [privateSection] the
/// type-specific fields after checkints + keytype.
String opensshPrivateKey(
  Uint8List publicBlob,
  List<int> privateSection,
  String comment,
) {
  final check = randBytes(4);
  final priv = BytesBuilder()
    ..add(check)
    ..add(check)
    ..add(privateSection)
    ..add(_sshString(utf8.encode(comment)));
  var body = priv.toBytes();
  final padLen = (8 - body.length % 8) % 8;
  body = Uint8List.fromList([...body, for (var i = 1; i <= padLen; i++) i]);
  final full = BytesBuilder()
    ..add(utf8.encode('openssh-key-v1\u0000'))
    ..add(_sshString(utf8.encode('none')))
    ..add(_sshString(utf8.encode('none')))
    ..add(_sshString(const []))
    ..add((ByteData(4)..setUint32(0, 1)).buffer.asUint8List())
    ..add(_sshString(publicBlob))
    ..add(_sshString(body));
  return pemEncode('OPENSSH PRIVATE KEY', full.toBytes());
}

String sshFingerprint(Uint8List publicBlob) =>
    'SHA256:${base64.encode(sha256.convert(publicBlob).bytes).replaceAll('=', '')}';

class KeyTools {
  static const _rsaOid = [1, 2, 840, 113549, 1, 1, 1];
  static const _ecOid = [1, 2, 840, 10045, 2, 1];
  static const curveOids = <String, List<int>>{
    'P-256': [1, 2, 840, 10045, 3, 1, 7],
    'P-384': [1, 3, 132, 0, 34],
    'secp256k1': [1, 3, 132, 0, 10],
  };

  static Map<String, String> rsa(int bits, {String comment = ''}) {
    final gen = RSAKeyGenerator()
      ..init(
        ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.from(65537), bits, 64),
          _secureRandom(),
        ),
      );
    final pair = gen.generateKeyPair();
    final pub = pair.publicKey;
    final priv = pair.privateKey;
    final n = pub.modulus!, e = pub.exponent!, d = priv.exponent!;
    final p = priv.p!, q = priv.q!;
    final dp = d % (p - BigInt.one);
    final dq = d % (q - BigInt.one);
    final qInv = q.modInverse(p);
    final pkcs1Pub = _derSeq([_derInt(n), _derInt(e)]);
    final spki = _derSeq([
      _derSeq([_derOid(_rsaOid), _der(0x05, const [])]),
      _der(0x03, [0, ...pkcs1Pub]),
    ]);
    final pkcs1Priv = _derSeq([
      _derInt(BigInt.zero),
      _derInt(n),
      _derInt(e),
      _derInt(d),
      _derInt(p),
      _derInt(q),
      _derInt(dp),
      _derInt(dq),
      _derInt(qInv),
    ]);
    final pkcs8 = _derSeq([
      _derInt(BigInt.zero),
      _derSeq([_derOid(_rsaOid), _der(0x05, const [])]),
      _der(0x04, pkcs1Priv),
    ]);
    final sshBlob = Uint8List.fromList([
      ..._sshString(utf8.encode('ssh-rsa')),
      ..._sshMpint(e),
      ..._sshMpint(n),
    ]);
    final sshPrivSection = <int>[
      ..._sshString(utf8.encode('ssh-rsa')),
      ..._sshMpint(n),
      ..._sshMpint(e),
      ..._sshMpint(d),
      ..._sshMpint(qInv),
      ..._sshMpint(p),
      ..._sshMpint(q),
    ];
    return {
      'publicPem': pemEncode('PUBLIC KEY', spki),
      'privatePem': pemEncode('RSA PRIVATE KEY', pkcs1Priv),
      'privatePkcs8': pemEncode('PRIVATE KEY', pkcs8),
      'jwk': const JsonEncoder.withIndent('  ').convert({
        'kty': 'RSA',
        'n': b64url(_bigBytes(n)),
        'e': b64url(_bigBytes(e)),
        'd': b64url(_bigBytes(d)),
        'p': b64url(_bigBytes(p)),
        'q': b64url(_bigBytes(q)),
        'dp': b64url(_bigBytes(dp)),
        'dq': b64url(_bigBytes(dq)),
        'qi': b64url(_bigBytes(qInv)),
      }),
      'jwkPublic': const JsonEncoder.withIndent('  ').convert({
        'kty': 'RSA',
        'n': b64url(_bigBytes(n)),
        'e': b64url(_bigBytes(e)),
      }),
      'sshPublic':
          'ssh-rsa ${base64.encode(sshBlob)}${comment.isEmpty ? '' : ' $comment'}',
      'sshPrivate': opensshPrivateKey(sshBlob, sshPrivSection, comment),
      'fingerprint': sshFingerprint(sshBlob),
      'bits': '$bits',
    };
  }

  static Map<String, String> ec(String curve, {String comment = ''}) {
    final params = switch (curve) {
      'P-384' => ECCurve_secp384r1(),
      'secp256k1' => ECCurve_secp256k1(),
      _ => ECCurve_prime256v1(),
    };
    final gen = ECKeyGenerator()
      ..init(
        ParametersWithRandom(ECKeyGeneratorParameters(params), _secureRandom()),
      );
    final pair = gen.generateKeyPair();
    final pub = pair.publicKey;
    final priv = pair.privateKey;
    final qBytes = pub.Q!.getEncoded(false);
    final coordLen = (qBytes.length - 1) ~/ 2;
    final dBytes = _bigBytes(priv.d!, coordLen);
    final algId = _derSeq([_derOid(_ecOid), _derOid(curveOids[curve]!)]);
    final spki = _derSeq([
      algId,
      _der(0x03, [0, ...qBytes]),
    ]);
    final sec1 = _derSeq([
      _derInt(BigInt.one),
      _der(0x04, dBytes),
      _der(0xA0, _derOid(curveOids[curve]!)),
      _der(0xA1, [
        ..._der(0x03, [0, ...qBytes]),
      ]),
    ]);
    final pkcs8 = _derSeq([_derInt(BigInt.zero), algId, _der(0x04, sec1)]);
    final sshType = switch (curve) {
      'P-384' => 'ecdsa-sha2-nistp384',
      'secp256k1' => '',
      _ => 'ecdsa-sha2-nistp256',
    };
    var sshPublic = '';
    var sshPrivate = '';
    var fingerprint = '';
    if (sshType.isNotEmpty) {
      final curveName = curve == 'P-384' ? 'nistp384' : 'nistp256';
      final blob = Uint8List.fromList([
        ..._sshString(utf8.encode(sshType)),
        ..._sshString(utf8.encode(curveName)),
        ..._sshString(qBytes),
      ]);
      sshPublic =
          '$sshType ${base64.encode(blob)}${comment.isEmpty ? '' : ' $comment'}';
      fingerprint = sshFingerprint(blob);
      sshPrivate = opensshPrivateKey(blob, [
        ..._sshString(utf8.encode(sshType)),
        ..._sshString(utf8.encode(curveName)),
        ..._sshString(qBytes),
        ..._sshMpint(priv.d!),
      ], comment);
    }
    return {
      'publicPem': pemEncode('PUBLIC KEY', spki),
      'privatePem': pemEncode('EC PRIVATE KEY', sec1),
      'privatePkcs8': pemEncode('PRIVATE KEY', pkcs8),
      'jwk': const JsonEncoder.withIndent('  ').convert({
        'kty': 'EC',
        'crv': curve,
        'x': b64url(qBytes.sublist(1, 1 + coordLen)),
        'y': b64url(qBytes.sublist(1 + coordLen)),
        'd': b64url(dBytes),
      }),
      'jwkPublic': const JsonEncoder.withIndent('  ').convert({
        'kty': 'EC',
        'crv': curve,
        'x': b64url(qBytes.sublist(1, 1 + coordLen)),
        'y': b64url(qBytes.sublist(1 + coordLen)),
      }),
      'sshPublic': sshPublic,
      'sshPrivate': sshPrivate,
      'fingerprint': fingerprint,
      'curve': curve,
    };
  }

  static Map<String, String> ed25519({String comment = '', List<int>? seed}) {
    final s = seed ?? randBytes(32);
    final pub = Ed25519.publicKeyFromSeed(s);
    final spki = Uint8List.fromList([
      ...unhex('302a300506032b6570032100')!,
      ...pub,
    ]);
    final pkcs8 = Uint8List.fromList([
      ...unhex('302e020100300506032b657004220420')!,
      ...s,
    ]);
    final blob = Uint8List.fromList([
      ..._sshString(utf8.encode('ssh-ed25519')),
      ..._sshString(pub),
    ]);
    final sshPrivate = opensshPrivateKey(blob, [
      ..._sshString(utf8.encode('ssh-ed25519')),
      ..._sshString(pub),
      ..._sshString([...s, ...pub]),
    ], comment);
    return {
      'publicPem': pemEncode('PUBLIC KEY', spki),
      'privatePem': pemEncode('PRIVATE KEY', pkcs8),
      'privatePkcs8': pemEncode('PRIVATE KEY', pkcs8),
      'jwk': const JsonEncoder.withIndent('  ').convert({
        'kty': 'OKP',
        'crv': 'Ed25519',
        'x': b64url(pub),
        'd': b64url(s),
      }),
      'jwkPublic': const JsonEncoder.withIndent('  ')
          .convert({'kty': 'OKP', 'crv': 'Ed25519', 'x': b64url(pub)}),
      'sshPublic':
          'ssh-ed25519 ${base64.encode(blob)}${comment.isEmpty ? '' : ' $comment'}',
      'sshPrivate': sshPrivate,
      'fingerprint': sshFingerprint(blob),
      'seedHex': hexOf(s),
      'publicHex': hexOf(pub),
    };
  }

  /// Sign a JWT signing-input with a freshly generated asymmetric key.
  /// Returns (token, publicPem, jwkPublic). RS256/PS256 use 2048-bit RSA.
  static (String, String, String) signJwtAsymmetric(
    String alg,
    Map<String, dynamic> payload,
  ) {
    final header = {'alg': alg, 'typ': 'JWT'};
    final input =
        '${b64url(utf8.encode(jsonEncode(header)))}.${b64url(utf8.encode(jsonEncode(payload)))}';
    final msg = Uint8List.fromList(utf8.encode(input));
    if (alg == 'EdDSA') {
      final seed = randBytes(32);
      final sig = Ed25519.sign(seed, msg);
      final keys = ed25519(seed: seed);
      return ('$input.${b64url(sig)}', keys['publicPem']!, keys['jwkPublic']!);
    }
    if (alg == 'ES256') {
      final params = ECCurve_prime256v1();
      final gen = ECKeyGenerator()
        ..init(
          ParametersWithRandom(
            ECKeyGeneratorParameters(params),
            _secureRandom(),
          ),
        );
      final pair = gen.generateKeyPair();
      final signer = ECDSASigner(SHA256Digest())
        ..init(
          true,
          ParametersWithRandom(
            PrivateKeyParameter<ECPrivateKey>(pair.privateKey),
            _secureRandom(),
          ),
        );
      final sig = signer.generateSignature(msg) as ECSignature;
      final raw = Uint8List.fromList([
        ..._bigBytes(sig.r, 32),
        ..._bigBytes(sig.s, 32),
      ]);
      final qBytes = pair.publicKey.Q!.getEncoded(false);
      final algId = _derSeq([_derOid(_ecOid), _derOid(curveOids['P-256']!)]);
      final spki = _derSeq([
        algId,
        _der(0x03, [0, ...qBytes]),
      ]);
      final jwk = const JsonEncoder.withIndent('  ').convert({
        'kty': 'EC',
        'crv': 'P-256',
        'x': b64url(qBytes.sublist(1, 33)),
        'y': b64url(qBytes.sublist(33)),
      });
      return ('$input.${b64url(raw)}', pemEncode('PUBLIC KEY', spki), jwk);
    }
    // RS256 / PS256
    final gen = RSAKeyGenerator()
      ..init(
        ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          _secureRandom(),
        ),
      );
    final pair = gen.generateKeyPair();
    final Uint8List sigBytes;
    if (alg == 'PS256') {
      final signer = PSSSigner(RSAEngine(), SHA256Digest(), SHA256Digest())
        ..init(
          true,
          ParametersWithSaltConfiguration(
            PrivateKeyParameter<RSAPrivateKey>(pair.privateKey),
            _secureRandom(),
            32, // PS256 salt length = hash length (RFC 7518)
          ),
        );
      sigBytes = signer.generateSignature(msg).bytes;
    } else {
      final signer = RSASigner(SHA256Digest(), '0609608648016503040201')
        ..init(true, PrivateKeyParameter<RSAPrivateKey>(pair.privateKey));
      sigBytes = signer.generateSignature(msg).bytes;
    }
    final n = pair.publicKey.modulus!, e = pair.publicKey.exponent!;
    final pkcs1Pub = _derSeq([_derInt(n), _derInt(e)]);
    final spki = _derSeq([
      _derSeq([_derOid(_rsaOid), _der(0x05, const [])]),
      _der(0x03, [0, ...pkcs1Pub]),
    ]);
    final jwk = const JsonEncoder.withIndent('  ').convert({
      'kty': 'RSA',
      'n': b64url(_bigBytes(n)),
      'e': b64url(_bigBytes(e)),
    });
    return ('$input.${b64url(sigBytes)}', pemEncode('PUBLIC KEY', spki), jwk);
  }

  /// Verify helpers used by tests (and the JWT generator self-check).
  static bool verifyRsaSha256(RSAPublicKey pub, Uint8List msg, Uint8List sig) {
    final verifier = RSASigner(SHA256Digest(), '0609608648016503040201')
      ..init(false, PublicKeyParameter<RSAPublicKey>(pub));
    return verifier.verifySignature(msg, RSASignature(sig));
  }
}

// ================= pure logic: generators =================
const dicewareWords = <String>[
  'apple',
  'river',
  'stone',
  'cloud',
  'tiger',
  'ocean',
  'forest',
  'silver',
  'golden',
  'winter',
  'summer',
  'autumn',
  'spring',
  'mountain',
  'valley',
  'desert',
  'island',
  'harbor',
  'bridge',
  'castle',
  'garden',
  'meadow',
  'canyon',
  'glacier',
  'volcano',
  'thunder',
  'lightning',
  'rainbow',
  'sunset',
  'sunrise',
  'moonlight',
  'starlight',
  'comet',
  'planet',
  'orbit',
  'rocket',
  'anchor',
  'sailor',
  'captain',
  'voyage',
  'compass',
  'lantern',
  'candle',
  'mirror',
  'window',
  'doorway',
  'staircase',
  'corridor',
  'library',
  'museum',
  'theatre',
  'market',
  'bakery',
  'workshop',
  'factory',
  'village',
  'harvest',
  'orchard',
  'vineyard',
  'pasture',
  'shepherd',
  'farmer',
  'baker',
  'painter',
  'sculptor',
  'musician',
  'poet',
  'writer',
  'teacher',
  'doctor',
  'engineer',
  'pilot',
  'driver',
  'sailboat',
  'bicycle',
  'train',
  'airplane',
  'helicopter',
  'submarine',
  'lighthouse',
  'waterfall',
  'rapids',
  'lagoon',
  'reef',
  'coral',
  'pearl',
  'diamond',
  'ruby',
  'emerald',
  'sapphire',
  'crystal',
  'marble',
  'granite',
  'copper',
  'bronze',
  'iron',
  'steel',
  'timber',
  'bamboo',
  'cotton',
  'linen',
  'velvet',
  'leather',
  'paper',
  'ink',
  'pencil',
  'notebook',
  'letter',
  'envelope',
  'stamp',
  'ticket',
  'passport',
  'journey',
  'adventure',
  'treasure',
  'mystery',
  'secret',
  'riddle',
  'puzzle',
  'chess',
  'guitar',
  'piano',
  'violin',
  'trumpet',
  'drum',
  'flute',
  'harp',
  'melody',
  'rhythm',
  'chorus',
  'falcon',
  'eagle',
  'owl',
  'raven',
  'sparrow',
  'penguin',
  'dolphin',
  'whale',
  'shark',
  'turtle',
  'elephant',
  'giraffe',
  'zebra',
  'lion',
  'leopard',
  'cheetah',
  'wolf',
  'fox',
  'bear',
  'deer',
  'rabbit',
  'squirrel',
  'beaver',
  'otter',
  'badger',
  'lynx',
  'panda',
  'koala',
  'kangaroo',
  'camel',
  'horse',
  'donkey',
  'goat',
  'sheep',
  'cow',
  'pig',
  'chicken',
  'duck',
  'goose',
  'swan',
  'butterfly',
  'bee',
  'ant',
  'spider',
  'snail',
  'frog',
  'snake',
  'lizard',
  'crocodile',
  'octopus',
  'rose',
  'tulip',
  'daisy',
  'sunflower',
  'orchid',
  'lavender',
  'jasmine',
  'violet',
  'lily',
  'iris',
  'oak',
  'pine',
  'maple',
  'birch',
  'cedar',
  'willow',
  'palm',
  'olive',
  'almond',
  'walnut',
  'lemon',
  'orange',
  'banana',
  'mango',
  'peach',
  'plum',
  'cherry',
  'grape',
  'melon',
  'berry',
  'coffee',
  'tea',
  'cocoa',
  'honey',
  'sugar',
  'pepper',
  'ginger',
  'cinnamon',
  'vanilla',
  'mint',
  'bread',
  'cheese',
  'butter',
  'cream',
  'yogurt',
  'pasta',
  'pizza',
  'salad',
  'soup',
  'cake',
  'morning',
  'evening',
  'midnight',
  'twilight',
  'dawn',
  'dusk',
  'season',
  'century',
  'moment',
  'memory',
  'dream',
  'hope',
  'courage',
  'wisdom',
  'honor',
  'freedom',
  'justice',
  'peace',
  'harmony',
  'victory',
  'amber',
  'ivory',
  'jade',
  'onyx',
  'opal',
  'quartz',
  'topaz',
  'garnet',
  'agate',
  'basalt',
  'fjord',
  'tundra',
  'savanna',
  'oasis',
  'delta',
  'summit',
  'cliff',
  'cave',
  'dune',
  'shore',
  'breeze',
  'storm',
  'frost',
  'mist',
  'fog',
  'rain',
  'snow',
  'hail',
  'wave',
  'tide',
  'ember',
  'flame',
  'spark',
  'ash',
  'smoke',
  'forge',
  'anvil',
  'hammer',
  'chisel',
  'loom',
  'quilt',
  'ribbon',
  'button',
  'needle',
  'thread',
  'basket',
  'bucket',
  'ladder',
  'rope',
  'chain',
];

class GenTools {
  static String passphrase({
    int words = 5,
    String separator = '-',
    bool capitalize = false,
    bool addNumber = false,
    bool addSymbol = false,
  }) {
    final r = math.Random.secure();
    final parts = [
      for (var i = 0; i < words; i++)
        () {
          var w = dicewareWords[r.nextInt(dicewareWords.length)];
          if (capitalize) w = '${w[0].toUpperCase()}${w.substring(1)}';
          return w;
        }(),
    ];
    var out = parts.join(separator);
    if (addNumber) out += '${r.nextInt(90) + 10}';
    if (addSymbol) out += '!@#\$%&*?'[r.nextInt(8)];
    return out;
  }

  static double passphraseEntropy(int words) =>
      words * (math.log(dicewareWords.length) / math.ln2);

  static String pin(int length, {bool avoidWeak = true}) {
    final r = math.Random.secure();
    for (var attempt = 0; attempt < 200; attempt++) {
      final digits = [for (var i = 0; i < length; i++) r.nextInt(10)];
      final s = digits.join();
      if (!avoidWeak) return s;
      final allSame = digits.every((d) => d == digits.first);
      var ascending = true, descending = true;
      for (var i = 1; i < digits.length; i++) {
        if (digits[i] != digits[i - 1] + 1) ascending = false;
        if (digits[i] != digits[i - 1] - 1) descending = false;
      }
      final repeatedPair =
          length.isEven &&
          s.substring(0, length ~/ 2) == s.substring(length ~/ 2);
      if (!allSame && !ascending && !descending && !repeatedPair) return s;
    }
    return List.generate(length, (_) => r.nextInt(10)).join();
  }

  static String uuidV4() {
    final b = randBytes(16);
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;
    return _uuidFormat(b);
  }

  static String uuidV7({int? epochMs}) {
    final ms = epochMs ?? DateTime.now().millisecondsSinceEpoch;
    final b = randBytes(16);
    b[0] = (ms >> 40) & 255;
    b[1] = (ms >> 32) & 255;
    b[2] = (ms >> 24) & 255;
    b[3] = (ms >> 16) & 255;
    b[4] = (ms >> 8) & 255;
    b[5] = ms & 255;
    b[6] = (b[6] & 0x0F) | 0x70;
    b[8] = (b[8] & 0x3F) | 0x80;
    return _uuidFormat(b);
  }

  static String _uuidFormat(Uint8List b) {
    final h = hexOf(b);
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  static int? uuidVersion(String s) {
    final m = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-([0-9a-fA-F])[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
    ).firstMatch(s.trim());
    return m == null ? null : int.parse(m[1]!, radix: 16);
  }

  static String randomString(
    int length, {
    bool lower = true,
    bool upper = true,
    bool digits = true,
    bool symbols = false,
    String custom = '',
    bool excludeAmbiguous = false,
  }) {
    var pool = custom;
    if (pool.isEmpty) {
      if (lower) pool += 'abcdefghijklmnopqrstuvwxyz';
      if (upper) pool += 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
      if (digits) pool += '0123456789';
      if (symbols) pool += '!@#\$%^&*()-_=+[]{};:,.?';
    }
    if (excludeAmbiguous) pool = pool.replaceAll(RegExp(r'[0O1lI|]'), '');
    if (pool.isEmpty) pool = 'abcdefghijklmnopqrstuvwxyz';
    final r = math.Random.secure();
    return List.generate(length, (_) => pool[r.nextInt(pool.length)]).join();
  }

  /// Password strength: score 0..4, entropy estimate, issue codes.
  static ({int score, double entropy, List<String> issues}) strength(
    String pw,
  ) {
    final issues = <String>[];
    if (pw.isEmpty) return (score: 0, entropy: 0, issues: ['empty']);
    var pool = 0;
    if (RegExp(r'[a-z]').hasMatch(pw)) pool += 26;
    if (RegExp(r'[A-Z]').hasMatch(pw)) pool += 26;
    if (RegExp(r'[0-9]').hasMatch(pw)) pool += 10;
    if (RegExp(r'[^a-zA-Z0-9]').hasMatch(pw)) pool += 33;
    var entropy = pw.length * (math.log(pool) / math.ln2);
    const common = [
      'password',
      '123456',
      'qwerty',
      'letmein',
      'admin',
      'welcome',
      'monkey',
      'dragon',
      'football',
      'iloveyou',
      'sunshine',
      'princess',
      'abc123',
    ];
    final lower = pw.toLowerCase();
    if (common.any(lower.contains)) {
      issues.add('common');
      entropy = math.min(entropy, 18);
    }
    if (RegExp(r'(.)\1{2,}').hasMatch(pw)) {
      issues.add('repeats');
      entropy -= 8;
    }
    if (RegExp(r'(012|123|234|345|456|567|678|789|abc|bcd|cde|qwerty|asdf)')
        .hasMatch(lower)) {
      issues.add('sequence');
      entropy -= 8;
    }
    if (pw.length < 8) issues.add('short');
    if (!RegExp(r'[A-Z]').hasMatch(pw)) issues.add('no-upper');
    if (!RegExp(r'[a-z]').hasMatch(pw)) issues.add('no-lower');
    if (!RegExp(r'[0-9]').hasMatch(pw)) issues.add('no-digit');
    if (!RegExp(r'[^a-zA-Z0-9]').hasMatch(pw)) issues.add('no-symbol');
    entropy = math.max(0, entropy);
    final score = entropy < 28
        ? 0
        : entropy < 40
        ? 1
        : entropy < 60
        ? 2
        : entropy < 80
        ? 3
        : 4;
    return (score: score, entropy: entropy, issues: issues);
  }
}

// ================= pure logic: MIME =================
const mimeMap = <String, String>{
  'html': 'text/html',
  'htm': 'text/html',
  'css': 'text/css',
  'js': 'text/javascript',
  'mjs': 'text/javascript',
  'json': 'application/json',
  'xml': 'application/xml',
  'csv': 'text/csv',
  'txt': 'text/plain',
  'md': 'text/markdown',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'svg': 'image/svg+xml',
  'ico': 'image/x-icon',
  'bmp': 'image/bmp',
  'tif': 'image/tiff',
  'tiff': 'image/tiff',
  'avif': 'image/avif',
  'heic': 'image/heic',
  'mp3': 'audio/mpeg',
  'wav': 'audio/wav',
  'ogg': 'audio/ogg',
  'flac': 'audio/flac',
  'm4a': 'audio/mp4',
  'aac': 'audio/aac',
  'opus': 'audio/opus',
  'mp4': 'video/mp4',
  'webm': 'video/webm',
  'mov': 'video/quicktime',
  'mkv': 'video/x-matroska',
  'avi': 'video/x-msvideo',
  'pdf': 'application/pdf',
  'zip': 'application/zip',
  'gz': 'application/gzip',
  'tar': 'application/x-tar',
  'rar': 'application/vnd.rar',
  '7z': 'application/x-7z-compressed',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'odt': 'application/vnd.oasis.opendocument.text',
  'ods': 'application/vnd.oasis.opendocument.spreadsheet',
  'rtf': 'application/rtf',
  'epub': 'application/epub+zip',
  'apk': 'application/vnd.android.package-archive',
  'exe': 'application/vnd.microsoft.portable-executable',
  'dmg': 'application/x-apple-diskimage',
  'iso': 'application/x-iso9660-image',
  'wasm': 'application/wasm',
  'woff': 'font/woff',
  'woff2': 'font/woff2',
  'ttf': 'font/ttf',
  'otf': 'font/otf',
  'yaml': 'application/yaml',
  'yml': 'application/yaml',
  'toml': 'application/toml',
  'sh': 'application/x-sh',
  'py': 'text/x-python',
  'java': 'text/x-java',
  'c': 'text/x-c',
  'cpp': 'text/x-c++',
  'dart': 'application/vnd.dart',
  'sql': 'application/sql',
  'db': 'application/octet-stream',
  'sqlite': 'application/vnd.sqlite3',
  'bin': 'application/octet-stream',
  'enc': 'application/octet-stream',
  'pem': 'application/x-pem-file',
  'crt': 'application/x-x509-ca-cert',
  'key': 'application/x-pem-file',
  'ics': 'text/calendar',
  'vcf': 'text/vcard',
  'eml': 'message/rfc822',
  'mpg': 'video/mpeg',
  'mpeg': 'video/mpeg',
  '3gp': 'video/3gpp',
  'ts': 'video/mp2t',
  'mid': 'audio/midi',
  'midi': 'audio/midi',
};

List<MapEntry<String, String>> mimeLookup(String query) {
  final q = query.trim().toLowerCase().replaceAll('.', '');
  if (q.isEmpty) return mimeMap.entries.toList();
  return mimeMap.entries
      .where((e) => e.key.contains(q) || e.value.toLowerCase().contains(q))
      .toList();
}

// ================= pure logic: files =================
class FileLogic {
  /// Pattern tokens: {name} {ext} {n} {n:03} {date} {parent-ext kept}.
  static String renameOne(
    String pattern,
    String fileName,
    int index, {
    DateTime? date,
    String find = '',
    String replace = '',
    bool regex = false,
    String caseMode = 'keep',
  }) {
    final dot = fileName.lastIndexOf('.');
    var name = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot + 1) : '';
    if (find.isNotEmpty) {
      name = regex
          ? name.replaceAll(RegExp(find), replace)
          : name.replaceAll(find, replace);
    }
    final d = date ?? DateTime.now();
    final dateStr =
        '${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';
    var out = pattern
        .replaceAll('{name}', name)
        .replaceAll('{ext}', ext)
        .replaceAll('{date}', dateStr)
        .replaceAllMapped(RegExp(r'\{n(?::0(\d+))?\}'), (m) {
          final width = int.tryParse(m[1] ?? '') ?? 0;
          return (index + 1).toString().padLeft(width, '0');
        });
    out = switch (caseMode) {
      'lower' => out.toLowerCase(),
      'upper' => out.toUpperCase(),
      'title' =>
        out
            .split(RegExp(r'([\s_-]+)'))
            .map(
              (w) => w.isEmpty
                  ? w
                  : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}',
            )
            .join(),
      'snake' => out.replaceAll(RegExp(r'[\s-]+'), '_').toLowerCase(),
      'kebab' => out.replaceAll(RegExp(r'[\s_]+'), '-').toLowerCase(),
      _ => out,
    };
    out = out.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_').trim();
    if (out.isEmpty) out = 'file${index + 1}';
    if (ext.isNotEmpty &&
        !out.toLowerCase().endsWith('.${ext.toLowerCase()}') &&
        !pattern.contains('{ext}')) {
      out = '$out.$ext';
    }
    return out;
  }

  /// Make names unique by appending -2, -3, ... before the extension.
  static List<String> dedupeNames(List<String> names) {
    final seen = <String, int>{};
    return [
      for (final n in names)
        () {
          final count = (seen[n.toLowerCase()] ?? 0) + 1;
          seen[n.toLowerCase()] = count;
          if (count == 1) return n;
          final dot = n.lastIndexOf('.');
          return dot > 0
              ? '${n.substring(0, dot)}-$count${n.substring(dot)}'
              : '$n-$count';
        }(),
    ];
  }

  static Map<String, List<String>> duplicateGroups(List<PickedInput> files) {
    final byHash = <String, List<String>>{};
    for (final f in files) {
      byHash.putIfAbsent(FileInspect.sha256Hex(f.bytes), () => []).add(f.name);
    }
    return Map.fromEntries(byHash.entries.where((e) => e.value.length > 1));
  }

  static ({
    bool identical,
    int sizeA,
    int sizeB,
    int? firstDiff,
    int diffBytes,
    double similarityPct,
  })
  compare(Uint8List a, Uint8List b) {
    final n = math.min(a.length, b.length);
    int? first;
    var diff = (a.length - b.length).abs();
    for (var i = 0; i < n; i++) {
      if (a[i] != b[i]) {
        first ??= i;
        diff++;
      }
    }
    final maxLen = math.max(a.length, b.length);
    return (
      identical: a.length == b.length && diff == 0,
      sizeA: a.length,
      sizeB: b.length,
      firstDiff: first ?? (a.length == b.length ? null : n),
      diffBytes: diff,
      similarityPct: maxLen == 0 ? 100 : (1 - diff / maxLen) * 100,
    );
  }

  /// Line diff via LCS, capped for very large inputs.
  static List<String> diffLines(String a, String b, {int cap = 400}) {
    final la = a.split('\n');
    final lb = b.split('\n');
    if (la.length > cap || lb.length > cap) {
      return [
        '… diff truncated: ${la.length} vs ${lb.length} lines (cap $cap each)',
      ];
    }
    final dp = List.generate(
      la.length + 1,
      (_) => List<int>.filled(lb.length + 1, 0),
    );
    for (var i = la.length - 1; i >= 0; i--) {
      for (var j = lb.length - 1; j >= 0; j--) {
        dp[i][j] = la[i] == lb[j]
            ? dp[i + 1][j + 1] + 1
            : math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    final out = <String>[];
    var i = 0, j = 0;
    while (i < la.length && j < lb.length) {
      if (la[i] == lb[j]) {
        out.add('  ${la[i]}');
        i++;
        j++;
      } else if (dp[i + 1][j] >= dp[i][j + 1]) {
        out.add('- ${la[i]}');
        i++;
      } else {
        out.add('+ ${lb[j]}');
        j++;
      }
    }
    while (i < la.length) {
      out.add('- ${la[i++]}');
    }
    while (j < lb.length) {
      out.add('+ ${lb[j++]}');
    }
    return out;
  }

  static String hexDump(Uint8List b, {int offset = 0, int length = 512}) {
    final end = math.min(b.length, offset + length);
    final out = StringBuffer();
    for (var i = offset; i < end; i += 16) {
      out.write(i.toRadixString(16).padLeft(8, '0'));
      out.write('  ');
      for (var j = 0; j < 16; j++) {
        out.write(
          i + j < end
              ? '${b[i + j].toRadixString(16).padLeft(2, '0')} '
              : '   ',
        );
        if (j == 7) out.write(' ');
      }
      out.write(' |');
      for (var j = 0; j < 16 && i + j < end; j++) {
        final c = b[i + j];
        out.write(c >= 32 && c < 127 ? String.fromCharCode(c) : '.');
      }
      out.writeln('|');
    }
    return out.toString();
  }

  static List<int> searchBytes(Uint8List haystack, List<int> needle) {
    final hits = <int>[];
    if (needle.isEmpty || needle.length > haystack.length) return hits;
    for (var i = 0; i <= haystack.length - needle.length; i++) {
      var ok = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        hits.add(i);
        if (hits.length >= 1000) break;
      }
    }
    return hits;
  }

  static String categoryOf(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    const cats = <String, List<String>>{
      'Images': [
        'png',
        'jpg',
        'jpeg',
        'gif',
        'webp',
        'svg',
        'bmp',
        'heic',
        'avif',
        'tiff',
      ],
      'Video': ['mp4', 'mkv', 'mov', 'webm', 'avi', '3gp', 'ts'],
      'Audio': ['mp3', 'wav', 'ogg', 'flac', 'm4a', 'aac', 'opus'],
      'Documents': [
        'pdf',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'ppt',
        'pptx',
        'txt',
        'md',
        'rtf',
        'odt',
        'epub',
        'csv',
      ],
      'Archives': ['zip', 'rar', '7z', 'gz', 'tar', 'bz2', 'xz'],
      'Code': [
        'dart',
        'js',
        'ts',
        'py',
        'java',
        'c',
        'cpp',
        'html',
        'css',
        'json',
        'xml',
        'yaml',
        'yml',
        'sh',
        'sql',
      ],
      'Apps': ['apk', 'exe', 'dmg', 'iso', 'msi', 'deb'],
    };
    for (final e in cats.entries) {
      if (e.value.contains(ext)) return e.key;
    }
    return 'Other';
  }
}

// ================= pure logic: text redactor =================
class Redactor {
  static bool _luhn(String digits) {
    var sum = 0;
    var alt = false;
    for (var i = digits.length - 1; i >= 0; i--) {
      var d = int.parse(digits[i]);
      if (alt) {
        d *= 2;
        if (d > 9) d -= 9;
      }
      sum += d;
      alt = !alt;
    }
    return digits.length >= 13 && sum % 10 == 0;
  }

  static ({String text, Map<String, int> counts}) redact(
    String input, {
    bool emails = true,
    bool phones = true,
    bool cards = true,
    bool urls = false,
    bool ips = false,
    List<String> customTerms = const [],
    String style = 'block', // block | label | stars
  }) {
    final counts = <String, int>{};
    String mask(String kind, String match) {
      counts[kind] = (counts[kind] ?? 0) + 1;
      return switch (style) {
        'label' => '[${kind.toUpperCase()}]',
        'stars' => '*' * math.min(match.length, 12),
        _ => '█' * math.min(match.length, 12),
      };
    }

    var out = input;
    if (cards) {
      out = out.replaceAllMapped(RegExp(r'\b(?:\d[ -]?){12,18}\d\b'), (m) {
        final digits = m[0]!.replaceAll(RegExp(r'[ -]'), '');
        return _luhn(digits) ? mask('card', m[0]!) : m[0]!;
      });
    }
    if (emails) {
      out = out.replaceAllMapped(
        RegExp(r'[\w.+-]+@[\w-]+(?:\.[\w-]+)+'),
        (m) => mask('email', m[0]!),
      );
    }
    if (urls) {
      out = out.replaceAllMapped(
        RegExp(r'https?://[^\s]+|www\.[^\s]+'),
        (m) => mask('url', m[0]!),
      );
    }
    if (ips) {
      out = out.replaceAllMapped(
        RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b'),
        (m) => mask('ip', m[0]!),
      );
    }
    if (phones) {
      out = out.replaceAllMapped(RegExp(r'\+?\d[\d\s\-()]{6,}\d'), (m) {
        final digits = m[0]!.replaceAll(RegExp(r'\D'), '');
        return digits.length >= 7 && digits.length <= 15
            ? mask('phone', m[0]!)
            : m[0]!;
      });
    }
    for (final term in customTerms.where((t) => t.trim().isNotEmpty)) {
      out = out.replaceAllMapped(
        RegExp(RegExp.escape(term.trim()), caseSensitive: false),
        (m) => mask('term', m[0]!),
      );
    }
    return (text: out, counts: counts);
  }
}

// ================= pure logic: EXIF =================
class ExifTools {
  static const tagNames = <int, String>{
    0x010F: 'Make',
    0x0110: 'Model',
    0x0112: 'Orientation',
    0x011A: 'XResolution',
    0x011B: 'YResolution',
    0x0128: 'ResolutionUnit',
    0x0131: 'Software',
    0x0132: 'DateTime',
    0x013B: 'Artist',
    0x0100: 'ImageWidth',
    0x0101: 'ImageLength',
    0x0102: 'BitsPerSample',
    0x0103: 'Compression',
    0x0106: 'PhotometricInterpretation',
    0x829A: 'ExposureTime',
    0x829D: 'FNumber',
    0x8822: 'ExposureProgram',
    0x8827: 'ISOSpeedRatings',
    0x9000: 'ExifVersion',
    0x9003: 'DateTimeOriginal',
    0x9004: 'DateTimeDigitized',
    0x9101: 'ComponentsConfiguration',
    0x9201: 'ShutterSpeedValue',
    0x9202: 'ApertureValue',
    0x9204: 'ExposureBiasValue',
    0x9207: 'MeteringMode',
    0x9208: 'LightSource',
    0x9209: 'Flash',
    0x920A: 'FocalLength',
    0xA002: 'PixelXDimension',
    0xA003: 'PixelYDimension',
    0xA217: 'SensingMethod',
    0xA405: 'FocalLengthIn35mmFilm',
    0xA433: 'LensMake',
    0xA434: 'LensModel',
    0x0001: 'GPSLatitudeRef',
    0x0002: 'GPSLatitude',
    0x0003: 'GPSLongitudeRef',
    0x0004: 'GPSLongitude',
    0x0005: 'GPSAltitudeRef',
    0x0006: 'GPSAltitude',
    0x0007: 'GPSTimeStamp',
    0x001D: 'GPSDateStamp',
    0x9286: 'UserComment',
    0xA430: 'CameraOwnerName',
    0xA431: 'BodySerialNumber',
    0x8298: 'Copyright',
  };

  static List<String> readTags(Uint8List bytes) {
    final image = img.decodeImage(bytes);
    if (image == null) throw const FormatException('Not a decodable image');
    final lines = <String>[
      'Dimensions: ${image.width} x ${image.height}',
      'Format (magic): ${FileInspect.magicType(bytes)}',
    ];
    var found = 0;
    void walk(String dirName, img.IfdDirectory dir) {
      for (final entry in dir.data.entries) {
        found++;
        final name =
            tagNames[entry.key] ??
            'Tag 0x${entry.key.toRadixString(16).padLeft(4, '0')}';
        lines.add('[$dirName] $name: ${entry.value}');
      }
      for (final sub in dir.sub.directories.entries) {
        walk(sub.key, sub.value);
      }
    }

    for (final dir in image.exif.directories.entries) {
      walk(dir.key, dir.value);
    }
    if (image.exif.thumbnailData != null) {
      lines.add(
        'Embedded thumbnail: ${image.exif.thumbnailData!.length} bytes',
      );
    }
    if (found == 0) lines.add('No EXIF tags present.');
    return lines;
  }

  /// Re-encode without EXIF. Orientation is baked in first so the photo
  /// does not appear rotated after its orientation tag is dropped.
  static ({Uint8List bytes, String ext, int tagsRemoved}) strip(
    Uint8List bytes, {
    int quality = 92,
    bool asPng = false,
  }) {
    final image = img.decodeImage(bytes);
    if (image == null) throw const FormatException('Not a decodable image');
    var tags = 0;
    void count(img.IfdDirectory dir) {
      tags += dir.data.length;
      for (final sub in dir.sub.directories.values) {
        count(sub);
      }
    }

    for (final dir in image.exif.directories.values) {
      count(dir);
    }
    final baked = img.bakeOrientation(image);
    baked.exif = img.ExifData();
    if (asPng) {
      return (bytes: img.encodePng(baked), ext: 'png', tagsRemoved: tags);
    }
    return (
      bytes: img.encodeJpg(baked, quality: quality),
      ext: 'jpg',
      tagsRemoved: tags,
    );
  }
}

// ================= screens: business calculators =================
typedef _CalcField = ({String key, String ar, String en, String def});
typedef _CalcResult = ({String key, String ar, String en, String fmt});

class _CalcSpec {
  final String id;
  final List<_CalcField> fields;
  final List<_CalcResult> results;
  final Map<String, double> Function(Map<String, double>) compute;
  final String noteAr;
  final String noteEn;
  const _CalcSpec(
    this.id,
    this.fields,
    this.results,
    this.compute,
    this.noteAr,
    this.noteEn,
  );
}

_CalcField _f(String k, String ar, String en, String def) =>
    (key: k, ar: ar, en: en, def: def);
_CalcResult _r(String k, String ar, String en, [String fmt = 'num']) =>
    (key: k, ar: ar, en: en, fmt: fmt);

final _calcSpecs = <String, _CalcSpec>{
  'break-even-calculator': _CalcSpec(
    'break-even-calculator',
    [
      _f('fixed', 'التكاليف الثابتة', 'Fixed costs', '10000'),
      _f('price', 'سعر البيع للوحدة', 'Price per unit', '50'),
      _f('var', 'التكلفة المتغيرة للوحدة', 'Variable cost per unit', '30'),
      _f('target', 'ربح مستهدف (اختياري)', 'Target profit (optional)', '0'),
    ],
    [
      _r('unitsCeil', 'وحدات التعادل', 'Break-even units'),
      _r('revenue', 'إيراد التعادل', 'Break-even revenue', 'money'),
      _r(
        'contribution',
        'هامش المساهمة للوحدة',
        'Contribution per unit',
        'money',
      ),
      _r('marginPct', 'نسبة هامش المساهمة', 'Contribution margin', 'pct'),
      _r('targetUnits', 'وحدات الربح المستهدف', 'Units for target profit'),
      _r(
        'targetRevenue',
        'إيراد الربح المستهدف',
        'Revenue for target profit',
        'money',
      ),
    ],
    (v) => BizCalc.breakEven(
      fixedCosts: v['fixed']!,
      price: v['price']!,
      variableCost: v['var']!,
      targetProfit: v['target']!,
    ),
    'إذا كان سعر البيع أقل من التكلفة المتغيرة فلن تصل أبدًا لنقطة التعادل.',
    'If price is at or below variable cost, break-even is never reached.',
  ),
  'commission-calculator': _CalcSpec(
    'commission-calculator',
    [
      _f('sales', 'إجمالي المبيعات', 'Total sales', '50000'),
      _f('rate', 'نسبة العمولة %', 'Commission rate %', '5'),
      _f('base', 'الراتب الأساسي', 'Base salary', '3000'),
      _f('quota', 'الحصة المستهدفة (اختياري)', 'Quota (optional)', '40000'),
      _f('bonus', 'نسبة مكافأة فوق الحصة %', 'Above-quota bonus rate %', '8'),
    ],
    [
      _r('commission', 'إجمالي العمولة', 'Total commission', 'money'),
      _r('baseCommission', 'عمولة أساسية', 'Base commission', 'money'),
      _r('bonus', 'مكافأة فوق الحصة', 'Above-quota bonus', 'money'),
      _r('totalPay', 'إجمالي الأجر', 'Total pay', 'money'),
      _r('quotaPct', 'تحقيق الحصة', 'Quota attainment', 'pct'),
      _r('effectiveRate', 'النسبة الفعلية', 'Effective rate', 'pct'),
    ],
    (v) => BizCalc.commission(
      sales: v['sales']!,
      ratePct: v['rate']!,
      baseSalary: v['base']!,
      quota: v['quota']!,
      bonusRatePct: v['bonus']!,
    ),
    'اترك الحصة صفرًا لعمولة ثابتة على كل المبيعات.',
    'Leave quota at 0 for a flat rate on all sales.',
  ),
  'conversion-rate-calculator': _CalcSpec(
    'conversion-rate-calculator',
    [
      _f('visitors', 'الزوار / العملاء المحتملون', 'Visitors / leads', '10000'),
      _f('conv', 'التحويلات', 'Conversions', '350'),
      _f('value', 'قيمة التحويلة الواحدة', 'Value per conversion', '80'),
      _f('target', 'نسبة مستهدفة %', 'Target rate %', '5'),
    ],
    [
      _r('ratePct', 'نسبة التحويل', 'Conversion rate', 'pct'),
      _r('revenue', 'الإيراد', 'Revenue', 'money'),
      _r('revenuePerVisitor', 'إيراد لكل زائر', 'Revenue per visitor', 'money'),
      _r('nonConverting', 'لم يحوّلوا', 'Did not convert'),
      _r('neededForTarget', 'تحويلات للهدف', 'Conversions for target'),
      _r('extraNeeded', 'تحويلات إضافية مطلوبة', 'Extra conversions needed'),
    ],
    (v) => BizCalc.conversion(
      visitors: v['visitors']!,
      conversions: v['conv']!,
      valuePerConversion: v['value']!,
      targetRatePct: v['target']!,
    ),
    'نسبة التحويل = التحويلات ÷ الزوار × ١٠٠.',
    'Conversion rate = conversions ÷ visitors × 100.',
  ),
  'cpc-calculator': _CalcSpec(
    'cpc-calculator',
    [
      _f('spend', 'الإنفاق الإعلاني', 'Ad spend', '1000'),
      _f('clicks', 'النقرات', 'Clicks', '500'),
      _f('impr', 'مرات الظهور', 'Impressions', '50000'),
      _f('conv', 'التحويلات', 'Conversions', '25'),
    ],
    [
      _r('cpc', 'تكلفة النقرة', 'Cost per click', 'money'),
      _r('ctrPct', 'نسبة النقر', 'CTR', 'pct'),
      _r('cpm', 'تكلفة الألف ظهور', 'CPM', 'money'),
      _r('costPerConversion', 'تكلفة التحويلة', 'Cost per conversion', 'money'),
      _r('conversionPct', 'نسبة تحويل النقرات', 'Click conversion rate', 'pct'),
    ],
    (v) => BizCalc.cpc(
      spend: v['spend']!,
      clicks: v['clicks']!,
      impressions: v['impr']!,
      conversions: v['conv']!,
    ),
    'CPC = الإنفاق ÷ النقرات.',
    'CPC = spend ÷ clicks.',
  ),
  'cpm-calculator': _CalcSpec(
    'cpm-calculator',
    [
      _f('spend', 'الإنفاق الإعلاني', 'Ad spend', '1000'),
      _f('impr', 'مرات الظهور', 'Impressions', '200000'),
      _f('clicks', 'النقرات', 'Clicks', '2000'),
      _f('budget', 'ميزانية مخططة', 'Planned budget', '5000'),
    ],
    [
      _r('cpm', 'تكلفة الألف ظهور', 'CPM', 'money'),
      _r(
        'impressionsPerUnit',
        'ظهور لكل وحدة عملة',
        'Impressions per currency unit',
      ),
      _r('ctrPct', 'نسبة النقر', 'CTR', 'pct'),
      _r('cpc', 'تكلفة النقرة', 'CPC', 'money'),
      _r(
        'budgetImpressions',
        'ظهور الميزانية المخططة',
        'Impressions the budget buys',
      ),
    ],
    (v) => BizCalc.cpm(
      spend: v['spend']!,
      impressions: v['impr']!,
      clicks: v['clicks']!,
      budget: v['budget']!,
    ),
    'CPM = الإنفاق ÷ مرات الظهور × ١٠٠٠.',
    'CPM = spend ÷ impressions × 1000.',
  ),
  'ctr-calculator': _CalcSpec(
    'ctr-calculator',
    [
      _f('impr', 'مرات الظهور', 'Impressions', '50000'),
      _f('clicks', 'النقرات', 'Clicks', '1500'),
      _f('target', 'نسبة نقر مستهدفة %', 'Target CTR %', '4'),
    ],
    [
      _r('ctrPct', 'نسبة النقر', 'CTR', 'pct'),
      _r(
        'clicksPerThousand',
        'نقرات لكل ألف ظهور',
        'Clicks per 1,000 impressions',
      ),
      _r('nonClicks', 'ظهور بدون نقر', 'Impressions without a click'),
      _r('neededClicks', 'نقرات للهدف', 'Clicks for target'),
      _r('extraClicks', 'نقرات إضافية مطلوبة', 'Extra clicks needed'),
    ],
    (v) => BizCalc.ctr(
      impressions: v['impr']!,
      clicks: v['clicks']!,
      targetCtrPct: v['target']!,
    ),
    'CTR = النقرات ÷ مرات الظهور × ١٠٠.',
    'CTR = clicks ÷ impressions × 100.',
  ),
  'markup-calculator': _CalcSpec(
    'markup-calculator',
    [
      _f('cost', 'تكلفة الوحدة', 'Unit cost', '40'),
      _f('markup', 'نسبة الزيادة %', 'Markup %', '50'),
      _f('qty', 'الكمية', 'Quantity', '100'),
      _f('tax', 'ضريبة %', 'Tax %', '0'),
    ],
    [
      _r('price', 'سعر البيع', 'Selling price', 'money'),
      _r('profitPerUnit', 'ربح الوحدة', 'Profit per unit', 'money'),
      _r('marginPct', 'هامش الربح المقابل', 'Equivalent margin', 'pct'),
      _r('priceWithTax', 'السعر شامل الضريبة', 'Price incl. tax', 'money'),
      _r('totalRevenue', 'إجمالي الإيراد', 'Total revenue', 'money'),
      _r('totalProfit', 'إجمالي الربح', 'Total profit', 'money'),
    ],
    (v) => BizCalc.markup(
      cost: v['cost']!,
      markupPct: v['markup']!,
      quantity: v['qty']!,
      taxPct: v['tax']!,
    ),
    'الزيادة تُحسب على التكلفة، أما الهامش فيُحسب على سعر البيع.',
    'Markup is on cost; margin is on selling price — they differ.',
  ),
  'profit-margin-calculator': _CalcSpec(
    'profit-margin-calculator',
    [
      _f('cost', 'تكلفة الوحدة', 'Unit cost', '40'),
      _f('price', 'سعر البيع', 'Selling price', '60'),
      _f('qty', 'الكمية', 'Quantity', '100'),
    ],
    [
      _r('profit', 'ربح الوحدة', 'Profit per unit', 'money'),
      _r('marginPct', 'هامش الربح', 'Profit margin', 'pct'),
      _r('markupPct', 'نسبة الزيادة', 'Markup', 'pct'),
      _r('totalRevenue', 'إجمالي الإيراد', 'Total revenue', 'money'),
      _r('totalCost', 'إجمالي التكلفة', 'Total cost', 'money'),
      _r('totalProfit', 'إجمالي الربح', 'Total profit', 'money'),
      _r('priceFor50Margin', 'سعر هامش ٥٠٪', 'Price for 50% margin', 'money'),
    ],
    (v) => BizCalc.margin(
      cost: v['cost']!,
      price: v['price']!,
      quantity: v['qty']!,
    ),
    'الهامش = الربح ÷ سعر البيع × ١٠٠.',
    'Margin = profit ÷ selling price × 100.',
  ),
  'revenue-calculator': _CalcSpec(
    'revenue-calculator',
    [
      _f('units', 'وحدات شهريًا', 'Units per month', '500'),
      _f('price', 'سعر الوحدة', 'Price per unit', '25'),
      _f('growth', 'نمو شهري %', 'Monthly growth %', '5'),
      _f('months', 'عدد الأشهر', 'Months to project', '12'),
      _f('costs', 'تكاليف شهرية', 'Monthly costs', '6000'),
    ],
    [
      _r('monthly', 'إيراد شهري', 'Monthly revenue', 'money'),
      _r('annualFlat', 'إيراد سنوي بدون نمو', 'Annual revenue (flat)', 'money'),
      _r(
        'projected',
        'إيراد الفترة مع النمو',
        'Projected period revenue',
        'money',
      ),
      _r('finalMonth', 'إيراد الشهر الأخير', 'Final month revenue', 'money'),
      _r('profit', 'ربح شهري', 'Monthly profit', 'money'),
      _r('profitMarginPct', 'هامش الربح', 'Profit margin', 'pct'),
    ],
    (v) => BizCalc.revenue(
      units: v['units']!,
      price: v['price']!,
      growthPct: v['growth']!,
      months: v['months']!,
      costs: v['costs']!,
    ),
    'النمو يُركّب شهريًا على الإيراد الشهري.',
    'Growth compounds monthly on monthly revenue.',
  ),
  'roas-calculator': _CalcSpec(
    'roas-calculator',
    [
      _f('spend', 'الإنفاق الإعلاني', 'Ad spend', '2000'),
      _f('rev', 'الإيراد من الإعلانات', 'Revenue from ads', '10000'),
      _f('cogs', 'تكلفة البضاعة % من الإيراد', 'COGS % of revenue', '40'),
      _f('other', 'تكاليف أخرى', 'Other costs', '0'),
    ],
    [
      _r('roas', 'العائد على الإنفاق الإعلاني', 'ROAS', 'x'),
      _r('roiPct', 'العائد على الاستثمار', 'ROI', 'pct'),
      _r('grossProfit', 'الربح الإجمالي', 'Gross profit', 'money'),
      _r('netProfit', 'صافي الربح', 'Net profit', 'money'),
      _r('breakEvenRoas', 'ROAS التعادل', 'Break-even ROAS', 'x'),
      _r(
        'profitPerUnitSpend',
        'ربح لكل وحدة إنفاق',
        'Profit per unit of spend',
        'money',
      ),
    ],
    (v) => BizCalc.roas(
      adSpend: v['spend']!,
      revenue: v['rev']!,
      cogsPct: v['cogs']!,
      otherCosts: v['other']!,
    ),
    'ROAS = الإيراد ÷ الإنفاق الإعلاني. قارنه بـ ROAS التعادل قبل التوسع.',
    'ROAS = revenue ÷ ad spend. Compare with break-even ROAS before scaling.',
  ),
};

class BizCalcScreen extends StatefulWidget {
  final String title;
  final String specId;
  const BizCalcScreen({super.key, required this.title, required this.specId});
  @override
  State<BizCalcScreen> createState() => _BizCalcScreenState();
}

class _BizCalcScreenState extends State<BizCalcScreen> {
  late final _CalcSpec _spec = _calcSpecs[widget.specId]!;
  late final Map<String, TextEditingController> _ctrl = {
    for (final f in _spec.fields) f.key: TextEditingController(text: f.def),
  };
  final _currency = TextEditingController(text: r'$');

  @override
  void dispose() {
    for (final c in _ctrl.values) {
      c.dispose();
    }
    _currency.dispose();
    super.dispose();
  }

  String _format(_CalcResult r, double v) => switch (r.fmt) {
    'money' => '${_currency.text.trim()}${fmtNum(v)}',
    'pct' => '${fmtNum(v)}%',
    'x' => '${fmtNum(v)}x',
    _ => fmtNum(v),
  };

  @override
  Widget build(BuildContext context) {
    final values = {for (final e in _ctrl.entries) e.key: numOf(e.value.text)};
    final results = _spec.compute(values);
    final summary = [
      widget.title,
      for (final f in _spec.fields) '${tr(f.ar, f.en)}: ${_ctrl[f.key]!.text}',
      '—',
      for (final r in _spec.results)
        '${tr(r.ar, r.en)}: ${_format(r, results[r.key] ?? 0)}',
    ].join('\n');
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          for (final f in _spec.fields) ...[
            _field(
              _ctrl[f.key]!,
              tr(f.ar, f.en),
              keyboard: _numKb,
              onChanged: (_) => setState(() {}),
            ),
            _sp(10),
          ],
          Row(
            children: [
              SizedBox(
                width: 110,
                child: _field(
                  _currency,
                  tr('العملة', 'Currency'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(18),
          _title(tr('النتيجة', 'Result')),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 2.1,
            children: [
              for (final r in _spec.results)
                _stat(tr(r.ar, r.en), _format(r, results[r.key] ?? 0)),
            ],
          ),
          _sp(14),
          Text(
            tr(_spec.noteAr, _spec.noteEn),
            style: const TextStyle(fontSize: 13),
          ),
          _sp(14),
          _copyShare(context, summary),
        ],
      ),
    );
  }
}

// ================= screens: business documents (PDF) =================
class _DocPreset {
  final String titleAr, titleEn;
  final String partyAr, partyEn; // second party label
  final String extraAr, extraEn; // extra header field label
  final String colDescAr, colDescEn;
  final String colQtyAr, colQtyEn;
  final String colPriceAr, colPriceEn;
  final bool showPrices;
  final bool credit;
  final String footerAr, footerEn;
  final String filePrefix;
  const _DocPreset({
    required this.titleAr,
    required this.titleEn,
    required this.partyAr,
    required this.partyEn,
    required this.extraAr,
    required this.extraEn,
    this.colDescAr = 'الوصف',
    this.colDescEn = 'Description',
    this.colQtyAr = 'الكمية',
    this.colQtyEn = 'Qty',
    this.colPriceAr = 'السعر',
    this.colPriceEn = 'Price',
    this.showPrices = true,
    this.credit = false,
    this.footerAr = '',
    this.footerEn = '',
    required this.filePrefix,
  });
}

const _docPresets = <String, _DocPreset>{
  'quote-estimate-generator': _DocPreset(
    titleAr: 'عرض سعر',
    titleEn: 'Quote / Estimate',
    partyAr: 'العميل',
    partyEn: 'Client',
    extraAr: 'صالح حتى',
    extraEn: 'Valid until',
    footerAr: 'هذا عرض سعر تقديري وليس فاتورة نهائية.',
    footerEn: 'This is an estimate, not a final invoice.',
    filePrefix: 'quote',
  ),
  'simple-bill-generator': _DocPreset(
    titleAr: 'فاتورة بسيطة',
    titleEn: 'Bill',
    partyAr: 'العميل',
    partyEn: 'Customer',
    extraAr: 'تاريخ الاستحقاق',
    extraEn: 'Due date',
    footerAr: 'شكرًا لتعاملكم معنا.',
    footerEn: 'Thank you for your business.',
    filePrefix: 'bill',
  ),
  'expense-report': _DocPreset(
    titleAr: 'تقرير مصروفات',
    titleEn: 'Expense Report',
    partyAr: 'الموظف',
    partyEn: 'Employee',
    extraAr: 'الفترة / القسم',
    extraEn: 'Period / department',
    colDescAr: 'المصروف',
    colDescEn: 'Expense',
    colQtyAr: 'العدد',
    colQtyEn: 'Count',
    colPriceAr: 'المبلغ',
    colPriceEn: 'Amount',
    footerAr: 'أقر بأن هذه المصروفات صحيحة ومتعلقة بالعمل.',
    footerEn: 'I certify these expenses are accurate and work-related.',
    filePrefix: 'expense-report',
  ),
  'packing-slip': _DocPreset(
    titleAr: 'قائمة تعبئة',
    titleEn: 'Packing Slip',
    partyAr: 'المستلم',
    partyEn: 'Ship to',
    extraAr: 'رقم الطلب / الشحنة',
    extraEn: 'Order / shipment no.',
    colDescAr: 'الصنف',
    colDescEn: 'Item',
    showPrices: false,
    footerAr: 'يرجى التحقق من المحتويات عند الاستلام.',
    footerEn: 'Please check contents on delivery.',
    filePrefix: 'packing-slip',
  ),
  'purchase-order-generator': _DocPreset(
    titleAr: 'أمر شراء',
    titleEn: 'Purchase Order',
    partyAr: 'المورّد',
    partyEn: 'Supplier',
    extraAr: 'تاريخ التسليم المطلوب',
    extraEn: 'Delivery date',
    colPriceAr: 'سعر الوحدة',
    colPriceEn: 'Unit price',
    footerAr: 'يرجى ذكر رقم أمر الشراء في الفاتورة.',
    footerEn: 'Please quote the PO number on your invoice.',
    filePrefix: 'purchase-order',
  ),
  'proforma-invoice': _DocPreset(
    titleAr: 'فاتورة أولية',
    titleEn: 'Proforma Invoice',
    partyAr: 'المشتري',
    partyEn: 'Buyer',
    extraAr: 'شروط الدفع',
    extraEn: 'Payment terms',
    footerAr: 'فاتورة أولية لأغراض الجمارك والدفع المسبق.',
    footerEn: 'Proforma invoice for customs / advance payment purposes.',
    filePrefix: 'proforma',
  ),
  'credit-note': _DocPreset(
    titleAr: 'إشعار دائن',
    titleEn: 'Credit Note',
    partyAr: 'العميل',
    partyEn: 'Customer',
    extraAr: 'رقم الفاتورة الأصلية',
    extraEn: 'Original invoice no.',
    credit: true,
    footerAr: 'يُخصم هذا المبلغ من رصيد العميل.',
    footerEn: 'This amount is credited to the customer account.',
    filePrefix: 'credit-note',
  ),
  'timesheet-to-invoice': _DocPreset(
    titleAr: 'فاتورة ساعات عمل',
    titleEn: 'Timesheet Invoice',
    partyAr: 'العميل',
    partyEn: 'Client',
    extraAr: 'الفترة',
    extraEn: 'Period',
    colDescAr: 'المهمة / المشروع',
    colDescEn: 'Task / project',
    colQtyAr: 'الساعات',
    colQtyEn: 'Hours',
    colPriceAr: 'الأجر/ساعة',
    colPriceEn: 'Rate/hour',
    footerAr: 'الساعات مسجلة حسب جدول الدوام المرفق.',
    footerEn: 'Hours as recorded on the attached timesheet.',
    filePrefix: 'timesheet-invoice',
  ),
};

class _LineCtrls {
  final desc = TextEditingController();
  final qty = TextEditingController(text: '1');
  final price = TextEditingController(text: '0');
  void dispose() {
    desc.dispose();
    qty.dispose();
    price.dispose();
  }
}

class BizDocScreen extends StatefulWidget {
  final String title;
  final String presetId;
  const BizDocScreen({super.key, required this.title, required this.presetId});
  @override
  State<BizDocScreen> createState() => _BizDocScreenState();
}

class _BizDocScreenState extends State<BizDocScreen> {
  late final _DocPreset _p = _docPresets[widget.presetId]!;
  final _business = TextEditingController();
  final _party = TextEditingController();
  final _number = TextEditingController(text: '001');
  final _date = TextEditingController();
  final _extra = TextEditingController();
  final _currency = TextEditingController(text: r'$');
  final _tax = TextEditingController(text: '0');
  final _discount = TextEditingController(text: '0');
  final _notes = TextEditingController();
  final List<_LineCtrls> _lines = [_LineCtrls()];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _date.text =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    for (final c in [
      _business,
      _party,
      _number,
      _date,
      _extra,
      _currency,
      _tax,
      _discount,
      _notes,
    ]) {
      c.dispose();
    }
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  List<BizLine> get _bizLines => [
    for (final l in _lines)
      BizLine(l.desc.text.trim(), numOf(l.qty.text), numOf(l.price.text)),
  ];

  ({double subtotal, double discount, double tax, double total}) get _totals =>
      BizDocMath.totals(
        _bizLines,
        discountPct: numOf(_discount.text),
        taxPct: numOf(_tax.text),
        credit: _p.credit,
      );

  String _money(double v) => '${_currency.text.trim()}${v.toStringAsFixed(2)}';

  Future<Uint8List> _buildPdf() async {
    pw.Font base, bold;
    try {
      base = pw.Font.ttf(
        await rootBundle.load('assets/fonts/PlexArabic-Regular.ttf'),
      );
      bold = pw.Font.ttf(
        await rootBundle.load('assets/fonts/PlexArabic-Bold.ttf'),
      );
    } catch (_) {
      base = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(base: base, bold: bold),
    );
    final t = _totals;
    pw.TextStyle st(double size, {bool b = false}) => pw.TextStyle(
      fontSize: size,
      fontWeight: b ? pw.FontWeight.bold : pw.FontWeight.normal,
    );
    pw.Widget row(String a, String b, {bool boldRow = false}) => pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Expanded(
          child: pw.Text(a, style: st(11, b: boldRow)),
        ),
        pw.Text(b, style: st(11, b: boldRow)),
      ],
    );
    final totalQty = _bizLines.fold(0.0, (a, l) => a + l.qty);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        textDirection: AppState.isAr
            ? pw.TextDirection.rtl
            : pw.TextDirection.ltr,
        build: (ctx) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Text(
                  _business.text.trim().isEmpty
                      ? tr('اسم النشاط', 'Business name')
                      : _business.text.trim(),
                  style: st(20, b: true),
                ),
              ),
              pw.Text(tr(_p.titleAr, _p.titleEn), style: st(22, b: true)),
            ],
          ),
          pw.SizedBox(height: 10),
          row(
            '${tr('رقم', 'No.')}: ${_number.text.trim()}',
            '${tr('التاريخ', 'Date')}: ${_date.text.trim()}',
          ),
          if (_party.text.trim().isNotEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(
                '${tr(_p.partyAr, _p.partyEn)}: ${_party.text.trim()}',
                style: st(11),
              ),
            ),
          if (_extra.text.trim().isNotEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(
                '${tr(_p.extraAr, _p.extraEn)}: ${_extra.text.trim()}',
                style: st(11),
              ),
            ),
          pw.SizedBox(height: 14),
          pw.TableHelper.fromTextArray(
            headerStyle: st(11, b: true),
            cellStyle: st(11),
            cellPadding: const pw.EdgeInsets.symmetric(
              horizontal: 5,
              vertical: 4,
            ),
            headers: _p.showPrices
                ? [
                    tr(_p.colDescAr, _p.colDescEn),
                    tr(_p.colQtyAr, _p.colQtyEn),
                    tr(_p.colPriceAr, _p.colPriceEn),
                    tr('الإجمالي', 'Total'),
                  ]
                : [
                    tr(_p.colDescAr, _p.colDescEn),
                    tr(_p.colQtyAr, _p.colQtyEn),
                  ],
            data: [
              for (final l in _bizLines)
                _p.showPrices
                    ? [
                        l.desc.isEmpty ? '—' : l.desc,
                        fmtNum(l.qty),
                        _money(l.price),
                        _money(l.total),
                      ]
                    : [l.desc.isEmpty ? '—' : l.desc, fmtNum(l.qty)],
            ],
          ),
          pw.SizedBox(height: 14),
          if (_p.showPrices) ...[
            row(tr('المجموع الفرعي', 'Subtotal'), _money(t.subtotal)),
            if (t.discount != 0)
              row(
                '${tr('خصم', 'Discount')} (${_discount.text.trim()}%)',
                '-${_money(t.discount)}',
              ),
            if (t.tax != 0)
              row(
                '${tr('ضريبة', 'Tax')} (${_tax.text.trim()}%)',
                _money(t.tax),
              ),
            pw.Divider(),
            row(
              _p.credit
                  ? tr('إجمالي الرصيد الدائن', 'Total credit')
                  : tr('الإجمالي', 'Total'),
              _money(t.total),
              boldRow: true,
            ),
          ] else
            row(
              tr('إجمالي الأصناف', 'Total items'),
              fmtNum(totalQty),
              boldRow: true,
            ),
          if (_notes.text.trim().isNotEmpty) ...[
            pw.SizedBox(height: 16),
            pw.Text(tr('ملاحظات', 'Notes'), style: st(12, b: true)),
            pw.Text(_notes.text.trim(), style: st(11)),
          ],
          pw.SizedBox(height: 24),
          pw.Text(tr(_p.footerAr, _p.footerEn), style: st(10)),
        ],
      ),
    );
    return doc.save();
  }

  Future<void> _export(bool share) async {
    setState(() => _busy = true);
    try {
      final bytes = await _buildPdf();
      final name = '${_p.filePrefix}-${_number.text.trim()}.pdf';
      if (!mounted) return;
      if (share) {
        await shareBytes(bytes, name, mimeType: 'application/pdf');
      } else {
        await saveBytes(context, bytes, name, mimeType: 'application/pdf');
      }
    } catch (e) {
      if (mounted) snack(context, tr('فشل إنشاء PDF: $e', 'PDF failed: $e'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _totals;
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          _field(_business, tr('اسم النشاط / الشركة', 'Your business')),
          _sp(10),
          _field(_party, tr(_p.partyAr, _p.partyEn)),
          _sp(10),
          Row(
            children: [
              Expanded(child: _field(_number, tr('الرقم', 'Number'))),
              const SizedBox(width: 10),
              Expanded(child: _field(_date, tr('التاريخ', 'Date'))),
            ],
          ),
          _sp(10),
          _field(_extra, tr(_p.extraAr, _p.extraEn)),
          _sp(18),
          _title(tr('البنود', 'Line items')),
          for (var i = 0; i < _lines.length; i++) ...[
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  _field(
                    _lines[i].desc,
                    '${tr(_p.colDescAr, _p.colDescEn)} ${i + 1}',
                    onChanged: (_) => setState(() {}),
                  ),
                  _sp(8),
                  Row(
                    children: [
                      Expanded(
                        child: _field(
                          _lines[i].qty,
                          tr(_p.colQtyAr, _p.colQtyEn),
                          keyboard: _numKb,
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      if (_p.showPrices) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: _field(
                            _lines[i].price,
                            tr(_p.colPriceAr, _p.colPriceEn),
                            keyboard: _numKb,
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                      ],
                      if (_lines.length > 1)
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(() {
                            _lines.removeAt(i).dispose();
                          }),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            _sp(10),
          ],
          GhostButton(
            label: tr('إضافة بند', 'Add item'),
            icon: Icons.add,
            onTap: () => setState(() => _lines.add(_LineCtrls())),
          ),
          _sp(16),
          if (_p.showPrices) ...[
            Row(
              children: [
                Expanded(
                  child: _field(
                    _currency,
                    tr('العملة', 'Currency'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _field(
                    _discount,
                    tr('خصم %', 'Discount %'),
                    keyboard: _numKb,
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _field(
                    _tax,
                    tr('ضريبة %', 'Tax %'),
                    keyboard: _numKb,
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            _sp(14),
            _stat(
              _p.credit
                  ? tr('إجمالي الرصيد الدائن', 'Total credit')
                  : tr('الإجمالي', 'Total'),
              _money(t.total),
            ),
            _sp(8),
            Text(
              '${tr('المجموع الفرعي', 'Subtotal')}: ${_money(t.subtotal)}'
              '  •  ${tr('خصم', 'Discount')}: ${_money(t.discount)}'
              '  •  ${tr('ضريبة', 'Tax')}: ${_money(t.tax)}',
              style: const TextStyle(fontSize: 13),
            ),
          ],
          _sp(14),
          _field(_notes, tr('ملاحظات', 'Notes'), maxLines: 3),
          _sp(18),
          _actions([
            PrimaryButton(
              label: _busy
                  ? tr('جارٍ الإنشاء…', 'Building…')
                  : tr('حفظ PDF', 'Save PDF'),
              icon: Icons.picture_as_pdf,
              onTap: _busy ? null : () => _export(false),
            ),
            GhostButton(
              label: tr('مشاركة PDF', 'Share PDF'),
              icon: Icons.share,
              onTap: _busy ? null : () => _export(true),
            ),
          ]),
        ],
      ),
    );
  }
}

// ================= screens: security / developer =================
class TotpScreen extends StatefulWidget {
  final String title;
  const TotpScreen({super.key, required this.title});
  @override
  State<TotpScreen> createState() => _TotpScreenState();
}

class _TotpScreenState extends State<TotpScreen> {
  final _secret = TextEditingController();
  final _account = TextEditingController(text: 'user@example.com');
  final _issuer = TextEditingController(text: 'Toolbox');
  String _algo = 'SHA1';
  int _digits = 6;
  int _period = 30;
  Timer? _timer;
  int _now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  void initState() {
    super.initState();
    _secret.text = Totp.base32Encode(randBytes(20));
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now().millisecondsSinceEpoch ~/ 1000);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _secret.dispose();
    _account.dispose();
    _issuer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String code = '------';
    String? error;
    try {
      code = Totp.code(
        Totp.base32Decode(_secret.text),
        epochSeconds: _now,
        digits: _digits,
        period: _period,
        algo: _algo,
      );
    } catch (e) {
      error = '$e';
    }
    final remaining = _period - (_now % _period);
    final uri = Totp.otpauthUri(
      secretBase32: _secret.text,
      account: _account.text.trim(),
      issuer: _issuer.text.trim(),
      digits: _digits,
      period: _period,
      algo: _algo,
    );
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Text(
                  code,
                  style: const TextStyle(
                    fontSize: 44,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 6,
                    fontFamily: 'monospace',
                  ),
                ),
                _sp(6),
                LinearProgressIndicator(
                  value: remaining / _period,
                  borderRadius: BorderRadius.circular(6),
                ),
                _sp(6),
                Text(
                  tr(
                    'يتجدد خلال $remaining ثانية',
                    'Refreshes in ${remaining}s',
                  ),
                ),
                if (error != null)
                  Text(error, style: const TextStyle(color: Colors.red)),
              ],
            ),
          ),
          _sp(14),
          _actions([
            PrimaryButton(
              label: tr('نسخ الرمز', 'Copy code'),
              icon: Icons.copy,
              onTap: () => copyText(context, code),
            ),
            GhostButton(
              label: tr('سر جديد', 'New secret'),
              icon: Icons.refresh,
              onTap: () => setState(
                () => _secret.text = Totp.base32Encode(randBytes(20)),
              ),
            ),
          ]),
          _sp(18),
          _field(
            _secret,
            tr('السر (Base32)', 'Secret (Base32)'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(10),
          _field(
            _account,
            tr('الحساب', 'Account'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(10),
          _field(
            _issuer,
            tr('الجهة', 'Issuer'),
            onChanged: (_) => setState(() {}),
          ),
          _sp(14),
          SegControl<String>(
            options: const [
              ('SHA1', 'SHA1'),
              ('SHA256', 'SHA256'),
              ('SHA512', 'SHA512'),
            ],
            value: _algo,
            onChanged: (v) => setState(() => _algo = v),
          ),
          _sp(10),
          SegControl<int>(
            options: [
              (6, tr('٦ أرقام', '6 digits')),
              (7, tr('٧ أرقام', '7 digits')),
              (8, tr('٨ أرقام', '8 digits')),
            ],
            value: _digits,
            onChanged: (v) => setState(() => _digits = v),
          ),
          _sp(10),
          SegControl<int>(
            options: [(30, tr('٣٠ ثانية', '30s')), (60, tr('٦٠ ثانية', '60s'))],
            value: _period,
            onChanged: (v) => setState(() => _period = v),
          ),
          _sp(18),
          _title(tr('رابط الإعداد otpauth', 'otpauth setup URI')),
          OutputBox(text: uri, maxLines: 4),
          _sp(10),
          _copyShare(context, uri),
          _sp(10),
          Text(
            tr(
              'الصق الرابط في تطبيق مصادقة أو حوّله إلى QR بأداة QR. احفظ السر في مكان آمن — من يملكه يستطيع توليد الرموز.',
              'Paste this URI into an authenticator app or turn it into a QR with the QR tool. Keep the secret safe — anyone holding it can generate codes.',
            ),
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class Base64Screen extends StatefulWidget {
  final String title;
  final PickedInput? input;
  const Base64Screen({super.key, required this.title, this.input});
  @override
  State<Base64Screen> createState() => _Base64ScreenState();
}

class _Base64ScreenState extends State<Base64Screen> {
  final _text = TextEditingController();
  PickedInput? _file;
  String _mode = 'encode';
  String _out = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _file = widget.input;
  }

  void _run() {
    setState(() {
      _error = null;
      try {
        if (_mode == 'encode') {
          final bytes = _file?.bytes ?? utf8.encode(_text.text);
          _out = base64.encode(bytes);
        } else if (_mode == 'dataurl') {
          final bytes = _file?.bytes ?? utf8.encode(_text.text);
          final mime = _file == null
              ? 'text/plain'
              : (mimeMap[_file!.ext] ?? 'application/octet-stream');
          _out = 'data:$mime;base64,${base64.encode(bytes)}';
        } else {
          var s = _text.text.trim();
          if (s.startsWith('data:')) s = s.split(',').skip(1).join(',');
          final bytes = base64.decode(s.replaceAll(RegExp(r'\s'), ''));
          _out = utf8.decode(bytes, allowMalformed: true);
          _decodedBytes = bytes;
        }
      } catch (e) {
        _error = '$e';
        _out = '';
      }
    });
  }

  Uint8List? _decodedBytes;

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          SegControl<String>(
            options: [
              ('encode', tr('ترميز', 'Encode')),
              ('dataurl', 'Data URL'),
              ('decode', tr('فك الترميز', 'Decode')),
            ],
            value: _mode,
            onChanged: (v) => setState(() => _mode = v),
          ),
          _sp(14),
          PickFileCard(
            label: tr('اختيار ملف (اختياري)', 'Pick a file (optional)'),
            fileName: _file == null
                ? null
                : '${_file!.name} • ${fmtBytes(_file!.bytes.length)}',
            onPick: () async {
              final f = await pickOne();
              if (f != null) setState(() => _file = f);
            },
          ),
          if (_file != null)
            TextButton(
              onPressed: () => setState(() => _file = null),
              child: Text(
                tr('إزالة الملف واستخدام النص', 'Clear file, use text'),
              ),
            ),
          _sp(10),
          _field(
            _text,
            _mode == 'decode'
                ? tr('نص Base64', 'Base64 text')
                : tr('أو اكتب نصًا', 'Or type text'),
            maxLines: 5,
          ),
          _sp(14),
          PrimaryButton(
            label: tr('تنفيذ', 'Run'),
            icon: Icons.play_arrow,
            onTap: _run,
          ),
          _sp(16),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          OutputBox(text: _out, maxLines: 10),
          _sp(10),
          _copyShare(context, _out, fileName: 'base64.txt'),
          if (_mode == 'decode' && _decodedBytes != null) ...[
            _sp(10),
            GhostButton(
              label: tr('حفظ البايتات المفكوكة', 'Save decoded bytes'),
              icon: Icons.save_alt,
              onTap: () => saveBytes(context, _decodedBytes!, 'decoded.bin'),
            ),
          ],
        ],
      ),
    );
  }
}

class HashScreen extends StatefulWidget {
  final String title;
  final bool fileMode;
  final PickedInput? input;
  const HashScreen({
    super.key,
    required this.title,
    this.fileMode = false,
    this.input,
  });
  @override
  State<HashScreen> createState() => _HashScreenState();
}

class _HashScreenState extends State<HashScreen> {
  final _text = TextEditingController();
  final _key = TextEditingController();
  final _expected = TextEditingController();
  PickedInput? _file;

  @override
  void initState() {
    super.initState();
    _file = widget.input;
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.fileMode
        ? (_file?.bytes ?? Uint8List(0))
        : utf8.encode(_text.text);
    final hashes = bytes.isEmpty && widget.fileMode
        ? <String, String>{}
        : hashAll(bytes, hmacKey: _key.text);
    final expected = _expected.text.trim().toLowerCase();
    final match = expected.isEmpty
        ? null
        : hashes.entries
              .where((e) => e.value.toLowerCase() == expected)
              .map((e) => e.key)
              .firstOrNull;
    final summary = [
      if (widget.fileMode && _file != null)
        '${_file!.name} (${fmtBytes(_file!.bytes.length)})',
      for (final e in hashes.entries) '${e.key}: ${e.value}',
    ].join('\n');
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          if (widget.fileMode) ...[
            PickFileCard(
              label: tr('اختيار ملف', 'Pick a file'),
              fileName: _file == null
                  ? null
                  : '${_file!.name} • ${fmtBytes(_file!.bytes.length)} • ${FileInspect.magicType(_file!.bytes)}',
              onPick: () async {
                final f = await pickOne();
                if (f != null) setState(() => _file = f);
              },
            ),
          ] else ...[
            _field(
              _text,
              tr('النص', 'Text'),
              maxLines: 4,
              onChanged: (_) => setState(() {}),
            ),
            _sp(10),
            _field(
              _key,
              tr('مفتاح HMAC (اختياري)', 'HMAC key (optional)'),
              onChanged: (_) => setState(() {}),
            ),
          ],
          _sp(16),
          for (final e in hashes.entries) ...[
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.key,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        SelectableText(
                          e.value,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 19),
                    onPressed: () => copyText(context, e.value),
                  ),
                ],
              ),
            ),
            _sp(8),
          ],
          _sp(8),
          _field(
            _expected,
            tr('تحقق: الصق بصمة متوقعة', 'Verify: paste an expected hash'),
            onChanged: (_) => setState(() {}),
          ),
          if (expected.isNotEmpty) ...[
            _sp(10),
            _stat(
              tr('نتيجة التحقق', 'Verification'),
              match == null
                  ? tr('✗ لا تطابق', '✗ No match')
                  : tr('✓ تطابق ($match)', '✓ Match ($match)'),
            ),
          ],
          _sp(14),
          _copyShare(context, summary, fileName: 'hashes.txt'),
        ],
      ),
    );
  }
}

class HexScreen extends StatefulWidget {
  final String title;
  final PickedInput? input;
  const HexScreen({super.key, required this.title, this.input});
  @override
  State<HexScreen> createState() => _HexScreenState();
}

class _HexScreenState extends State<HexScreen> {
  PickedInput? _file;
  Uint8List _bytes = Uint8List(0);
  int _offset = 0;
  final _search = TextEditingController();
  final _editOffset = TextEditingController();
  final _editValue = TextEditingController();
  String _searchResult = '';
  static const _page = 512;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _load(widget.input!);
  }

  void _load(PickedInput f) {
    _file = f;
    _bytes = Uint8List.fromList(f.bytes);
    _offset = 0;
  }

  @override
  Widget build(BuildContext context) {
    final dump = _bytes.isEmpty
        ? ''
        : FileLogic.hexDump(_bytes, offset: _offset, length: _page);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملف', 'Pick a file'),
            fileName: _file == null
                ? null
                : '${_file!.name} • ${fmtBytes(_bytes.length)}',
            onPick: () async {
              final f = await pickOne();
              if (f != null) setState(() => _load(f));
            },
          ),
          if (_bytes.isNotEmpty) ...[
            _sp(14),
            Row(
              children: [
                GhostButton(
                  label: tr('السابق', 'Prev'),
                  icon: Icons.chevron_left,
                  onTap: _offset == 0
                      ? null
                      : () => setState(
                          () => _offset = math.max(0, _offset - _page),
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${tr('الإزاحة', 'Offset')} $_offset / ${_bytes.length}',
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(width: 10),
                GhostButton(
                  label: tr('التالي', 'Next'),
                  icon: Icons.chevron_right,
                  onTap: _offset + _page >= _bytes.length
                      ? null
                      : () => setState(() => _offset += _page),
                ),
              ],
            ),
            _sp(12),
            OutputBox(text: dump, maxLines: 34),
            _sp(16),
            _title(tr('بحث', 'Search')),
            Row(
              children: [
                Expanded(
                  child: _field(
                    _search,
                    tr(
                      'نص أو hex مثل de ad be ef',
                      'Text or hex like de ad be ef',
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                PrimaryButton(
                  label: tr('بحث', 'Find'),
                  onTap: () {
                    final q = _search.text.trim();
                    final asHex = unhex(q);
                    final needle =
                        (asHex != null &&
                            RegExp(r'^[0-9a-fA-F\s]+$').hasMatch(q) &&
                            q.replaceAll(' ', '').length.isEven)
                        ? asHex
                        : utf8.encode(q);
                    final hits = FileLogic.searchBytes(_bytes, needle);
                    setState(() {
                      _searchResult = hits.isEmpty
                          ? tr('لا نتائج', 'No matches')
                          : '${hits.length} ${tr('نتيجة عند الإزاحات', 'matches at offsets')}: '
                                '${hits.take(50).join(', ')}${hits.length > 50 ? '…' : ''}';
                      if (hits.isNotEmpty) {
                        _offset = (hits.first ~/ _page) * _page;
                      }
                    });
                  },
                ),
              ],
            ),
            if (_searchResult.isNotEmpty) ...[
              _sp(8),
              Text(_searchResult, style: const TextStyle(fontSize: 13)),
            ],
            _sp(16),
            _title(tr('تعديل بايت', 'Edit a byte')),
            Row(
              children: [
                Expanded(
                  child: _field(
                    _editOffset,
                    tr('الإزاحة (عشري أو 0x)', 'Offset (decimal or 0x)'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _field(_editValue, tr('القيمة hex', 'Value (hex)')),
                ),
                const SizedBox(width: 10),
                PrimaryButton(
                  label: tr('تطبيق', 'Apply'),
                  onTap: () {
                    final offText = _editOffset.text.trim();
                    final off = offText.startsWith('0x')
                        ? int.tryParse(offText.substring(2), radix: 16)
                        : int.tryParse(offText);
                    final val = int.tryParse(
                      _editValue.text.trim().replaceAll('0x', ''),
                      radix: 16,
                    );
                    if (off == null ||
                        val == null ||
                        off < 0 ||
                        off >= _bytes.length ||
                        val < 0 ||
                        val > 255) {
                      snack(
                        context,
                        tr(
                          'إزاحة أو قيمة غير صالحة',
                          'Invalid offset or value',
                        ),
                      );
                      return;
                    }
                    setState(() {
                      _bytes[off] = val;
                      _offset = (off ~/ _page) * _page;
                    });
                    snack(context, tr('تم التعديل', 'Byte updated'));
                  },
                ),
              ],
            ),
            _sp(16),
            _actions([
              PrimaryButton(
                label: tr('حفظ الملف المعدّل', 'Save edited file'),
                icon: Icons.save_alt,
                onTap: () => saveBytes(context, _bytes, _file!.name),
              ),
              GhostButton(
                label: tr('نسخ العرض', 'Copy dump'),
                icon: Icons.copy,
                onTap: () => copyText(context, dump),
              ),
            ]),
          ],
        ],
      ),
    );
  }
}

String _prettyJson(Object? v) => const JsonEncoder.withIndent('  ').convert(v);

String _claimTime(Object? v) {
  if (v is! num) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(
    (v * 1000).round(),
    isUtc: true,
  );
  return ' (${dt.toIso8601String().replaceAll('T', ' ').split('.').first} UTC)';
}

class JwtDecodeScreen extends StatefulWidget {
  final String title;
  final bool inspector;
  const JwtDecodeScreen({
    super.key,
    required this.title,
    this.inspector = false,
  });
  @override
  State<JwtDecodeScreen> createState() => _JwtDecodeScreenState();
}

class _JwtDecodeScreenState extends State<JwtDecodeScreen> {
  final _token = TextEditingController();
  final _secret = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final token = _token.text.trim();
    Widget body;
    if (token.isEmpty) {
      body = OutputBox(text: '');
    } else {
      try {
        final d = JwtTools.decode(token);
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final status = JwtTools.timeStatus(d.payload, now);
        final statusText = switch (status) {
          'valid' => tr('✓ ساري', '✓ Valid (not expired)'),
          'expired' => tr('✗ منتهي الصلاحية', '✗ Expired'),
          'not-yet-valid' => tr('⏳ لم يبدأ بعد', '⏳ Not yet valid'),
          _ => tr('بدون تاريخ انتهاء', 'No expiry claim'),
        };
        final alg = '${d.header['alg'] ?? '?'}';
        final verified = _secret.text.isEmpty
            ? null
            : JwtTools.verifyHs(token, _secret.text);
        final lines = <String>[
          '${tr('الخوارزمية', 'Algorithm')}: $alg',
          '${tr('الحالة الزمنية', 'Time status')}: $statusText',
          if (d.payload['exp'] != null)
            'exp: ${d.payload['exp']}${_claimTime(d.payload['exp'])}',
          if (d.payload['iat'] != null)
            'iat: ${d.payload['iat']}${_claimTime(d.payload['iat'])}',
          if (d.payload['nbf'] != null)
            'nbf: ${d.payload['nbf']}${_claimTime(d.payload['nbf'])}',
          if (widget.inspector) ...[
            '${tr('طول الرمز', 'Token length')}: ${token.length}',
            '${tr('بصمة SHA-256', 'SHA-256 fingerprint')}: ${sha256.convert(utf8.encode(token))}',
          ],
          if (verified != null)
            '${tr('التوقيع', 'Signature')}: ${verified ? tr('✓ صحيح', '✓ valid') : tr('✗ غير صحيح', '✗ invalid')}',
        ];
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _stat(tr('الحالة', 'Status'), statusText),
            _sp(12),
            OutputBox(text: lines.join('\n'), maxLines: 12),
            _sp(14),
            _title(tr('الترويسة', 'Header')),
            OutputBox(text: _prettyJson(d.header), maxLines: 10),
            _sp(14),
            _title(tr('الحمولة', 'Payload')),
            OutputBox(text: _prettyJson(d.payload), maxLines: 16),
            _sp(10),
            _copyShare(
              context,
              '${_prettyJson(d.header)}\n${_prettyJson(d.payload)}',
              fileName: 'jwt.json',
            ),
          ],
        );
      } catch (e) {
        if (widget.inspector && token.isNotEmpty) {
          final pool = <String>{};
          if (RegExp(r'[a-z]').hasMatch(token)) pool.add('lower');
          if (RegExp(r'[A-Z]').hasMatch(token)) pool.add('upper');
          if (RegExp(r'[0-9]').hasMatch(token)) pool.add('digits');
          if (RegExp(r'[^a-zA-Z0-9]').hasMatch(token)) pool.add('symbols');
          final charset = pool.length * 26;
          body = OutputBox(
            text: [
              tr(
                'ليس JWT صالحًا — فحص رمز عام:',
                'Not a valid JWT — opaque token inspection:',
              ),
              '${tr('الطول', 'Length')}: ${token.length}',
              '${tr('مجموعات الأحرف', 'Character classes')}: ${pool.join(', ')}',
              '${tr('إنتروبيا تقريبية', 'Approx. entropy')}: ${fmtNum(token.length * (math.log(math.max(charset, 2)) / math.ln2))} bits',
              'SHA-256: ${sha256.convert(utf8.encode(token))}',
              '${tr('الخطأ', 'Parse error')}: $e',
            ].join('\n'),
            maxLines: 10,
          );
        } else {
          body = Text(
            tr('رمز غير صالح: $e', 'Invalid token: $e'),
            style: const TextStyle(color: Colors.red),
          );
        }
      }
    }
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          _field(
            _token,
            tr('الصق الرمز JWT', 'Paste the JWT'),
            maxLines: 5,
            onChanged: (_) => setState(() {}),
          ),
          _sp(10),
          _field(
            _secret,
            tr('سر HS للتحقق (اختياري)', 'HS secret to verify (optional)'),
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
          _sp(16),
          body,
        ],
      ),
    );
  }
}

Map<String, String> _rsaCompute(Map<String, Object?> args) =>
    KeyTools.rsa(args['bits'] as int, comment: args['comment'] as String);
Map<String, String> _ecCompute(Map<String, Object?> args) =>
    KeyTools.ec(args['curve'] as String, comment: args['comment'] as String);
Map<String, String> _edCompute(Map<String, Object?> args) =>
    KeyTools.ed25519(comment: args['comment'] as String);
(String, String, String) _jwtAsymCompute(Map<String, Object?> args) =>
    KeyTools.signJwtAsymmetric(
      args['alg'] as String,
      (args['payload'] as Map).cast<String, dynamic>(),
    );

class JwtGenScreen extends StatefulWidget {
  final String title;
  const JwtGenScreen({super.key, required this.title});
  @override
  State<JwtGenScreen> createState() => _JwtGenScreenState();
}

class _JwtGenScreenState extends State<JwtGenScreen> {
  final _payload = TextEditingController(
    text: '{\n  "sub": "1234567890",\n  "name": "Ahmed",\n  "admin": true\n}',
  );
  final _secret = TextEditingController(text: 'your-256-bit-secret');
  final _expMinutes = TextEditingController(text: '60');
  String _alg = 'HS256';
  String _token = '';
  String _pubInfo = '';
  String? _error;
  bool _busy = false;

  Future<void> _sign() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final decoded = jsonDecode(_payload.text);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Payload must be a JSON object');
      }
      final payload = Map<String, dynamic>.from(decoded);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      payload['iat'] = now;
      final expMin = int.tryParse(_expMinutes.text.trim()) ?? 0;
      if (expMin > 0) payload['exp'] = now + expMin * 60;
      if (_alg.startsWith('HS')) {
        _token = JwtTools.signHs(payload, _secret.text, alg: _alg);
        _pubInfo = JwtTools.verifyHs(_token, _secret.text)
            ? tr('✓ تم التحقق من التوقيع', '✓ Signature verified')
            : '';
      } else {
        final (token, pubPem, jwk) = await compute(_jwtAsymCompute, {
          'alg': _alg,
          'payload': payload,
        });
        _token = token;
        _pubInfo =
            '${tr('المفتاح العام (لأي خادم للتحقق)', 'Public key (give to any verifying server)')}:\n$pubPem\n\nJWK:\n$jwk';
      }
    } catch (e) {
      _error = '$e';
      _token = '';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          SegControl<String>(
            options: const [
              ('HS256', 'HS256'),
              ('HS512', 'HS512'),
              ('RS256', 'RS256'),
              ('PS256', 'PS256'),
              ('ES256', 'ES256'),
              ('EdDSA', 'EdDSA'),
            ],
            value: _alg,
            onChanged: (v) => setState(() => _alg = v),
          ),
          _sp(14),
          _field(_payload, tr('الحمولة JSON', 'Payload JSON'), maxLines: 7),
          _sp(10),
          if (_alg.startsWith('HS'))
            _field(_secret, tr('السر', 'Secret'), obscure: false)
          else
            Text(
              tr(
                'سيُولّد زوج مفاتيح جديد ويُوقّع به؛ المفتاح العام يظهر أسفل الرمز.',
                'A fresh key pair is generated and used to sign; the public key appears below the token.',
              ),
              style: const TextStyle(fontSize: 13),
            ),
          _sp(10),
          _field(
            _expMinutes,
            tr('انتهاء بعد (دقائق، ٠ = بدون)', 'Expires in minutes (0 = none)'),
            keyboard: _numKb,
          ),
          _sp(16),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ التوقيع…', 'Signing…')
                : tr('توقيع', 'Sign'),
            icon: Icons.draw,
            onTap: _busy ? null : _sign,
          ),
          _sp(16),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_token.isNotEmpty) ...[
            _title(tr('الرمز', 'Token')),
            OutputBox(text: _token, maxLines: 8),
            _sp(10),
            _copyShare(context, _token),
            if (_pubInfo.isNotEmpty) ...[
              _sp(14),
              OutputBox(text: _pubInfo, maxLines: 18),
              _sp(10),
              _copyShare(context, _pubInfo, fileName: 'jwt-public-key.txt'),
            ],
          ],
        ],
      ),
    );
  }
}

/// Shared key-pair screen: mode = keypair | rsa | ssh.
class KeyGenScreen extends StatefulWidget {
  final String title;
  final String mode;
  const KeyGenScreen({super.key, required this.title, required this.mode});
  @override
  State<KeyGenScreen> createState() => _KeyGenScreenState();
}

class _KeyGenScreenState extends State<KeyGenScreen> {
  String _type = 'Ed25519';
  int _bits = 2048;
  String _curve = 'P-256';
  final _comment = TextEditingController();
  Map<String, String> _keys = {};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.mode == 'rsa') _type = 'RSA';
    if (widget.mode == 'ssh') _type = 'Ed25519';
  }

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final comment = _comment.text.trim();
      _keys = switch (_type) {
        'RSA' => await compute(_rsaCompute, {
          'bits': _bits,
          'comment': comment,
        }),
        'ECDSA' => await compute(_ecCompute, {
          'curve': _curve,
          'comment': comment,
        }),
        _ => await compute(_edCompute, {'comment': comment}),
      };
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _keyBlock(String label, String value, String fileName) {
    if (value.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(label),
        OutputBox(text: value, maxLines: 12),
        _sp(8),
        _copyShare(context, value, fileName: fileName),
        _sp(16),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ssh = widget.mode == 'ssh';
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          if (widget.mode != 'rsa') ...[
            SegControl<String>(
              options: const [
                ('Ed25519', 'Ed25519'),
                ('RSA', 'RSA'),
                ('ECDSA', 'ECDSA'),
              ],
              value: _type,
              onChanged: (v) => setState(() => _type = v),
            ),
            _sp(12),
          ],
          if (_type == 'RSA') ...[
            SegControl<int>(
              options: const [(2048, '2048'), (3072, '3072'), (4096, '4096')],
              value: _bits,
              onChanged: (v) => setState(() => _bits = v),
            ),
            _sp(8),
            Text(
              tr(
                '٤٠٩٦ بت قد يستغرق وقتًا ملحوظًا على الهاتف.',
                '4096-bit can take a while on a phone.',
              ),
              style: const TextStyle(fontSize: 12.5),
            ),
            _sp(12),
          ],
          if (_type == 'ECDSA') ...[
            SegControl<String>(
              options: const [
                ('P-256', 'P-256'),
                ('P-384', 'P-384'),
                ('secp256k1', 'secp256k1'),
              ],
              value: _curve,
              onChanged: (v) => setState(() => _curve = v),
            ),
            _sp(12),
          ],
          _field(
            _comment,
            tr('تعليق (مثل بريدك)', 'Comment (e.g. your email)'),
          ),
          _sp(16),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ التوليد…', 'Generating…')
                : tr('توليد زوج مفاتيح', 'Generate key pair'),
            icon: Icons.vpn_key,
            onTap: _busy ? null : _generate,
          ),
          _sp(16),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          if (_keys.isNotEmpty) ...[
            if ((_keys['fingerprint'] ?? '').isNotEmpty) ...[
              _stat(
                tr('بصمة المفتاح العام', 'Public key fingerprint'),
                _keys['fingerprint']!,
              ),
              _sp(16),
            ],
            if (ssh) ...[
              _keyBlock(
                tr(
                  'المفتاح العام (authorized_keys)',
                  'Public key (authorized_keys)',
                ),
                _keys['sshPublic'] ?? '',
                'id.pub',
              ),
              _keyBlock(
                tr('المفتاح الخاص OpenSSH', 'OpenSSH private key'),
                _keys['sshPrivate'] ?? '',
                'id_key',
              ),
              if ((_keys['sshPublic'] ?? '').isEmpty)
                Text(
                  tr(
                    'هذا المنحنى غير مدعوم في SSH هنا؛ اختر P-256 أو P-384.',
                    'This curve has no SSH form here; pick P-256 or P-384.',
                  ),
                ),
            ] else ...[
              _keyBlock(
                tr('المفتاح العام PEM', 'Public key PEM'),
                _keys['publicPem'] ?? '',
                'public.pem',
              ),
              _keyBlock(
                tr('المفتاح الخاص PEM', 'Private key PEM'),
                _keys['privatePem'] ?? '',
                'private.pem',
              ),
              if ((_keys['privatePkcs8'] ?? '') != (_keys['privatePem'] ?? ''))
                _keyBlock(
                  tr('المفتاح الخاص PKCS#8', 'Private key PKCS#8'),
                  _keys['privatePkcs8'] ?? '',
                  'private-pkcs8.pem',
                ),
              _keyBlock(
                tr('المفتاح العام JWK', 'Public key JWK'),
                _keys['jwkPublic'] ?? '',
                'public.jwk.json',
              ),
              _keyBlock(
                tr('زوج المفاتيح JWK (خاص!)', 'Full JWK (private!)'),
                _keys['jwk'] ?? '',
                'keypair.jwk.json',
              ),
              _keyBlock(
                tr('المفتاح العام SSH', 'SSH public key'),
                _keys['sshPublic'] ?? '',
                'id.pub',
              ),
            ],
            Text(
              tr(
                'المفتاح الخاص غير مشفّر — احفظه في مكان آمن ولا تشاركه.',
                'The private key is unencrypted — store it safely and never share it.',
              ),
              style: const TextStyle(fontSize: 13, color: Colors.orange),
            ),
          ],
        ],
      ),
    );
  }
}

class MimeScreen extends StatefulWidget {
  final String title;
  const MimeScreen({super.key, required this.title});
  @override
  State<MimeScreen> createState() => _MimeScreenState();
}

class _MimeScreenState extends State<MimeScreen> {
  final _query = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final results = mimeLookup(_query.text);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          _field(
            _query,
            tr('ابحث بامتداد أو نوع MIME', 'Search by extension or MIME type'),
            hint: 'png / image / pdf…',
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          Text(
            '${results.length} ${tr('نتيجة', 'results')}',
            style: const TextStyle(fontSize: 13),
          ),
          _sp(10),
          for (final e in results.take(120)) ...[
            Glass(
              radius: 12,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 80,
                    child: Text(
                      '.${e.key}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                  Expanded(
                    child: SelectableText(
                      e.value,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 13,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () => copyText(context, e.value),
                  ),
                ],
              ),
            ),
            _sp(6),
          ],
        ],
      ),
    );
  }
}

class RandomStringScreen extends StatefulWidget {
  final String title;
  const RandomStringScreen({super.key, required this.title});
  @override
  State<RandomStringScreen> createState() => _RandomStringScreenState();
}

class _RandomStringScreenState extends State<RandomStringScreen> {
  double _length = 24;
  double _count = 5;
  bool _lower = true, _upper = true, _digits = true, _symbols = false;
  bool _excludeAmbiguous = false;
  final _custom = TextEditingController();
  List<String> _out = [];

  void _gen() {
    setState(() {
      _out = [
        for (var i = 0; i < _count.round(); i++)
          GenTools.randomString(
            _length.round(),
            lower: _lower,
            upper: _upper,
            digits: _digits,
            symbols: _symbols,
            custom: _custom.text,
            excludeAmbiguous: _excludeAmbiguous,
          ),
      ];
    });
  }

  @override
  void initState() {
    super.initState();
    _gen();
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('الطول', 'Length'),
            value: _length,
            min: 4,
            max: 128,
            divisions: 124,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _length = v),
          ),
          LabeledSlider(
            label: tr('العدد', 'Count'),
            value: _count,
            min: 1,
            max: 50,
            divisions: 49,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _count = v),
          ),
          _toggle(
            tr('أحرف صغيرة a-z', 'Lowercase a-z'),
            _lower,
            (v) => setState(() => _lower = v),
          ),
          _sp(8),
          _toggle(
            tr('أحرف كبيرة A-Z', 'Uppercase A-Z'),
            _upper,
            (v) => setState(() => _upper = v),
          ),
          _sp(8),
          _toggle(
            tr('أرقام 0-9', 'Digits 0-9'),
            _digits,
            (v) => setState(() => _digits = v),
          ),
          _sp(8),
          _toggle(
            tr('رموز', 'Symbols'),
            _symbols,
            (v) => setState(() => _symbols = v),
          ),
          _sp(8),
          _toggle(
            tr('استبعاد المتشابهة 0O1lI', 'Exclude ambiguous 0O1lI'),
            _excludeAmbiguous,
            (v) => setState(() => _excludeAmbiguous = v),
          ),
          _sp(12),
          _field(
            _custom,
            tr(
              'مجموعة أحرف مخصصة (تتجاوز ما فوق)',
              'Custom charset (overrides above)',
            ),
          ),
          _sp(16),
          PrimaryButton(
            label: tr('توليد', 'Generate'),
            icon: Icons.refresh,
            onTap: _gen,
          ),
          _sp(16),
          OutputBox(text: _out.join('\n'), maxLines: 20),
          _sp(10),
          _copyShare(context, _out.join('\n'), fileName: 'random-strings.txt'),
        ],
      ),
    );
  }
}

/// Secret key / API key / random base64 / random hex share this screen.
class RandomBytesScreen extends StatefulWidget {
  final String title;
  final String mode; // secret | base64 | hex
  const RandomBytesScreen({super.key, required this.title, required this.mode});
  @override
  State<RandomBytesScreen> createState() => _RandomBytesScreenState();
}

class _RandomBytesScreenState extends State<RandomBytesScreen> {
  double _bytes = 32;
  double _count = 3;
  bool _upper = false;
  bool _group = false;
  final _prefix = TextEditingController();
  List<String> _out = [];

  String _encode(Uint8List b) => switch (widget.mode) {
    'hex' => () {
      var s = hexOf(b);
      if (_upper) s = s.toUpperCase();
      if (_group) {
        s = [
          for (var i = 0; i < s.length; i += 8)
            s.substring(i, math.min(i + 8, s.length)),
        ].join('-');
      }
      return s;
    }(),
    'base64' => base64.encode(b),
    _ => '${_prefix.text.trim()}${b64url(b)}',
  };

  void _gen() {
    setState(() {
      _out = [
        for (var i = 0; i < _count.round(); i++)
          _encode(randBytes(_bytes.round())),
      ];
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.mode == 'hex') _bytes = 16;
    _gen();
  }

  @override
  Widget build(BuildContext context) {
    final bits = _bytes.round() * 8;
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('بايتات عشوائية', 'Random bytes'),
            value: _bytes,
            min: 4,
            max: 128,
            divisions: 124,
            format: (v) => '${v.round()} B (${v.round() * 8} bit)',
            onChanged: (v) => setState(() => _bytes = v),
          ),
          LabeledSlider(
            label: tr('العدد', 'Count'),
            value: _count,
            min: 1,
            max: 50,
            divisions: 49,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _count = v),
          ),
          if (widget.mode == 'secret') ...[
            _sp(8),
            _field(
              _prefix,
              tr('بادئة مفتاح API (مثل sk-)', 'API key prefix (e.g. sk-)'),
              onChanged: (_) => _gen(),
            ),
            _sp(8),
            Text(
              tr(
                '٣٢ بايت = مفتاح ٢٥٦ بت بصيغة Base64URL آمنة للروابط.',
                '32 bytes = a 256-bit key in URL-safe Base64.',
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ],
          if (widget.mode == 'base64')
            Text(
              tr(
                'كل سطر: نفس البايتات العشوائية مرمّزة Base64. للإصدار الآمن للروابط استخدم مولّد المفاتيح السرية.',
                'Each line is fresh random bytes in standard Base64. For URL-safe keys use the Secret Key Generator.',
              ),
              style: const TextStyle(fontSize: 13),
            ),
          if (widget.mode == 'hex') ...[
            _sp(8),
            _toggle(tr('أحرف كبيرة', 'Uppercase'), _upper, (v) {
              setState(() => _upper = v);
              _gen();
            }),
            _sp(8),
            _toggle(tr('تجميع كل ٨ أحرف', 'Group every 8 chars'), _group, (v) {
              setState(() => _group = v);
              _gen();
            }),
          ],
          _sp(16),
          PrimaryButton(
            label: tr('توليد', 'Generate'),
            icon: Icons.refresh,
            onTap: _gen,
          ),
          _sp(16),
          _stat(tr('القوة', 'Strength'), '$bits ${tr('بت', 'bits')}'),
          _sp(12),
          OutputBox(text: _out.join('\n'), maxLines: 20),
          _sp(10),
          _copyShare(context, _out.join('\n'), fileName: 'keys.txt'),
        ],
      ),
    );
  }
}

class UuidScreen extends StatefulWidget {
  final String title;
  const UuidScreen({super.key, required this.title});
  @override
  State<UuidScreen> createState() => _UuidScreenState();
}

class _UuidScreenState extends State<UuidScreen> {
  int _version = 4;
  double _count = 5;
  bool _upper = false;
  bool _braces = false;
  List<String> _out = [];
  final _check = TextEditingController();

  void _gen() {
    setState(() {
      _out = [
        for (var i = 0; i < _count.round(); i++)
          () {
            var u = _version == 7 ? GenTools.uuidV7() : GenTools.uuidV4();
            if (_upper) u = u.toUpperCase();
            if (_braces) u = '{$u}';
            return u;
          }(),
      ];
    });
  }

  @override
  void initState() {
    super.initState();
    _gen();
  }

  @override
  Widget build(BuildContext context) {
    final checkVersion = GenTools.uuidVersion(_check.text);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          SegControl<int>(
            options: const [(4, 'UUID v4'), (7, 'UUID v7')],
            value: _version,
            onChanged: (v) {
              setState(() => _version = v);
              _gen();
            },
          ),
          _sp(8),
          Text(
            _version == 7
                ? tr(
                    'v7 مرتب زمنيًا — مناسب كمفاتيح قواعد بيانات.',
                    'v7 is time-ordered — good for database keys.',
                  )
                : tr('v4 عشوائي بالكامل.', 'v4 is fully random.'),
            style: const TextStyle(fontSize: 13),
          ),
          _sp(10),
          LabeledSlider(
            label: tr('العدد', 'Count'),
            value: _count,
            min: 1,
            max: 100,
            divisions: 99,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _count = v),
          ),
          _toggle(tr('أحرف كبيرة', 'Uppercase'), _upper, (v) {
            setState(() => _upper = v);
            _gen();
          }),
          _sp(8),
          _toggle(tr('أقواس { }', 'Braces { }'), _braces, (v) {
            setState(() => _braces = v);
            _gen();
          }),
          _sp(16),
          PrimaryButton(
            label: tr('توليد', 'Generate'),
            icon: Icons.refresh,
            onTap: _gen,
          ),
          _sp(16),
          OutputBox(text: _out.join('\n'), maxLines: 20),
          _sp(10),
          _copyShare(context, _out.join('\n'), fileName: 'uuids.txt'),
          _sp(20),
          _title(tr('فحص UUID', 'Check a UUID')),
          _field(
            _check,
            tr('الصق UUID', 'Paste a UUID'),
            onChanged: (_) => setState(() {}),
          ),
          if (_check.text.trim().isNotEmpty) ...[
            _sp(10),
            _stat(
              tr('النتيجة', 'Result'),
              checkVersion == null
                  ? tr('✗ غير صالح', '✗ Invalid')
                  : tr(
                      '✓ صالح — الإصدار $checkVersion',
                      '✓ Valid — version $checkVersion',
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

class PassphraseScreen extends StatefulWidget {
  final String title;
  const PassphraseScreen({super.key, required this.title});
  @override
  State<PassphraseScreen> createState() => _PassphraseScreenState();
}

class _PassphraseScreenState extends State<PassphraseScreen> {
  double _words = 5;
  String _sep = '-';
  bool _capitalize = false;
  bool _number = true;
  bool _symbol = false;
  List<String> _out = [];
  final _check = TextEditingController();

  void _gen() {
    setState(() {
      _out = [
        for (var i = 0; i < 5; i++)
          GenTools.passphrase(
            words: _words.round(),
            separator: _sep,
            capitalize: _capitalize,
            addNumber: _number,
            addSymbol: _symbol,
          ),
      ];
    });
  }

  @override
  void initState() {
    super.initState();
    _gen();
  }

  String _issueText(String code) => switch (code) {
    'common' => tr(
      'يحتوي كلمة شائعة سهلة التخمين',
      'Contains a common, guessable word',
    ),
    'repeats' => tr('أحرف مكررة', 'Repeated characters'),
    'sequence' => tr('تسلسل لوحة مفاتيح/أرقام', 'Keyboard/number sequence'),
    'short' => tr('أقصر من ٨ أحرف', 'Shorter than 8 characters'),
    'no-upper' => tr('بدون أحرف كبيرة', 'No uppercase letters'),
    'no-lower' => tr('بدون أحرف صغيرة', 'No lowercase letters'),
    'no-digit' => tr('بدون أرقام', 'No digits'),
    'no-symbol' => tr('بدون رموز', 'No symbols'),
    _ => code,
  };

  @override
  Widget build(BuildContext context) {
    final entropy = GenTools.passphraseEntropy(_words.round());
    final strength = GenTools.strength(_check.text);
    final labels = [
      tr('ضعيفة جدًا', 'Very weak'),
      tr('ضعيفة', 'Weak'),
      tr('متوسطة', 'Fair'),
      tr('قوية', 'Strong'),
      tr('ممتازة', 'Excellent'),
    ];
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('عدد الكلمات', 'Words'),
            value: _words,
            min: 3,
            max: 10,
            divisions: 7,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _words = v),
          ),
          SegControl<String>(
            options: [
              ('-', tr('شرطة -', 'Dash -')),
              (' ', tr('مسافة', 'Space')),
              ('.', tr('نقطة .', 'Dot .')),
              ('_', tr('سفلية _', 'Underscore _')),
            ],
            value: _sep,
            onChanged: (v) => setState(() => _sep = v),
          ),
          _sp(10),
          _toggle(
            tr('بدء كل كلمة بحرف كبير', 'Capitalize words'),
            _capitalize,
            (v) => setState(() => _capitalize = v),
          ),
          _sp(8),
          _toggle(
            tr('إضافة رقم', 'Add a number'),
            _number,
            (v) => setState(() => _number = v),
          ),
          _sp(8),
          _toggle(
            tr('إضافة رمز', 'Add a symbol'),
            _symbol,
            (v) => setState(() => _symbol = v),
          ),
          _sp(16),
          PrimaryButton(
            label: tr('توليد عبارات', 'Generate passphrases'),
            icon: Icons.refresh,
            onTap: _gen,
          ),
          _sp(16),
          _stat(
            tr('إنتروبيا الكلمات', 'Word entropy'),
            '${fmtNum(entropy)} ${tr('بت', 'bits')}',
          ),
          _sp(12),
          OutputBox(text: _out.join('\n'), maxLines: 10),
          _sp(10),
          _copyShare(context, _out.join('\n')),
          _sp(22),
          _title(tr('محلّل قوة كلمة المرور', 'Password strength analyzer')),
          _field(
            _check,
            tr(
              'اكتب كلمة مرور للفحص (لا تغادر الجهاز)',
              'Type a password to check (never leaves the device)',
            ),
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
          if (_check.text.isNotEmpty) ...[
            _sp(12),
            LinearProgressIndicator(
              value: (strength.score + 1) / 5,
              minHeight: 10,
              borderRadius: BorderRadius.circular(6),
              color: [
                Colors.red,
                Colors.orange,
                Colors.amber,
                Colors.lightGreen,
                Colors.green,
              ][strength.score],
            ),
            _sp(8),
            Text(
              '${labels[strength.score]} • ${fmtNum(strength.entropy)} ${tr('بت إنتروبيا تقريبية', 'bits approx. entropy')}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            for (final issue in strength.issues)
              Text(
                '• ${_issueText(issue)}',
                style: const TextStyle(fontSize: 13),
              ),
          ],
        ],
      ),
    );
  }
}

class PinScreen extends StatefulWidget {
  final String title;
  const PinScreen({super.key, required this.title});
  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  double _length = 6;
  double _count = 10;
  bool _avoidWeak = true;
  List<String> _out = [];

  void _gen() {
    setState(() {
      _out = [
        for (var i = 0; i < _count.round(); i++)
          GenTools.pin(_length.round(), avoidWeak: _avoidWeak),
      ];
    });
  }

  @override
  void initState() {
    super.initState();
    _gen();
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          LabeledSlider(
            label: tr('طول PIN', 'PIN length'),
            value: _length,
            min: 4,
            max: 12,
            divisions: 8,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _length = v),
          ),
          LabeledSlider(
            label: tr('العدد', 'Count'),
            value: _count,
            min: 1,
            max: 100,
            divisions: 99,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _count = v),
          ),
          _toggle(
            tr(
              'تجنّب الضعيفة (1111، 1234، 1212)',
              'Avoid weak PINs (1111, 1234, 1212)',
            ),
            _avoidWeak,
            (v) => setState(() => _avoidWeak = v),
          ),
          _sp(16),
          PrimaryButton(
            label: tr('توليد', 'Generate'),
            icon: Icons.refresh,
            onTap: _gen,
          ),
          _sp(16),
          OutputBox(text: _out.join('\n'), maxLines: 24),
          _sp(10),
          _copyShare(context, _out.join('\n'), fileName: 'pins.txt'),
        ],
      ),
    );
  }
}

// ================= screens: files =================
class ArchiveScreen extends StatefulWidget {
  final String title;
  final bool extractor;
  final PickedInput? input;
  const ArchiveScreen({
    super.key,
    required this.title,
    this.extractor = false,
    this.input,
  });
  @override
  State<ArchiveScreen> createState() => _ArchiveScreenState();
}

class _ArchiveScreenState extends State<ArchiveScreen> {
  PickedInput? _file;
  List<ArchiveFile> _entries = [];
  String? _error;
  final _search = TextEditingController();
  final Set<String> _selected = {};
  String _preview = '';

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _load(widget.input!);
  }

  void _load(PickedInput f) {
    _file = f;
    _error = null;
    _selected.clear();
    _preview = '';
    try {
      _entries = ZipDecoder().decodeBytes(f.bytes).files;
    } catch (e) {
      _entries = [];
      _error = tr('ليس ملف ZIP صالحًا: $e', 'Not a valid ZIP file: $e');
    }
  }

  String _entryBase(String name) => name.split('/').last;

  Future<void> _extract(List<ArchiveFile> files) async {
    for (final f in files.where((e) => e.isFile)) {
      if (!mounted) return;
      await saveBytes(context, f.content, _entryBase(f.name));
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    final shown = _entries
        .where((e) => q.isEmpty || e.name.toLowerCase().contains(q))
        .toList();
    final totalSize = _entries.fold(0, (a, e) => a + e.size);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملف ZIP', 'Pick a ZIP file'),
            fileName: _file == null
                ? null
                : '${_file!.name} • ${fmtBytes(_file!.bytes.length)}',
            onPick: () async {
              final f = await pickOne(
                extensions: ['zip', 'jar', 'apk', 'epub', 'docx', 'xlsx'],
              );
              if (f != null) setState(() => _load(f));
            },
          ),
          if (_error != null) ...[
            _sp(12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          if (_entries.isNotEmpty) ...[
            _sp(14),
            Row(
              children: [
                Expanded(
                  child: _stat(
                    tr('العناصر', 'Entries'),
                    '${_entries.where((e) => e.isFile).length}',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _stat(
                    tr('الحجم بعد الفك', 'Uncompressed'),
                    fmtBytes(totalSize),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _stat(
                    tr('نسبة الضغط', 'Compression'),
                    totalSize == 0
                        ? '—'
                        : '${fmtNum((1 - _file!.bytes.length / totalSize) * 100)}%',
                  ),
                ),
              ],
            ),
            _sp(12),
            _field(
              _search,
              tr('بحث داخل الأرشيف', 'Search inside archive'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(12),
            if (widget.extractor)
              _actions([
                PrimaryButton(
                  label: tr(
                    'استخراج المحدد (${_selected.length})',
                    'Extract selected (${_selected.length})',
                  ),
                  icon: Icons.unarchive,
                  onTap: _selected.isEmpty
                      ? null
                      : () => _extract(
                          _entries
                              .where((e) => _selected.contains(e.name))
                              .toList(),
                        ),
                ),
                GhostButton(
                  label: tr('استخراج الكل', 'Extract all'),
                  icon: Icons.folder_zip,
                  onTap: () => _extract(_entries),
                ),
                GhostButton(
                  label: tr('تحديد الكل', 'Select all'),
                  onTap: () => setState(
                    () => _selected.addAll(
                      shown.where((e) => e.isFile).map((e) => e.name),
                    ),
                  ),
                ),
              ]),
            _sp(12),
            for (final e in shown.take(300)) ...[
              Glass(
                radius: 12,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    if (widget.extractor && e.isFile)
                      Checkbox(
                        value: _selected.contains(e.name),
                        onChanged: (v) => setState(() {
                          if (v == true) {
                            _selected.add(e.name);
                          } else {
                            _selected.remove(e.name);
                          }
                        }),
                      ),
                    Icon(
                      e.isFile ? Icons.insert_drive_file : Icons.folder,
                      size: 20,
                      color: kAccent,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            e.name,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 13,
                            ),
                          ),
                          if (e.isFile)
                            Text(
                              '${fmtBytes(e.size)} • ${DateTime.fromMillisecondsSinceEpoch(e.lastModTime * 1000).toIso8601String().split('T').first}',
                              style: const TextStyle(fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                    if (e.isFile) ...[
                      IconButton(
                        icon: const Icon(Icons.visibility, size: 19),
                        tooltip: tr('معاينة', 'Preview'),
                        onPressed: () {
                          final bytes = e.content;
                          setState(() {
                            _preview =
                                FileInspect.magicType(bytes) == 'Text file'
                                ? utf8.decode(
                                    bytes.take(4000).toList(),
                                    allowMalformed: true,
                                  )
                                : '${e.name}\n${FileInspect.magicType(bytes)} • ${fmtBytes(bytes.length)}\nSHA-256: ${FileInspect.sha256Hex(bytes)}\n\n${FileInspect.hexPreview(bytes, maxBytes: 256)}';
                          });
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.save_alt, size: 19),
                        tooltip: tr('استخراج', 'Extract'),
                        onPressed: () => _extract([e]),
                      ),
                    ],
                  ],
                ),
              ),
              _sp(6),
            ],
            if (shown.length > 300)
              Text(
                tr(
                  'يُعرض أول ٣٠٠ عنصر — ابحث للتصفية.',
                  'Showing first 300 entries — search to filter.',
                ),
                style: const TextStyle(fontSize: 12.5),
              ),
            if (_preview.isNotEmpty) ...[
              _sp(14),
              _title(tr('معاينة', 'Preview')),
              OutputBox(text: _preview, maxLines: 20),
            ],
          ],
        ],
      ),
    );
  }
}

class BatchRenameScreen extends StatefulWidget {
  final String title;
  const BatchRenameScreen({super.key, required this.title});
  @override
  State<BatchRenameScreen> createState() => _BatchRenameScreenState();
}

class _BatchRenameScreenState extends State<BatchRenameScreen> {
  List<PickedInput> _files = [];
  final _pattern = TextEditingController(text: '{name}-{n:03}');
  final _find = TextEditingController();
  final _replace = TextEditingController();
  bool _regex = false;
  String _case = 'keep';
  String? _error;

  List<String> get _newNames {
    try {
      _error = null;
      return FileLogic.dedupeNames([
        for (var i = 0; i < _files.length; i++)
          FileLogic.renameOne(
            _pattern.text,
            _files[i].name,
            i,
            find: _find.text,
            replace: _replace.text,
            regex: _regex,
            caseMode: _case,
          ),
      ]);
    } catch (e) {
      _error = '$e';
      return [for (final f in _files) f.name];
    }
  }

  @override
  Widget build(BuildContext context) {
    final names = _newNames;
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملفات', 'Pick files'),
            fileName: _files.isEmpty
                ? null
                : '${_files.length} ${tr('ملف', 'files')}',
            onPick: () async {
              final files = await pickInputs(multiple: true);
              if (files.isNotEmpty) setState(() => _files = files);
            },
          ),
          _sp(14),
          _field(
            _pattern,
            tr('النمط', 'Pattern'),
            hint: '{name}-{n:03}',
            onChanged: (_) => setState(() {}),
          ),
          _sp(6),
          Text(
            tr(
              'رموز: {name} الاسم، {ext} الامتداد، {n} الرقم، {n:03} رقم مبطّن، {date} التاريخ. الامتداد يُضاف تلقائيًا إن لم تستخدم {ext}.',
              'Tokens: {name}, {ext}, {n}, {n:03} padded number, {date}. Extension is kept automatically unless you use {ext}.',
            ),
            style: const TextStyle(fontSize: 12.5),
          ),
          _sp(12),
          Row(
            children: [
              Expanded(
                child: _field(
                  _find,
                  tr('ابحث في الاسم', 'Find in name'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _field(
                  _replace,
                  tr('استبدل بـ', 'Replace with'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          _sp(10),
          _toggle(
            tr('بحث Regex', 'Regex find'),
            _regex,
            (v) => setState(() => _regex = v),
          ),
          _sp(10),
          SegControl<String>(
            options: [
              ('keep', tr('كما هو', 'Keep')),
              ('lower', tr('صغير', 'lower')),
              ('upper', tr('كبير', 'UPPER')),
              ('snake', 'snake'),
              ('kebab', 'kebab'),
            ],
            value: _case,
            onChanged: (v) => setState(() => _case = v),
          ),
          if (_error != null) ...[
            _sp(10),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          _sp(16),
          if (_files.isNotEmpty) ...[
            _title(tr('معاينة', 'Preview')),
            OutputBox(
              text: [
                for (var i = 0; i < _files.length; i++)
                  '${_files[i].name}  →  ${names[i]}',
              ].join('\n'),
              maxLines: 20,
            ),
            _sp(14),
            _actions([
              PrimaryButton(
                label: tr(
                  'حفظ ZIP بالأسماء الجديدة',
                  'Save ZIP with new names',
                ),
                icon: Icons.folder_zip,
                onTap: () {
                  final zip = ZipTools.create({
                    for (var i = 0; i < _files.length; i++)
                      names[i]: _files[i].bytes,
                  });
                  saveBytes(
                    context,
                    zip,
                    'renamed.zip',
                    mimeType: 'application/zip',
                  );
                },
              ),
              GhostButton(
                label: tr('مشاركة ZIP', 'Share ZIP'),
                icon: Icons.share,
                onTap: () {
                  final zip = ZipTools.create({
                    for (var i = 0; i < _files.length; i++)
                      names[i]: _files[i].bytes,
                  });
                  shareBytes(zip, 'renamed.zip', mimeType: 'application/zip');
                },
              ),
            ]),
            _sp(8),
            Text(
              tr(
                'الملفات الأصلية لا تُمس؛ الناتج أرشيف ZIP بالأسماء الجديدة.',
                'Originals are untouched; output is a ZIP with the new names.',
              ),
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
        ],
      ),
    );
  }
}

class DuplicateScreen extends StatefulWidget {
  final String title;
  const DuplicateScreen({super.key, required this.title});
  @override
  State<DuplicateScreen> createState() => _DuplicateScreenState();
}

class _DuplicateScreenState extends State<DuplicateScreen> {
  List<PickedInput> _files = [];

  @override
  Widget build(BuildContext context) {
    final groups = FileLogic.duplicateGroups(_files);
    final byName = {for (final f in _files) f.name: f};
    var wasted = 0;
    for (final names in groups.values) {
      final size = byName[names.first]?.bytes.length ?? 0;
      wasted += size * (names.length - 1);
    }
    final report = [
      '${tr('ملفات مفحوصة', 'Files scanned')}: ${_files.length}',
      '${tr('مجموعات مكررة', 'Duplicate groups')}: ${groups.length}',
      '${tr('مساحة مهدرة', 'Wasted space')}: ${fmtBytes(wasted)}',
      '',
      for (final e in groups.entries) ...[
        'SHA-256 ${e.key.substring(0, 16)}…',
        for (final n in e.value)
          '  $n (${fmtBytes(byName[n]?.bytes.length ?? 0)})',
        '',
      ],
    ].join('\n');
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملفات للفحص', 'Pick files to scan'),
            fileName: _files.isEmpty
                ? null
                : '${_files.length} ${tr('ملف', 'files')} • ${fmtBytes(_files.fold(0, (a, f) => a + f.bytes.length))}',
            onPick: () async {
              final files = await pickInputs(multiple: true);
              if (files.isNotEmpty) setState(() => _files = files);
            },
          ),
          _sp(8),
          Text(
            tr(
              'التطابق يُحسب ببصمة SHA-256 للمحتوى، لا بالاسم أو الحجم.',
              'Duplicates are matched by SHA-256 of content, not name or size.',
            ),
            style: const TextStyle(fontSize: 12.5),
          ),
          if (_files.isNotEmpty) ...[
            _sp(16),
            Row(
              children: [
                Expanded(
                  child: _stat(
                    tr('مجموعات مكررة', 'Duplicate groups'),
                    '${groups.length}',
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _stat(
                    tr('مساحة مهدرة', 'Wasted space'),
                    fmtBytes(wasted),
                  ),
                ),
              ],
            ),
            _sp(14),
            OutputBox(text: report, maxLines: 24),
            _sp(12),
            _actions([
              PrimaryButton(
                label: tr(
                  'حفظ ZIP نظيف (نسخة واحدة)',
                  'Save cleaned ZIP (one copy each)',
                ),
                icon: Icons.cleaning_services,
                onTap: () {
                  final seen = <String>{};
                  final keep = <String, Uint8List>{};
                  final usedNames = <String>[];
                  for (final f in _files) {
                    if (seen.add(FileInspect.sha256Hex(f.bytes))) {
                      usedNames.add(f.name);
                    }
                  }
                  final uniqueNames = FileLogic.dedupeNames(usedNames);
                  var i = 0;
                  seen.clear();
                  for (final f in _files) {
                    if (seen.add(FileInspect.sha256Hex(f.bytes))) {
                      keep[uniqueNames[i++]] = f.bytes;
                    }
                  }
                  saveBytes(
                    context,
                    ZipTools.create(keep),
                    'deduplicated.zip',
                    mimeType: 'application/zip',
                  );
                },
              ),
              GhostButton(
                label: tr('نسخ التقرير', 'Copy report'),
                icon: Icons.copy,
                onTap: () => copyText(context, report),
              ),
            ]),
          ],
        ],
      ),
    );
  }
}

class CompareScreen extends StatefulWidget {
  final String title;
  final PickedInput? input;
  const CompareScreen({super.key, required this.title, this.input});
  @override
  State<CompareScreen> createState() => _CompareScreenState();
}

class _CompareScreenState extends State<CompareScreen> {
  PickedInput? _a;
  PickedInput? _b;

  @override
  void initState() {
    super.initState();
    _a = widget.input;
  }

  @override
  Widget build(BuildContext context) {
    Widget result = const SizedBox.shrink();
    if (_a != null && _b != null) {
      final c = FileLogic.compare(_a!.bytes, _b!.bytes);
      final bothText =
          FileInspect.magicType(_a!.bytes) == 'Text file' &&
          FileInspect.magicType(_b!.bytes) == 'Text file';
      final diff = bothText && !c.identical
          ? FileLogic.diffLines(
              utf8.decode(_a!.bytes, allowMalformed: true),
              utf8.decode(_b!.bytes, allowMalformed: true),
            ).join('\n')
          : '';
      result = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _stat(
            tr('النتيجة', 'Result'),
            c.identical
                ? tr('✓ متطابقان تمامًا', '✓ Byte-identical')
                : tr('✗ مختلفان', '✗ Different'),
          ),
          _sp(12),
          OutputBox(
            text: [
              '${_a!.name}: ${fmtBytes(c.sizeA)}  SHA-256 ${FileInspect.sha256Hex(_a!.bytes)}',
              '${_b!.name}: ${fmtBytes(c.sizeB)}  SHA-256 ${FileInspect.sha256Hex(_b!.bytes)}',
              '${tr('بايتات مختلفة', 'Differing bytes')}: ${c.diffBytes}',
              if (c.firstDiff != null)
                '${tr('أول اختلاف عند الإزاحة', 'First difference at offset')}: ${c.firstDiff} (0x${c.firstDiff!.toRadixString(16)})',
              '${tr('التشابه', 'Similarity')}: ${fmtNum(c.similarityPct)}%',
            ].join('\n'),
            maxLines: 10,
          ),
          if (diff.isNotEmpty) ...[
            _sp(14),
            _title(tr('فرق الأسطر', 'Line diff')),
            OutputBox(text: diff, maxLines: 30),
            _sp(10),
            _copyShare(context, diff, fileName: 'diff.txt'),
          ],
        ],
      );
    }
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('الملف الأول', 'First file'),
            fileName: _a == null
                ? null
                : '${_a!.name} • ${fmtBytes(_a!.bytes.length)}',
            onPick: () async {
              final f = await pickOne();
              if (f != null) setState(() => _a = f);
            },
          ),
          _sp(12),
          PickFileCard(
            label: tr('الملف الثاني', 'Second file'),
            fileName: _b == null
                ? null
                : '${_b!.name} • ${fmtBytes(_b!.bytes.length)}',
            onPick: () async {
              final f = await pickOne();
              if (f != null) setState(() => _b = f);
            },
          ),
          _sp(16),
          result,
        ],
      ),
    );
  }
}

/// Folder overview (counts by category) / file size analyzer (space).
class FolderScreen extends StatefulWidget {
  final String title;
  final bool sizeMode;
  const FolderScreen({super.key, required this.title, this.sizeMode = false});
  @override
  State<FolderScreen> createState() => _FolderScreenState();
}

class _FolderScreenState extends State<FolderScreen> {
  List<PickedInput> _files = [];

  @override
  Widget build(BuildContext context) {
    final total = _files.fold(0, (a, f) => a + f.bytes.length);
    final byCat = <String, (int, int)>{};
    final byExt = <String, (int, int)>{};
    for (final f in _files) {
      final cat = FileLogic.categoryOf(f.name);
      final c = byCat[cat] ?? (0, 0);
      byCat[cat] = (c.$1 + 1, c.$2 + f.bytes.length);
      final ext = f.ext.isEmpty ? '(none)' : f.ext;
      final e = byExt[ext] ?? (0, 0);
      byExt[ext] = (e.$1 + 1, e.$2 + f.bytes.length);
    }
    final sorted = [..._files]
      ..sort((a, b) => b.bytes.length.compareTo(a.bytes.length));
    final sizes = [for (final f in _files) f.bytes.length]..sort();
    final median = sizes.isEmpty
        ? 0
        : sizes.length.isOdd
        ? sizes[sizes.length ~/ 2]
        : (sizes[sizes.length ~/ 2 - 1] + sizes[sizes.length ~/ 2]) ~/ 2;
    final report = [
      '${tr('الملفات', 'Files')}: ${_files.length}',
      '${tr('الحجم الكلي', 'Total size')}: ${fmtBytes(total)}',
      '',
      for (final e in byCat.entries)
        '${e.key}: ${e.value.$1} ${tr('ملف', 'files')} • ${fmtBytes(e.value.$2)}',
      '',
      for (final f in sorted) '${fmtBytes(f.bytes.length)}\t${f.name}',
    ].join('\n');

    Widget barRow(String label, int count, int size) {
      final frac = widget.sizeMode
          ? (total == 0 ? 0.0 : size / total)
          : (_files.isEmpty ? 0.0 : count / _files.length);
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  '$count • ${fmtBytes(size)} • ${fmtNum(frac * 100)}%',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ],
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: frac.clamp(0, 1),
              minHeight: 8,
              borderRadius: BorderRadius.circular(5),
            ),
          ],
        ),
      );
    }

    final catEntries = byCat.entries.toList()
      ..sort(
        (a, b) => widget.sizeMode
            ? b.value.$2.compareTo(a.value.$2)
            : b.value.$1.compareTo(a.value.$1),
      );
    final extEntries = byExt.entries.toList()
      ..sort((a, b) => b.value.$2.compareTo(a.value.$2));

    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملفات المجلد', 'Pick the folder’s files'),
            fileName: _files.isEmpty
                ? null
                : '${_files.length} ${tr('ملف', 'files')} • ${fmtBytes(total)}',
            onPick: () async {
              final files = await pickInputs(multiple: true);
              if (files.isNotEmpty) setState(() => _files = files);
            },
          ),
          _sp(8),
          Text(
            tr(
              'اختر كل ملفات المجلد دفعة واحدة؛ التحليل يتم على الجهاز فقط.',
              'Select all files in the folder at once; analysis stays on-device.',
            ),
            style: const TextStyle(fontSize: 12.5),
          ),
          if (_files.isNotEmpty) ...[
            _sp(16),
            Row(
              children: [
                Expanded(
                  child: _stat(tr('الملفات', 'Files'), '${_files.length}'),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _stat(tr('الحجم الكلي', 'Total'), fmtBytes(total)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _stat(
                    widget.sizeMode
                        ? tr('الوسيط', 'Median size')
                        : tr('الأنواع', 'Types'),
                    widget.sizeMode ? fmtBytes(median) : '${byExt.length}',
                  ),
                ),
              ],
            ),
            _sp(18),
            _title(tr('حسب الفئة', 'By category')),
            for (final e in catEntries) barRow(e.key, e.value.$1, e.value.$2),
            _sp(10),
            _title(tr('حسب الامتداد', 'By extension')),
            for (final e in extEntries.take(20))
              barRow('.${e.key}', e.value.$1, e.value.$2),
            _sp(10),
            _title(tr('الأكبر حجمًا', 'Largest files')),
            OutputBox(
              text: [
                for (final f in sorted.take(30))
                  '${fmtBytes(f.bytes.length).padLeft(10)}  ${f.name}',
              ].join('\n'),
              maxLines: 30,
            ),
            _sp(12),
            _copyShare(context, report, fileName: 'folder-report.txt'),
          ],
        ],
      ),
    );
  }
}

class FileTypeScreen extends StatefulWidget {
  final String title;
  final PickedInput? input;
  const FileTypeScreen({super.key, required this.title, this.input});
  @override
  State<FileTypeScreen> createState() => _FileTypeScreenState();
}

class _FileTypeScreenState extends State<FileTypeScreen> {
  List<PickedInput> _files = [];

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _files = [widget.input!];
  }

  @override
  Widget build(BuildContext context) {
    final lines = <String>[];
    for (final f in _files) {
      final magic = FileInspect.magicType(f.bytes);
      final mime = mimeMap[f.ext];
      lines.addAll([
        f.name,
        '  ${tr('المحتوى الفعلي', 'Actual content')}: $magic',
        '  ${tr('الحجم', 'Size')}: ${fmtBytes(f.bytes.length)}',
        '  ${tr('الامتداد', 'Extension')}: .${f.ext.isEmpty ? '—' : f.ext}'
            '${mime == null ? '' : '  →  $mime'}',
        '  SHA-256: ${FileInspect.sha256Hex(f.bytes)}',
        '',
      ]);
    }
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملفات', 'Pick files'),
            fileName: _files.isEmpty
                ? null
                : '${_files.length} ${tr('ملف', 'files')}',
            onPick: () async {
              final files = await pickInputs(multiple: true);
              if (files.isNotEmpty) setState(() => _files = files);
            },
          ),
          _sp(8),
          Text(
            tr(
              'النوع يُكشف من بايتات التوقيع الأولى (magic bytes) لا من الامتداد.',
              'Type is detected from magic bytes, not from the extension.',
            ),
            style: const TextStyle(fontSize: 12.5),
          ),
          if (_files.isNotEmpty) ...[
            _sp(16),
            OutputBox(text: lines.join('\n'), maxLines: 30),
            _sp(10),
            _copyShare(context, lines.join('\n'), fileName: 'file-types.txt'),
          ],
        ],
      ),
    );
  }
}

Uint8List _encryptCompute(Map<String, Object?> args) => CryptoBox.encryptBytes(
  args['bytes'] as Uint8List,
  args['password'] as String,
  name: args['name'] as String,
);
({String name, Uint8List plain}) _decryptCompute(Map<String, Object?> args) =>
    CryptoBox.decryptBytes(
      args['bytes'] as Uint8List,
      args['password'] as String,
    );

class CryptFileScreen extends StatefulWidget {
  final String title;
  final bool encrypt;
  final PickedInput? input;
  const CryptFileScreen({
    super.key,
    required this.title,
    required this.encrypt,
    this.input,
  });
  @override
  State<CryptFileScreen> createState() => _CryptFileScreenState();
}

class _CryptFileScreenState extends State<CryptFileScreen> {
  PickedInput? _file;
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;
  String _done = '';

  @override
  void initState() {
    super.initState();
    _file = widget.input;
  }

  Future<void> _run(bool share) async {
    if (_file == null) return;
    if (_password.text.isEmpty) {
      setState(() => _error = tr('أدخل كلمة مرور', 'Enter a password'));
      return;
    }
    if (widget.encrypt && _password.text != _confirm.text) {
      setState(
        () =>
            _error = tr('كلمتا المرور غير متطابقتين', 'Passwords do not match'),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _done = '';
    });
    try {
      if (widget.encrypt) {
        final out = await compute(_encryptCompute, {
          'bytes': _file!.bytes,
          'password': _password.text,
          'name': _file!.name,
        });
        final name = '${_file!.name}.enc';
        if (!mounted) return;
        if (share) {
          await shareBytes(out, name);
        } else {
          await saveBytes(context, out, name);
        }
        _done = tr(
          'تم التشفير: $name (${fmtBytes(out.length)})',
          'Encrypted: $name (${fmtBytes(out.length)})',
        );
      } else {
        final result = await compute(_decryptCompute, {
          'bytes': _file!.bytes,
          'password': _password.text,
        });
        final name = result.name.isNotEmpty
            ? result.name
            : _file!.name.replaceAll(RegExp(r'\.enc$'), '');
        if (!mounted) return;
        if (share) {
          await shareBytes(result.plain, name);
        } else {
          await saveBytes(context, result.plain, name);
        }
        _done = tr(
          'تم فك التشفير: $name (${fmtBytes(result.plain.length)})',
          'Decrypted: $name (${fmtBytes(result.plain.length)})',
        );
      }
    } catch (e) {
      _error = '$e'.replaceAll('FormatException: ', '');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strength = GenTools.strength(_password.text);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: widget.encrypt
                ? tr('اختيار ملف للتشفير', 'Pick a file to encrypt')
                : tr('اختيار ملف .enc', 'Pick a .enc file'),
            fileName: _file == null
                ? null
                : '${_file!.name} • ${fmtBytes(_file!.bytes.length)}',
            onPick: () async {
              final f = await pickOne();
              if (f != null) setState(() => _file = f);
            },
          ),
          _sp(14),
          _field(
            _password,
            tr('كلمة المرور', 'Password'),
            obscure: true,
            onChanged: (_) => setState(() {}),
          ),
          if (widget.encrypt) ...[
            _sp(10),
            _field(
              _confirm,
              tr('تأكيد كلمة المرور', 'Confirm password'),
              obscure: true,
            ),
            if (_password.text.isNotEmpty) ...[
              _sp(10),
              LinearProgressIndicator(
                value: (strength.score + 1) / 5,
                minHeight: 8,
                borderRadius: BorderRadius.circular(5),
                color: [
                  Colors.red,
                  Colors.orange,
                  Colors.amber,
                  Colors.lightGreen,
                  Colors.green,
                ][strength.score],
              ),
            ],
          ],
          _sp(16),
          _actions([
            PrimaryButton(
              label: _busy
                  ? tr('جارٍ العمل…', 'Working…')
                  : widget.encrypt
                  ? tr('تشفير وحفظ', 'Encrypt & save')
                  : tr('فك التشفير وحفظ', 'Decrypt & save'),
              icon: widget.encrypt ? Icons.lock : Icons.lock_open,
              onTap: _busy || _file == null ? null : () => _run(false),
            ),
            GhostButton(
              label: tr('مشاركة الناتج', 'Share result'),
              icon: Icons.share,
              onTap: _busy || _file == null ? null : () => _run(true),
            ),
          ]),
          if (_error != null) ...[
            _sp(12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          if (_done.isNotEmpty) ...[_sp(12), _stat(tr('تم', 'Done'), _done)],
          _sp(16),
          Text(
            tr(
              'AES-256-GCM مع مفتاح مشتق بـ PBKDF2-HMAC-SHA256 ‏(${CryptoBox.defaultIterations} تكرار). بدون كلمة المرور لا يمكن الاسترجاع.',
              'AES-256-GCM with a PBKDF2-HMAC-SHA256 derived key (${CryptoBox.defaultIterations} iterations). Without the password there is no recovery.',
            ),
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class CryptTextScreen extends StatefulWidget {
  final String title;
  final bool encrypt;
  const CryptTextScreen({
    super.key,
    required this.title,
    required this.encrypt,
  });
  @override
  State<CryptTextScreen> createState() => _CryptTextScreenState();
}

class _CryptTextScreenState extends State<CryptTextScreen> {
  final _text = TextEditingController();
  final _password = TextEditingController();
  String _out = '';
  String? _error;
  bool _busy = false;

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.encrypt) {
        final bytes = await compute(_encryptCompute, {
          'bytes': Uint8List.fromList(utf8.encode(_text.text)),
          'password': _password.text,
          'name': '',
        });
        _out = base64.encode(bytes);
      } else {
        final raw = base64.decode(_text.text.replaceAll(RegExp(r'\s'), ''));
        final result = await compute(_decryptCompute, {
          'bytes': raw,
          'password': _password.text,
        });
        _out = utf8.decode(result.plain);
      }
    } catch (e) {
      _error = '$e'.replaceAll('FormatException: ', '');
      _out = '';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          _field(
            _text,
            widget.encrypt
                ? tr('النص', 'Text')
                : tr('النص المشفّر Base64', 'Encrypted Base64 text'),
            maxLines: 6,
          ),
          _sp(10),
          _field(_password, tr('كلمة المرور', 'Password'), obscure: true),
          _sp(16),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ العمل…', 'Working…')
                : widget.encrypt
                ? tr('تشفير', 'Encrypt')
                : tr('فك التشفير', 'Decrypt'),
            icon: widget.encrypt ? Icons.lock : Icons.lock_open,
            onTap: _busy ? null : _run,
          ),
          _sp(16),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: Colors.red)),
          OutputBox(text: _out, maxLines: 10),
          _sp(10),
          _copyShare(context, _out),
          _sp(10),
          Text(
            tr(
              'نفس صيغة تشفير الملفات: AES-256-GCM + PBKDF2، والناتج Base64 جاهز للإرسال.',
              'Same format as file encryption: AES-256-GCM + PBKDF2, output as sendable Base64.',
            ),
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class ExifScreen extends StatefulWidget {
  final String title;
  final bool remover;
  final PickedInput? input;
  const ExifScreen({
    super.key,
    required this.title,
    this.remover = false,
    this.input,
  });
  @override
  State<ExifScreen> createState() => _ExifScreenState();
}

class _ExifScreenState extends State<ExifScreen> {
  PickedInput? _file;
  List<String> _tags = [];
  String? _error;
  bool _asPng = false;
  double _quality = 92;
  bool _busy = false;
  String _done = '';

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _load(widget.input!);
  }

  void _load(PickedInput f) {
    _file = f;
    _error = null;
    _done = '';
    try {
      _tags = ExifTools.readTags(f.bytes);
    } catch (e) {
      _tags = [];
      _error = '$e'.replaceAll('FormatException: ', '');
    }
  }

  Future<void> _strip(bool share) async {
    if (_file == null) return;
    setState(() => _busy = true);
    try {
      final result = await compute(
        (Map<String, Object?> args) => ExifTools.strip(
          args['bytes'] as Uint8List,
          quality: args['quality'] as int,
          asPng: args['asPng'] as bool,
        ),
        {'bytes': _file!.bytes, 'quality': _quality.round(), 'asPng': _asPng},
      );
      final name = '${baseName(_file!.name)}-clean.${result.ext}';
      if (!mounted) return;
      if (share) {
        await shareBytes(
          result.bytes,
          name,
          mimeType: result.ext == 'png' ? 'image/png' : 'image/jpeg',
        );
      } else {
        await saveBytes(
          context,
          result.bytes,
          name,
          mimeType: result.ext == 'png' ? 'image/png' : 'image/jpeg',
        );
      }
      _done = tr(
        'أُزيلت ${result.tagsRemoved} وسوم • ${fmtBytes(_file!.bytes.length)} ← ${fmtBytes(result.bytes.length)}',
        'Removed ${result.tagsRemoved} tags • ${fmtBytes(_file!.bytes.length)} → ${fmtBytes(result.bytes.length)}',
      );
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gps = _tags.where((t) => t.contains('GPS')).toList();
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار صورة', 'Pick a photo'),
            fileName: _file == null
                ? null
                : '${_file!.name} • ${fmtBytes(_file!.bytes.length)}',
            onPick: () async {
              final f = await pickOne(
                extensions: ['jpg', 'jpeg', 'png', 'webp', 'tif', 'tiff'],
              );
              if (f != null) setState(() => _load(f));
            },
          ),
          if (_error != null) ...[
            _sp(12),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
          if (_file != null && _error == null) ...[
            _sp(16),
            if (gps.isNotEmpty)
              Glass(
                radius: 14,
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.location_on, color: Colors.orange),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        tr(
                          'تحذير: الصورة تحتوي بيانات موقع GPS.',
                          'Warning: this photo contains GPS location data.',
                        ),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            if (gps.isNotEmpty) _sp(12),
            OutputBox(text: _tags.join('\n'), maxLines: 30),
            _sp(10),
            _copyShare(context, _tags.join('\n'), fileName: 'exif.txt'),
          ],
          if (widget.remover && _file != null) ...[
            _sp(18),
            _title(tr('إزالة البيانات', 'Remove metadata')),
            SegControl<bool>(
              options: [
                (false, tr('JPEG (أصغر)', 'JPEG (smaller)')),
                (true, tr('PNG (بدون فقد)', 'PNG (lossless)')),
              ],
              value: _asPng,
              onChanged: (v) => setState(() => _asPng = v),
            ),
            if (!_asPng)
              LabeledSlider(
                label: tr('جودة JPEG', 'JPEG quality'),
                value: _quality,
                min: 50,
                max: 100,
                divisions: 50,
                format: (v) => '${v.round()}',
                onChanged: (v) => setState(() => _quality = v),
              ),
            _sp(12),
            _actions([
              PrimaryButton(
                label: _busy
                    ? tr('جارٍ العمل…', 'Working…')
                    : tr('إزالة وحفظ', 'Strip & save'),
                icon: Icons.cleaning_services,
                onTap: _busy ? null : () => _strip(false),
              ),
              GhostButton(
                label: tr('مشاركة النظيفة', 'Share cleaned'),
                icon: Icons.share,
                onTap: _busy ? null : () => _strip(true),
              ),
            ]),
            if (_done.isNotEmpty) ...[_sp(12), _stat(tr('تم', 'Done'), _done)],
            _sp(10),
            Text(
              tr(
                'تُعاد كتابة الصورة بدون EXIF مع تثبيت اتجاهها، فتختفي بيانات الموقع والكاميرا والوقت.',
                'The image is re-encoded without EXIF (orientation baked in), removing location, camera and time data.',
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }
}

class RedactorScreen extends StatefulWidget {
  final String title;
  const RedactorScreen({super.key, required this.title});
  @override
  State<RedactorScreen> createState() => _RedactorScreenState();
}

class _RedactorScreenState extends State<RedactorScreen> {
  final _text = TextEditingController();
  final _terms = TextEditingController();
  bool _emails = true, _phones = true, _cards = true;
  bool _urls = false, _ips = false;
  String _style = 'block';

  @override
  Widget build(BuildContext context) {
    final result = Redactor.redact(
      _text.text,
      emails: _emails,
      phones: _phones,
      cards: _cards,
      urls: _urls,
      ips: _ips,
      customTerms: _terms.text.split(','),
      style: _style,
    );
    final total = result.counts.values.fold(0, (a, b) => a + b);
    return ToolScaffold(
      title: widget.title,
      child: ToolBody(
        children: [
          _field(
            _text,
            tr('النص', 'Text'),
            maxLines: 7,
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          _toggle(
            tr('بريد إلكتروني', 'Emails'),
            _emails,
            (v) => setState(() => _emails = v),
          ),
          _sp(8),
          _toggle(
            tr('أرقام هواتف', 'Phone numbers'),
            _phones,
            (v) => setState(() => _phones = v),
          ),
          _sp(8),
          _toggle(
            tr('بطاقات دفع (تحقق Luhn)', 'Payment cards (Luhn-checked)'),
            _cards,
            (v) => setState(() => _cards = v),
          ),
          _sp(8),
          _toggle(tr('روابط', 'URLs'), _urls, (v) => setState(() => _urls = v)),
          _sp(8),
          _toggle(
            tr('عناوين IP', 'IP addresses'),
            _ips,
            (v) => setState(() => _ips = v),
          ),
          _sp(12),
          _field(
            _terms,
            tr(
              'أسماء/كلمات إضافية (بفواصل)',
              'Extra names/words (comma-separated)',
            ),
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          SegControl<String>(
            options: [
              ('block', tr('تسويد █', 'Black out █')),
              ('label', tr('وسم [EMAIL]', 'Label [EMAIL]')),
              ('stars', tr('نجوم *', 'Stars *')),
            ],
            value: _style,
            onChanged: (v) => setState(() => _style = v),
          ),
          _sp(16),
          _stat(
            tr('عناصر حُجبت', 'Items redacted'),
            '$total${result.counts.isEmpty ? '' : '  (${result.counts.entries.map((e) => '${e.key}: ${e.value}').join(', ')})'}',
          ),
          _sp(12),
          OutputBox(text: result.text, maxLines: 14),
          _sp(10),
          _copyShare(context, result.text, fileName: 'redacted.txt'),
        ],
      ),
    );
  }
}
