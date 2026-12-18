import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App-wide state: language, favourites, recents. Persisted locally only.
class AppState {
  static final ValueNotifier<String> langMode = ValueNotifier('auto');
  static final ValueNotifier<Locale> locale = ValueNotifier(const Locale('en'));
  static final ValueNotifier<Set<String>> favourites = ValueNotifier(
    <String>{},
  );
  static final ValueNotifier<List<String>> recents = ValueNotifier(<String>[]);
  static SharedPreferences? _prefs;

  static bool get isAr => locale.value.languageCode == 'ar';

  static Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    langMode.value = _prefs!.getString('langMode') ?? 'auto';
    favourites.value = (_prefs!.getStringList('favourites') ?? []).toSet();
    recents.value = _prefs!.getStringList('recents') ?? [];
    _applyLocale();
  }

  static void _applyLocale() {
    if (langMode.value == 'ar') {
      locale.value = const Locale('ar');
    } else if (langMode.value == 'en') {
      locale.value = const Locale('en');
    } else {
      final dev = ui.PlatformDispatcher.instance.locale.languageCode;
      locale.value = Locale(dev == 'ar' ? 'ar' : 'en');
    }
  }

  static Future<void> setLangMode(String mode) async {
    langMode.value = mode;
    _applyLocale();
    await _prefs?.setString('langMode', mode);
  }

  static Future<void> toggleFavourite(String id) async {
    final s = {...favourites.value};
    if (!s.remove(id)) s.add(id);
    favourites.value = s;
    await _prefs?.setStringList('favourites', s.toList());
  }

  static Future<void> markRecent(String id) async {
    final l = [id, ...recents.value.where((e) => e != id)];
    recents.value = l.take(12).toList();
    await _prefs?.setStringList('recents', recents.value);
  }
}

/// Bilingual string helper. Every user-visible label goes through this.
String tr(String ar, String en) => AppState.isAr ? ar : en;

class ToolDef {
  final String id;
  final String nameAr;
  final String nameEn;
  final String descAr;
  final String descEn;
  final String category; // images|pdf|data|developer|text|design|files|utilities|business|social|security
  final IconData icon;
  final String keywords;
  final Widget Function(PickedInput? input) builder;
  const ToolDef({
    required this.id,
    required this.nameAr,
    required this.nameEn,
    required this.descAr,
    required this.descEn,
    required this.category,
    required this.icon,
    required this.keywords,
    required this.builder,
  });
  String get name => tr(nameAr, nameEn);
  String get desc => tr(descAr, descEn);
  bool matches(String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return true;
    return nameAr.contains(s) ||
        nameEn.toLowerCase().contains(s) ||
        keywords.toLowerCase().contains(s) ||
        descAr.contains(s) ||
        descEn.toLowerCase().contains(s);
  }
}

class PickedInput {
  final String name;
  final Uint8List bytes;
  const PickedInput(this.name, this.bytes);
  String get ext =>
      name.contains('.') ? name.split('.').last.toLowerCase() : '';
}

Future<List<PickedInput>> pickInputs({
  List<String>? extensions,
  bool multiple = false,
}) async {
  final files = await FilePicker.pickFiles(
    type: extensions == null ? FileType.any : FileType.custom,
    allowedExtensions: extensions,
  );
  final out = <PickedInput>[];
  for (final f in files) {
    if (!multiple && out.isNotEmpty) break;
    final bytes = await f.readAsBytes();
    out.add(PickedInput(f.name, bytes));
  }
  return out;
}

Future<PickedInput?> pickOne({List<String>? extensions}) async {
  final l = await pickInputs(extensions: extensions);
  return l.isEmpty ? null : l.first;
}

void snack(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
  );
}

/// Save bytes through the system save dialog (SAF). Returns true if saved.
Future<bool> saveBytes(
  BuildContext context,
  Uint8List bytes,
  String fileName, {
  String? mimeType,
}) async {
  try {
    final uri = await FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType ?? 'application/octet-stream',
    );
    if (uri != null && context.mounted) {
      snack(context, tr('تم الحفظ', 'Saved'));
    }
    return uri != null;
  } catch (e) {
    if (context.mounted) {
      snack(context, tr('تعذّر الحفظ: $e', 'Save failed: $e'));
    }
    return false;
  }
}

Future<void> shareBytes(
  Uint8List bytes,
  String fileName, {
  String? mimeType,
}) async {
  final dir = await getTemporaryDirectory();
  final f = File('${dir.path}/$fileName');
  await f.writeAsBytes(bytes, flush: true);
  await SharePlus.instance.share(
    ShareParams(files: [XFile(f.path, mimeType: mimeType)]),
  );
}

Future<void> shareText(String text) =>
    SharePlus.instance.share(ShareParams(text: text));

Future<void> copyText(BuildContext context, String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) snack(context, tr('تم النسخ', 'Copied'));
}

String fmtBytes(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  if (n < 1024 * 1024 * 1024) {
    return '${(n / 1048576).toStringAsFixed(2)} MB';
  }
  return '${(n / 1073741824).toStringAsFixed(2)} GB';
}

String baseName(String name) =>
    name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;

/// Capture a RepaintBoundary as PNG bytes at [pixelRatio].
Future<Uint8List?> capturePng(GlobalKey key, {double pixelRatio = 3}) async {
  final ctx = key.currentContext;
  if (ctx == null) return null;
  final boundary = ctx.findRenderObject() as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: pixelRatio);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data?.buffer.asUint8List();
}

// ---------- Glass theme widgets ----------

const kAccent = Color(0xFF0A84FF);
const kAccent2 = Color(0xFF30D158);

BoxDecoration glowBg(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: dark
          ? const [Color(0xFF0B1226), Color(0xFF101A33), Color(0xFF0A1F1C)]
          : const [Color(0xFFEAF2FF), Color(0xFFF2F2F7), Color(0xFFE7F7EE)],
    ),
  );
}

/// Frosted glass surface with a mandatory opaque fallback when blur is off.
class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  const Glass({super.key, required this.child, this.radius = 20, this.padding});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final reduceTransparency =
        MediaQuery.maybeOf(context)?.accessibleNavigation ?? false;
    final fill = reduceTransparency
        ? (dark ? const Color(0xF21C1C1E) : const Color(0xF2FFFFFF))
        : (dark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.white.withValues(alpha: 0.65));
    final content = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.white.withValues(alpha: dark ? 0.16 : 0.55),
          width: 0.7,
        ),
      ),
      child: child,
    );
    if (reduceTransparency) return content;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: content,
      ),
    );
  }
}

/// Press feedback: scale 0.97 with spring-back, no ripple.
class PressScale extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const PressScale({super.key, required this.child, this.onTap});
  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  double _scale = 1;

  void _to(double target) {
    final from = _scale;
    _c.reset();
    final anim = Tween<double>(
      begin: from,
      end: target,
    ).animate(CurvedAnimation(parent: _c, curve: Curves.easeOutBack));
    void tick() => setState(() => _scale = anim.value);
    anim.addListener(tick);
    _c.forward().whenComplete(() => anim.removeListener(tick));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _to(0.97),
      onTapUp: (_) => _to(1),
      onTapCancel: () => _to(1),
      onTap: widget.onTap,
      child: Transform.scale(scale: _scale, child: widget.child),
    );
  }
}

/// Staggered entrance: fade + rise with spring curve.
class StaggerIn extends StatelessWidget {
  final int index;
  final Widget child;
  const StaggerIn({super.key, required this.index, required this.child});
  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 420 + (index.clamp(0, 12)) * 45),
      curve: Curves.easeOutBack,
      builder: (_, v, c) => Opacity(
        opacity: v.clamp(0, 1),
        child: Transform.translate(offset: Offset(0, 18 * (1 - v)), child: c),
      ),
      child: child,
    );
  }
}

class ToolScaffold extends StatelessWidget {
  final String title;
  final Widget child;
  final List<Widget> actions;
  const ToolScaffold({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
  });
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: glowBg(context),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                child: Row(
                  children: [
                    PressScale(
                      onTap: () => Navigator.of(context).maybePop(),
                      child: const Glass(
                        radius: 14,
                        padding: EdgeInsets.all(9),
                        child: Icon(Icons.arrow_back_ios_new, size: 18),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ...actions,
                  ],
                ),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class PrimaryButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  const PrimaryButton({super.key, required this.label, this.icon, this.onTap});
  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return PressScale(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        decoration: BoxDecoration(
          color: enabled ? kAccent : kAccent.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, color: Colors.white, size: 19),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class GhostButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  const GhostButton({super.key, required this.label, this.icon, this.onTap});
  @override
  Widget build(BuildContext context) {
    return PressScale(
      onTap: onTap,
      child: Glass(
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 19),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LabeledSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  const LabeledSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.format,
    required this.onChanged,
  });
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(format(value)),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

/// iOS-style segmented control with sliding capsule.
class SegControl<T> extends StatelessWidget {
  final List<(T, String)> options;
  final T value;
  final ValueChanged<T> onChanged;
  const SegControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  @override
  Widget build(BuildContext context) {
    final idx = options.indexWhere((o) => o.$1 == value);
    return Glass(
      radius: 14,
      padding: const EdgeInsets.all(3),
      child: LayoutBuilder(
        builder: (context, c) {
          final total = c.maxWidth.isFinite
              ? c.maxWidth
              : options.length * 76.0;
          final w = total / options.length;
          return SizedBox(
            width: total,
            child: Stack(
            children: [
              AnimatedPositionedDirectional(
                duration: const Duration(milliseconds: 380),
                curve: Curves.easeOutBack,
                start: w * (idx < 0 ? 0 : idx),
                top: 0,
                bottom: 0,
                width: w,
                child: Container(
                  decoration: BoxDecoration(
                    color: kAccent,
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
              ),
              Row(
                children: [
                  for (final o in options)
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChanged(o.$1),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          child: Text(
                            o.$2,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: o.$1 == value ? Colors.white : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
            ),
          );
        },
      ),
    );
  }
}

class OutputBox extends StatelessWidget {
  final String text;
  final int maxLines;
  const OutputBox({super.key, required this.text, this.maxLines = 12});
  @override
  Widget build(BuildContext context) {
    return Glass(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: SelectableText(
        text.isEmpty ? tr('لا ناتج بعد', 'No output yet') : text,
        maxLines: maxLines,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5),
      ),
    );
  }
}

InputDecoration fieldDeco(String label, {String? hint}) => InputDecoration(
  labelText: label,
  hintText: hint,
  filled: true,
  fillColor: Colors.white.withValues(alpha: 0.08),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(14),
    borderSide: BorderSide.none,
  ),
);

/// Standard scrollable tool body with bouncing overscroll.
class ToolBody extends StatelessWidget {
  final List<Widget> children;
  const ToolBody({super.key, required this.children});
  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
      children: [
        for (var i = 0; i < children.length; i++)
          StaggerIn(index: i, child: children[i]),
      ],
    );
  }
}

class PickFileCard extends StatelessWidget {
  final String label;
  final String? fileName;
  final VoidCallback onPick;
  const PickFileCard({
    super.key,
    required this.label,
    required this.fileName,
    required this.onPick,
  });
  @override
  Widget build(BuildContext context) {
    return PressScale(
      onTap: onPick,
      child: Glass(
        radius: 18,
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            const Icon(Icons.folder_open, color: kAccent, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    fileName ?? tr('لم يتم اختيار ملف', 'No file chosen'),
                    style: TextStyle(
                      color: Theme.of(context).textTheme.bodyMedium?.color
                          ?.withValues(alpha: 0.65),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right),
          ],
        ),
      ),
    );
  }
}
