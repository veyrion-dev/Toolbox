import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'catalogue.dart';
import 'core.dart';

const appVersion = '2.0.0';
const updateManifestUrl =
    'https://github.com/veyrion-dev/Toolbox/releases/latest/download/update.json';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppState.init();
  runApp(const ToolboxApp());
}

class ToolboxApp extends StatelessWidget {
  const ToolboxApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: AppState.locale,
      builder: (context, locale, _) {
        final ar = locale.languageCode == 'ar';
        ThemeData theme(Brightness b) => ThemeData(
          brightness: b,
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: kAccent, brightness: b),
          fontFamily: ar ? 'PlexArabic' : 'Inter',
          fontFamilyFallback: const ['PlexArabic', 'Inter'],
          scaffoldBackgroundColor: b == Brightness.dark
              ? Colors.black
              : Colors.white,
          sliderTheme: const SliderThemeData(
            activeTrackColor: kAccent,
            thumbColor: kAccent,
          ),
        );
        return MaterialApp(
          title: 'Toolbox',
          debugShowCheckedModeBanner: false,
          locale: locale,
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: theme(Brightness.light),
          darkTheme: theme(Brightness.dark),
          themeMode: ThemeMode.system,
          home: const Shell(),
        );
      },
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  static const _channel = MethodChannel('toolbox/intent');

  @override
  void initState() {
    super.initState();
    _checkIntent();
  }

  Future<void> _checkIntent() async {
    try {
      final path = await _channel.invokeMethod<String>('initialFile');
      if (path == null || path.isEmpty || !mounted) return;
      final f = File(path);
      if (!await f.exists()) return;
      final bytes = await f.readAsBytes();
      final name = path.split('/').last;
      final input = PickedInput(name, bytes);
      if (!mounted) return;
      Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => OpenWithScreen(input: input)));
    } catch (_) {
      // No intent file; normal launch.
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      const HomePage(),
      const ToolsPage(),
      const FavouritesPage(),
      const SettingsPage(),
    ];
    return Scaffold(
      body: Container(
        decoration: glowBg(context),
        child: Stack(
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 380),
              switchInCurve: Curves.easeOutBack,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0, 0.03),
                    end: Offset.zero,
                  ).animate(anim),
                  child: child,
                ),
              ),
              child: KeyedSubtree(key: ValueKey(_tab), child: pages[_tab]),
            ),
            PositionedDirectional(
              start: 18,
              end: 18,
              bottom: 14 + MediaQuery.of(context).padding.bottom,
              child: _GlassTabBar(
                index: _tab,
                onChanged: (i) => setState(() => _tab = i),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlassTabBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onChanged;
  const _GlassTabBar({required this.index, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final items = <(IconData, String)>[
      (Icons.home_outlined, tr('الرئيسية', 'Home')),
      (Icons.grid_view_outlined, tr('الأدوات', 'Tools')),
      (Icons.star_outline, tr('المفضلة', 'Favourites')),
      (Icons.settings_outlined, tr('الإعدادات', 'Settings')),
    ];
    return Glass(
      radius: 30,
      padding: const EdgeInsets.all(5),
      child: LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth / items.length;
          return Stack(
            children: [
              AnimatedPositionedDirectional(
                duration: const Duration(milliseconds: 460),
                curve: Curves.easeOutBack,
                start: w * index,
                top: 0,
                bottom: 0,
                width: w,
                child: Container(
                  decoration: BoxDecoration(
                    color: kAccent.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(25),
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < items.length; i++)
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChanged(i),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                items[i].$1,
                                size: 22,
                                color: i == index ? Colors.white : null,
                              ),
                              Text(
                                items[i].$2,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: i == index ? Colors.white : null,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

void openTool(BuildContext context, ToolDef tool, [PickedInput? input]) {
  AppState.markRecent(tool.id);
  Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => tool.builder(input)));
}

class ToolTile extends StatelessWidget {
  final ToolDef tool;
  final PickedInput? input;
  const ToolTile({super.key, required this.tool, this.input});
  @override
  Widget build(BuildContext context) {
    return PressScale(
      onTap: () => openTool(context, tool, input),
      child: Glass(
        radius: 20,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: kAccent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(tool.icon, color: kAccent, size: 24),
                ),
                const Spacer(),
                ValueListenableBuilder<Set<String>>(
                  valueListenable: AppState.favourites,
                  builder: (_, favs, _) => GestureDetector(
                    onTap: () => AppState.toggleFavourite(tool.id),
                    child: Icon(
                      favs.contains(tool.id) ? Icons.star : Icons.star_outline,
                      color: favs.contains(tool.id)
                          ? const Color(0xFFFFCC00)
                          : null,
                      size: 22,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              tool.name,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              tool.desc,
              style: TextStyle(
                fontSize: 13,
                color: Theme.of(context).textTheme.bodyMedium?.color
                    ?.withValues(alpha: 0.68),
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class ToolGrid extends StatelessWidget {
  final List<ToolDef> tools;
  final PickedInput? input;
  const ToolGrid({super.key, required this.tools, this.input});
  @override
  Widget build(BuildContext context) {
    if (tools.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          tr('لا أدوات هنا بعد', 'No tools here yet'),
          textAlign: TextAlign.center,
        ),
      );
    }
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      shrinkWrap: true,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 0.92,
      ),
      itemCount: tools.length,
      itemBuilder: (_, i) => StaggerIn(
        index: i,
        child: ToolTile(tool: tools[i], input: input),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final results = catalogue.where((t) => t.matches(_query)).toList();
    return SafeArea(
      bottom: false,
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
        children: [
          StaggerIn(
            index: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Toolbox',
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  tr(
                    '${catalogue.length} أداة تعمل على جهازك، دون إعلانات أو تتبع',
                    '${catalogue.length} tools on your device, no ads, no tracking',
                  ),
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyMedium?.color
                        ?.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          StaggerIn(
            index: 1,
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: fieldDeco(tr('ابحث عن أداة…', 'Search tools…'))
                  .copyWith(prefixIcon: const Icon(Icons.search)),
            ),
          ),
          const SizedBox(height: 14),
          StaggerIn(
            index: 2,
            child: PressScale(
              onTap: () async {
                final f = await pickOne();
                if (f != null && context.mounted) {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => OpenWithScreen(input: f)),
                  );
                }
              },
              child: Glass(
                radius: 20,
                padding: const EdgeInsets.all(18),
                child: Row(
                  children: [
                    const Icon(Icons.folder_open, color: kAccent, size: 30),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('افتح أي ملف', 'Open any file'),
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 17,
                            ),
                          ),
                          Text(
                            tr(
                              'سنقترح الأدوات المناسبة لنوعه',
                              'We will suggest the right tools for it',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right),
                  ],
                ),
              ),
            ),
          ),
          if (_query.isEmpty) ...[
            const SizedBox(height: 22),
            ValueListenableBuilder<List<String>>(
              valueListenable: AppState.recents,
              builder: (_, recents, _) {
                final tools = [
                  for (final id in recents)
                    ...catalogue.where((t) => t.id == id),
                ];
                if (tools.isEmpty) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('استخدمتها مؤخرًا', 'Recently used'),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    ToolGrid(tools: tools.take(4).toList()),
                    const SizedBox(height: 22),
                  ],
                );
              },
            ),
            Text(
              tr('كل الأدوات', 'All tools'),
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
          ],
          ToolGrid(tools: results),
        ],
      ),
    );
  }
}

class ToolsPage extends StatefulWidget {
  const ToolsPage({super.key});
  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  String? _cat;
  @override
  Widget build(BuildContext context) {
    final cats = categoryNames.keys
        .where((c) => catalogue.any((t) => t.category == c))
        .toList();
    final tools = _cat == null
        ? catalogue
        : catalogue.where((t) => t.category == _cat).toList();
    return SafeArea(
      bottom: false,
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
        children: [
          Text(
            tr('الأدوات', 'Tools'),
            style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                _chip(null, tr('الكل', 'All')),
                for (final c in cats)
                  _chip(c, tr(categoryNames[c]!.$1, categoryNames[c]!.$2)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          ToolGrid(tools: tools),
        ],
      ),
    );
  }

  Widget _chip(String? cat, String label) {
    final selected = _cat == cat;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: PressScale(
        onTap: () => setState(() => _cat = cat),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: selected ? kAccent : Colors.white.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.18),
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
      ),
    );
  }
}

class FavouritesPage extends StatelessWidget {
  const FavouritesPage({super.key});
  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: ValueListenableBuilder<Set<String>>(
        valueListenable: AppState.favourites,
        builder: (_, favs, _) {
          final tools = catalogue.where((t) => favs.contains(t.id)).toList();
          return ListView(
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
            children: [
              Text(
                tr('المفضلة', 'Favourites'),
                style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              if (tools.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 60),
                  child: Column(
                    children: [
                      const Icon(Icons.star_outline, size: 54),
                      const SizedBox(height: 12),
                      Text(
                        tr(
                          'اضغط نجمة أي أداة لتثبيتها هنا',
                          'Tap the star on any tool to pin it here',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              else
                ToolGrid(tools: tools),
            ],
          );
        },
      ),
    );
  }
}

class OpenWithScreen extends StatelessWidget {
  final PickedInput input;
  const OpenWithScreen({super.key, required this.input});
  @override
  Widget build(BuildContext context) {
    final tools = toolsForExtension(input.ext);
    return ToolScaffold(
      title: input.name,
      child: ToolBody(
        children: [
          Glass(
            radius: 16,
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                const Icon(Icons.insert_drive_file_outlined, color: kAccent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    input.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(fmtBytes(input.bytes.length)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            tr('افتح باستخدام', 'Open with'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          ToolGrid(tools: tools, input: input),
        ],
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _checking = false;
  String? _updateMsg;
  String? _apkUrl;
  Map<String, dynamic>? _manifest;

  Future<void> _checkUpdate() async {
    setState(() {
      _checking = true;
      _updateMsg = null;
      _apkUrl = null;
    });
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      final req = await client.getUrl(Uri.parse(updateManifestUrl));
      final res = await req.close();
      if (res.statusCode != 200) {
        throw Exception('HTTP ${res.statusCode}');
      }
      final body = await res.transform(utf8.decoder).join();
      final json = jsonDecode(body) as Map<String, dynamic>;
      final latest = json['version'] as String? ?? appVersion;
      if (_isNewer(latest, appVersion)) {
        _apkUrl = json['apkUrl'] as String?;
        _manifest = json;
        _updateMsg = tr(
          'يتوفر إصدار جديد: $latest',
          'A new version is available: $latest',
        );
      } else {
        _updateMsg = tr('أنت على أحدث إصدار', 'You are on the latest version');
      }
    } catch (e) {
      _updateMsg = tr(
        'تعذّر التحقق من التحديثات',
        'Could not check for updates',
      );
    }
    if (mounted) setState(() => _checking = false);
  }

  bool _isNewer(String a, String b) {
    final pa = a.split('.').map(int.tryParse).toList();
    final pb = b.split('.').map(int.tryParse).toList();
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? (pa[i] ?? 0) : 0;
      final y = i < pb.length ? (pb[i] ?? 0) : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  Future<File> _downloadTo(String url, String name) async {
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse(url));
    final res = await req.close();
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$name');
    final sink = file.openWrite();
    await res.pipe(sink);
    await sink.close();
    return file;
  }

  Future<void> _downloadAndInstall() async {
    final url = _apkUrl;
    if (url == null) return;
    setState(() => _checking = true);
    const delta = MethodChannel('com.ahmed.toolbox/delta_update');
    // Delta first: small patch from the installed version, verified hashes,
    // any failure falls back to the full APK.
    try {
      final patchUrl = _manifest?['patchUrl'] as String?;
      final fromVersion = _manifest?['patchFromVersion'] as String?;
      final apkSha = _manifest?['apkSha256'] as String?;
      if (patchUrl != null && fromVersion == appVersion && apkSha != null) {
        final patch = await _downloadTo(patchUrl, 'toolbox-update.patch');
        final patchSha = _manifest?['patchSha256'] as String?;
        if (patchSha != null) {
          final ok = await delta.invokeMethod<bool>('verifyFileSha256', {
            'path': patch.path,
            'expectedSha256': patchSha,
          });
          if (ok != true) throw Exception('patch hash mismatch');
        }
        final result = await delta.invokeMethod<Map<dynamic, dynamic>>(
          'applyPatch',
          {'patchPath': patch.path, 'expectedApkSha256': apkSha},
        );
        final rebuilt = result?['apkPath'] as String?;
        if (rebuilt == null) throw Exception('patch produced no APK');
        await delta.invokeMethod('installApk', {'path': rebuilt});
        if (mounted) setState(() => _checking = false);
        return;
      }
    } catch (_) {
      // fall through to full APK
    }
    try {
      final file = await _downloadTo(url, 'toolbox-update.apk');
      const channel = MethodChannel('toolbox/intent');
      await channel.invokeMethod('installApk', {'path': file.path});
    } catch (e) {
      if (mounted) {
        snack(context, tr('تعذّر تنزيل التحديث', 'Update download failed'));
      }
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
        children: [
          Text(
            tr('الإعدادات', 'Settings'),
            style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 18),
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('لغة التطبيق', 'App language'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                  ),
                ),
                const SizedBox(height: 12),
                ValueListenableBuilder<String>(
                  valueListenable: AppState.langMode,
                  builder: (_, mode, _) => SegControl<String>(
                    options: [
                      ('auto', tr('تلقائي', 'Auto')),
                      ('ar', 'العربية'),
                      ('en', 'English'),
                    ],
                    value: mode,
                    onChanged: (v) => AppState.setLangMode(v),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('التحديثات', 'Updates'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  tr(
                    'الإصدار الحالي $appVersion',
                    'Current version $appVersion',
                  ),
                ),
                if (_updateMsg != null) ...[
                  const SizedBox(height: 6),
                  Text(_updateMsg!),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: PrimaryButton(
                        label: _checking
                            ? tr('جارٍ التحقق…', 'Checking…')
                            : tr('التحقق من التحديثات', 'Check for updates'),
                        icon: Icons.system_update_outlined,
                        onTap: _checking ? null : _checkUpdate,
                      ),
                    ),
                    if (_apkUrl != null) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: GhostButton(
                          label: tr('تنزيل وتثبيت', 'Download & install'),
                          icon: Icons.download_outlined,
                          onTap: _checking ? null : _downloadAndInstall,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('الخصوصية', 'Privacy'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 17,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  tr(
                    'كل الأدوات تعمل على جهازك. لا إعلانات، لا تتبع، لا تحليلات، وملفاتك لا تغادر الهاتف. الإنترنت يُستخدم فقط للتحقق من التحديثات.',
                    'Every tool runs on your device. No ads, no tracking, no analytics, and your files never leave the phone. Internet is used only to check for updates.',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Glass(
            radius: 20,
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const Icon(Icons.handyman_outlined, color: kAccent, size: 30),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    tr(
                      'Toolbox $appVersion — ${catalogue.length} tools, all on your device.',
                      'Toolbox $appVersion — ${catalogue.length} tools, all on your device.'
                    ),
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
