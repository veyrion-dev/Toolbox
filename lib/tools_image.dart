import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;

import 'core.dart';
import 'engines.dart';

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

const _imgExts = ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif'];
const _gap = SizedBox(height: 14);
const _gapS = SizedBox(height: 8);

typedef _Grad = ({String ar, String en, List<Color> colors});

const _gradients = <_Grad>[
  (ar: 'محيط', en: 'Ocean', colors: [Color(0xFF0A84FF), Color(0xFF30D5C8)]),
  (ar: 'غروب', en: 'Sunset', colors: [Color(0xFFFF7A45), Color(0xFFFF2D78)]),
  (ar: 'بنفسجي', en: 'Violet', colors: [Color(0xFF5E5CE6), Color(0xFFBF5AF2)]),
  (ar: 'غابة', en: 'Forest', colors: [Color(0xFF0B6E4F), Color(0xFF7ED957)]),
  (ar: 'ليل', en: 'Night', colors: [Color(0xFF0B1226), Color(0xFF2C3E70)]),
  (ar: 'خوخي', en: 'Peach', colors: [Color(0xFFFFC3A0), Color(0xFFFF8FA3)]),
  (ar: 'نار', en: 'Ember', colors: [Color(0xFF8E0E00), Color(0xFFF39C12)]),
  (ar: 'رمادي', en: 'Mono', colors: [Color(0xFF232526), Color(0xFF8E9EAB)]),
];

const _solids = <Color>[
  Color(0xFF0A84FF),
  Color(0xFF30D158),
  Color(0xFFFF9F0A),
  Color(0xFFFF453A),
  Color(0xFFBF5AF2),
  Color(0xFF1C1C1E),
  Color(0xFFF2F2F7),
  Color(0xFFFFFFFF),
];

Widget _title(String text) => Padding(
  padding: const EdgeInsets.only(bottom: 8, top: 4),
  child: Text(
    text,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
  ),
);

Widget _chip(String label, bool selected, VoidCallback onTap) {
  return PressScale(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: selected ? kAccent : Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? kAccent : Colors.white.withValues(alpha: 0.25),
          width: 0.7,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: selected ? Colors.white : null,
        ),
      ),
    ),
  );
}

Widget _gradientSwatches(int selected, ValueChanged<int> onPick) {
  return Wrap(
    spacing: 10,
    runSpacing: 10,
    children: [
      for (var i = 0; i < _gradients.length; i++)
        PressScale(
          onTap: () => onPick(i),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: _gradients[i].colors,
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: i == selected ? kAccent : Colors.transparent,
                    width: 3,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tr(_gradients[i].ar, _gradients[i].en),
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
    ],
  );
}

Widget _saveShareRow({
  required bool enabled,
  required VoidCallback onSave,
  required VoidCallback onShare,
}) {
  return Row(
    children: [
      Expanded(
        child: PrimaryButton(
          label: tr('حفظ', 'Save'),
          icon: Icons.save_alt,
          onTap: enabled ? onSave : null,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: GhostButton(
          label: tr('مشاركة', 'Share'),
          icon: Icons.share,
          onTap: enabled ? onShare : null,
        ),
      ),
    ],
  );
}

Widget _infoLine(String text) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 4),
  child: Text(text, style: const TextStyle(fontSize: 14)),
);

Widget _errorBox(String text) => Glass(
  radius: 16,
  padding: const EdgeInsets.all(14),
  child: Row(
    children: [
      const Icon(Icons.error_outline, color: Color(0xFFFF453A)),
      const SizedBox(width: 10),
      Expanded(child: Text(text)),
    ],
  ),
);

/// Decode in an isolate; returns [width, height] or null when undecodable.
List<int>? _decodeInfo(Uint8List bytes) {
  try {
    final image = img.decodeImage(bytes);
    if (image == null) return null;
    final baked = img.bakeOrientation(image);
    return [baked.width, baked.height];
  } catch (_) {
    return null;
  }
}

String _hexOf(Color c) {
  final v = c.toARGB32();
  return ColorTools.hex((v >> 16) & 255, (v >> 8) & 255, v & 255);
}

// ---------------------------------------------------------------------------
// 1. Photo editor
// ---------------------------------------------------------------------------

Uint8List? _photoExport(Map<String, Object?> a) {
  try {
    var image = img.decodeImage(a['bytes']! as Uint8List);
    if (image == null) return null;
    image = img.bakeOrientation(image);
    final quarter = a['quarter']! as int;
    if (quarter % 4 != 0) {
      image = img.copyRotate(image, angle: quarter * 90);
    }
    if (a['flipH']! as bool) {
      image = img.flip(image, direction: img.FlipDirection.horizontal);
    }
    if (a['flipV']! as bool) {
      image = img.flip(image, direction: img.FlipDirection.vertical);
    }
    final aspect = a['aspect']! as double;
    if (aspect > 0) {
      var w = image.width;
      var h = (w / aspect).round();
      if (h > image.height) {
        h = image.height;
        w = (h * aspect).round();
      }
      image = img.copyCrop(
        image,
        x: (image.width - w) ~/ 2,
        y: (image.height - h) ~/ 2,
        width: w,
        height: h,
      );
    }
    final scale = a['scale']! as double;
    if (scale < 0.999) {
      image = img.copyResize(
        image,
        width: math.max(1, (image.width * scale).round()),
        interpolation: img.Interpolation.linear,
      );
    }
    final brightness = a['brightness']! as double;
    final contrast = a['contrast']! as double;
    final saturation = a['saturation']! as double;
    if (brightness != 1 || contrast != 1 || saturation != 1) {
      image = img.adjustColor(
        image,
        brightness: brightness,
        contrast: contrast,
        saturation: saturation,
      );
    }
    if (a['format'] == 'png') return img.encodePng(image);
    return img.encodeJpg(image, quality: a['quality']! as int);
  } catch (_) {
    return null;
  }
}

class PhotoEditorScreen extends StatefulWidget {
  final PickedInput? input;
  const PhotoEditorScreen({super.key, this.input});
  @override
  State<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

class _PhotoEditorScreenState extends State<PhotoEditorScreen> {
  PickedInput? _input;
  List<int>? _dims;
  bool _decodeFailed = false;
  bool _busy = false;

  double _brightness = 100; // %
  double _contrast = 100; // %
  double _saturation = 100; // %
  int _quarter = 0;
  bool _flipH = false;
  bool _flipV = false;
  double _aspect = 0; // 0 = original
  double _scale = 100; // %
  String _format = 'jpg';
  double _quality = 90;

  @override
  void initState() {
    super.initState();
    _input = widget.input;
    if (_input != null) _loadDims();
  }

  Future<void> _loadDims() async {
    final bytes = _input!.bytes;
    final dims = await compute(_decodeInfo, bytes);
    if (!mounted || _input?.bytes != bytes) return;
    setState(() {
      _dims = dims;
      _decodeFailed = dims == null;
    });
  }

  Future<void> _pick() async {
    final picked = await pickOne(extensions: _imgExts);
    if (picked == null || !mounted) return;
    setState(() {
      _input = picked;
      _dims = null;
      _decodeFailed = false;
      _resetEdits();
    });
    _loadDims();
  }

  void _resetEdits() {
    _brightness = 100;
    _contrast = 100;
    _saturation = 100;
    _quarter = 0;
    _flipH = false;
    _flipV = false;
    _aspect = 0;
    _scale = 100;
  }

  List<double> get _matrix {
    final b = _brightness / 100;
    final c = _contrast / 100;
    final s = _saturation / 100;
    final k = b * c;
    final sr = (1 - s) * 0.299;
    final sg = (1 - s) * 0.587;
    final sb = (1 - s) * 0.114;
    final off = b * (1 - c) * 127.5;
    return [
      k * (sr + s),
      k * sg,
      k * sb,
      0,
      off,
      k * sr,
      k * (sg + s),
      k * sb,
      0,
      off,
      k * sr,
      k * sg,
      k * (sb + s),
      0,
      off,
      0,
      0,
      0,
      1,
      0,
    ];
  }

  (int, int)? get _outputDims {
    final d = _dims;
    if (d == null) return null;
    var w = d[0];
    var h = d[1];
    if (_quarter % 2 != 0) {
      final t = w;
      w = h;
      h = t;
    }
    if (_aspect > 0) {
      var cw = w;
      var ch = (cw / _aspect).round();
      if (ch > h) {
        ch = h;
        cw = (ch * _aspect).round();
      }
      w = cw;
      h = ch;
    }
    final s = _scale / 100;
    return (math.max(1, (w * s).round()), math.max(1, (h * s).round()));
  }

  Future<void> _export({required bool share}) async {
    final input = _input;
    if (input == null || _busy) return;
    setState(() => _busy = true);
    final bytes = await compute(_photoExport, <String, Object?>{
      'bytes': input.bytes,
      'quarter': _quarter,
      'flipH': _flipH,
      'flipV': _flipV,
      'aspect': _aspect,
      'scale': _scale / 100,
      'brightness': _brightness / 100,
      'contrast': _contrast / 100,
      'saturation': _saturation / 100,
      'format': _format,
      'quality': _quality.round(),
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (bytes == null) {
      snack(
        context,
        tr('تعذّر معالجة هذه الصورة', 'Could not process this image'),
      );
      return;
    }
    final name = '${baseName(input.name)}-edited.$_format';
    final mime = _format == 'png' ? 'image/png' : 'image/jpeg';
    if (share) {
      await shareBytes(bytes, name, mimeType: mime);
    } else {
      await saveBytes(context, bytes, name, mimeType: mime);
    }
  }

  @override
  Widget build(BuildContext context) {
    final input = _input;
    final out = _outputDims;
    return ToolScaffold(
      title: tr('محرر الصور', 'Photo Editor'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر صورة', 'Pick an image'),
            fileName: input?.name,
            onPick: _pick,
          ),
          _gap,
          if (_decodeFailed)
            _errorBox(
              tr(
                'تعذّر فكّ ترميز هذه الصورة. جرّب صورة أخرى بصيغة JPG أو PNG.',
                'This image could not be decoded. Try another JPG or PNG.',
              ),
            ),
          if (input != null && !_decodeFailed) ...[
            Glass(
              radius: 20,
              padding: const EdgeInsets.all(10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: AspectRatio(
                  aspectRatio: _previewAspect,
                  child: ColorFiltered(
                    colorFilter: ColorFilter.matrix(_matrix),
                    child: FittedBox(
                      fit: BoxFit.cover,
                      child: Transform.scale(
                        scaleX: _flipH ? -1 : 1,
                        scaleY: _flipV ? -1 : 1,
                        child: RotatedBox(
                          quarterTurns: _quarter,
                          child: Image.memory(
                            input.bytes,
                            gaplessPlayback: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _gapS,
            _infoLine(
              _dims == null
                  ? tr('جارٍ قراءة الأبعاد…', 'Reading dimensions…')
                  : '${tr('الأصلية', 'Original')}: ${_dims![0]}×${_dims![1]}'
                        ' • ${fmtBytes(input.bytes.length)}'
                        '${out == null ? '' : '  →  ${tr('الناتج', 'Output')}: ${out.$1}×${out.$2}'}',
            ),
            _gap,
            _title(tr('التعديلات', 'Adjustments')),
            LabeledSlider(
              label: tr('السطوع', 'Brightness'),
              value: _brightness,
              min: 50,
              max: 150,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _brightness = v),
            ),
            LabeledSlider(
              label: tr('التباين', 'Contrast'),
              value: _contrast,
              min: 50,
              max: 150,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _contrast = v),
            ),
            LabeledSlider(
              label: tr('التشبع', 'Saturation'),
              value: _saturation,
              min: 0,
              max: 200,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _saturation = v),
            ),
            _gapS,
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                GhostButton(
                  label: tr('تدوير ٩٠°', 'Rotate 90°'),
                  icon: Icons.rotate_right,
                  onTap: () => setState(() => _quarter = (_quarter + 1) % 4),
                ),
                GhostButton(
                  label: tr('قلب أفقي', 'Flip H'),
                  icon: Icons.flip,
                  onTap: () => setState(() => _flipH = !_flipH),
                ),
                GhostButton(
                  label: tr('قلب رأسي', 'Flip V'),
                  icon: Icons.swap_vert,
                  onTap: () => setState(() => _flipV = !_flipV),
                ),
                GhostButton(
                  label: tr('إعادة تعيين', 'Reset'),
                  icon: Icons.restart_alt,
                  onTap: () => setState(_resetEdits),
                ),
              ],
            ),
            _gap,
            _title(tr('قصّ بنسبة أبعاد (من المنتصف)', 'Crop aspect (center)')),
            SegControl<double>(
              options: [
                (0.0, tr('الأصلي', 'Original')),
                (1.0, '1:1'),
                (4 / 3, '4:3'),
                (16 / 9, '16:9'),
                (3 / 4, '3:4'),
              ],
              value: _aspect,
              onChanged: (v) => setState(() => _aspect = v),
            ),
            _gap,
            LabeledSlider(
              label: tr('حجم الناتج', 'Output scale'),
              value: _scale,
              min: 10,
              max: 100,
              divisions: 18,
              format: (v) => '${v.round()}%',
              onChanged: (v) => setState(() => _scale = v),
            ),
            _gapS,
            _title(tr('صيغة الحفظ', 'Save format')),
            SegControl<String>(
              options: const [('jpg', 'JPG'), ('png', 'PNG')],
              value: _format,
              onChanged: (v) => setState(() => _format = v),
            ),
            if (_format == 'jpg') ...[
              _gapS,
              LabeledSlider(
                label: tr('جودة JPG', 'JPG quality'),
                value: _quality,
                min: 10,
                max: 100,
                divisions: 18,
                format: (v) => '${v.round()}',
                onChanged: (v) => setState(() => _quality = v),
              ),
            ],
            _gap,
            if (_busy) ...[const LinearProgressIndicator(), _gap],
            _saveShareRow(
              enabled: !_busy && _dims != null,
              onSave: () => _export(share: false),
              onShare: () => _export(share: true),
            ),
          ],
        ],
      ),
    );
  }

  double get _previewAspect {
    if (_aspect > 0) return _aspect;
    final d = _dims;
    if (d == null || d[1] == 0) return 4 / 3;
    final a = d[0] / d[1];
    return _quarter % 2 != 0 ? 1 / a : a;
  }
}

// ---------------------------------------------------------------------------
// 2. Screenshot studio
// ---------------------------------------------------------------------------

class ScreenshotStudioScreen extends StatefulWidget {
  final PickedInput? input;
  const ScreenshotStudioScreen({super.key, this.input});
  @override
  State<ScreenshotStudioScreen> createState() => _ScreenshotStudioScreenState();
}

class _ScreenshotStudioScreenState extends State<ScreenshotStudioScreen> {
  final _boundaryKey = GlobalKey();
  final _caption = TextEditingController();
  PickedInput? _input;
  int _gradient = 0;
  double _padding = 28;
  double _radius = 18;
  bool _shadow = true;
  bool _captionWhite = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _input = widget.input;
  }

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final picked = await pickOne(extensions: _imgExts);
    if (picked == null || !mounted) return;
    setState(() => _input = picked);
  }

  Future<void> _export({required bool share}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await capturePng(_boundaryKey, pixelRatio: 3);
      if (!mounted) return;
      if (bytes == null) {
        snack(context, tr('تعذّر إنشاء الصورة', 'Could not render image'));
        return;
      }
      const name = 'screenshot-studio.png';
      if (share) {
        await shareBytes(bytes, name, mimeType: 'image/png');
      } else {
        await saveBytes(context, bytes, name, mimeType: 'image/png');
      }
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر إنشاء الصورة: $e', 'Render failed: $e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final input = _input;
    return ToolScaffold(
      title: tr('استوديو لقطات الشاشة', 'Screenshot Studio'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر لقطة شاشة', 'Pick a screenshot'),
            fileName: input?.name,
            onPick: _pick,
          ),
          _gap,
          if (input == null)
            _infoLine(
              tr(
                'اختر لقطة شاشة لوضعها على خلفية متدرجة مع تعليق.',
                'Pick a screenshot to place it on a gradient background '
                    'with a caption.',
              ),
            )
          else ...[
            RepaintBoundary(
              key: _boundaryKey,
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: _gradients[_gradient].colors,
                  ),
                ),
                padding: EdgeInsets.all(_padding),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(_radius),
                        boxShadow: _shadow
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.35),
                                  blurRadius: 28,
                                  offset: const Offset(0, 14),
                                ),
                              ]
                            : null,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(_radius),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 520),
                          child: Image.memory(
                            input.bytes,
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                          ),
                        ),
                      ),
                    ),
                    if (_caption.text.trim().isNotEmpty) ...[
                      const SizedBox(height: 18),
                      Text(
                        _caption.text.trim(),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _captionWhite
                              ? Colors.white
                              : const Color(0xFF1C1C1E),
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            _gap,
            _title(tr('الخلفية', 'Background')),
            _gradientSwatches(_gradient, (i) => setState(() => _gradient = i)),
            _gap,
            LabeledSlider(
              label: tr('الحشو حول الصورة', 'Padding'),
              value: _padding,
              min: 0,
              max: 80,
              format: (v) => '${v.round()}',
              onChanged: (v) => setState(() => _padding = v),
            ),
            LabeledSlider(
              label: tr('استدارة الزوايا', 'Corner radius'),
              value: _radius,
              min: 0,
              max: 48,
              format: (v) => '${v.round()}',
              onChanged: (v) => setState(() => _radius = v),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  tr('ظل', 'Shadow'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Switch(
                  value: _shadow,
                  onChanged: (v) => setState(() => _shadow = v),
                ),
              ],
            ),
            _gapS,
            TextField(
              controller: _caption,
              onChanged: (_) => setState(() {}),
              decoration: fieldDeco(
                tr('تعليق أسفل الصورة', 'Caption under the image'),
              ),
            ),
            _gapS,
            SegControl<bool>(
              options: [
                (true, tr('نص أبيض', 'White text')),
                (false, tr('نص داكن', 'Dark text')),
              ],
              value: _captionWhite,
              onChanged: (v) => setState(() => _captionWhite = v),
            ),
            _gap,
            if (_busy) ...[const LinearProgressIndicator(), _gap],
            _saveShareRow(
              enabled: !_busy,
              onSave: () => _export(share: false),
              onShare: () => _export(share: true),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Image compressor
// ---------------------------------------------------------------------------

Uint8List? _compressEncode(Map<String, Object?> a) {
  try {
    var image = img.decodeImage(a['bytes']! as Uint8List);
    if (image == null) return null;
    image = img.bakeOrientation(image);
    final maxWidth = a['maxWidth']! as int;
    if (maxWidth > 0 && image.width > maxWidth) {
      image = img.copyResize(
        image,
        width: maxWidth,
        interpolation: img.Interpolation.linear,
      );
    }
    final quality = a['quality']! as int;
    return switch (a['format']) {
      'png' => img.encodePng(image),
      'webp' => img.encodeWebP(image, lossless: false, quality: quality),
      _ => img.encodeJpg(image, quality: quality),
    };
  } catch (_) {
    return null;
  }
}

class ImageCompressorScreen extends StatefulWidget {
  final PickedInput? input;
  const ImageCompressorScreen({super.key, this.input});
  @override
  State<ImageCompressorScreen> createState() => _ImageCompressorScreenState();
}

class _ImageCompressorScreenState extends State<ImageCompressorScreen> {
  PickedInput? _input;
  List<int>? _dims;
  bool _decodeFailed = false;
  double _quality = 75;
  double _maxWidth = 1920;
  String _format = 'jpg';
  Uint8List? _result;
  bool _estimating = false;
  Timer? _debounce;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _input = widget.input;
    if (_input != null) _onInputChanged();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _pick() async {
    final picked = await pickOne(extensions: _imgExts);
    if (picked == null || !mounted) return;
    setState(() => _input = picked);
    _onInputChanged();
  }

  Future<void> _onInputChanged() async {
    final bytes = _input!.bytes;
    setState(() {
      _dims = null;
      _decodeFailed = false;
      _result = null;
    });
    final dims = await compute(_decodeInfo, bytes);
    if (!mounted || _input?.bytes != bytes) return;
    setState(() {
      _dims = dims;
      _decodeFailed = dims == null;
    });
    if (dims != null) _scheduleEstimate();
  }

  void _scheduleEstimate() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), _estimate);
  }

  Future<void> _estimate() async {
    final input = _input;
    if (input == null) return;
    final gen = ++_generation;
    setState(() => _estimating = true);
    final bytes = await compute(_compressEncode, <String, Object?>{
      'bytes': input.bytes,
      'maxWidth': _maxWidth.round(),
      'quality': _quality.round(),
      'format': _format,
    });
    if (!mounted || gen != _generation) return;
    setState(() {
      _estimating = false;
      _result = bytes;
      if (bytes == null) _decodeFailed = true;
    });
  }

  void _changed(VoidCallback update) {
    setState(() {
      update();
      _result = null;
    });
    _scheduleEstimate();
  }

  Future<void> _export({required bool share}) async {
    final result = _result;
    final input = _input;
    if (result == null || input == null) return;
    final name = '${baseName(input.name)}-compressed.$_format';
    final mime = switch (_format) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };
    if (share) {
      await shareBytes(result, name, mimeType: mime);
    } else {
      await saveBytes(context, result, name, mimeType: mime);
    }
  }

  @override
  Widget build(BuildContext context) {
    final input = _input;
    final result = _result;
    final savedPct = (input != null && result != null && input.bytes.isNotEmpty)
        ? (1 - result.length / input.bytes.length) * 100
        : null;
    return ToolScaffold(
      title: tr('ضغط الصور', 'Image Compressor'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر صورة', 'Pick an image'),
            fileName: input?.name,
            onPick: _pick,
          ),
          _gap,
          if (_decodeFailed)
            _errorBox(
              tr(
                'تعذّر فكّ ترميز هذه الصورة. جرّب صورة أخرى.',
                'This image could not be decoded. Try another image.',
              ),
            ),
          if (input != null && !_decodeFailed) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 300),
                child: Image.memory(
                  input.bytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                ),
              ),
            ),
            _gapS,
            _infoLine(
              _dims == null
                  ? tr('جارٍ قراءة الصورة…', 'Reading image…')
                  : '${_dims![0]}×${_dims![1]} • '
                        '${tr('الحجم الأصلي', 'Original size')}: '
                        '${fmtBytes(input.bytes.length)}',
            ),
            _gap,
            _title(tr('الصيغة', 'Format')),
            SegControl<String>(
              options: const [('jpg', 'JPG'), ('webp', 'WebP'), ('png', 'PNG')],
              value: _format,
              onChanged: (v) => _changed(() => _format = v),
            ),
            _gapS,
            if (_format != 'png')
              LabeledSlider(
                label: tr('الجودة', 'Quality'),
                value: _quality,
                min: 5,
                max: 100,
                divisions: 19,
                format: (v) => '${v.round()}',
                onChanged: (v) => _changed(() => _quality = v),
              )
            else
              _infoLine(
                tr(
                  'PNG بلا فقدان؛ صغّر العرض الأقصى لتقليل الحجم.',
                  'PNG is lossless; lower the max width to shrink it.',
                ),
              ),
            LabeledSlider(
              label: tr('العرض الأقصى', 'Max width'),
              value: _maxWidth,
              min: 320,
              max: 3840,
              divisions: 44,
              format: (v) => '${v.round()} px',
              onChanged: (v) => _changed(() => _maxWidth = v),
            ),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final w in [640, 1280, 1920, 2560, 3840])
                  _chip(
                    '$w',
                    _maxWidth.round() == w,
                    () => _changed(() => _maxWidth = w.toDouble()),
                  ),
              ],
            ),
            _gap,
            Glass(
              radius: 16,
              padding: const EdgeInsets.all(16),
              child: _estimating
                  ? Row(
                      children: [
                        const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          tr(
                            'جارٍ الترميز لحساب الحجم الحقيقي…',
                            'Encoding to measure the real size…',
                          ),
                        ),
                      ],
                    )
                  : Text(
                      result == null || savedPct == null
                          ? tr('لا نتيجة بعد', 'No result yet')
                          : '${fmtBytes(input.bytes.length)}  →  '
                                '${fmtBytes(result.length)}'
                                '   (${savedPct >= 0 ? '−' : '+'}'
                                '${savedPct.abs().toStringAsFixed(1)}%)',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
            ),
            _gap,
            _saveShareRow(
              enabled: result != null && !_estimating,
              onSave: () => _export(share: false),
              onShare: () => _export(share: true),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 4. Image converter
// ---------------------------------------------------------------------------

Uint8List? _convertEncode(Map<String, Object?> a) {
  try {
    var image = img.decodeImage(a['bytes']! as Uint8List);
    if (image == null) return null;
    image = img.bakeOrientation(image);
    final scale = a['scale']! as double;
    if (scale < 0.999) {
      image = img.copyResize(
        image,
        width: math.max(1, (image.width * scale).round()),
        interpolation: img.Interpolation.linear,
      );
    }
    final quality = a['quality']! as int;
    return switch (a['format']) {
      'png' => img.encodePng(image),
      'webp' => img.encodeWebP(image, lossless: false, quality: quality),
      'bmp' => img.encodeBmp(image),
      'gif' => img.encodeGif(image),
      _ => img.encodeJpg(image, quality: quality),
    };
  } catch (_) {
    return null;
  }
}

class ImageConverterScreen extends StatefulWidget {
  final PickedInput? input;
  const ImageConverterScreen({super.key, this.input});
  @override
  State<ImageConverterScreen> createState() => _ImageConverterScreenState();
}

class _ImageConverterScreenState extends State<ImageConverterScreen> {
  PickedInput? _input;
  List<int>? _dims;
  bool _decodeFailed = false;
  String _format = 'png';
  double _quality = 90;
  double _scale = 100;
  Uint8List? _result;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _input = widget.input;
    if (_input != null) _loadDims();
  }

  Future<void> _loadDims() async {
    final bytes = _input!.bytes;
    final dims = await compute(_decodeInfo, bytes);
    if (!mounted || _input?.bytes != bytes) return;
    setState(() {
      _dims = dims;
      _decodeFailed = dims == null;
    });
  }

  Future<void> _pick() async {
    final picked = await pickOne(extensions: _imgExts);
    if (picked == null || !mounted) return;
    setState(() {
      _input = picked;
      _dims = null;
      _decodeFailed = false;
      _result = null;
    });
    _loadDims();
  }

  void _changed(VoidCallback update) => setState(() {
    update();
    _result = null;
  });

  Future<void> _convert() async {
    final input = _input;
    if (input == null || _busy) return;
    setState(() => _busy = true);
    final bytes = await compute(_convertEncode, <String, Object?>{
      'bytes': input.bytes,
      'format': _format,
      'quality': _quality.round(),
      'scale': _scale / 100,
    });
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = bytes;
      if (bytes == null) _decodeFailed = true;
    });
    if (bytes == null) {
      snack(
        context,
        tr(
          'تعذّر تحويل هذه الصورة؛ ربما صيغتها غير مدعومة.',
          'Could not convert this image; its format may be unsupported.',
        ),
      );
    }
  }

  String get _mime => switch (_format) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'gif' => 'image/gif',
    _ => 'image/jpeg',
  };

  Future<void> _export({required bool share}) async {
    final result = _result;
    final input = _input;
    if (result == null || input == null) return;
    final name = '${baseName(input.name)}.$_format';
    if (share) {
      await shareBytes(result, name, mimeType: _mime);
    } else {
      await saveBytes(context, result, name, mimeType: _mime);
    }
  }

  @override
  Widget build(BuildContext context) {
    final input = _input;
    final result = _result;
    return ToolScaffold(
      title: tr('تحويل الصور', 'Image Converter'),
      child: ToolBody(
        children: [
          PickFileCard(
            label: tr('اختر صورة', 'Pick an image'),
            fileName: input?.name,
            onPick: _pick,
          ),
          _gap,
          if (_decodeFailed)
            _errorBox(
              tr(
                'تعذّر فكّ ترميز هذه الصورة؛ ربما صيغتها غير مدعومة '
                    '(مثل HEIC). جرّب JPG أو PNG.',
                'This image could not be decoded; its format may be '
                    'unsupported (e.g. HEIC). Try JPG or PNG.',
              ),
            ),
          if (input != null && !_decodeFailed) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: Image.memory(
                  input.bytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                ),
              ),
            ),
            _gapS,
            _infoLine(
              _dims == null
                  ? tr('جارٍ قراءة الصورة…', 'Reading image…')
                  : '${_dims![0]}×${_dims![1]} • '
                        '${fmtBytes(input.bytes.length)}'
                        '${input.ext.isEmpty ? '' : ' • ${input.ext.toUpperCase()}'}',
            ),
            _gap,
            _title(tr('الصيغة الهدف', 'Target format')),
            SegControl<String>(
              options: const [
                ('jpg', 'JPG'),
                ('png', 'PNG'),
                ('webp', 'WebP'),
                ('bmp', 'BMP'),
                ('gif', 'GIF'),
              ],
              value: _format,
              onChanged: (v) => _changed(() => _format = v),
            ),
            _gapS,
            if (_format == 'jpg' || _format == 'webp')
              LabeledSlider(
                label: tr('الجودة', 'Quality'),
                value: _quality,
                min: 5,
                max: 100,
                divisions: 19,
                format: (v) => '${v.round()}',
                onChanged: (v) => _changed(() => _quality = v),
              ),
            LabeledSlider(
              label: tr('تغيير الحجم', 'Resize'),
              value: _scale,
              min: 10,
              max: 100,
              divisions: 18,
              format: (v) => '${v.round()}%',
              onChanged: (v) => _changed(() => _scale = v),
            ),
            _gapS,
            PrimaryButton(
              label: tr('تحويل', 'Convert'),
              icon: Icons.swap_horiz,
              onTap: _busy || _dims == null ? null : _convert,
            ),
            if (_busy) ...[_gap, const LinearProgressIndicator()],
            if (result != null) ...[
              _gap,
              _infoLine(
                '${tr('حجم الناتج', 'Result size')}: '
                '${fmtBytes(result.length)} '
                '(${_format.toUpperCase()})',
              ),
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: Image.memory(
                    result,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => _infoLine(
                      tr(
                        'لا معاينة لهذه الصيغة، لكن الملف جاهز للحفظ.',
                        'No preview for this format, but the file is '
                            'ready to save.',
                      ),
                    ),
                  ),
                ),
              ),
              _gap,
              _saveShareRow(
                enabled: !_busy,
                onSave: () => _export(share: false),
                onShare: () => _export(share: true),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 5. Social image maker
// ---------------------------------------------------------------------------

class SocialImageScreen extends StatefulWidget {
  const SocialImageScreen({super.key});
  @override
  State<SocialImageScreen> createState() => _SocialImageScreenState();
}

class _SocialImageScreenState extends State<SocialImageScreen> {
  final _boundaryKey = GlobalKey();
  final _titleCtl = TextEditingController();
  final _subtitleCtl = TextEditingController();

  // (ar label, en label, width, height)
  static const _presets = <(String, String, int, int)>[
    ('منشور 1080×1080', 'Post 1080×1080', 1080, 1080),
    ('قصة 1080×1920', 'Story 1080×1920', 1080, 1920),
    ('رابط 1200×630', 'Link 1200×630', 1200, 630),
    ('عريض 1600×900', 'Wide 1600×900', 1600, 900),
  ];

  int _preset = 0;
  int _gradient = 2;
  Color? _solid;
  double _textSize = 64; // px at 1080 wide
  String _align = 'center';
  bool _whiteText = true;
  bool _busy = false;
  double _previewWidth = 320;

  @override
  void initState() {
    super.initState();
    _titleCtl.text = tr('عنوانك هنا', 'Your title here');
  }

  @override
  void dispose() {
    _titleCtl.dispose();
    _subtitleCtl.dispose();
    super.dispose();
  }

  Future<void> _export({required bool share}) async {
    if (_busy) return;
    final (_, _, w, h) = _presets[_preset];
    setState(() => _busy = true);
    try {
      final ratio = w / _previewWidth;
      final bytes = await capturePng(_boundaryKey, pixelRatio: ratio);
      if (!mounted) return;
      if (bytes == null) {
        snack(context, tr('تعذّر إنشاء الصورة', 'Could not render image'));
        return;
      }
      final name = 'social-${w}x$h.png';
      if (share) {
        await shareBytes(bytes, name, mimeType: 'image/png');
      } else {
        await saveBytes(context, bytes, name, mimeType: 'image/png');
      }
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر إنشاء الصورة: $e', 'Render failed: $e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (_, _, w, h) = _presets[_preset];
    final textAlign = switch (_align) {
      'start' => TextAlign.start,
      'end' => TextAlign.end,
      _ => TextAlign.center,
    };
    final crossAlign = switch (_align) {
      'start' => CrossAxisAlignment.start,
      'end' => CrossAxisAlignment.end,
      _ => CrossAxisAlignment.center,
    };
    final fg = _whiteText ? Colors.white : const Color(0xFF1C1C1E);

    return ToolScaffold(
      title: tr('صور التواصل', 'Social Images'),
      child: ToolBody(
        children: [
          _title(tr('مقاس اللوحة', 'Canvas size')),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (var i = 0; i < _presets.length; i++)
                _chip(
                  tr(_presets[i].$1, _presets[i].$2),
                  _preset == i,
                  () => setState(() => _preset = i),
                ),
            ],
          ),
          _gap,
          LayoutBuilder(
            builder: (context, constraints) {
              var pw = constraints.maxWidth;
              var ph = pw * h / w;
              const maxH = 560.0;
              if (ph > maxH) {
                ph = maxH;
                pw = ph * w / h;
              }
              _previewWidth = pw;
              final unit = pw / 1080; // preview px per design px
              return Center(
                child: RepaintBoundary(
                  key: _boundaryKey,
                  child: Container(
                    width: pw,
                    height: ph,
                    decoration: BoxDecoration(
                      color: _solid,
                      gradient: _solid == null
                          ? LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: _gradients[_gradient].colors,
                            )
                          : null,
                    ),
                    padding: EdgeInsets.all(72 * unit),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: crossAlign,
                      children: [
                        if (_titleCtl.text.trim().isNotEmpty)
                          Text(
                            _titleCtl.text.trim(),
                            textAlign: textAlign,
                            style: TextStyle(
                              color: fg,
                              fontSize: _textSize * unit,
                              fontWeight: FontWeight.w800,
                              height: 1.15,
                            ),
                          ),
                        if (_subtitleCtl.text.trim().isNotEmpty) ...[
                          SizedBox(height: 24 * unit),
                          Text(
                            _subtitleCtl.text.trim(),
                            textAlign: textAlign,
                            style: TextStyle(
                              color: fg.withValues(alpha: 0.85),
                              fontSize: _textSize * 0.45 * unit,
                              fontWeight: FontWeight.w500,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          _gapS,
          _infoLine('${tr('يُصدَّر بحجم', 'Exports at')} $w×$h PNG'),
          _gap,
          TextField(
            controller: _titleCtl,
            onChanged: (_) => setState(() {}),
            decoration: fieldDeco(tr('العنوان', 'Title')),
          ),
          _gapS,
          TextField(
            controller: _subtitleCtl,
            onChanged: (_) => setState(() {}),
            maxLines: 2,
            decoration: fieldDeco(tr('العنوان الفرعي', 'Subtitle')),
          ),
          _gap,
          LabeledSlider(
            label: tr('حجم النص', 'Text size'),
            value: _textSize,
            min: 28,
            max: 130,
            format: (v) => '${v.round()}',
            onChanged: (v) => setState(() => _textSize = v),
          ),
          SegControl<String>(
            options: [
              ('start', tr('بداية', 'Start')),
              ('center', tr('وسط', 'Center')),
              ('end', tr('نهاية', 'End')),
            ],
            value: _align,
            onChanged: (v) => setState(() => _align = v),
          ),
          _gapS,
          SegControl<bool>(
            options: [
              (true, tr('نص أبيض', 'White text')),
              (false, tr('نص داكن', 'Dark text')),
            ],
            value: _whiteText,
            onChanged: (v) => setState(() => _whiteText = v),
          ),
          _gap,
          _title(tr('خلفية متدرجة', 'Gradient background')),
          _gradientSwatches(
            _solid == null ? _gradient : -1,
            (i) => setState(() {
              _gradient = i;
              _solid = null;
            }),
          ),
          _gap,
          _title(tr('أو لون ثابت', 'Or a solid color')),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final c in _solids)
                PressScale(
                  onTap: () => setState(() => _solid = c),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: c,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _solid == c
                            ? kAccent
                            : Colors.white.withValues(alpha: 0.35),
                        width: _solid == c ? 3 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          _gap,
          if (_busy) ...[const LinearProgressIndicator(), _gap],
          _saveShareRow(
            enabled: !_busy,
            onSave: () => _export(share: false),
            onShare: () => _export(share: true),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 6. Gradient maker
// ---------------------------------------------------------------------------

class GradientScreen extends StatefulWidget {
  const GradientScreen({super.key});
  @override
  State<GradientScreen> createState() => _GradientScreenState();
}

class _GradientScreenState extends State<GradientScreen> {
  final _boundaryKey = GlobalKey();
  final List<Color> _stops = [
    const Color(0xFF5E5CE6),
    const Color(0xFFBF5AF2),
    const Color(0xFFFF2D78),
  ];
  int _stopCount = 2;
  int _selected = 0;
  double _angle = 135;
  bool _busy = false;

  List<Color> get _active => _stops.sublist(0, _stopCount);

  String get _css {
    final parts = <String>[];
    for (var i = 0; i < _stopCount; i++) {
      final pct = _stopCount == 1 ? 0 : (i * 100 / (_stopCount - 1)).round();
      parts.add('${_hexOf(_stops[i])} $pct%');
    }
    return 'background: linear-gradient(${_angle.round()}deg, '
        '${parts.join(', ')});';
  }

  (Alignment, Alignment) get _alignments {
    final rad = _angle * math.pi / 180;
    final dx = math.sin(rad);
    final dy = -math.cos(rad);
    return (Alignment(-dx, -dy), Alignment(dx, dy));
  }

  void _applyPreset(_Grad g) {
    setState(() {
      _stops[0] = g.colors.first;
      _stops[1] = g.colors.last;
      _stops[2] = Color.lerp(g.colors.first, g.colors.last, 0.5)!;
      _stopCount = 2;
      _selected = 0;
    });
  }

  Future<void> _export({required bool share}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await capturePng(_boundaryKey, pixelRatio: 3);
      if (!mounted) return;
      if (bytes == null) {
        snack(context, tr('تعذّر إنشاء الصورة', 'Could not render image'));
        return;
      }
      const name = 'gradient.png';
      if (share) {
        await shareBytes(bytes, name, mimeType: 'image/png');
      } else {
        await saveBytes(context, bytes, name, mimeType: 'image/png');
      }
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر إنشاء الصورة: $e', 'Render failed: $e'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (begin, end) = _alignments;
    final sel = _stops[_selected];
    final selArgb = sel.toARGB32();
    final r = (selArgb >> 16) & 255;
    final g = (selArgb >> 8) & 255;
    final b = selArgb & 255;

    void setChannel({int? nr, int? ng, int? nb}) {
      setState(() {
        _stops[_selected] = Color.fromARGB(255, nr ?? r, ng ?? g, nb ?? b);
      });
    }

    return ToolScaffold(
      title: tr('صانع التدرجات', 'Gradient Maker'),
      child: ToolBody(
        children: [
          RepaintBoundary(
            key: _boundaryKey,
            child: Container(
              height: 220,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: begin,
                  end: end,
                  colors: _active,
                ),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          ),
          _gap,
          _title(tr('إعدادات جاهزة', 'Presets')),
          _gradientSwatches(-1, (i) => _applyPreset(_gradients[i])),
          _gap,
          _title(tr('عدد نقاط اللون', 'Color stops')),
          SegControl<int>(
            options: [
              (2, tr('نقطتان', '2 stops')),
              (3, tr('ثلاث نقاط', '3 stops')),
            ],
            value: _stopCount,
            onChanged: (v) => setState(() {
              _stopCount = v;
              if (_selected >= v) _selected = v - 1;
            }),
          ),
          _gapS,
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (var i = 0; i < _stopCount; i++)
                PressScale(
                  onTap: () => setState(() => _selected = i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: i == _selected
                            ? kAccent
                            : Colors.white.withValues(alpha: 0.25),
                        width: i == _selected ? 2.5 : 0.7,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: _stops[i],
                            borderRadius: BorderRadius.circular(7),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${tr('نقطة', 'Stop')} ${i + 1} • '
                          '${_hexOf(_stops[i])}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          _gapS,
          LabeledSlider(
            label: tr('أحمر', 'Red'),
            value: r.toDouble(),
            min: 0,
            max: 255,
            format: (v) => '${v.round()}',
            onChanged: (v) => setChannel(nr: v.round()),
          ),
          LabeledSlider(
            label: tr('أخضر', 'Green'),
            value: g.toDouble(),
            min: 0,
            max: 255,
            format: (v) => '${v.round()}',
            onChanged: (v) => setChannel(ng: v.round()),
          ),
          LabeledSlider(
            label: tr('أزرق', 'Blue'),
            value: b.toDouble(),
            min: 0,
            max: 255,
            format: (v) => '${v.round()}',
            onChanged: (v) => setChannel(nb: v.round()),
          ),
          LabeledSlider(
            label: tr('الزاوية', 'Angle'),
            value: _angle,
            min: 0,
            max: 360,
            divisions: 72,
            format: (v) => '${v.round()}°',
            onChanged: (v) => setState(() => _angle = v),
          ),
          _gapS,
          _title('CSS'),
          OutputBox(text: _css, maxLines: 3),
          _gapS,
          GhostButton(
            label: tr('نسخ CSS', 'Copy CSS'),
            icon: Icons.copy,
            onTap: () => copyText(context, _css),
          ),
          _gap,
          if (_busy) ...[const LinearProgressIndicator(), _gap],
          _saveShareRow(
            enabled: !_busy,
            onSave: () => _export(share: false),
            onShare: () => _export(share: true),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 7. Color picker
// ---------------------------------------------------------------------------

class ColorPickerScreen extends StatefulWidget {
  const ColorPickerScreen({super.key});
  @override
  State<ColorPickerScreen> createState() => _ColorPickerScreenState();
}

class _ColorPickerScreenState extends State<ColorPickerScreen> {
  Color _color = kAccent;
  final _hexCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _hexCtl.text = _hexOf(_color);
  }

  @override
  void dispose() {
    _hexCtl.dispose();
    super.dispose();
  }

  (int, int, int) get _rgb {
    final v = _color.toARGB32();
    return ((v >> 16) & 255, (v >> 8) & 255, v & 255);
  }

  void _setColor(Color c, {bool updateHex = true}) {
    setState(() {
      _color = c;
      if (updateHex) _hexCtl.text = _hexOf(c);
    });
  }

  void _applyHex() {
    final parsed = ColorTools.parseHex(_hexCtl.text);
    if (parsed == null) {
      snack(
        context,
        tr(
          'صيغة Hex غير صحيحة؛ مثال: #0A84FF',
          'Invalid hex; example: #0A84FF',
        ),
      );
      return;
    }
    _setColor(Color.fromARGB(255, parsed.$1, parsed.$2, parsed.$3));
  }

  Widget _valueRow(String label, String value) {
    return Glass(
      radius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 15),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy, size: 19),
            tooltip: tr('نسخ', 'Copy'),
            onPressed: () => copyText(context, value),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (r, g, b) = _rgb;
    final hsl = HSLColor.fromColor(_color);
    final hex = ColorTools.hex(r, g, b);
    final luminance = _color.computeLuminance();
    final fg = luminance > 0.45 ? const Color(0xFF1C1C1E) : Colors.white;
    final palette = ColorTools.palette(r, g, b);

    return ToolScaffold(
      title: tr('منتقي الألوان', 'Color Picker'),
      child: ToolBody(
        children: [
          Container(
            height: 170,
            decoration: BoxDecoration(
              color: _color,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.3),
                width: 0.7,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              hex,
              style: TextStyle(
                color: fg,
                fontSize: 30,
                fontWeight: FontWeight.w800,
                fontFamily: 'monospace',
              ),
            ),
          ),
          _gap,
          _title('RGB'),
          LabeledSlider(
            label: tr('أحمر', 'Red'),
            value: r.toDouble(),
            min: 0,
            max: 255,
            format: (v) => '${v.round()}',
            onChanged: (v) => _setColor(Color.fromARGB(255, v.round(), g, b)),
          ),
          LabeledSlider(
            label: tr('أخضر', 'Green'),
            value: g.toDouble(),
            min: 0,
            max: 255,
            format: (v) => '${v.round()}',
            onChanged: (v) => _setColor(Color.fromARGB(255, r, v.round(), b)),
          ),
          LabeledSlider(
            label: tr('أزرق', 'Blue'),
            value: b.toDouble(),
            min: 0,
            max: 255,
            format: (v) => '${v.round()}',
            onChanged: (v) => _setColor(Color.fromARGB(255, r, g, v.round())),
          ),
          _gapS,
          _title('HSL'),
          LabeledSlider(
            label: tr('درجة اللون', 'Hue'),
            value: hsl.hue,
            min: 0,
            max: 360,
            format: (v) => '${v.round()}°',
            onChanged: (v) => _setColor(
              HSLColor.fromAHSL(1, v, hsl.saturation, hsl.lightness).toColor(),
            ),
          ),
          LabeledSlider(
            label: tr('التشبع', 'Saturation'),
            value: hsl.saturation * 100,
            min: 0,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) => _setColor(
              HSLColor.fromAHSL(1, hsl.hue, v / 100, hsl.lightness).toColor(),
            ),
          ),
          LabeledSlider(
            label: tr('الإضاءة', 'Lightness'),
            value: hsl.lightness * 100,
            min: 0,
            max: 100,
            format: (v) => '${v.round()}%',
            onChanged: (v) => _setColor(
              HSLColor.fromAHSL(1, hsl.hue, hsl.saturation, v / 100).toColor(),
            ),
          ),
          _gapS,
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _hexCtl,
                  onSubmitted: (_) => _applyHex(),
                  decoration: fieldDeco('HEX', hint: '#0A84FF'),
                ),
              ),
              const SizedBox(width: 12),
              PrimaryButton(
                label: tr('تطبيق', 'Apply'),
                icon: Icons.check,
                onTap: _applyHex,
              ),
            ],
          ),
          _gap,
          _valueRow('HEX', hex),
          _gapS,
          _valueRow('RGB', 'rgb($r, $g, $b)'),
          _gapS,
          _valueRow(
            'HSL',
            'hsl(${hsl.hue.round()}, '
                '${(hsl.saturation * 100).round()}%, '
                '${(hsl.lightness * 100).round()}%)',
          ),
          _gap,
          _title(tr('لوحة الألوان', 'Palette')),
          _infoLine(
            tr(
              'اضغط لونًا لتطبيقه، أو أيقونة النسخ لنسخ Hex.',
              'Tap a color to apply it, or the copy icon for its hex.',
            ),
          ),
          Row(
            children: [
              for (final (pr, pg, pb) in palette)
                Expanded(
                  child: Column(
                    children: [
                      PressScale(
                        onTap: () => _setColor(Color.fromARGB(255, pr, pg, pb)),
                        child: Container(
                          height: 56,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: Color.fromARGB(255, pr, pg, pb),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.3),
                              width: 0.7,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        ColorTools.hex(pr, pg, pb),
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.copy, size: 16),
                        tooltip: tr('نسخ', 'Copy'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            copyText(context, ColorTools.hex(pr, pg, pb)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
