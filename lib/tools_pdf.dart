import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'core.dart';
import 'engines.dart';
import 'pdf_engine.dart';

String pdfErrorText(Object e) {
  if (e is PdfException) {
    return switch (e.message) {
      'wrong-password' => tr('كلمة مرور خاطئة', 'Wrong password'),
      'encrypted' => tr(
        'الملف محمي بكلمة مرور، افتحه أولًا بأداة فتح PDF',
        'File is password-protected; unlock it first',
      ),
      'object-streams-unsupported' => tr(
        'هذا الملف يستخدم بنية مضغوطة غير مدعومة بعد',
        'This PDF uses a compressed structure not supported yet',
      ),
      _ => e.message,
    };
  }
  return '$e';
}

Future<void> runPdf(
  BuildContext context,
  Future<Uint8List> Function() op,
  String outName,
) async {
  try {
    final bytes = await op();
    if (!context.mounted) return;
    await saveBytes(context, bytes, outName, mimeType: 'application/pdf');
  } catch (e) {
    if (context.mounted) snack(context, pdfErrorText(e));
  }
}

class _PdfPick extends StatefulWidget {
  final PickedInput? input;
  final Widget Function(PickedInput file, PdfInfo info) builder;
  const _PdfPick({required this.input, required this.builder});
  @override
  State<_PdfPick> createState() => _PdfPickState();
}

class _PdfPickState extends State<_PdfPick> {
  PickedInput? _file;
  PdfInfo? _info;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _set(widget.input!);
  }

  void _set(PickedInput f) {
    try {
      _info = PdfEngine.inspect(f.bytes);
      _error = null;
    } catch (e) {
      _info = null;
      _error = pdfErrorText(e);
    }
    _file = f;
  }

  Future<void> _pick() async {
    final f = await pickOne(extensions: ['pdf']);
    if (f != null && mounted) setState(() => _set(f));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PickFileCard(
          label: tr('اختر ملف PDF', 'Choose a PDF file'),
          fileName: _file?.name,
          onPick: _pick,
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(_error!, style: const TextStyle(color: Colors.redAccent)),
        ],
        if (_file != null && _info != null) ...[
          const SizedBox(height: 10),
          Glass(
            radius: 16,
            padding: const EdgeInsets.all(14),
            child: Wrap(
              spacing: 18,
              runSpacing: 6,
              children: [
                Text('${tr('الصفحات', 'Pages')}: ${_info!.pageCount}'),
                Text(
                  '${tr('الحجم', 'Size')}: ${fmtBytes(_file!.bytes.length)}',
                ),
                if (_info!.encrypted)
                  Text(tr('محمي بكلمة مرور', 'Password protected')),
                if (_info!.title != null)
                  Text('${tr('العنوان', 'Title')}: ${_info!.title}'),
                if (_info!.author != null)
                  Text('${tr('المؤلف', 'Author')}: ${_info!.author}'),
              ],
            ),
          ),
          const SizedBox(height: 14),
          widget.builder(_file!, _info!),
        ],
      ],
    );
  }
}

class MergePdfScreen extends StatefulWidget {
  final PickedInput? input;
  const MergePdfScreen({super.key, this.input});
  @override
  State<MergePdfScreen> createState() => _MergePdfScreenState();
}

class _MergePdfScreenState extends State<MergePdfScreen> {
  final List<PickedInput> _files = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.input != null) _files.add(widget.input!);
  }

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('دمج PDF', 'Merge PDF'),
      child: ToolBody(
        children: [
          Text(
            tr(
              'أضف ملفين أو أكثر ورتّبهم ثم ادمجهم في ملف واحد.',
              'Add two or more files, order them, then merge into one.',
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < _files.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Glass(
                radius: 16,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Text(
                      '${i + 1}.',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _files[i].name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(fmtBytes(_files[i].bytes.length)),
                    IconButton(
                      icon: const Icon(Icons.arrow_upward, size: 19),
                      onPressed: i == 0
                          ? null
                          : () => setState(() {
                              final f = _files.removeAt(i);
                              _files.insert(i - 1, f);
                            }),
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_downward, size: 19),
                      onPressed: i == _files.length - 1
                          ? null
                          : () => setState(() {
                              final f = _files.removeAt(i);
                              _files.insert(i + 1, f);
                            }),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 19),
                      onPressed: () => setState(() => _files.removeAt(i)),
                    ),
                  ],
                ),
              ),
            ),
          GhostButton(
            label: tr('إضافة ملفات PDF', 'Add PDF files'),
            icon: Icons.add,
            onTap: () async {
              final picked = await pickInputs(
                extensions: ['pdf'],
                multiple: true,
              );
              if (mounted) setState(() => _files.addAll(picked));
            },
          ),
          const SizedBox(height: 16),
          PrimaryButton(
            label: _busy
                ? tr('جارٍ الدمج…', 'Merging…')
                : tr('دمج وحفظ', 'Merge & save'),
            icon: Icons.merge,
            onTap: _files.length < 2 || _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    await runPdf(
                      context,
                      () async =>
                          PdfEngine.merge(_files.map((f) => f.bytes).toList()),
                      'merged.pdf',
                    );
                    if (mounted) setState(() => _busy = false);
                  },
          ),
        ],
      ),
    );
  }
}

class SplitPdfScreen extends StatelessWidget {
  final PickedInput? input;
  const SplitPdfScreen({super.key, this.input});
  @override
  Widget build(BuildContext context) {
    final ctrl = TextEditingController();
    return ToolScaffold(
      title: tr('تقسيم PDF', 'Split PDF'),
      child: ToolBody(
        children: [
          _PdfPick(
            input: input,
            builder: (file, info) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: ctrl,
                  decoration: fieldDeco(
                    tr('الصفحات المطلوبة', 'Pages to extract'),
                    hint: tr('مثال: 1-3, 5, 8-10', 'e.g. 1-3, 5, 8-10'),
                  ),
                  keyboardType: TextInputType.text,
                ),
                const SizedBox(height: 14),
                PrimaryButton(
                  label: tr('استخراج وحفظ', 'Extract & save'),
                  icon: Icons.call_split,
                  onTap: () async {
                    final pages = parsePageRanges(ctrl.text, info.pageCount);
                    if (pages.isEmpty) {
                      snack(
                        context,
                        tr(
                          'اكتب نطاق صفحات صحيحًا',
                          'Enter a valid page range',
                        ),
                      );
                      return;
                    }
                    await runPdf(
                      context,
                      () async => PdfEngine.extractPages(file.bytes, pages),
                      '${baseName(file.name)}-split.pdf',
                    );
                  },
                ),
                const SizedBox(height: 10),
                GhostButton(
                  label: tr(
                    'كل صفحة في ملف منفصل (ZIP)',
                    'Each page as separate file (ZIP)',
                  ),
                  icon: Icons.folder_zip,
                  onTap: () async {
                    try {
                      final files = <String, Uint8List>{};
                      for (var i = 0; i < info.pageCount; i++) {
                        files['page-${i + 1}.pdf'] = PdfEngine.extractPages(
                          file.bytes,
                          [i],
                        );
                      }
                      final zip = _zipOf(files);
                      if (context.mounted) {
                        await saveBytes(
                          context,
                          zip,
                          '${baseName(file.name)}-pages.zip',
                          mimeType: 'application/zip',
                        );
                      }
                    } catch (e) {
                      if (context.mounted) snack(context, pdfErrorText(e));
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Uint8List _zipOf(Map<String, Uint8List> files) => ZipTools.create(files);

List<int> parsePageRanges(String text, int pageCount) {
  final out = <int>[];
  for (final part in text.split(',')) {
    final p = part.trim();
    if (p.isEmpty) continue;
    final range = p.split('-');
    if (range.length == 2) {
      final a = int.tryParse(range[0].trim());
      final b = int.tryParse(range[1].trim());
      if (a == null || b == null) continue;
      for (var i = a; i <= b; i++) {
        if (i >= 1 && i <= pageCount && !out.contains(i - 1)) out.add(i - 1);
      }
    } else {
      final a = int.tryParse(p);
      if (a != null && a >= 1 && a <= pageCount && !out.contains(a - 1)) {
        out.add(a - 1);
      }
    }
  }
  return out;
}

class CompressPdfScreen extends StatelessWidget {
  final PickedInput? input;
  const CompressPdfScreen({super.key, this.input});
  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('ضغط PDF', 'Compress PDF'),
      child: ToolBody(
        children: [
          _PdfPick(
            input: input,
            builder: (file, info) => PrimaryButton(
              label: tr('ضغط وحفظ', 'Compress & save'),
              icon: Icons.compress,
              onTap: () async {
                try {
                  final (bytes, saved) = PdfEngine.compress(file.bytes);
                  if (!context.mounted) return;
                  snack(
                    context,
                    saved > 0
                        ? tr(
                            'وفّرت ${(saved * 100).toStringAsFixed(1)}٪ — ${fmtBytes(bytes.length)}',
                            'Saved ${(saved * 100).toStringAsFixed(1)}% — ${fmtBytes(bytes.length)}',
                          )
                        : tr(
                            'الملف مضغوط أصلًا، لا توفير إضافي',
                            'Already compressed; no further saving',
                          ),
                  );
                  await saveBytes(
                    context,
                    bytes,
                    '${baseName(file.name)}-compressed.pdf',
                    mimeType: 'application/pdf',
                  );
                } catch (e) {
                  if (context.mounted) snack(context, pdfErrorText(e));
                }
              },
            ),
          ),
          const SizedBox(height: 12),
          Text(
            tr(
              'يعيد ضغط محتوى الملف ويحذف العناصر غير المستخدمة دون تغيير الصفحات.',
              'Recompresses file content and drops unused objects without changing pages.',
            ),
          ),
        ],
      ),
    );
  }
}

class UnlockPdfScreen extends StatelessWidget {
  final PickedInput? input;
  const UnlockPdfScreen({super.key, this.input});
  @override
  Widget build(BuildContext context) {
    final ctrl = TextEditingController();
    return ToolScaffold(
      title: tr('فتح PDF', 'Unlock PDF'),
      child: ToolBody(
        children: [
          _PdfPick(
            input: input,
            builder: (file, info) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!info.encrypted)
                  Text(
                    tr(
                      'هذا الملف غير محمي بكلمة مرور.',
                      'This file is not password protected.',
                    ),
                  ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctrl,
                  obscureText: true,
                  decoration: fieldDeco(tr('كلمة المرور', 'Password')),
                ),
                const SizedBox(height: 14),
                PrimaryButton(
                  label: tr('فتح وحفظ نسخة بلا حماية', 'Unlock & save'),
                  icon: Icons.lock_open,
                  onTap: () => runPdf(
                    context,
                    () async => PdfEngine.unlock(file.bytes, ctrl.text),
                    '${baseName(file.name)}-unlocked.pdf',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class PdfEditorScreen extends StatefulWidget {
  final PickedInput? input;
  const PdfEditorScreen({super.key, this.input});
  @override
  State<PdfEditorScreen> createState() => _PdfEditorScreenState();
}

class _PdfEditorScreenState extends State<PdfEditorScreen> {
  final _stampCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _authorCtrl = TextEditingController();
  double _opacity = 0.35;

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('محرر PDF', 'PDF Editor'),
      child: ToolBody(
        children: [
          _PdfPick(
            input: widget.input,
            builder: (file, info) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('تدوير كل الصفحات', 'Rotate all pages'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: GhostButton(
                        label: '90°',
                        icon: Icons.rotate_right,
                        onTap: () => runPdf(
                          context,
                          () async =>
                              PdfEngine.rotatePages(file.bytes, null, 90),
                          '${baseName(file.name)}-rotated.pdf',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GhostButton(
                        label: '180°',
                        icon: Icons.flip,
                        onTap: () => runPdf(
                          context,
                          () async =>
                              PdfEngine.rotatePages(file.bytes, null, 180),
                          '${baseName(file.name)}-rotated.pdf',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GhostButton(
                        label: '-90°',
                        icon: Icons.rotate_left,
                        onTap: () => runPdf(
                          context,
                          () async =>
                              PdfEngine.rotatePages(file.bytes, null, -90),
                          '${baseName(file.name)}-rotated.pdf',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Text(
                  tr('علامة نصية', 'Text stamp'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _stampCtrl,
                  decoration: fieldDeco(
                    tr('نص العلامة', 'Stamp text'),
                    hint: 'CONFIDENTIAL',
                  ),
                ),
                LabeledSlider(
                  label: tr('الشفافية', 'Opacity'),
                  value: _opacity,
                  min: 0.1,
                  max: 0.9,
                  format: (v) => '${(v * 100).round()}٪',
                  onChanged: (v) => setState(() => _opacity = v),
                ),
                PrimaryButton(
                  label: tr('إضافة العلامة لكل الصفحات', 'Stamp all pages'),
                  icon: Icons.text_fields,
                  onTap: () {
                    if (_stampCtrl.text.trim().isEmpty) {
                      snack(context, tr('اكتب نص العلامة', 'Enter stamp text'));
                      return;
                    }
                    runPdf(
                      context,
                      () async => PdfEngine.addTextStamp(
                        file.bytes,
                        _stampCtrl.text.trim(),
                        opacity: _opacity,
                      ),
                      '${baseName(file.name)}-stamped.pdf',
                    );
                  },
                ),
                const SizedBox(height: 20),
                Text(
                  tr('بيانات الملف', 'Metadata'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _titleCtrl,
                  decoration: fieldDeco(tr('العنوان', 'Title')),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _authorCtrl,
                  decoration: fieldDeco(tr('المؤلف', 'Author')),
                ),
                const SizedBox(height: 12),
                PrimaryButton(
                  label: tr('حفظ البيانات', 'Save metadata'),
                  icon: Icons.info_outline,
                  onTap: () => runPdf(
                    context,
                    () async => PdfEngine.setMetadata(
                      file.bytes,
                      title: _titleCtrl.text.trim().isEmpty
                          ? null
                          : _titleCtrl.text.trim(),
                      author: _authorCtrl.text.trim().isEmpty
                          ? null
                          : _authorCtrl.text.trim(),
                    ),
                    '${baseName(file.name)}-meta.pdf',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class PdfStudioScreen extends StatefulWidget {
  final PickedInput? input;
  const PdfStudioScreen({super.key, this.input});
  @override
  State<PdfStudioScreen> createState() => _PdfStudioScreenState();
}

class _PdfStudioScreenState extends State<PdfStudioScreen> {
  List<int> _order = [];
  int _pageCount = 0;

  @override
  Widget build(BuildContext context) {
    return ToolScaffold(
      title: tr('استوديو PDF', 'PDF Studio'),
      child: ToolBody(
        children: [
          _PdfPick(
            input: widget.input,
            builder: (file, info) {
              if (_pageCount != info.pageCount) {
                _pageCount = info.pageCount;
                _order = List.generate(info.pageCount, (i) => i);
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    tr(
                      'رتّب الصفحات أو احذف منها، ثم احفظ.',
                      'Reorder or delete pages, then save.',
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (var i = 0; i < _order.length; i++)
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
                            const Icon(Icons.description_outlined),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '${tr('صفحة', 'Page')} ${_order[i] + 1}',
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.arrow_upward, size: 19),
                              onPressed: i == 0
                                  ? null
                                  : () => setState(() {
                                      final v = _order.removeAt(i);
                                      _order.insert(i - 1, v);
                                    }),
                            ),
                            IconButton(
                              icon: const Icon(Icons.arrow_downward, size: 19),
                              onPressed: i == _order.length - 1
                                  ? null
                                  : () => setState(() {
                                      final v = _order.removeAt(i);
                                      _order.insert(i + 1, v);
                                    }),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 19),
                              onPressed: _order.length <= 1
                                  ? null
                                  : () => setState(() => _order.removeAt(i)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: GhostButton(
                          label: tr('عكس الترتيب', 'Reverse'),
                          icon: Icons.swap_vert,
                          onTap: () =>
                              setState(() => _order = _order.reversed.toList()),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: GhostButton(
                          label: tr('إضافة صفحة فارغة', 'Add blank page'),
                          icon: Icons.note_add_outlined,
                          onTap: () => runPdf(
                            context,
                            () async => PdfEngine.addBlankPage(file.bytes),
                            '${baseName(file.name)}-blank.pdf',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  PrimaryButton(
                    label: tr('حفظ بالترتيب الجديد', 'Save new order'),
                    icon: Icons.save_outlined,
                    onTap: () => runPdf(
                      context,
                      () async => PdfEngine.reorderPages(file.bytes, _order),
                      '${baseName(file.name)}-organized.pdf',
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
