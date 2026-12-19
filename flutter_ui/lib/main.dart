import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import 'src/bridge/host_bridge.dart';
import 'src/bridge/engine_sessions_stub.dart'
    if (dart.library.io) 'src/bridge/engine_sessions_native.dart';
import 'src/state/chat_controller.dart';
import 'src/theme/dsh_theme.dart';
import 'src/transport/fixture_transport.dart';
import 'src/ui/chat_shell.dart';
import 'src/ui/chat_strings.dart';
import 'src/ui/session_drawer.dart';
import 'src/ui/header_cards.dart';
import 'src/ui/launch_fade.dart';
import 'src/state/settings_controller.dart';
import 'src/theme/display_scale.dart';
import 'src/ui/settings/settings_scope.dart';
import 'src/ui/settings/settings_background.dart';
import 'src/ui/settings/settings_home.dart';
import 'src/model/settings_model.dart';
import 'src/bridge/settings_service_stub.dart'
    if (dart.library.io) 'src/bridge/settings_service_native.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Preserve the native window geometry when Flutter takes system-UI ownership.
  try {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)
        .timeout(LaunchFade.hostAckTimeout);
  } catch (_) {
    // Previews and unsupported platforms have no Android system bars.
  }
  // 外观必须在 runApp 之前读出来。
  //
  // 原先这里直接 runApp，_themeMode 的初始值是 ThemeMode.dark，用户保存的 light
  // 要等一个 MethodChannel 往返回来才生效 —— 于是冷启动的第一帧永远是深色
  // （实测中心像素 #151517），几百毫秒后才跳成浅色。从 Web 切过来时这段深色
  // 正好落在引擎冷启的空窗里，看起来就是「先黑一下再变白」。
  //
  // 这次读取就是一次 SharedPreferences 往返（毫秒级），换来首帧即正确的外观；
  // Web 预览下没有桥，readAppearance 返回 null，行为不变。
  final appearance = HostBridge.readAppearance();
  final cachedProfile = HostBridge.readCachedAccountProfile();
  // 入场底图：宿主在点击「切换原生对话」那一刻拍下的 Web 那一屏。
  // 它在冷启动那几秒里替我们挡住黑屏，起来后再由 LaunchFade 在自己这层淡掉。
  final backdrop = HostBridge.readBackdrop();
  final locale = HostBridge.readLocale();
  // The chrome is drawn with Flutter's own BackdropFilter/ImageFilter, so the
  // app no longer initializes a third-party glass renderer at startup.
  runApp(
    DshApp(
      initialAppearance: await appearance,
      initialProfile: await cachedProfile,
      backdrop: await backdrop,
      initialLocale: await locale,
    ),
  );
}

SystemUiOverlayStyle _transparentSystemBars(Brightness brightness) =>
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: brightness == Brightness.light
          ? Brightness.dark
          : Brightness.light,
      statusBarBrightness: brightness,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: brightness == Brightness.light
          ? Brightness.dark
          : Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    );

ThemeData _withTransparentSystemBars(ThemeData theme) => theme.copyWith(
  appBarTheme: theme.appBarTheme.copyWith(
    systemOverlayStyle: _transparentSystemBars(theme.brightness),
  ),
);

class DshApp extends StatefulWidget {
  const DshApp({
    super.key,
    this.preview = kIsWeb,
    this.initialAppearance,
    this.initialProfile,
    this.backdrop,
    this.initialLocale,
  });

  final bool preview;

  /// 启动前就读到的外观；非 null 时首帧直接用它，不再先画深色再改。
  final Map<String, Object?>? initialAppearance;
  final AccountProfile? initialProfile;

  /// 宿主拍下的 Web 那一屏：入场时盖在页面之上，再淡掉露出会话页。
  final Uint8List? backdrop;

  /// The Android app locale, read before the first Flutter frame.
  final String? initialLocale;

  @override
  State<DshApp> createState() => _DshAppState();
}

class _DshAppState extends State<DshApp> with WidgetsBindingObserver {
  late ChatController _controller;
  HostInfo? _hostInfo;
  late SettingsController _settings;
  String _settingsHostUrl = 'preview';
  int _hostReadEpoch = 0;
  Timer? _hostPoll;
  bool _hostResolved = false;
  Map<Object?, Object?>? _initialSettings;
  bool _initialSettingsResolved = false;
  bool _initialSettingsScheduled = false;
  bool _initialSettingsFramePending = false;
  ThemeMode _themeMode = ThemeMode.dark;
  DshMood _mood = DshMood.mist;
  DshDisplaySize _displaySize = DshDisplaySize.fallback;
  SettingsIndexLayout _settingsIndexLayout = SettingsIndexLayout.list;
  int _settingsIndexLayoutEpoch = 0;
  bool _sessionSidebarOpen = true;
  bool _sessionSidebarChanged = false;
  int _sessionSidebarWriteEpoch = 0;
  bool _headerSymbols = false;
  bool _headerSymbolsChanged = false;
  int _headerSymbolsWriteEpoch = 0;
  HeaderLayout _headerLayout = HeaderLayout.defaults;
  bool _headerLayoutChanged = false;
  int _headerLayoutWriteEpoch = 0;
  final _settingsBackground = SettingsBackgroundController();
  Locale? _locale;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _consumeInitialSettings();
    _locale = _localeFromWire(widget.initialLocale);
    // Web preview has no Android bridge; native hosts enter real engine sessions.
    _controller = ChatController(FixtureTransport());
    _settingsHostUrl = widget.preview ? 'preview' : 'unavailable';
    _settings = SettingsController(
      createSettingsService(
        widget.preview
            ? null
            : const HostInfo(
                webUrl: '',
                state: 'unavailable',
                available: false,
              ),
      ),
      initialProfile: widget.initialProfile,
    );
    _hostResolved = widget.preview;
    if (widget.preview) {
      unawaited(_settings.refresh());
    } else {
      _refreshHostInfo();
    }
    _applyInitialAppearance();
    _readAppearance();
    _readDisplaySize();
    unawaited(_readSettingsIndexLayout());
    unawaited(_settingsBackground.run('Get'));
  }

  Future<void> _consumeInitialSettings() async {
    final request = await HostBridge.consumeInitialSettings();
    if (!mounted) return;
    setState(() {
      if (request != null && request['destination'] is String) {
        _initialSettings = request;
      }
      _initialSettingsResolved = true;
    });
  }

  void _scheduleInitialSettings() {
    final request = _initialSettings;
    if (request == null ||
        _initialSettingsScheduled ||
        _initialSettingsFramePending) {
      return;
    }
    _initialSettingsFramePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _initialSettingsFramePending = false;
      final routeContext = _navigatorKey.currentContext;
      if (!mounted) return;
      if (routeContext == null || !routeContext.mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scheduleInitialSettings();
        });
        return;
      }
      _initialSettingsScheduled = true;
      final value = request['destination'] as String;
      if (value == 'home') {
        await showSettingsHome(routeContext);
      } else {
        final destination = SettingsDestination.values
            .where((item) => item.name == value)
            .firstOrNull;
        if (destination == null) {
          await showSettingsHome(routeContext);
        } else {
          final query = request['query'];
          await showSettingsDestination(
            routeContext,
            destination,
            initialSearch: query is String ? query : null,
          );
        }
      }
      if (mounted) await SystemNavigator.pop();
    });
  }

  Locale? _localeFromWire(String? value) {
    final code = value?.trim().toLowerCase();
    if (code == null || code.isEmpty) return null;
    // The Android app has Taiwan translations; Flutter still shares the zh strings.
    if (code == 'zh-tw') return const Locale('zh', 'TW');
    return Locale(code);
  }

  Future<void> _readLocale() async {
    if (widget.preview) return;
    final value = _localeFromWire(await HostBridge.readLocale());
    if (!mounted || value == null || value == _locale) return;
    setState(() => _locale = value);
  }

  int _appearanceEpoch = 0;

  /// Read at startup and on every resume: the native settings page (外观 →
  /// 显示大小) writes the same preference. A slow read must not overwrite a
  /// size the user has already picked in this run, so the epoch of the last
  /// local write wins.
  int _displayEpoch = 0;
  Future<void> _readDisplaySize() async {
    final epoch = _displayEpoch;
    final saved = await HostBridge.readDisplaySize();
    if (!mounted || epoch != _displayEpoch || saved == null) return;
    final size = DshDisplaySize.fromWire(saved);
    if (size == _displaySize) return;
    setState(() => _displaySize = size);
  }

  Future<void> _saveDisplaySize(DshDisplaySize size) async {
    ++_displayEpoch;
    final ok = await HostBridge.writeDisplaySize(size.wireValue);
    if (ok || !mounted) return;
    final context = _navigatorKey.currentContext;
    if (context != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('显示大小没能保存，重启后会恢复上一个选择')));
    }
  }

  /// 把 main() 里提前读到的外观落到状态上（在 initState 同步执行）。
  void _applyInitialAppearance() {
    final saved = widget.initialAppearance;
    if (saved == null) return;
    final mode = saved['mode'];
    final mood = saved['mood'];
    _themeMode =
        ThemeMode.values.where((m) => m.name == mode).firstOrNull ?? _themeMode;
    _mood = DshMood.values.where((m) => m.name == mood).firstOrNull ?? _mood;
    DshPalette.systemSeed = DshPalette.parseSeed(saved['systemAccent']);
    final sidebar = _boolFromWire(saved['sessionSidebarOpen']);
    if (sidebar != null) _sessionSidebarOpen = sidebar;
    final symbols = _boolFromWire(saved['headerSymbols']);
    if (symbols != null) _headerSymbols = symbols;
    if (saved['headerCards'] is String) {
      _headerLayout = HeaderLayout.parse(saved['headerCards']);
    }
  }

  bool? _boolFromWire(Object? value) {
    if (value is bool) return value;
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'true':
          return true;
        case 'false':
          return false;
      }
    }
    return null;
  }

  Future<void> _readAppearance() async {
    final epoch = _appearanceEpoch;
    final saved = await HostBridge.readAppearance();
    if (!mounted || epoch != _appearanceEpoch || saved == null) return;
    final mode = saved['mode'];
    final mood = saved['mood'];
    setState(() {
      _themeMode =
          ThemeMode.values.where((m) => m.name == mode).firstOrNull ??
          _themeMode;
      _mood = DshMood.values.where((m) => m.name == mood).firstOrNull ?? _mood;
      DshPalette.systemSeed = DshPalette.parseSeed(saved['systemAccent']);
      if (!_sessionSidebarChanged && saved.containsKey('sessionSidebarOpen')) {
        final sidebar = _boolFromWire(saved['sessionSidebarOpen']);
        if (sidebar != null) _sessionSidebarOpen = sidebar;
      }
      if (!_headerSymbolsChanged && saved.containsKey('headerSymbols')) {
        final symbols = _boolFromWire(saved['headerSymbols']);
        if (symbols != null) _headerSymbols = symbols;
      }
      if (!_headerLayoutChanged && saved['headerCards'] is String) {
        _headerLayout = HeaderLayout.parse(saved['headerCards']);
      }
    });
  }

  Future<void> _setSessionSidebar(bool open) async {
    if (_sessionSidebarOpen == open) return;
    final previous = _sessionSidebarOpen;
    final epoch = ++_sessionSidebarWriteEpoch;
    _sessionSidebarChanged = true;
    setState(() => _sessionSidebarOpen = open);
    final saved = await HostBridge.writeSessionSidebar(open);
    if (saved || !mounted || epoch != _sessionSidebarWriteEpoch) return;
    final persisted = await HostBridge.readAppearance();
    if (!mounted || epoch != _sessionSidebarWriteEpoch) return;
    final restored =
        _boolFromWire(persisted?['sessionSidebarOpen']) ?? previous;
    setState(() => _sessionSidebarOpen = restored);
    final context = _navigatorKey.currentContext;
    if (context != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('侧栏状态未能保存，已恢复原设置。')));
    }
  }

  Future<void> _setHeaderSymbols(bool symbols) async {
    if (_headerSymbols == symbols) return;
    final previous = _headerSymbols;
    final epoch = ++_headerSymbolsWriteEpoch;
    _headerSymbolsChanged = true;
    setState(() => _headerSymbols = symbols);
    final saved = await HostBridge.writeHeaderSymbols(symbols);
    if (saved || !mounted || epoch != _headerSymbolsWriteEpoch) return;
    final persisted = await HostBridge.readAppearance();
    if (!mounted || epoch != _headerSymbolsWriteEpoch) return;
    setState(
      () => _headerSymbols =
          _boolFromWire(persisted?['headerSymbols']) ?? previous,
    );
    final context = _navigatorKey.currentContext;
    if (context != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('顶栏显示方式未能保存，已恢复原设置。')));
    }
  }

  Future<void> _setHeaderLayout(HeaderLayout layout) async {
    if (_headerLayout == layout) return;
    final previous = _headerLayout;
    final epoch = ++_headerLayoutWriteEpoch;
    _headerLayoutChanged = true;
    setState(() => _headerLayout = layout);
    final saved = await HostBridge.writeHeaderCards(layout.encode());
    if (saved || !mounted || epoch != _headerLayoutWriteEpoch) return;
    final persisted = await HostBridge.readAppearance();
    if (!mounted || epoch != _headerLayoutWriteEpoch) return;
    final kept = persisted?['headerCards'];
    setState(
      () =>
          _headerLayout = kept is String ? HeaderLayout.parse(kept) : previous,
    );
    final context = _navigatorKey.currentContext;
    if (context != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('卡片设置未能保存，已恢复原设置。')));
    }
  }

  /// Remembers the front card. Unlike an edit, a failed write is not rolled
  /// back or announced: the deck simply opens on its first card next time.
  void _setHeaderFront(String id) {
    if (_headerLayout.front == id) return;
    final layout = _headerLayout.copyWith(front: id);
    ++_headerLayoutWriteEpoch;
    _headerLayoutChanged = true;
    setState(() => _headerLayout = layout);
    unawaited(HostBridge.writeHeaderCards(layout.encode()));
  }

  Future<void> _saveAppearance() async {
    ++_appearanceEpoch;
    final ok = await HostBridge.writeAppearance(_themeMode.name, _mood.name);
    if (!ok && mounted && _hostInfo != null) {
      final context = _navigatorKey.currentContext;
      if (context != null && context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('外观保存失败，请重试')));
      }
    }
  }

  final _navigatorKey = GlobalKey<NavigatorState>();

  Future<void> _readSettingsIndexLayout() async {
    final epoch = _settingsIndexLayoutEpoch;
    final saved = await HostBridge.readSettingsIndexLayout();
    if (!mounted || saved == null || epoch != _settingsIndexLayoutEpoch) return;
    final layout = SettingsIndexLayout.fromWire(saved);
    if (layout != _settingsIndexLayout) {
      setState(() => _settingsIndexLayout = layout);
    }
  }

  Future<void> _changeSettingsIndexLayout(SettingsIndexLayout layout) async {
    if (_settingsIndexLayout == layout) return;
    final epoch = ++_settingsIndexLayoutEpoch;
    setState(() => _settingsIndexLayout = layout);
    final saved = await HostBridge.writeSettingsIndexLayout(layout.name);
    if (saved ||
        !mounted ||
        widget.preview ||
        epoch != _settingsIndexLayoutEpoch) {
      return;
    }
    final context = _navigatorKey.currentContext;
    if (context != null && context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('未能保存设置布局，重新打开应用后可能恢复上一次选择。')),
      );
    }
  }

  void _refreshHostInfo({
    bool refreshSettings = true,
    bool refreshAccountOnResume = false,
  }) {
    final readEpoch = ++_hostReadEpoch;
    HostBridge.readEngineInfo().then((info) {
      if (!mounted || readEpoch != _hostReadEpoch) return;
      final key = info == null
          ? 'unavailable'
          : info.available && info.webUrl.isNotEmpty
          ? info.webUrl
          : 'unavailable';
      final changed = key != _settingsHostUrl;
      const unavailable = HostInfo(
        webUrl: '',
        state: 'unavailable',
        available: false,
      );
      final next = info ?? unavailable;
      if (!_hostResolved || changed || !next.hasSameSnapshot(_hostInfo)) {
        setState(() {
          if (changed) {
            final oldProfile = _settings.profile;
            final oldUsage = _settings.usage;
            _settings.dispose();
            _settingsHostUrl = key;
            _settings = SettingsController(
              createSettingsService(key == 'unavailable' ? unavailable : next),
              initialProfile: oldProfile,
              initialUsage: oldUsage,
            );
          }
          _hostResolved = true;
          _hostInfo = next;
        });
      }
      if (changed || refreshSettings)
        unawaited(_settings.refresh());
      else if (refreshAccountOnResume &&
          _settings.profile == null &&
          !_settings.busy &&
          !_settings.loading) {
        unawaited(_settings.refreshProfile());
      }
      if (_hostInfo != null && _hostPoll == null) _startHostPolling();
    });
  }

  void _startHostPolling() {
    _hostPoll?.cancel();
    _hostPoll = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _refreshHostInfo(refreshSettings: false),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !widget.preview) {
      _readLocale();
      _readDisplaySize();
      _refreshHostInfo(refreshSettings: false, refreshAccountOnResume: true);
      if (_hostInfo != null) _startHostPolling();
    } else {
      _hostPoll?.cancel();
      _hostPoll = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hostPoll?.cancel();
    _controller.dispose();
    _settings.dispose();
    _settingsBackground.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScope(
      controller: _settings,
      indexLayout: _settingsIndexLayout,
      onIndexLayoutChanged: (layout) =>
          unawaited(_changeSettingsIndexLayout(layout)),
      background: _settingsBackground,
      child: DshDisplayScope(
        size: _displaySize,
        onChanged: (value) {
          if (_displaySize == value) return;
          setState(() => _displaySize = value);
          unawaited(_saveDisplaySize(value));
        },
        child: DshAppearance(
          mode: _themeMode,
          mood: _mood,
          onMoodChanged: (value) {
            setState(() => _mood = value);
            unawaited(_saveAppearance());
          },
          onChanged: (mode) {
            setState(() => _themeMode = mode);
            unawaited(_saveAppearance());
          },
          child: MaterialApp(
            navigatorKey: _navigatorKey,
            title: 'DSH',
            theme: _withTransparentSystemBars(
              DshTheme.light(mood: _mood, displayFactor: _displaySize.factor),
            ),
            darkTheme: _withTransparentSystemBars(
              DshTheme.dark(mood: _mood, displayFactor: _displaySize.factor),
            ),
            themeMode: _themeMode,
            debugShowCheckedModeBanner: false,
            // The in-app size is applied above the navigator, so every pushed
            // route and overlay scales together, and below nothing that owns
            // state: the widget chain is identical at every size, so switching
            // never remounts routes, focus, drafts or scroll offsets.
            // Keep the handoff image in real window coordinates. Scaling it
            // inside DshDisplayCanvas would crop or magnify the host snapshot
            // when the user chooses compact/relaxed display size.
            builder: (context, child) => DshChatLocale(
              languageCode: _locale?.languageCode ?? 'zh',
              onLanguageChanged: (code) =>
                  setState(() => _locale = _localeFromWire(code)),
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: _transparentSystemBars(Theme.of(context).brightness),
                child: LaunchFade(
                  backdrop: widget.backdrop,
                  child: DshDisplayCanvas(
                    child: HeaderCardsScope(
                      symbols: _headerSymbols,
                      onChanged: (symbols) =>
                          unawaited(_setHeaderSymbols(symbols)),
                      layout: _headerLayout,
                      onLayoutChanged: (layout) =>
                          unawaited(_setHeaderLayout(layout)),
                      onFrontChanged: _setHeaderFront,
                      child: SessionSidebarScope(
                        open: _sessionSidebarOpen,
                        onChanged: (open) =>
                            unawaited(_setSessionSidebar(open)),
                        child: child ?? const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            home: Builder(
              builder: (context) {
                if (_hostResolved) _scheduleInitialSettings();
                // The host may report a settings destination before the
                // first frame; wait for that answer on Android. A web preview
                // has no host bridge, so it must never be held on the
                // spinner when no handler answers.
                if (!_initialSettingsResolved && !widget.preview) {
                  return const Scaffold(
                    body: Center(child: CircularProgressIndicator()),
                  );
                }
                if (_initialSettings != null) {
                  return const SizedBox.expand();
                }
                return !_hostResolved
                    ? const Scaffold(
                        body: Center(child: CircularProgressIndicator()),
                      )
                    : _hostInfo != null
                    ? buildEngineHome(_hostInfo!)
                    : ChatShell(
                        controller: _controller,
                        hostInfo: _hostInfo,
                        onOpenEngineSessions: _hostInfo?.available == true
                            ? () => showEngineSessions(context, _hostInfo!)
                            : null,
                        onOpenWebFallback: () async {
                          final opened = await HostBridge.openWebFallback();
                          if (!opened && context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Web 版入口由 Android HostBridge 提供。',
                                ),
                              ),
                            );
                          }
                        },
                      );
              },
            ),
          ),
        ),
      ),
    );
  }
}
