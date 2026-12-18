import 'dart:convert';
import 'dart:math' as math;

// Matches core.dart/main.dart, which use material.dart for shared widgets.
// ignore: deprecated_member_use
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:qr/qr.dart';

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
  ValueChanged<String>? onChanged,
}) => TextField(
  controller: c,
  keyboardType: keyboard,
  maxLines: maxLines,
  onChanged: onChanged,
  decoration: fieldDeco(label, hint: hint),
);

Widget _actions(List<Widget> children) =>
    Wrap(spacing: 10, runSpacing: 10, children: children);

String _fmtNum(double v) {
  if (!v.isFinite) return '—';
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  var s = v.abs() >= 1000 || v.abs() < 0.001 && v != 0
      ? v.toStringAsPrecision(8)
      : v.toStringAsFixed(4);
  if (s.contains('.') && !s.contains('e')) {
    s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return s;
}

double _num(String s) => double.tryParse(s.trim().replaceAll(',', '.')) ?? 0;

Widget _statCard(String label, String value) => Glass(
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

Widget _toggleRow(String label, bool value, ValueChanged<bool> onChanged) =>
    Glass(
      radius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 15))),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );

// ================= 1. Password =================
class PasswordScreen extends StatefulWidget {
  const PasswordScreen({super.key});
  @override
  State<PasswordScreen> createState() => _PasswordScreenState();
}

class _PasswordScreenState extends State<PasswordScreen> {
  double _length = 16;
  bool _lower = true, _upper = true, _digits = true, _symbols = true;
  bool _avoid = false;
  String _password = '';
  final List<String> _history = [];

  int get _poolSize {
    var n = 0;
    if (_lower) n += 25 + (_avoid ? 0 : 1);
    if (_upper) n += 24 + (_avoid ? 0 : 2);
    if (_digits) n += 8 + (_avoid ? 0 : 2);
    if (_symbols) n += 23;
    return n == 0 ? 25 : n;
  }

  double get _entropy =>
      _password.isEmpty ? 0 : PasswordGen.entropyBits(_password, _poolSize);

  void _generate() {
    final pwText = PasswordGen.generate(
      length: _length.round(),
      lower: _lower,
      upper: _upper,
      digits: _digits,
      symbols: _symbols,
      avoidAmbiguous: _avoid,
    );
    setState(() {
      _password = pwText;
      _history.remove(pwText);
      _history.insert(0, pwText);
      if (_history.length > 20) _history.removeLast();
    });
  }

  void _setToggle(String which, bool v) {
    final count = [_lower, _upper, _digits, _symbols].where((e) => e).length;
    if (!v && count <= 1) {
      snack(
        context,
        tr('اختر نوع أحرف واحد على الأقل', 'Keep at least one character type'),
      );
      return;
    }
    setState(() {
      switch (which) {
        case 'lower':
          _lower = v;
        case 'upper':
          _upper = v;
        case 'digits':
          _digits = v;
        case 'symbols':
          _symbols = v;
        case 'avoid':
          _avoid = v;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _password = PasswordGen.generate(length: 16);
    _history.add(_password);
  }

  @override
  Widget build(BuildContext context) {
    final e = _entropy;
    final (label, color) = e < 40
        ? (tr('ضعيفة', 'Weak'), Colors.red)
        : e < 70
        ? (tr('متوسطة', 'Fair'), Colors.orange)
        : e < 100
        ? (tr('قوية', 'Strong'), kAccent2)
        : (tr('ممتازة', 'Excellent'), kAccent);
    return ToolScaffold(
      title: tr('مولّد كلمات المرور', 'Password Generator'),
      child: ToolBody(
        children: [
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText(
                  _password,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                _sp(12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: (e / 128).clamp(0.0, 1.0),
                    minHeight: 10,
                    color: color,
                    backgroundColor: color.withValues(alpha: 0.18),
                  ),
                ),
                _sp(8),
                Text(
                  '${tr('القوة', 'Strength')}: $label · '
                  '${e.toStringAsFixed(0)} ${tr('بت إنتروبيا', 'bits of entropy')}',
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
          _sp(),
          LabeledSlider(
            label: tr('الطول', 'Length'),
            value: _length,
            min: 4,
            max: 64,
            divisions: 60,
            format: (v) => v.round().toString(),
            onChanged: (v) => setState(() => _length = v),
          ),
          _toggleRow(
            tr('أحرف صغيرة (a-z)', 'Lowercase (a-z)'),
            _lower,
            (v) => _setToggle('lower', v),
          ),
          _sp(8),
          _toggleRow(
            tr('أحرف كبيرة (A-Z)', 'Uppercase (A-Z)'),
            _upper,
            (v) => _setToggle('upper', v),
          ),
          _sp(8),
          _toggleRow(
            tr('أرقام (0-9)', 'Digits (0-9)'),
            _digits,
            (v) => _setToggle('digits', v),
          ),
          _sp(8),
          _toggleRow(
            tr('رموز (!@#…)', 'Symbols (!@#…)'),
            _symbols,
            (v) => _setToggle('symbols', v),
          ),
          _sp(8),
          _toggleRow(
            tr(
              'تجنّب الأحرف الملتبسة (l, I, O, 0, 1)',
              'Avoid ambiguous (l, I, O, 0, 1)',
            ),
            _avoid,
            (v) => _setToggle('avoid', v),
          ),
          _sp(),
          PrimaryButton(
            label: tr('توليد كلمة مرور', 'Generate password'),
            icon: Icons.refresh,
            onTap: _generate,
          ),
          _sp(10),
          _actions([
            GhostButton(
              label: tr('نسخ', 'Copy'),
              icon: Icons.copy,
              onTap: () => copyText(context, _password),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: () => shareText(_password),
            ),
          ]),
          if (_history.length > 1) ...[
            _sp(20),
            _title(tr('السجل (هذه الجلسة فقط)', 'History (this session only)')),
            for (final h in _history.skip(1))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: PressScale(
                  onTap: () => copyText(context, h),
                  child: Glass(
                    radius: 14,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            h,
                            style: const TextStyle(fontFamily: 'monospace'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const Icon(Icons.copy, size: 17),
                      ],
                    ),
                  ),
                ),
              ),
            GhostButton(
              label: tr('مسح السجل', 'Clear history'),
              icon: Icons.delete_outline,
              onTap: () => setState(() {
                _history
                  ..clear()
                  ..add(_password);
              }),
            ),
          ],
        ],
      ),
    );
  }
}

// ================= 2. Invoice / Receipt =================
class _InvoiceItem {
  final desc = TextEditingController();
  final qty = TextEditingController(text: '1');
  final price = TextEditingController(text: '0');
  void dispose() {
    desc.dispose();
    qty.dispose();
    price.dispose();
  }

  double get total => _num(qty.text) * _num(price.text);
}

class InvoiceScreen extends StatefulWidget {
  final bool receipt;
  const InvoiceScreen({super.key, this.receipt = false});
  @override
  State<InvoiceScreen> createState() => _InvoiceScreenState();
}

class _InvoiceScreenState extends State<InvoiceScreen> {
  final _business = TextEditingController();
  final _client = TextEditingController();
  final _number = TextEditingController(text: '001');
  final _date = TextEditingController();
  final _currency = TextEditingController(text: r'$');
  final _tax = TextEditingController(text: '0');
  final _discount = TextEditingController(text: '0');
  final List<_InvoiceItem> _items = [_InvoiceItem()];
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
      _client,
      _number,
      _date,
      _currency,
      _tax,
      _discount,
    ]) {
      c.dispose();
    }
    for (final i in _items) {
      i.dispose();
    }
    super.dispose();
  }

  double get _subtotal => _items.fold(0.0, (a, i) => a + i.total);
  double get _discountAmt => _subtotal * _num(_discount.text) / 100;
  double get _taxAmt => (_subtotal - _discountAmt) * _num(_tax.text) / 100;
  double get _total => _subtotal - _discountAmt + _taxAmt;
  String _money(double v) => '${_currency.text.trim()}${v.toStringAsFixed(2)}';

  Future<Uint8List> _buildPdf() async {
    pw.Font base, bold;
    try {
      final reg = await rootBundle.load('assets/fonts/PlexArabic-Regular.ttf');
      final bld = await rootBundle.load('assets/fonts/PlexArabic-Bold.ttf');
      base = pw.Font.ttf(reg);
      bold = pw.Font.ttf(bld);
    } catch (_) {
      base = pw.Font.helvetica();
      bold = pw.Font.helveticaBold();
    }
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(base: base, bold: bold),
    );
    final receipt = widget.receipt;
    final title = receipt ? tr('إيصال', 'Receipt') : tr('فاتورة', 'Invoice');
    final format = receipt
        ? PdfPageFormat(
            80 * PdfPageFormat.mm,
            (120 + _items.length * 16) * PdfPageFormat.mm,
            marginAll: 5 * PdfPageFormat.mm,
          )
        : PdfPageFormat.a4;
    pw.TextStyle st(double size, {bool b = false}) => pw.TextStyle(
      fontSize: size,
      fontWeight: b ? pw.FontWeight.bold : pw.FontWeight.normal,
    );
    pw.Widget row(
      String a,
      String b, {
      bool boldRow = false,
      double size = 11,
    }) => pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Expanded(
          child: pw.Text(a, style: st(size, b: boldRow)),
        ),
        pw.Text(b, style: st(size, b: boldRow)),
      ],
    );
    doc.addPage(
      pw.MultiPage(
        pageFormat: format,
        textDirection: AppState.isAr
            ? pw.TextDirection.rtl
            : pw.TextDirection.ltr,
        build: (ctx) => [
          if (receipt) ...[
            pw.Center(
              child: pw.Text(
                _business.text.trim().isEmpty ? title : _business.text.trim(),
                style: st(18, b: true),
                textAlign: pw.TextAlign.center,
              ),
            ),
            pw.Center(child: pw.Text(title, style: st(13, b: true))),
          ] else ...[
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
                pw.Text(title, style: st(22, b: true)),
              ],
            ),
          ],
          pw.SizedBox(height: 10),
          row(
            '${tr('رقم', 'No.')}: ${_number.text.trim()}',
            '${tr('التاريخ', 'Date')}: ${_date.text.trim()}',
            size: receipt ? 10 : 11,
          ),
          if (_client.text.trim().isNotEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4),
              child: pw.Text(
                '${tr('العميل', 'Client')}: ${_client.text.trim()}',
                style: st(receipt ? 10 : 11),
              ),
            ),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headerStyle: st(receipt ? 9.5 : 11, b: true),
            cellStyle: st(receipt ? 9.5 : 11),
            cellPadding: const pw.EdgeInsets.symmetric(
              horizontal: 5,
              vertical: 4,
            ),
            headers: [
              tr('الوصف', 'Description'),
              tr('الكمية', 'Qty'),
              tr('السعر', 'Price'),
              tr('الإجمالي', 'Total'),
            ],
            data: [
              for (final i in _items)
                [
                  i.desc.text.trim().isEmpty ? '—' : i.desc.text.trim(),
                  _fmtNum(_num(i.qty.text)),
                  _money(_num(i.price.text)),
                  _money(i.total),
                ],
            ],
          ),
          pw.SizedBox(height: 12),
          row(
            tr('المجموع الفرعي', 'Subtotal'),
            _money(_subtotal),
            size: receipt ? 10.5 : 12,
          ),
          if (_num(_discount.text) != 0)
            row(
              '${tr('الخصم', 'Discount')} (${_fmtNum(_num(_discount.text))}%)',
              '-${_money(_discountAmt)}',
              size: receipt ? 10.5 : 12,
            ),
          if (_num(_tax.text) != 0)
            row(
              '${tr('الضريبة', 'Tax')} (${_fmtNum(_num(_tax.text))}%)',
              _money(_taxAmt),
              size: receipt ? 10.5 : 12,
            ),
          pw.Divider(),
          row(
            tr('الإجمالي المستحق', 'Total due'),
            _money(_total),
            boldRow: true,
            size: receipt ? 13 : 15,
          ),
          pw.SizedBox(height: 16),
          pw.Center(
            child: pw.Text(
              tr('شكراً لتعاملكم معنا', 'Thank you for your business'),
              style: st(10),
              textAlign: pw.TextAlign.center,
            ),
          ),
        ],
      ),
    );
    return doc.save();
  }

  Future<void> _export({required bool share}) async {
    setState(() => _busy = true);
    try {
      final bytes = await _buildPdf();
      final name =
          '${widget.receipt ? 'receipt' : 'invoice'}-${_number.text.trim().isEmpty ? '001' : _number.text.trim()}.pdf';
      if (share) {
        await shareBytes(bytes, name, mimeType: 'application/pdf');
      } else if (mounted) {
        await saveBytes(context, bytes, name, mimeType: 'application/pdf');
      }
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر إنشاء PDF: $e', 'PDF generation failed: $e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    void refresh(String _) => setState(() {});
    return ToolScaffold(
      title: widget.receipt
          ? tr('مولّد الإيصالات', 'Receipt Generator')
          : tr('مولّد الفواتير', 'Invoice Generator'),
      child: ToolBody(
        children: [
          _field(_business, tr('اسم النشاط', 'Business name')),
          _sp(10),
          _field(_client, tr('اسم العميل', 'Client name')),
          _sp(10),
          Row(
            children: [
              Expanded(
                child: _field(_number, tr('رقم الفاتورة', 'Invoice number')),
              ),
              const SizedBox(width: 10),
              Expanded(child: _field(_date, tr('التاريخ', 'Date'))),
              const SizedBox(width: 10),
              SizedBox(
                width: 84,
                child: _field(
                  _currency,
                  tr('العملة', 'Currency'),
                  onChanged: refresh,
                ),
              ),
            ],
          ),
          _sp(18),
          _title(tr('البنود', 'Items')),
          for (var idx = 0; idx < _items.length; idx++) ...[
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _field(
                          _items[idx].desc,
                          '${tr('الوصف', 'Description')} ${idx + 1}',
                        ),
                      ),
                      IconButton(
                        tooltip: tr('حذف البند', 'Remove item'),
                        icon: const Icon(Icons.delete_outline),
                        onPressed: _items.length <= 1
                            ? null
                            : () => setState(() {
                                _items.removeAt(idx).dispose();
                              }),
                      ),
                    ],
                  ),
                  _sp(8),
                  Row(
                    children: [
                      Expanded(
                        child: _field(
                          _items[idx].qty,
                          tr('الكمية', 'Qty'),
                          keyboard: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: refresh,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _field(
                          _items[idx].price,
                          tr('السعر', 'Price'),
                          keyboard: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: refresh,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _money(_items[idx].total),
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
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
            onTap: () => setState(() => _items.add(_InvoiceItem())),
          ),
          _sp(14),
          Row(
            children: [
              Expanded(
                child: _field(
                  _discount,
                  tr('الخصم %', 'Discount %'),
                  keyboard: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: refresh,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _field(
                  _tax,
                  tr('الضريبة %', 'Tax %'),
                  keyboard: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  onChanged: refresh,
                ),
              ),
            ],
          ),
          _sp(14),
          Glass(
            radius: 16,
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                _totalRow(tr('المجموع الفرعي', 'Subtotal'), _money(_subtotal)),
                _totalRow(
                  '${tr('الخصم', 'Discount')} (${_fmtNum(_num(_discount.text))}%)',
                  '-${_money(_discountAmt)}',
                ),
                _totalRow(
                  '${tr('الضريبة', 'Tax')} (${_fmtNum(_num(_tax.text))}%)',
                  _money(_taxAmt),
                ),
                const Divider(),
                _totalRow(tr('الإجمالي', 'Total'), _money(_total), bold: true),
              ],
            ),
          ),
          _sp(),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ الإنشاء…', 'Generating…')
                : tr('حفظ PDF', 'Save PDF'),
            icon: Icons.picture_as_pdf,
            onTap: _busy ? null : () => _export(share: false),
          ),
          _sp(10),
          GhostButton(
            label: tr('مشاركة PDF', 'Share PDF'),
            icon: Icons.share,
            onTap: _busy ? null : () => _export(share: true),
          ),
        ],
      ),
    );
  }

  Widget _totalRow(String a, String b, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          a,
          style: TextStyle(
            fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
            fontSize: bold ? 17 : 15,
          ),
        ),
        Text(
          b,
          style: TextStyle(
            fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
            fontSize: bold ? 17 : 15,
          ),
        ),
      ],
    ),
  );
}

// ================= 3. CSV =================
class CsvScreen extends StatefulWidget {
  final PickedInput? input;
  const CsvScreen({super.key, this.input});
  @override
  State<CsvScreen> createState() => _CsvScreenState();
}

class _CsvScreenState extends State<CsvScreen> {
  final _paste = TextEditingController();
  final _search = TextEditingController();
  List<List<String>> _rows = [];
  String? _fileName;
  int? _sortCol;
  bool _sortAsc = true;
  int? _selectedCol;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _fileName = widget.input!.name;
      _load(utf8.decode(widget.input!.bytes, allowMalformed: true));
    }
  }

  @override
  void dispose() {
    _paste.dispose();
    _search.dispose();
    super.dispose();
  }

  void _load(String text) {
    setState(() {
      _rows = Csv.parse(text);
      _sortCol = null;
      _selectedCol = _rows.isEmpty ? null : 0;
    });
  }

  Future<void> _pick() async {
    final f = await pickOne(extensions: ['csv', 'tsv', 'txt']);
    if (f == null || !mounted) return;
    setState(() => _fileName = f.name);
    _load(utf8.decode(f.bytes, allowMalformed: true));
  }

  int get _colCount => _rows.fold(0, (a, r) => math.max(a, r.length));

  List<List<String>> get _visible {
    if (_rows.isEmpty) return const [];
    final q = _search.text.trim().toLowerCase();
    final body = _rows
        .skip(1)
        .where((r) => q.isEmpty || r.any((c) => c.toLowerCase().contains(q)))
        .toList();
    if (_sortCol != null) {
      body.sort((a, b) {
        final av = _sortCol! < a.length ? a[_sortCol!] : '';
        final bv = _sortCol! < b.length ? b[_sortCol!] : '';
        final an = double.tryParse(av), bn = double.tryParse(bv);
        final cmp = (an != null && bn != null)
            ? an.compareTo(bn)
            : av.toLowerCase().compareTo(bv.toLowerCase());
        return _sortAsc ? cmp : -cmp;
      });
    }
    return body;
  }

  void _tapHeader(int col) {
    setState(() {
      _selectedCol = col;
      if (_sortCol == col) {
        _sortAsc = !_sortAsc;
      } else {
        _sortCol = col;
        _sortAsc = true;
      }
    });
  }

  Uint8List get _exportBytes =>
      Uint8List.fromList(utf8.encode(Csv.encode(_rows)));

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final stats = (_selectedCol != null && _rows.length > 1)
        ? Csv.columnStats(_rows, _selectedCol!)
        : const <String, double>{};
    return ToolScaffold(
      title: tr('عارض ومحرّر CSV', 'CSV Viewer & Editor'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملف CSV', 'Pick a CSV file'),
            fileName: _fileName,
            onPick: _pick,
          ),
          _sp(10),
          _field(
            _paste,
            tr('أو الصق نص CSV', 'Or paste CSV text'),
            maxLines: 4,
          ),
          _sp(10),
          PrimaryButton(
            label: tr('تحليل النص الملصق', 'Parse pasted text'),
            icon: Icons.table_chart,
            onTap: () {
              if (_paste.text.trim().isEmpty) {
                snack(context, tr('الصق نصاً أولاً', 'Paste some text first'));
                return;
              }
              setState(() => _fileName = null);
              _load(_paste.text);
            },
          ),
          if (_rows.isNotEmpty) ...[
            _sp(16),
            Text(
              '${tr('الصفوف', 'Rows')}: ${_rows.length} · '
              '${tr('الأعمدة', 'Columns')}: $_colCount · '
              '${tr('المعروضة', 'Showing')}: ${math.min(visible.length, 100)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            _sp(10),
            _field(
              _search,
              tr('بحث في الصفوف', 'Search rows'),
              onChanged: (_) => setState(() {}),
            ),
            _sp(10),
            Text(
              tr(
                'اضغط عنوان العمود للفرز وتحديد العمود',
                'Tap a column header to sort & select it',
              ),
              style: const TextStyle(fontSize: 12.5),
            ),
            _sp(6),
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(8),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowHeight: 44,
                  dataRowMinHeight: 34,
                  dataRowMaxHeight: 44,
                  columns: [
                    for (var c = 0; c < _colCount; c++)
                      DataColumn(
                        label: InkWell(
                          onTap: () => _tapHeader(c),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                c < _rows.first.length &&
                                        _rows.first[c].isNotEmpty
                                    ? _rows.first[c]
                                    : '${tr('عمود', 'Col')} ${c + 1}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: _selectedCol == c ? kAccent : null,
                                ),
                              ),
                              if (_sortCol == c)
                                Icon(
                                  _sortAsc
                                      ? Icons.arrow_upward
                                      : Icons.arrow_downward,
                                  size: 15,
                                  color: kAccent,
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                  rows: [
                    for (final r in visible.take(100))
                      DataRow(
                        cells: [
                          for (var c = 0; c < _colCount; c++)
                            DataCell(Text(c < r.length ? r[c] : '')),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            if (_selectedCol != null) ...[
              _sp(14),
              _title(
                '${tr('إحصاءات العمود', 'Column stats')}: '
                '${_selectedCol! < _rows.first.length ? _rows.first[_selectedCol!] : _selectedCol! + 1}',
              ),
              if (stats.isEmpty)
                Text(
                  tr(
                    'لا قيم رقمية في هذا العمود',
                    'No numeric values in this column',
                  ),
                )
              else
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _statCard(tr('العدد', 'Count'), _fmtNum(stats['count']!)),
                    _statCard(tr('المجموع', 'Sum'), _fmtNum(stats['sum']!)),
                    _statCard(tr('المتوسط', 'Average'), _fmtNum(stats['avg']!)),
                    _statCard(tr('الأدنى', 'Min'), _fmtNum(stats['min']!)),
                    _statCard(tr('الأقصى', 'Max'), _fmtNum(stats['max']!)),
                    _statCard(
                      tr('الوسيط', 'Median'),
                      _fmtNum(stats['median']!),
                    ),
                  ],
                ),
              _sp(12),
              GhostButton(
                label: tr('حذف العمود المحدد', 'Delete selected column'),
                icon: Icons.delete_outline,
                onTap: _colCount <= 1
                    ? null
                    : () => setState(() {
                        for (final r in _rows) {
                          if (_selectedCol! < r.length) {
                            r.removeAt(_selectedCol!);
                          }
                        }
                        _selectedCol = 0;
                        _sortCol = null;
                      }),
              ),
            ],
            _sp(14),
            _actions([
              PrimaryButton(
                label: tr('حفظ CSV', 'Save CSV'),
                icon: Icons.save,
                onTap: () => saveBytes(
                  context,
                  _exportBytes,
                  _fileName == null
                      ? 'data.csv'
                      : '${baseName(_fileName!)}.csv',
                  mimeType: 'text/csv',
                ),
              ),
              GhostButton(
                label: tr('مشاركة', 'Share'),
                icon: Icons.share,
                onTap: () =>
                    shareBytes(_exportBytes, 'data.csv', mimeType: 'text/csv'),
              ),
              GhostButton(
                label: tr('نسخ', 'Copy'),
                icon: Icons.copy,
                onTap: () => copyText(context, Csv.encode(_rows)),
              ),
            ]),
          ],
        ],
      ),
    );
  }
}

// ================= 4. JSON =================
class JsonScreen extends StatefulWidget {
  final PickedInput? input;
  const JsonScreen({super.key, this.input});
  @override
  State<JsonScreen> createState() => _JsonScreenState();
}

class _JsonScreenState extends State<JsonScreen> {
  final _input = TextEditingController();
  String _output = '';
  String _status = '';
  bool _ok = false;
  int _indent = 2;
  String? _fileName;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _fileName = widget.input!.name;
      _input.text = utf8.decode(widget.input!.bytes, allowMalformed: true);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  String _errorText(Object e) {
    if (e is FormatException) {
      final off = e.offset;
      var pos = '';
      if (off != null) {
        final before = _input.text.substring(
          0,
          math.min(off, _input.text.length),
        );
        final line = '\n'.allMatches(before).length + 1;
        final col = off - before.lastIndexOf('\n');
        pos =
            ' (${tr('سطر', 'line')} $line, ${tr('عمود', 'col')} $col, '
            '${tr('موضع', 'offset')} $off)';
      }
      return '${tr('JSON غير صالح', 'Invalid JSON')}: ${e.message}$pos';
    }
    return '${tr('خطأ', 'Error')}: $e';
  }

  void _run(String mode) {
    final text = _input.text.trim();
    if (text.isEmpty) {
      setState(() {
        _status = tr('أدخل JSON أولاً', 'Enter JSON first');
        _ok = false;
      });
      return;
    }
    try {
      final out = switch (mode) {
        'format' => JsonTools.format(text, indent: _indent),
        'minify' => JsonTools.minify(text),
        _ => JsonTools.format(text, indent: _indent),
      };
      setState(() {
        _output = out;
        _ok = true;
        _status = mode == 'validate'
            ? tr('JSON صالح ✓', 'Valid JSON ✓')
            : tr('تم بنجاح ✓', 'Done ✓');
      });
    } catch (e) {
      setState(() {
        _ok = false;
        _status = _errorText(e);
      });
    }
  }

  Map<String, int>? get _stats {
    try {
      return JsonTools.stats(_input.text.trim());
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final stats = _input.text.trim().isEmpty ? null : _stats;
    return ToolScaffold(
      title: tr('أدوات JSON', 'JSON Tools'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار ملف JSON', 'Pick a JSON file'),
            fileName: _fileName,
            onPick: () async {
              final f = await pickOne(extensions: ['json', 'txt']);
              if (f == null || !mounted) return;
              setState(() {
                _fileName = f.name;
                _input.text = utf8.decode(f.bytes, allowMalformed: true);
                _output = '';
                _status = '';
              });
            },
          ),
          _sp(10),
          _field(
            _input,
            tr('نص JSON', 'JSON text'),
            maxLines: 8,
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          _title(tr('مسافة الإزاحة', 'Indent')),
          SegControl<int>(
            options: [
              (2, tr('مسافتان', '2 spaces')),
              (4, tr('٤ مسافات', '4 spaces')),
            ],
            value: _indent,
            onChanged: (v) => setState(() => _indent = v),
          ),
          _sp(12),
          _actions([
            PrimaryButton(
              label: tr('تنسيق', 'Format'),
              icon: Icons.format_align_left,
              onTap: () => _run('format'),
            ),
            GhostButton(
              label: tr('تصغير', 'Minify'),
              icon: Icons.compress,
              onTap: () => _run('minify'),
            ),
            GhostButton(
              label: tr('تحقق', 'Validate'),
              icon: Icons.verified,
              onTap: () => _run('validate'),
            ),
          ]),
          if (_status.isNotEmpty) ...[
            _sp(12),
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Icon(
                    _ok ? Icons.check_circle : Icons.error,
                    color: _ok ? kAccent2 : Colors.red,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: SelectableText(_status)),
                ],
              ),
            ),
          ],
          if (stats != null) ...[
            _sp(14),
            _title(tr('الإحصاءات', 'Statistics')),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _statCard(tr('كائنات', 'Objects'), '${stats['objects']}'),
                _statCard(tr('مصفوفات', 'Arrays'), '${stats['arrays']}'),
                _statCard(tr('نصوص', 'Strings'), '${stats['strings']}'),
                _statCard(tr('أرقام', 'Numbers'), '${stats['numbers']}'),
                _statCard(tr('منطقية', 'Booleans'), '${stats['booleans']}'),
                _statCard(tr('فارغة', 'Nulls'), '${stats['nulls']}'),
                _statCard(tr('أقصى عمق', 'Max depth'), '${stats['maxDepth']}'),
              ],
            ),
          ],
          _sp(14),
          _title(tr('الناتج', 'Output')),
          OutputBox(text: _output, maxLines: 16),
          _sp(12),
          _actions([
            GhostButton(
              label: tr('نسخ الناتج', 'Copy output'),
              icon: Icons.copy,
              onTap: _output.isEmpty ? null : () => copyText(context, _output),
            ),
            PrimaryButton(
              label: tr('حفظ الناتج', 'Save output'),
              icon: Icons.save,
              onTap: _output.isEmpty
                  ? null
                  : () => saveBytes(
                      context,
                      Uint8List.fromList(utf8.encode(_output)),
                      _fileName == null
                          ? 'output.json'
                          : '${baseName(_fileName!)}.json',
                      mimeType: 'application/json',
                    ),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: _output.isEmpty ? null : () => shareText(_output),
            ),
          ]),
        ],
      ),
    );
  }
}

// ================= 5. QR =================
class QrScreen extends StatefulWidget {
  const QrScreen({super.key});
  @override
  State<QrScreen> createState() => _QrScreenState();
}

class _QrScreenState extends State<QrScreen> {
  String _type = 'text';
  int _level = QrErrorCorrectLevel.M;
  final _main = TextEditingController(text: 'https://example.com');
  final _ssid = TextEditingController();
  final _wifiPass = TextEditingController();
  final _subject = TextEditingController();
  final _body = TextEditingController();
  String _wifiSec = 'WPA';
  Color _fg = Colors.black;
  Color _bg = Colors.white;
  final _boundaryKey = GlobalKey();

  static const _fgPresets = <(Color, String, String)>[
    (Colors.black, 'أسود', 'Black'),
    (Color(0xFF0A3D91), 'أزرق داكن', 'Dark blue'),
    (Color(0xFF14532D), 'أخضر داكن', 'Dark green'),
    (Color(0xFF7F1D1D), 'أحمر داكن', 'Dark red'),
    (Color(0xFF3B0764), 'بنفسجي داكن', 'Dark purple'),
  ];
  static const _bgPresets = <(Color, String, String)>[
    (Colors.white, 'أبيض', 'White'),
    (Color(0xFFFFF7D6), 'أصفر فاتح', 'Pale yellow'),
    (Color(0xFFE0F2FE), 'سماوي فاتح', 'Pale blue'),
    (Color(0xFFDCFCE7), 'أخضر فاتح', 'Pale green'),
  ];

  @override
  void dispose() {
    for (final c in [_main, _ssid, _wifiPass, _subject, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  String _escWifi(String s) =>
      s.replaceAllMapped(RegExp(r'([\\;,:"])'), (m) => '\\${m[1]}');

  String get _payload {
    final v = _main.text.trim();
    return switch (_type) {
      'url' => v.isEmpty || v.contains('://') ? v : 'https://$v',
      'wifi' =>
        _wifiSec == 'nopass'
            ? 'WIFI:T:nopass;S:${_escWifi(_ssid.text.trim())};;'
            : 'WIFI:T:$_wifiSec;S:${_escWifi(_ssid.text.trim())};'
                  'P:${_escWifi(_wifiPass.text)};;',
      'email' =>
        'mailto:$v'
            '${_subject.text.trim().isEmpty && _body.text.trim().isEmpty ? '' : '?subject=${Uri.encodeComponent(_subject.text.trim())}&body=${Uri.encodeComponent(_body.text.trim())}'}',
      'phone' => 'tel:$v',
      'sms' => 'SMSTO:$v:${_body.text.trim()}',
      _ => _main.text,
    };
  }

  QrImage? get _qrImage {
    final data = _payload;
    if (data.trim().isEmpty) return null;
    try {
      return QrImage(QrCode.fromData(data: data, errorCorrectLevel: _level));
    } catch (_) {
      return null;
    }
  }

  Future<void> _export({required bool share}) async {
    final png = await capturePng(_boundaryKey, pixelRatio: 4);
    if (png == null) {
      if (mounted) {
        snack(context, tr('تعذّر إنشاء الصورة', 'Could not render image'));
      }
      return;
    }
    if (share) {
      await shareBytes(png, 'qr-code.png', mimeType: 'image/png');
    } else if (mounted) {
      await saveBytes(context, png, 'qr-code.png', mimeType: 'image/png');
    }
  }

  Widget _swatches(
    List<(Color, String, String)> presets,
    Color current,
    ValueChanged<Color> onPick,
  ) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final p in presets)
          PressScale(
            onTap: () => onPick(p.$1),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: p.$1,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: current == p.$1 ? kAccent : Colors.grey,
                      width: current == p.$1 ? 3 : 1,
                    ),
                  ),
                  child: current == p.$1
                      ? Icon(
                          Icons.check,
                          size: 20,
                          color: p.$1.computeLuminance() > 0.5
                              ? Colors.black
                              : Colors.white,
                        )
                      : null,
                ),
                const SizedBox(height: 4),
                Text(tr(p.$2, p.$3), style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final qr = _qrImage;
    void refresh(String _) => setState(() {});
    return ToolScaffold(
      title: tr('مولّد رموز QR', 'QR Code Generator'),
      child: ToolBody(
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final t in const [
                ('text', 'نص', 'Text'),
                ('url', 'رابط', 'URL'),
                ('wifi', 'واي فاي', 'Wi-Fi'),
                ('email', 'بريد', 'Email'),
                ('phone', 'هاتف', 'Phone'),
                ('sms', 'رسالة SMS', 'SMS'),
              ])
                ChoiceChip(
                  label: Text(tr(t.$2, t.$3)),
                  selected: _type == t.$1,
                  onSelected: (_) => setState(() => _type = t.$1),
                ),
            ],
          ),
          _sp(14),
          if (_type == 'wifi') ...[
            _field(
              _ssid,
              tr('اسم الشبكة (SSID)', 'Network name (SSID)'),
              onChanged: refresh,
            ),
            _sp(10),
            _title(tr('نوع الحماية', 'Security')),
            SegControl<String>(
              options: [
                ('WPA', 'WPA'),
                ('WEP', 'WEP'),
                ('nopass', tr('مفتوحة', 'Open')),
              ],
              value: _wifiSec,
              onChanged: (v) => setState(() => _wifiSec = v),
            ),
            if (_wifiSec != 'nopass') ...[
              _sp(10),
              _field(
                _wifiPass,
                tr('كلمة مرور الشبكة', 'Wi-Fi password'),
                onChanged: refresh,
              ),
            ],
          ] else ...[
            _field(
              _main,
              switch (_type) {
                'url' => tr('الرابط', 'URL'),
                'email' => tr('البريد الإلكتروني', 'Email address'),
                'phone' => tr('رقم الهاتف', 'Phone number'),
                'sms' => tr('رقم الهاتف', 'Phone number'),
                _ => tr('النص', 'Text'),
              },
              keyboard: switch (_type) {
                'url' => TextInputType.url,
                'email' => TextInputType.emailAddress,
                'phone' || 'sms' => TextInputType.phone,
                _ => TextInputType.multiline,
              },
              maxLines: _type == 'text' ? 3 : 1,
              onChanged: refresh,
            ),
            if (_type == 'email') ...[
              _sp(10),
              _field(_subject, tr('الموضوع', 'Subject'), onChanged: refresh),
              _sp(10),
              _field(
                _body,
                tr('نص الرسالة', 'Message body'),
                maxLines: 3,
                onChanged: refresh,
              ),
            ],
            if (_type == 'sms') ...[
              _sp(10),
              _field(
                _body,
                tr('نص الرسالة', 'Message text'),
                maxLines: 3,
                onChanged: refresh,
              ),
            ],
          ],
          _sp(16),
          _title(tr('مستوى تصحيح الخطأ', 'Error correction level')),
          SegControl<int>(
            options: const [
              (QrErrorCorrectLevel.L, 'L'),
              (QrErrorCorrectLevel.M, 'M'),
              (QrErrorCorrectLevel.Q, 'Q'),
              (QrErrorCorrectLevel.H, 'H'),
            ],
            value: _level,
            onChanged: (v) => setState(() => _level = v),
          ),
          _sp(16),
          Center(
            child: qr == null
                ? Glass(
                    radius: 18,
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      _payload.trim().isEmpty
                          ? tr(
                              'أدخل محتوى لعرض رمز QR',
                              'Enter content to show a QR code',
                            )
                          : tr(
                              'المحتوى طويل جداً لرمز QR واحد',
                              'Content is too long for one QR code',
                            ),
                      textAlign: TextAlign.center,
                    ),
                  )
                : RepaintBoundary(
                    key: _boundaryKey,
                    child: Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: _bg,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: CustomPaint(
                        size: const Size(260, 260),
                        painter: _QrPainter(qr, _fg, _bg),
                      ),
                    ),
                  ),
          ),
          _sp(10),
          OutputBox(text: _payload, maxLines: 3),
          _sp(16),
          _title(tr('لون الرمز', 'Code colour')),
          _swatches(_fgPresets, _fg, (c) => setState(() => _fg = c)),
          _sp(14),
          _title(tr('لون الخلفية', 'Background colour')),
          _swatches(_bgPresets, _bg, (c) => setState(() => _bg = c)),
          _sp(18),
          _actions([
            PrimaryButton(
              label: tr('حفظ PNG', 'Save PNG'),
              icon: Icons.save,
              onTap: qr == null ? null : () => _export(share: false),
            ),
            GhostButton(
              label: tr('مشاركة PNG', 'Share PNG'),
              icon: Icons.share,
              onTap: qr == null ? null : () => _export(share: true),
            ),
            GhostButton(
              label: tr('نسخ المحتوى', 'Copy payload'),
              icon: Icons.copy,
              onTap: _payload.isEmpty
                  ? null
                  : () => copyText(context, _payload),
            ),
          ]),
        ],
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrImage image;
  final Color fg;
  final Color bg;
  const _QrPainter(this.image, this.fg, this.bg);

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cell = size.width / n;
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    final paint = Paint()..color = fg;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (image.isDark(r, c)) {
          // +0.5 overlap avoids hairline gaps between modules.
          canvas.drawRect(
            Rect.fromLTWH(c * cell, r * cell, cell + 0.5, cell + 0.5),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) =>
      old.image != image || old.fg != fg || old.bg != bg;
}

// ================= 6. File Inspector =================
class FileInspectorScreen extends StatefulWidget {
  final PickedInput? input;
  const FileInspectorScreen({super.key, this.input});
  @override
  State<FileInspectorScreen> createState() => _FileInspectorScreenState();
}

class _FileInspectorScreenState extends State<FileInspectorScreen> {
  PickedInput? _file;

  @override
  void initState() {
    super.initState();
    _file = widget.input;
  }

  Future<void> _pick() async {
    final f = await pickOne();
    if (f != null && mounted) setState(() => _file = f);
  }

  Widget _infoRow(String label, String value, {bool copyable = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 118,
              child: Text(
                label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Expanded(child: SelectableText(value)),
            if (copyable)
              IconButton(
                tooltip: tr('نسخ', 'Copy'),
                icon: const Icon(Icons.copy, size: 18),
                onPressed: () => copyText(context, value),
              ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final f = _file;
    String? textPreview;
    if (f != null && FileInspect.magicType(f.bytes) == 'Text file') {
      final decoded = utf8.decode(f.bytes, allowMalformed: true);
      textPreview = decoded.length > 2000
          ? decoded.substring(0, 2000)
          : decoded;
    }
    return ToolScaffold(
      title: tr('فاحص الملفات', 'File Inspector'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختيار أي ملف', 'Pick any file'),
            fileName: f?.name,
            onPick: _pick,
          ),
          if (f != null) ...[
            _sp(16),
            Glass(
              radius: 18,
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  _infoRow(tr('الاسم', 'Name'), f.name, copyable: true),
                  _infoRow(
                    tr('الحجم', 'Size'),
                    '${fmtBytes(f.bytes.length)} (${f.bytes.length} ${tr('بايت', 'bytes')})',
                  ),
                  _infoRow(
                    tr('الامتداد', 'Extension'),
                    f.ext.isEmpty ? tr('بدون امتداد', '(none)') : '.${f.ext}',
                  ),
                  _infoRow(
                    tr('النوع الفعلي', 'Detected type'),
                    FileInspect.magicType(f.bytes),
                  ),
                  _infoRow(
                    'SHA-256',
                    FileInspect.sha256Hex(f.bytes),
                    copyable: true,
                  ),
                  _infoRow('MD5', FileInspect.md5Hex(f.bytes), copyable: true),
                ],
              ),
            ),
            _sp(16),
            _title(
              tr(
                'معاينة سداسية عشرية (أول 256 بايت)',
                'Hex preview (first 256 bytes)',
              ),
            ),
            OutputBox(text: FileInspect.hexPreview(f.bytes), maxLines: 18),
            if (textPreview != null) ...[
              _sp(16),
              _title(
                tr(
                  'معاينة نصية (أول 2000 حرف)',
                  'Text preview (first 2000 chars)',
                ),
              ),
              OutputBox(text: textPreview, maxLines: 16),
            ],
            _sp(14),
            _actions([
              GhostButton(
                label: tr('نسخ SHA-256', 'Copy SHA-256'),
                icon: Icons.copy,
                onTap: () => copyText(context, FileInspect.sha256Hex(f.bytes)),
              ),
              GhostButton(
                label: tr('مشاركة الملف', 'Share file'),
                icon: Icons.share,
                onTap: () => shareBytes(f.bytes, f.name),
              ),
            ]),
          ],
        ],
      ),
    );
  }
}

// ================= 7. Markdown =================
class MarkdownScreen extends StatefulWidget {
  final PickedInput? input;
  const MarkdownScreen({super.key, this.input});
  @override
  State<MarkdownScreen> createState() => _MarkdownScreenState();
}

class _MarkdownScreenState extends State<MarkdownScreen> {
  final _editor = TextEditingController(
    text:
        '# Title\n\nWrite **bold**, *italic* and `code` here.\n\n'
        '- First item\n- Second item\n\n> A quote\n\n'
        '[A link](https://example.com)',
  );
  String? _fileName;
  bool _showPreview = true;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _fileName = widget.input!.name;
      _editor.text = utf8.decode(widget.input!.bytes, allowMalformed: true);
    }
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  List<TextSpan> _inline(String s, TextStyle base) {
    final spans = <TextSpan>[];
    final pattern = RegExp(
      r'(\*\*(.+?)\*\*)|(\*(.+?)\*)|(`([^`]+)`)|(\[([^\]]+)\]\(([^)]+)\))',
    );
    var last = 0;
    for (final m in pattern.allMatches(s)) {
      if (m.start > last) {
        spans.add(TextSpan(text: s.substring(last, m.start), style: base));
      }
      if (m.group(2) != null) {
        spans.add(
          TextSpan(
            text: m.group(2),
            style: base.copyWith(fontWeight: FontWeight.w800),
          ),
        );
      } else if (m.group(4) != null) {
        spans.add(
          TextSpan(
            text: m.group(4),
            style: base.copyWith(fontStyle: FontStyle.italic),
          ),
        );
      } else if (m.group(6) != null) {
        spans.add(
          TextSpan(
            text: m.group(6),
            style: base.copyWith(
              fontFamily: 'monospace',
              backgroundColor: kAccent.withValues(alpha: 0.15),
            ),
          ),
        );
      } else if (m.group(8) != null) {
        spans.add(
          TextSpan(
            text: m.group(8),
            style: base.copyWith(
              color: kAccent,
              decoration: TextDecoration.underline,
            ),
          ),
        );
      }
      last = m.end;
    }
    if (last < s.length) {
      spans.add(TextSpan(text: s.substring(last), style: base));
    }
    if (spans.isEmpty) spans.add(TextSpan(text: s, style: base));
    return spans;
  }

  List<Widget> _renderPreview(BuildContext context) {
    const base = TextStyle(fontSize: 15.5, height: 1.45);
    final out = <Widget>[];
    var inCode = false;
    final codeBuf = StringBuffer();
    void flushCode() {
      out.add(
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.symmetric(vertical: 6),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(10),
          ),
          child: SelectableText(
            codeBuf.toString().trimRight(),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          ),
        ),
      );
      codeBuf.clear();
    }

    for (final line in _editor.text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.startsWith('```')) {
        if (inCode) flushCode();
        inCode = !inCode;
        continue;
      }
      if (inCode) {
        codeBuf.writeln(line);
        continue;
      }
      if (trimmed.isEmpty) {
        out.add(const SizedBox(height: 8));
        continue;
      }
      final h = RegExp(r'^(#{1,6})\s+(.*)').firstMatch(line);
      final ul = RegExp(r'^\s*[-*]\s+(.*)').firstMatch(line);
      final ol = RegExp(r'^\s*(\d+)\.\s+(.*)').firstMatch(line);
      if (h != null) {
        final level = h.group(1)!.length;
        final size = [26.0, 22.0, 19.0, 17.0, 16.0, 15.0][level - 1];
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text.rich(
              TextSpan(
                children: _inline(
                  h.group(2)!,
                  base.copyWith(fontSize: size, fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ),
        );
      } else if (ul != null || ol != null) {
        out.add(
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: 10,
              top: 2,
              bottom: 2,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ul != null ? '•  ' : '${ol!.group(1)}.  ', style: base),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: _inline(
                        (ul ?? ol)!.group(ul != null ? 1 : 2)!,
                        base,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      } else if (trimmed.startsWith('> ')) {
        out.add(
          Container(
            margin: const EdgeInsets.symmetric(vertical: 6),
            padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
            decoration: const BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(color: kAccent, width: 3),
              ),
            ),
            child: Text.rich(
              TextSpan(
                children: _inline(
                  trimmed.substring(2),
                  base.copyWith(fontStyle: FontStyle.italic),
                ),
              ),
            ),
          ),
        );
      } else if (trimmed == '---' || trimmed == '***') {
        out.add(const Divider(height: 22));
      } else {
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text.rich(TextSpan(children: _inline(line, base))),
          ),
        );
      }
    }
    if (inCode && codeBuf.isNotEmpty) flushCode();
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final stats = WordStats.analyze(_editor.text);
    final base = _fileName == null ? 'document' : baseName(_fileName!);
    return ToolScaffold(
      title: tr('محرّر Markdown', 'Markdown Editor'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('فتح ملف Markdown', 'Open a Markdown file'),
            fileName: _fileName,
            onPick: () async {
              final f = await pickOne(extensions: ['md', 'markdown', 'txt']);
              if (f == null || !mounted) return;
              setState(() {
                _fileName = f.name;
                _editor.text = utf8.decode(f.bytes, allowMalformed: true);
              });
            },
          ),
          _sp(12),
          _field(
            _editor,
            tr('نص Markdown', 'Markdown text'),
            maxLines: 10,
            onChanged: (_) => setState(() {}),
          ),
          _sp(10),
          Text(
            '${tr('الكلمات', 'Words')}: ${stats.words} · '
            '${tr('الأحرف', 'Chars')}: ${stats.chars} · '
            '${tr('الأسطر', 'Lines')}: ${stats.lines}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          _sp(12),
          _toggleRow(
            tr('إظهار المعاينة المباشرة', 'Show live preview'),
            _showPreview,
            (v) => setState(() => _showPreview = v),
          ),
          if (_showPreview) ...[
            _sp(12),
            _title(tr('المعاينة', 'Preview')),
            Glass(
              radius: 18,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _renderPreview(context),
              ),
            ),
          ],
          _sp(16),
          _actions([
            PrimaryButton(
              label: tr('حفظ .md', 'Save .md'),
              icon: Icons.save,
              onTap: () => saveBytes(
                context,
                Uint8List.fromList(utf8.encode(_editor.text)),
                '$base.md',
                mimeType: 'text/markdown',
              ),
            ),
            GhostButton(
              label: tr('مشاركة .md', 'Share .md'),
              icon: Icons.share,
              onTap: () => shareBytes(
                Uint8List.fromList(utf8.encode(_editor.text)),
                '$base.md',
                mimeType: 'text/markdown',
              ),
            ),
            GhostButton(
              label: tr('حفظ .html', 'Save .html'),
              icon: Icons.html,
              onTap: () => saveBytes(
                context,
                Uint8List.fromList(
                  utf8.encode(
                    '<!DOCTYPE html>\n<html><head><meta charset="utf-8">'
                    '</head><body>\n${Markdown.toHtml(_editor.text)}'
                    '</body></html>',
                  ),
                ),
                '$base.html',
                mimeType: 'text/html',
              ),
            ),
            GhostButton(
              label: tr('مشاركة .html', 'Share .html'),
              icon: Icons.share,
              onTap: () => shareBytes(
                Uint8List.fromList(
                  utf8.encode(
                    '<!DOCTYPE html>\n<html><head><meta charset="utf-8">'
                    '</head><body>\n${Markdown.toHtml(_editor.text)}'
                    '</body></html>',
                  ),
                ),
                '$base.html',
                mimeType: 'text/html',
              ),
            ),
            GhostButton(
              label: tr('نسخ النص', 'Copy text'),
              icon: Icons.copy,
              onTap: () => copyText(context, _editor.text),
            ),
          ]),
        ],
      ),
    );
  }
}

// ================= 8. Regex =================
class RegexScreen extends StatefulWidget {
  const RegexScreen({super.key});
  @override
  State<RegexScreen> createState() => _RegexScreenState();
}

class _RegexScreenState extends State<RegexScreen> {
  final _pattern = TextEditingController();
  final _test = TextEditingController(
    text: 'Contact ahmed@example.com or visit https://example.com/page',
  );
  final _replace = TextEditingController();
  bool _caseInsensitive = false;
  bool _multiLine = false;
  bool _dotAll = false;

  static const _presets = <(String, String, String)>[
    (r'[\w.+-]+@[\w-]+\.[\w.]+', 'بريد إلكتروني', 'Email'),
    (r'https?://[^\s]+', 'رابط', 'URL'),
    (r'\+?\d[\d\s-]{7,}\d', 'رقم هاتف', 'Phone'),
    (r'\d{4}-\d{2}-\d{2}', 'تاريخ', 'Date'),
    (r'\b(?:\d{1,3}\.){3}\d{1,3}\b', 'IPv4', 'IPv4'),
  ];

  @override
  void dispose() {
    _pattern.dispose();
    _test.dispose();
    _replace.dispose();
    super.dispose();
  }

  (RegExp?, String?) get _compiled {
    if (_pattern.text.isEmpty) return (null, null);
    try {
      return (
        RegExp(
          _pattern.text,
          caseSensitive: !_caseInsensitive,
          multiLine: _multiLine,
          dotAll: _dotAll,
        ),
        null,
      );
    } catch (e) {
      return (null, e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final (regex, error) = _compiled;
    final matches = regex == null
        ? const <RegExpMatch>[]
        : regex.allMatches(_test.text).toList();
    final replaced = regex == null
        ? ''
        : _test.text.replaceAllMapped(regex, (m) {
            var r = _replace.text;
            for (var g = m.groupCount; g >= 1; g--) {
              r = r.replaceAll('\$$g', m.group(g) ?? '');
            }
            return r.replaceAll(r'$&', m.group(0) ?? '');
          });
    const baseStyle = TextStyle(fontSize: 15, height: 1.5);
    final spans = <TextSpan>[];
    var last = 0;
    for (final m in matches) {
      if (m.start > last) {
        spans.add(TextSpan(text: _test.text.substring(last, m.start)));
      }
      spans.add(
        TextSpan(
          text: _test.text.substring(m.start, m.end),
          style: TextStyle(
            backgroundColor: kAccent.withValues(alpha: 0.35),
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      last = m.end;
    }
    if (last < _test.text.length) {
      spans.add(TextSpan(text: _test.text.substring(last)));
    }

    void refresh(String _) => setState(() {});
    return ToolScaffold(
      title: tr('مختبر التعبيرات النمطية', 'Regex Tester'),
      child: ToolBody(
        children: [
          _title(tr('أنماط جاهزة', 'Preset patterns')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in _presets)
                ActionChip(
                  label: Text(tr(p.$2, p.$3)),
                  onPressed: () => setState(() => _pattern.text = p.$1),
                ),
            ],
          ),
          _sp(14),
          _field(
            _pattern,
            tr('النمط (Regex)', 'Pattern (Regex)'),
            onChanged: refresh,
          ),
          if (error != null) ...[
            _sp(8),
            Glass(
              radius: 14,
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  const Icon(Icons.error, color: Colors.red),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(
                      '${tr('نمط غير صالح', 'Invalid pattern')}: $error',
                    ),
                  ),
                ],
              ),
            ),
          ],
          _sp(10),
          _toggleRow(
            tr('تجاهل حالة الأحرف', 'Case-insensitive'),
            _caseInsensitive,
            (v) => setState(() => _caseInsensitive = v),
          ),
          _sp(8),
          _toggleRow(
            tr('متعدد الأسطر (^ و \$ لكل سطر)', 'Multiline (^/\$ per line)'),
            _multiLine,
            (v) => setState(() => _multiLine = v),
          ),
          _sp(8),
          _toggleRow(
            tr('النقطة تطابق كل شيء (dotAll)', 'Dot matches all (dotAll)'),
            _dotAll,
            (v) => setState(() => _dotAll = v),
          ),
          _sp(14),
          _field(
            _test,
            tr('نص الاختبار', 'Test text'),
            maxLines: 5,
            onChanged: refresh,
          ),
          _sp(14),
          _title(
            '${tr('المعاينة المظللة', 'Highlighted preview')} · '
            '${matches.length} ${tr('مطابقة', 'matches')}',
          ),
          Glass(
            radius: 16,
            padding: const EdgeInsets.all(14),
            child: SelectableText.rich(
              TextSpan(
                style: baseStyle,
                children: spans.isEmpty ? [TextSpan(text: _test.text)] : spans,
              ),
            ),
          ),
          if (matches.isNotEmpty) ...[
            _sp(14),
            _title(tr('المطابقات والمجموعات', 'Matches & groups')),
            for (var i = 0; i < matches.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: PressScale(
                  onTap: () => copyText(context, matches[i].group(0) ?? ''),
                  child: Glass(
                    radius: 14,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '#${i + 1}  [${matches[i].start}–${matches[i].end}]  '
                          '${matches[i].group(0)}',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        for (var g = 1; g <= matches[i].groupCount; g++)
                          Text(
                            '  \$$g: ${matches[i].group(g) ?? '∅'}',
                            style: const TextStyle(fontFamily: 'monospace'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
          _sp(8),
          _field(
            _replace,
            tr(
              'نص الاستبدال (استخدم \$1 للمجموعات)',
              'Replacement (use \$1 for groups)',
            ),
            onChanged: refresh,
          ),
          _sp(12),
          _title(tr('نتيجة الاستبدال', 'Replace result')),
          OutputBox(text: replaced, maxLines: 8),
          _sp(12),
          _actions([
            GhostButton(
              label: tr('نسخ النتيجة', 'Copy result'),
              icon: Icons.copy,
              onTap: replaced.isEmpty
                  ? null
                  : () => copyText(context, replaced),
            ),
            GhostButton(
              label: tr('مشاركة النتيجة', 'Share result'),
              icon: Icons.share,
              onTap: replaced.isEmpty ? null : () => shareText(replaced),
            ),
          ]),
        ],
      ),
    );
  }
}

// ================= 9. Unit Converter =================
class UnitScreen extends StatefulWidget {
  const UnitScreen({super.key});
  @override
  State<UnitScreen> createState() => _UnitScreenState();
}

class _UnitScreenState extends State<UnitScreen> {
  String _catId = 'length';
  String _from = 'm';
  String _to = 'km';
  final _value = TextEditingController(text: '1');

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  bool get _isTemp => _catId == 'temp';
  UnitCat? get _cat =>
      _isTemp ? null : unitCats.firstWhere((c) => c.id == _catId);
  List<String> get _units =>
      _isTemp ? const ['C', 'F', 'K'] : _cat!.factors.keys.toList();

  double _convert(double v, String from, String to) =>
      _isTemp ? convertTemp(v, from, to) : convertUnit(_cat!, v, from, to);

  String _unitLabel(String u) {
    if (_isTemp) {
      return switch (u) {
        'C' => tr('مئوية °C', 'Celsius °C'),
        'F' => tr('فهرنهايت °F', 'Fahrenheit °F'),
        _ => tr('كلفن K', 'Kelvin K'),
      };
    }
    return u;
  }

  void _pickCat(String id) {
    setState(() {
      _catId = id;
      final units = _units;
      _from = units.first;
      _to = units.length > 1 ? units[1] : units.first;
    });
  }

  Widget _unitDropdown(
    String label,
    String value,
    ValueChanged<String> onPick,
  ) {
    return DropdownButtonFormField<String>(
      initialValue: value,
      decoration: fieldDeco(label),
      items: [
        for (final u in _units)
          DropdownMenuItem(value: u, child: Text(_unitLabel(u))),
      ],
      onChanged: (v) {
        if (v != null) onPick(v);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = double.tryParse(_value.text.trim().replaceAll(',', '.'));
    final result = v == null ? null : _convert(v, _from, _to);
    return ToolScaffold(
      title: tr('محول الوحدات', 'Unit Converter'),
      child: ToolBody(
        children: [
          _title(tr('الفئة', 'Category')),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in unitCats)
                ChoiceChip(
                  label: Text(tr(c.ar, c.en)),
                  selected: _catId == c.id,
                  onSelected: (_) => _pickCat(c.id),
                ),
              ChoiceChip(
                label: Text(tr('الحرارة', 'Temperature')),
                selected: _isTemp,
                onSelected: (_) => _pickCat('temp'),
              ),
            ],
          ),
          _sp(16),
          _field(
            _value,
            tr('القيمة', 'Value'),
            keyboard: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
          _sp(12),
          Row(
            children: [
              Expanded(
                child: _unitDropdown(
                  tr('من', 'From'),
                  _from,
                  (u) => setState(() => _from = u),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: PressScale(
                  onTap: () => setState(() {
                    final t = _from;
                    _from = _to;
                    _to = t;
                  }),
                  child: Glass(
                    radius: 14,
                    padding: const EdgeInsets.all(11),
                    child: Icon(
                      AppState.isAr ? Icons.swap_horiz : Icons.swap_horiz,
                      color: kAccent,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: _unitDropdown(
                  tr('إلى', 'To'),
                  _to,
                  (u) => setState(() => _to = u),
                ),
              ),
            ],
          ),
          _sp(16),
          Glass(
            radius: 18,
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Text(
                  v == null
                      ? tr('أدخل قيمة رقمية', 'Enter a numeric value')
                      : '${_fmtNum(v)} ${_unitLabel(_from)} =',
                  style: const TextStyle(fontSize: 15),
                ),
                _sp(6),
                SelectableText(
                  result == null
                      ? '—'
                      : '${_fmtNum(result)} ${_unitLabel(_to)}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: kAccent,
                  ),
                ),
              ],
            ),
          ),
          _sp(12),
          _actions([
            GhostButton(
              label: tr('نسخ النتيجة', 'Copy result'),
              icon: Icons.copy,
              onTap: result == null
                  ? null
                  : () => copyText(
                      context,
                      '${_fmtNum(v!)} $_from = ${_fmtNum(result)} $_to',
                    ),
            ),
            GhostButton(
              label: tr('مشاركة', 'Share'),
              icon: Icons.share,
              onTap: result == null
                  ? null
                  : () => shareText(
                      '${_fmtNum(v!)} $_from = ${_fmtNum(result)} $_to',
                    ),
            ),
          ]),
          if (v != null) ...[
            _sp(18),
            _title(
              tr(
                'كل التحويلات في هذه الفئة',
                'All conversions in this category',
              ),
            ),
            Glass(
              radius: 16,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                children: [
                  for (final u in _units)
                    PressScale(
                      onTap: () => setState(() => _to = u),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _unitLabel(u),
                              style: TextStyle(
                                fontWeight: u == _to
                                    ? FontWeight.w800
                                    : FontWeight.w500,
                                color: u == _to ? kAccent : null,
                              ),
                            ),
                            Text(
                              _fmtNum(_convert(v, _from, u)),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 15,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ================= 10. Word Counter =================
class WordCounterScreen extends StatefulWidget {
  final PickedInput? input;
  const WordCounterScreen({super.key, this.input});
  @override
  State<WordCounterScreen> createState() => _WordCounterScreenState();
}

class _WordCounterScreenState extends State<WordCounterScreen> {
  final _text = TextEditingController();
  String? _fileName;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      _fileName = widget.input!.name;
      _text.text = utf8.decode(widget.input!.bytes, allowMalformed: true);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = WordStats.analyze(_text.text);
    final reading = s.readingMinutes < 1
        ? '${(s.readingMinutes * 60).round()} ${tr('ثانية', 'sec')}'
        : '${s.readingMinutes.toStringAsFixed(1)} ${tr('دقيقة', 'min')}';
    final summary =
        '${tr('الكلمات', 'Words')}: ${s.words}\n'
        '${tr('الأحرف', 'Characters')}: ${s.chars}\n'
        '${tr('الأحرف بدون مسافات', 'Characters (no spaces)')}: ${s.charsNoSpaces}\n'
        '${tr('الجمل', 'Sentences')}: ${s.sentences}\n'
        '${tr('الفقرات', 'Paragraphs')}: ${s.paragraphs}\n'
        '${tr('الأسطر', 'Lines')}: ${s.lines}\n'
        '${tr('وقت القراءة', 'Reading time')}: $reading';
    return ToolScaffold(
      title: tr('عدّاد الكلمات', 'Word Counter'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('فتح ملف نصي', 'Open a text file'),
            fileName: _fileName,
            onPick: () async {
              final f = await pickOne(extensions: ['txt', 'md']);
              if (f == null || !mounted) return;
              setState(() {
                _fileName = f.name;
                _text.text = utf8.decode(f.bytes, allowMalformed: true);
              });
            },
          ),
          _sp(12),
          _field(
            _text,
            tr('النص', 'Text'),
            maxLines: 9,
            onChanged: (_) => setState(() {}),
          ),
          _sp(10),
          _actions([
            GhostButton(
              label: tr('مسح النص', 'Clear text'),
              icon: Icons.clear,
              onTap: _text.text.isEmpty
                  ? null
                  : () => setState(() {
                      _text.clear();
                      _fileName = null;
                    }),
            ),
            GhostButton(
              label: tr('نسخ الملخص', 'Copy summary'),
              icon: Icons.copy,
              onTap: () => copyText(context, summary),
            ),
            GhostButton(
              label: tr('مشاركة الملخص', 'Share summary'),
              icon: Icons.share,
              onTap: () => shareText(summary),
            ),
          ]),
          _sp(16),
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.25,
            children: [
              _statCard(tr('كلمات', 'Words'), '${s.words}'),
              _statCard(tr('أحرف', 'Characters'), '${s.chars}'),
              _statCard(tr('بدون مسافات', 'No spaces'), '${s.charsNoSpaces}'),
              _statCard(tr('جمل', 'Sentences'), '${s.sentences}'),
              _statCard(tr('فقرات', 'Paragraphs'), '${s.paragraphs}'),
              _statCard(tr('أسطر', 'Lines'), '${s.lines}'),
              _statCard(tr('وقت القراءة', 'Reading time'), reading),
              _statCard(
                tr('متوسط طول الكلمة', 'Avg word length'),
                s.words == 0
                    ? '0'
                    : (s.charsNoSpaces / s.words).toStringAsFixed(1),
              ),
              _statCard(
                tr('كلمات/جملة', 'Words/sentence'),
                s.sentences == 0
                    ? '0'
                    : (s.words / s.sentences).toStringAsFixed(1),
              ),
            ],
          ),
          if (s.topWords.isNotEmpty) ...[
            _sp(18),
            _title(tr('أكثر الكلمات تكراراً', 'Top words')),
            Glass(
              radius: 16,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                children: [
                  for (final e in s.topWords)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(child: Text(e.key)),
                          Text(
                            '${e.value}×',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ================= 11. ZIP =================
class ZipScreen extends StatefulWidget {
  final PickedInput? input;
  const ZipScreen({super.key, this.input});
  @override
  State<ZipScreen> createState() => _ZipScreenState();
}

class _ZipScreenState extends State<ZipScreen> {
  final List<PickedInput> _files = [];
  List<String> _entries = [];
  String? _zipName;
  String? _inspectError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) {
      if (widget.input!.ext == 'zip') {
        _inspect(widget.input!);
      } else {
        _files.add(widget.input!);
      }
    }
  }

  void _inspect(PickedInput f) {
    try {
      _entries = ZipTools.listEntries(f.bytes);
      _zipName = f.name;
      _inspectError = null;
    } catch (e) {
      _entries = [];
      _zipName = f.name;
      _inspectError = e.toString();
    }
  }

  Future<void> _pickFiles() async {
    final picked = await pickInputs(multiple: true);
    if (picked.isEmpty || !mounted) return;
    setState(() => _files.addAll(picked));
  }

  Future<void> _pickZip() async {
    final f = await pickOne(extensions: ['zip']);
    if (f == null || !mounted) return;
    setState(() => _inspect(f));
  }

  Map<String, Uint8List> get _deduped {
    final out = <String, Uint8List>{};
    for (final f in _files) {
      var name = f.name;
      if (out.containsKey(name)) {
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        var i = 2;
        while (out.containsKey('$stem ($i)$ext')) {
          i++;
        }
        name = '$stem ($i)$ext';
      }
      out[name] = f.bytes;
    }
    return out;
  }

  Future<void> _create({required bool share}) async {
    setState(() => _busy = true);
    try {
      final bytes = ZipTools.create(_deduped);
      if (share) {
        await shareBytes(bytes, 'archive.zip', mimeType: 'application/zip');
      } else if (mounted) {
        await saveBytes(
          context,
          bytes,
          'archive.zip',
          mimeType: 'application/zip',
        );
      }
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر إنشاء ZIP: $e', 'ZIP creation failed: $e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _files.fold<int>(0, (a, f) => a + f.bytes.length);
    return ToolScaffold(
      title: tr('أدوات ZIP', 'ZIP Tools'),
      child: ToolBody(
        children: [
          _title(tr('إنشاء أرشيف ZIP', 'Create a ZIP archive')),
          PrimaryButton(
            label: tr('اختيار ملفات (متعدد)', 'Pick files (multiple)'),
            icon: Icons.folder_open,
            onTap: _pickFiles,
          ),
          if (_files.isNotEmpty) ...[
            _sp(12),
            for (var i = 0; i < _files.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Glass(
                  radius: 14,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.insert_drive_file, color: kAccent),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _files[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              fmtBytes(_files[i].bytes.length),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: tr('إزالة', 'Remove'),
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => _files.removeAt(i)),
                      ),
                    ],
                  ),
                ),
              ),
            Text(
              '${tr('عدد الملفات', 'Files')}: ${_files.length} · '
              '${tr('الحجم الإجمالي', 'Total size')}: ${fmtBytes(total)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            _sp(12),
            _actions([
              PrimaryButton(
                label: _busy
                    ? tr('جارٍ الإنشاء…', 'Creating…')
                    : tr('حفظ ZIP', 'Save ZIP'),
                icon: Icons.archive,
                onTap: _busy ? null : () => _create(share: false),
              ),
              GhostButton(
                label: tr('مشاركة ZIP', 'Share ZIP'),
                icon: Icons.share,
                onTap: _busy ? null : () => _create(share: true),
              ),
              GhostButton(
                label: tr('مسح القائمة', 'Clear list'),
                icon: Icons.delete_outline,
                onTap: () => setState(_files.clear),
              ),
            ]),
          ],
          _sp(22),
          _title(tr('فحص أرشيف ZIP', 'Inspect a ZIP archive')),
          GhostButton(
            label: tr('اختيار ملف ZIP', 'Pick a ZIP file'),
            icon: Icons.folder_zip,
            onTap: _pickZip,
          ),
          if (_zipName != null) ...[
            _sp(12),
            Text(
              '$_zipName · ${_entries.length} ${tr('عنصر', 'entries')}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            _sp(8),
            if (_inspectError != null)
              Glass(
                radius: 14,
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.error, color: Colors.red),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SelectableText(
                        '${tr('تعذّرت قراءة الأرشيف', 'Could not read archive')}: $_inspectError',
                      ),
                    ),
                  ],
                ),
              )
            else if (_entries.isEmpty)
              Text(tr('الأرشيف فارغ', 'The archive is empty'))
            else
              Glass(
                radius: 16,
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final e in _entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            const Icon(Icons.insert_drive_file, size: 17),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SelectableText(
                                e,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            if (_entries.isNotEmpty) ...[
              _sp(10),
              GhostButton(
                label: tr('نسخ قائمة العناصر', 'Copy entry list'),
                icon: Icons.copy,
                onTap: () => copyText(context, _entries.join('\n')),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
