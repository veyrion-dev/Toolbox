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

import 'tool_icons.dart';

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

  /// Pictogram showing what the tool does: the curated override when the
  /// catalogue icon was generic/repeated, otherwise the catalogue icon.
  IconData get pictogram => toolPictogramOverrides[id] ?? icon;

  ToolDef copyWith({Widget Function(PickedInput? input)? builder}) => ToolDef(
    id: id,
    nameAr: nameAr,
    nameEn: nameEn,
    descAr: descAr,
    descEn: descEn,
    category: category,
    icon: icon,
    keywords: keywords,
    builder: builder ?? this.builder,
  );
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

/// Category color system (v2.1.0): every category owns one distinct,
/// curated accent so tool types are distinguishable at a glance on the
/// glass theme. Each entry is (light-mode color, dark-mode color); the
/// light variant is deepened for contrast on pale glass, the dark variant
/// is brightened for the near-black glow background. Hues are spread
/// around the wheel (red, pink, orange, gold, brown, green, mint, teal,
/// blue, indigo, purple, slate) without rainbow clash.
const Map<String, (Color, Color)> categoryColors = {
  'images': (Color(0xFFD81B60), Color(0xFFFF5C8A)), // pink
  'pdf': (Color(0xFFC62828), Color(0xFFFF6B5E)), // red
  'developer': (Color(0xFF4F46C8), Color(0xFF8B8AFF)), // indigo
  'text': (Color(0xFF007A8A), Color(0xFF40C8E0)), // teal
  'data': (Color(0xFF1E8E3E), Color(0xFF30D158)), // green
  'media': (Color(0xFF8E44AD), Color(0xFFBF5AF2)), // purple
  'design': (Color(0xFFD35400), Color(0xFFFF9F0A)), // orange
  'business': (Color(0xFF96613D), Color(0xFFD2A679)), // brown
  'social': (Color(0xFF00897B), Color(0xFF3EDBB5)), // mint
  'files': (Color(0xFF546E7A), Color(0xFFA7C0D8)), // slate
  'utilities': (Color(0xFF0066D6), Color(0xFF409CFF)), // blue
  'security': (Color(0xFF9C6B00), Color(0xFFFFD60A)), // gold
};

Color categoryColorFor(String category, Brightness brightness) {
  final pair = categoryColors[category];
  if (pair == null) return kAccent;
  return brightness == Brightness.dark ? pair.$2 : pair.$1;
}

Color categoryColor(BuildContext context, String category) =>
    categoryColorFor(category, Theme.of(context).brightness);

/// Category display names (Arabic, English) and category pictograms.
const categoryNames = <String, (String, String, IconData)>{
  'images': ('الصور', 'Images', Icons.image_outlined),
  'pdf': ('PDF', 'PDF', Icons.picture_as_pdf_outlined),
  'data': ('البيانات', 'Data', Icons.table_chart_outlined),
  'developer': ('المطورون', 'Developer', Icons.code),
  'text': ('النصوص', 'Text', Icons.text_fields),
  'design': ('التصميم', 'Design', Icons.palette_outlined),
  'files': ('الملفات', 'Files', Icons.folder_outlined),
  'utilities': ('أدوات يومية', 'Utilities', Icons.handyman_outlined),
  'business': ('الأعمال', 'Business', Icons.business_center_outlined),
  'social': ('السوشيال', 'Social', Icons.ios_share),
  'security': ('الأمان', 'Security', Icons.shield_outlined),
  'media': ('الوسائط', 'Media', Icons.movie_outlined),
};

String categoryLabel(String category) {
  final entry = categoryNames[category];
  if (entry == null) return category;
  return tr(entry.$1, entry.$2);
}

/// Readable foreground on a filled category-color surface.
Color onCategoryColor(Color c) =>
    c.computeLuminance() > 0.42 ? const Color(0xFF1C1C1E) : Colors.white;

/// Carries the open tool down to its screen so the scaffold, buttons,
/// sliders and pickers can wear the tool's category color and header.
class ToolScope extends InheritedWidget {
  final ToolDef tool;
  const ToolScope({super.key, required this.tool, required super.child});

  static ToolDef? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ToolScope>()?.tool;

  @override
  bool updateShouldNotify(ToolScope oldWidget) => tool.id != oldWidget.tool.id;
}

/// Accent for the current tool screen, falling back to the app accent.
Color scopeAccent(BuildContext context) {
  final tool = ToolScope.maybeOf(context);
  return tool == null ? kAccent : categoryColor(context, tool.category);
}

/// Colored glass tile holding a tool's pictogram in its category color.
class ToolPictogramTile extends StatelessWidget {
  final ToolDef tool;
  final double size;
  const ToolPictogramTile({super.key, required this.tool, this.size = 46});

  @override
  Widget build(BuildContext context) {
    final color = categoryColor(context, tool.category);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: dark ? 0.34 : 0.22),
            color.withValues(alpha: dark ? 0.16 : 0.10),
          ],
        ),
        borderRadius: BorderRadius.circular(size * 0.30),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Icon(tool.pictogram, color: color, size: size * 0.54),
    );
  }
}

/// Small category label: colored dot + category name in its color.
class CategoryLabel extends StatelessWidget {
  final String category;
  final String label;
  const CategoryLabel({super.key, required this.category, required this.label});

  @override
  Widget build(BuildContext context) {
    final color = categoryColor(context, category);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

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

  /// Optional category accent: tints the fill and colors the hairline.
  final Color? accent;
  const Glass({
    super.key,
    required this.child,
    this.radius = 20,
    this.padding,
    this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final reduceTransparency =
        MediaQuery.maybeOf(context)?.accessibleNavigation ?? false;
    var fill = reduceTransparency
        ? (dark ? const Color(0xF21C1C1E) : const Color(0xF2FFFFFF))
        : (dark
              ? Colors.white.withValues(alpha: 0.10)
              : Colors.white.withValues(alpha: 0.65));
    if (accent != null) {
      fill = Color.alphaBlend(accent!.withValues(alpha: 0.07), fill);
    }
    final content = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color:
              accent?.withValues(alpha: 0.38) ??
              Colors.white.withValues(alpha: dark ? 0.16 : 0.55),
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
    final tool = ToolScope.maybeOf(context);
    final accent = scopeAccent(context);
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
                      child: Glass(
                        radius: 14,
                        padding: const EdgeInsets.all(9),
                        accent: tool == null ? null : accent,
                        child: Icon(
                          Icons.arrow_back_ios_new,
                          size: 18,
                          color: tool == null ? null : accent,
                        ),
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
              if (tool != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Glass(
                    radius: 18,
                    padding: const EdgeInsets.all(12),
                    accent: accent,
                    child: Row(
                      children: [
                        ToolPictogramTile(tool: tool, size: 50),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CategoryLabel(
                                category: tool.category,
                                label: categoryLabel(tool.category),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                tool.desc,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: Theme.of(context)
                                      .textTheme
                                      .bodyMedium
                                      ?.color
                                      ?.withValues(alpha: 0.78),
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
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
    final accent = scopeAccent(context);
    final fg = onCategoryColor(accent);
    return PressScale(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        decoration: BoxDecoration(
          color: enabled ? accent : accent.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, color: fg, size: 19),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  color: fg,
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
        accent: ToolScope.maybeOf(context) == null
            ? null
            : scopeAccent(context),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 19,
                color: ToolScope.maybeOf(context) == null
                    ? null
                    : scopeAccent(context),
              ),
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
        SliderTheme(
          data: SliderThemeData(
            activeTrackColor: scopeAccent(context),
            thumbColor: scopeAccent(context),
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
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
    final accent = scopeAccent(context);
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
                      color: accent,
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
                                color: o.$1 == value
                                    ? onCategoryColor(accent)
                                    : null,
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
        accent: ToolScope.maybeOf(context) == null
            ? null
            : scopeAccent(context),
        child: Row(
          children: [
            Icon(Icons.folder_open, color: scopeAccent(context), size: 28),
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
