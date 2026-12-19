import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../bridge/web_panel_shortcuts.dart';

import '../model/engine_session.dart';
import '../model/engine_workspace.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'chat_strings.dart';
import 'design/dsh_floating_panel.dart';
import 'design/dsh_transitions.dart';
import 'glass_panel.dart';
import 'session_list.dart';
import 'settings/account_footer.dart';
import '../theme/dsh_tokens.dart';

class SessionDeviceScope extends InheritedWidget {
  const SessionDeviceScope({
    super.key,
    required this.remoteName,
    required this.open,
    required super.child,
  });

  final String? remoteName;
  final VoidCallback open;

  static SessionDeviceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionDeviceScope>();

  @override
  bool updateShouldNotify(SessionDeviceScope oldWidget) =>
      remoteName != oldWidget.remoteName || open != oldWidget.open;
}

class SessionSidebarScope extends InheritedWidget {
  const SessionSidebarScope({
    super.key,
    required this.open,
    required this.onChanged,
    required super.child,
  });

  final bool open;
  final ValueChanged<bool> onChanged;

  static SessionSidebarScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionSidebarScope>();

  @override
  bool updateShouldNotify(SessionSidebarScope oldWidget) =>
      open != oldWidget.open || onChanged != oldWidget.onChanged;
}

/// The hosted drawer receives live grouping without coupling the ChatShell
/// to the workspace feed or its connection lifecycle.
class SessionWorkspaceScope extends InheritedWidget {
  const SessionWorkspaceScope({
    super.key,
    required this.catalog,
    required this.online,
    required this.error,
    required this.onCreate,
    this.onSetArchived,
    this.onSetPinned,
    this.archivePending = false,
    required super.child,
  });

  final EngineWorkspaceCatalog catalog;
  final bool online;
  final String? error;
  final ValueChanged<EngineWorkspace?>? onCreate;
  final Future<void> Function(EngineSession row, bool archived)? onSetArchived;

  /// Pins or unpins through the engine (workspace/pinSession).
  final Future<void> Function(EngineSession row, bool pinned)? onSetPinned;

  /// A session action (archive or pin) is in flight; row menus wait.
  final bool archivePending;

  static SessionWorkspaceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionWorkspaceScope>();

  @override
  bool updateShouldNotify(SessionWorkspaceScope oldWidget) => true;
}

/// Session navigation over the Host's real Session catalogue.
///
/// Top to bottom: the device capsule, 新建会话 as one plain row, the plugin web
/// panels (only when there are any), the list's line (count, search, archive,
/// refresh; the search field takes its place while searching), the list, then
/// the few entries that do not belong to "which session am I in" and the
/// account footer.
///
/// Rows carry a human title only — a Session identity or a working directory is
/// never rendered, because a person should not have to pick a technical handle.
class SessionDrawer extends StatefulWidget {
  const SessionDrawer({
    super.key,
    this.onNewSession,
    this.onOpenSettings,
    this.onShowcase,
    this.onOpenEngineSessions,
    this.onOpenSession,
    this.currentTitle,
    this.currentSessionId,
    this.sessions = const [],
    this.sessionsLoading = false,
    this.sessionsError,
    this.onRefreshSessions,
    this.isFixture = false,
    this.sessionsLabel = '连接本机引擎',
    this.onCollapse,
    this.now = DateTime.now,
  });

  final Future<bool> Function()? onNewSession;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onShowcase;
  final VoidCallback? onOpenEngineSessions;

  /// Opens one catalogue row. Null keeps the rows read-only.
  final ValueChanged<EngineSession>? onOpenSession;
  final String? currentTitle;

  /// Identity of the open Session, used only to mark the current row.
  final String? currentSessionId;
  final List<EngineSession> sessions;
  final bool sessionsLoading;
  final String? sessionsError;
  final VoidCallback? onRefreshSessions;
  final bool isFixture;
  final VoidCallback? onCollapse;

  /// A hosted Android conversation lists sessions in place, so the entry keeps
  /// its identity as the session list. The fixture preview keeps the older
  /// wording, where it really links to the host engine.
  final String sessionsLabel;

  /// The clock the row times are read against; tests pin it.
  final DateTime Function() now;

  @override
  State<SessionDrawer> createState() => _SessionDrawerState();
}

class _SessionDrawerState extends State<SessionDrawer> {
  bool _showArchived = false;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  /// The heading line has given way to the search field.
  bool _searching = false;

  // Web panels registered by plugins on this device. They live beside the
  // conversation list, never inside it: no pins, no rows, no session state.
  bool _panelsBound = false;
  bool _panelsRemote = false;
  WebPanelShortcutProvider? _panelProvider;
  List<WebPanelShortcut> _panels = const [];
  WebPanelLayout _layout = const WebPanelLayout();
  static const _panelLimit = 3;
  int _panelRequest = 0;
  String? _openingPanel;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _panelRequest++;
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A modal drawer mounts each time it opens, so this is the open refresh.
    // The persistent sidebar refreshes when the provider or device changes.
    final remote = SessionDeviceScope.maybeOf(context)?.remoteName != null;
    final provider = remote ? null : WebPanelShortcutScope.maybeOf(context);
    if (_panelsBound &&
        remote == _panelsRemote &&
        identical(provider, _panelProvider)) {
      return;
    }
    _panelsBound = true;
    _panelsRemote = remote;
    _panelProvider = provider;
    // Rows from another provider or device are never shown, not even briefly.
    _panels = const [];
    _layout = const WebPanelLayout();
    _openingPanel = null;
    unawaited(_loadPanels());
  }

  Future<void> _loadPanels() async {
    final request = ++_panelRequest;
    final provider = _panelProvider;
    if (provider == null) return;
    final saved = provider.readLayout();
    List<WebPanelShortcut> rows;
    try {
      rows = await provider.listShortcuts();
    } catch (_) {
      rows = const [];
    }
    final layout = await saved;
    // A late answer for a device or drawer that is gone is dropped.
    if (!mounted ||
        request != _panelRequest ||
        !identical(provider, _panelProvider)) {
      return;
    }
    final seen = <String>{};
    final next =
        [
          for (final row in rows)
            if (row.id.isNotEmpty &&
                row.label.trim().isNotEmpty &&
                seen.add(row.id))
              row,
        ]..sort(
          (a, b) => a.order == b.order
              ? a.id.compareTo(b.id)
              : a.order.compareTo(b.order),
        );
    setState(() {
      if (_panels.isEmpty) _layout = layout;
      _panels = _layout.arrange(next);
    });
  }

  void _saveLayout(WebPanelLayout layout) {
    setState(() {
      _layout = layout;
      _panels = layout.arrange(_panels);
    });
    unawaited(_panelProvider?.saveLayout(layout));
  }

  Future<void> _showPanels(VoidCallback dismissDrawer) async {
    final provider = _panelProvider;
    final rows = [..._panels];
    final strings = DshChatStrings.of(context);
    final type = DshTokens.of(context).text;
    final picked = await showDshBottomPanel<WebPanelShortcut>(
      context,
      builder: (sheet) => FloatingSheetInsets(
        child: GlassPanel(
          child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * .7),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    dense: true,
                    title: Text(strings.webPanels, style: TextStyle(fontSize: type.body)),
                    subtitle: rows.length > 1
                        ? Text(strings.reorderPanels, style: TextStyle(fontSize: type.meta))
                        : null,
                    trailing: IconButton(
                      tooltip: MaterialLocalizations.of(sheet).closeButtonTooltip,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => Navigator.pop(sheet),
                    ),
                  ),
                  Flexible(
                    child: StatefulBuilder(
                      builder: (context, refresh) => ReorderableListView.builder(
                        shrinkWrap: true,
                        buildDefaultDragHandles: false,
                        proxyDecorator: dshReorderProxy,
                        itemCount: rows.length,
                        onReorderItem: (from, to) {
                          if (!mounted || !identical(provider, _panelProvider)) return;
                          refresh(() => rows.insert(to, rows.removeAt(from)));
                          _saveLayout(WebPanelLayout(
                            ids: [for (final row in rows) row.id],
                            collapsed: _layout.collapsed,
                          ));
                        },
                        itemBuilder: (context, i) {
                          final row = rows[i];
                          return ListTile(
                            key: ValueKey('web-panel-option-${row.id}'),
                            dense: true,
                            minTileHeight: drawerTarget,
                            minVerticalPadding: 0,
                            minLeadingWidth: 20,
                            horizontalTitleGap: 8,
                            title: Text(row.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: type.label)),
                            leading: Text('${i + 1}', style: TextStyle(fontSize: type.meta)),
                            trailing: ReorderableDragStartListener(
                              key: ValueKey('web-panel-drag-${row.id}'),
                              index: i,
                              child: const SizedBox.square(
                                dimension: drawerTarget,
                                child: Icon(Icons.drag_handle_rounded, size: 18),
                              ),
                            ),
                            onTap: () => Navigator.pop(sheet, row),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted && picked != null && identical(provider, _panelProvider) &&
        _panels.any((row) => row.id == picked.id)) {
      await _openPanel(picked, dismissDrawer);
    }
  }

  /// Opens the host's registered panel by its stable ID only. The active
  /// conversation, the drawer state and the list are left exactly as they are.
  Future<void> _openPanel(
    WebPanelShortcut row,
    VoidCallback dismissDrawer,
  ) async {
    final provider = _panelProvider;
    if (provider == null || _panelsRemote || _openingPanel != null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = DshChatStrings.of(context).webPanelOpenFailed(row.label);
    setState(() => _openingPanel = row.id);
    var opened = false;
    try {
      opened = await provider.openShortcut(row.id);
    } catch (_) {
      opened = false;
    }
    if (!mounted || !identical(provider, _panelProvider)) return;
    setState(() => _openingPanel = null);
    if (opened) {
      dismissDrawer();
      return;
    }
    // Stay on the current native screen; the entry may have been withdrawn.
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(failed)));
    unawaited(_loadPanels());
  }

  @override
  void didUpdateWidget(covariant SessionDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentSessionId != widget.currentSessionId) {
      _showArchived = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final workspaces = SessionWorkspaceScope.maybeOf(context);
    final device = SessionDeviceScope.maybeOf(context);
    final scaffold = Scaffold.maybeOf(context);
    final strings = DshChatStrings.of(context);
    void dismissDrawer() {
      if (widget.onCollapse == null && scaffold?.mounted == true) {
        scaffold!.closeDrawer();
      }
    }

    final currentTitle = widget.currentTitle?.trim();
    final title = (currentTitle == null || currentTitle.isEmpty)
        ? '新的对话'
        : currentTitle;
    final archived = workspaces?.catalog.archived ?? const <String>{};
    final archivedCount = widget.sessions
        .where((row) => archived.contains(row.id))
        .length;
    final liveCount = widget.sessions.length - archivedCount;
    final showToggle = workspaces?.catalog.ready == true || _showArchived;
    final faint = TextStyle(
      color: palette.inkFaint,
      fontSize: DshTokens.of(context).text.meta,
    );
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : DshTokens.of(context).motion.base;
    return _frame(
      context,
      child: SafeArea(
        right: widget.onCollapse == null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top line: which device the list belongs to, and closing.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 6, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: device == null
                          ? null
                          : _deviceCapsule(context, device),
                    ),
                  ),
                  IconButton(
                    tooltip: widget.onCollapse == null
                        ? strings.closeSessionDrawer
                        : strings.hideSessionSidebar,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    color: palette.inkSoft,
                    onPressed: widget.onCollapse ?? dismissDrawer,
                  ),
                ],
              ),
            ),
            if (widget.isFixture)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 2),
                child: Text('本机演示 · 尚未连接真实引擎', style: faint),
              ),
            // The one large entry: start a conversation. A soft grey fill
            // sets it apart, with its own hand-drawn pencil.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
              child: TextButton(
                key: const ValueKey('drawer-new-session'),
                style: _rowStyle(context).copyWith(
                  backgroundColor: WidgetStatePropertyAll(
                    palette.ink.withValues(alpha: .08),
                  ),
                  shape: WidgetStatePropertyAll(
                    RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        DshTokens.of(context).radius.md,
                      ),
                    ),
                  ),
                  textStyle: WidgetStatePropertyAll(
                    Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontSize: DshTokens.of(context).text.body,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                onPressed: widget.onNewSession == null
                    ? null
                    : () async {
                        if (!await widget.onNewSession!() || !mounted) {
                          return;
                        }
                        if (_showArchived) {
                          setState(() => _showArchived = false);
                        }
                        _closeSearch();
                        dismissDrawer();
                      },
                child: const Row(
                  children: [
                    NewSessionPencil(key: ValueKey('new-session-icon')),
                    SizedBox(width: 12),
                    Expanded(child: Text('新建会话')),
                  ],
                ),
              ),
            ),
            if (!_panelsRemote && _panels.isNotEmpty && !_searching)
              _panelShortcuts(context, dismissDrawer),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
              child: Divider(height: 1, color: palette.line),
            ),
            // The list's own line: its name and count, or the search field
            // that takes its place while searching.
            AnimatedSwitcher(
              duration: motion,
              switchInCurve: DshTokens.of(context).motion.enter,
              switchOutCurve: DshTokens.of(context).motion.enter,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween(
                    begin: const Offset(0.04, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.centerLeft,
                children: [...previous, ?current],
              ),
              child: _searching
                  ? KeyedSubtree(
                      key: const ValueKey('sessions-search-line'),
                      child: _searchLine(context),
                    )
                  : Padding(
                      key: const ValueKey('sessions-heading-line'),
                      padding: const EdgeInsets.fromLTRB(22, 4, 6, 0),
                      child: Row(
                        children: [
                          // On a narrow drawer or with large text the heading
                          // gives way first; the actions keep their targets.
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _showArchived ? '已归档会话' : '会话',
                                    key: const ValueKey('sessions-heading'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: palette.inkFaint,
                                      fontSize: DshTokens.of(context)
                                          .text
                                          .label,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${_showArchived ? archivedCount : liveCount}',
                                  key: const ValueKey('sessions-count'),
                                  style: faint,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('sessions-search-open'),
                            tooltip: '搜索会话',
                            iconSize: 19,
                            color: palette.inkSoft,
                            onPressed: () => setState(() => _searching = true),
                            icon: const Icon(Icons.search_rounded),
                          ),
                          if (showToggle)
                            TextButton(
                              key: const ValueKey('sessions-archived-toggle'),
                              onPressed: () => setState(
                                () => _showArchived = !_showArchived,
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: palette.inkSoft,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                minimumSize: Size(
                                  0,
                                  DshDisplayScope.atLeastTarget(context, 36),
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _showArchived
                                        ? Icons.arrow_back_rounded
                                        : Icons.inventory_2_outlined,
                                    size: 15,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    _showArchived
                                        ? '返回会话'
                                        // A zero count is noise; the entry
                                        // stays so the archive is one tap away.
                                        : archivedCount == 0
                                        ? '归档'
                                        : '归档 $archivedCount',
                                    style: TextStyle(
                                      fontSize: DshTokens.of(context).text.meta,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (widget.onRefreshSessions != null)
                            IconButton(
                              key: const ValueKey('sessions-refresh'),
                              tooltip: widget.sessionsLoading ? '刷新中' : '刷新',
                              iconSize: 18,
                              color: palette.inkFaint,
                              onPressed: widget.sessionsLoading
                                  ? null
                                  : () {
                                      widget.onRefreshSessions!();
                                      unawaited(_loadPanels());
                                    },
                              icon: widget.sessionsLoading
                                  ? SizedBox.square(
                                      dimension: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: palette.inkFaint,
                                      ),
                                    )
                                  : const Icon(Icons.refresh_rounded),
                            ),
                        ],
                      ),
                    ),
            ),
            if (workspaces?.error case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 4),
                child: Text(
                  error,
                  style: TextStyle(
                    color: palette.bad,
                    fontSize: DshTokens.of(context).text.meta,
                  ),
                ),
              ),
            Expanded(
              child: SessionList(
                sessions: widget.sessions,
                currentSessionId: widget.currentSessionId,
                currentTitle: title,
                loading: widget.sessionsLoading,
                error: widget.sessionsError,
                onOpen: widget.onOpenSession,
                onRetry: widget.onRefreshSessions,
                catalog: workspaces?.catalog,
                online: workspaces?.online ?? false,
                onCreate: workspaces?.onCreate,
                onSetArchived: workspaces?.onSetArchived,
                onSetPinned: workspaces?.onSetPinned,
                actionPending: workspaces?.archivePending ?? false,
                onNavigate: dismissDrawer,
                showArchived: _showArchived,
                query: _search.text,
                now: widget.now,
              ),
            ),
            // 抽屉只留「新建会话 + 会话列表」：工具展示、引擎跳转这类入口
            // 不属于「我在哪个会话」，混进来只会让列表变矮。
            if (widget.onShowcase != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
                child: TextButton(
                  key: const ValueKey('tool-showcase'),
                  onPressed: () {
                    dismissDrawer();
                    widget.onShowcase!();
                  },
                  child: const Text('工具展示演示'),
                ),
              ),
            if (widget.onOpenEngineSessions != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 4),
                child: TextButton(
                  key: const ValueKey('engine-sessions'),
                  onPressed: () {
                    dismissDrawer();
                    widget.onOpenEngineSessions!();
                  },
                  child: Text(widget.sessionsLabel),
                ),
              ),
            // 外观与自然配色已经搬进「设置 · 个性化主题」，这里不再重复一份：
            // 同一个开关有两个入口，两边显示的当前值迟早会不一致。
            if (widget.onOpenSettings != null && device?.remoteName == null)
              AccountFooter(
                onOpenSettings: () {
                  dismissDrawer();
                  widget.onOpenSettings!();
                },
              ),
            if (widget.onOpenSettings != null && device?.remoteName != null)
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('本机设置'),
                onTap: () {
                  dismissDrawer();
                  widget.onOpenSettings!();
                },
              ),
            const Divider(height: 1),
          ],
        ),
      ),
    );
  }

  void _closeSearch() {
    _search.clear();
    _searchFocus.unfocus();
    if (_searching) setState(() => _searching = false);
  }

  /// A full-width, unfilled row: icon, label, room for a trailing mark.
  ButtonStyle _rowStyle(BuildContext context) {
    final palette = DshPalette.of(context);
    return TextButton.styleFrom(
      foregroundColor: palette.ink,
      disabledForegroundColor: palette.inkFaint,
      alignment: Alignment.centerLeft,
      minimumSize: Size.fromHeight(DshDisplayScope.minTargetOf(context)),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
      ),
    );
  }

  /// Which device the list belongs to, as a small capsule; a tap opens the
  /// device picker. The paint is small, the touch target is not.
  Widget _deviceCapsule(BuildContext context, SessionDeviceScope device) {
    final palette = DshPalette.of(context);
    final tokens = DshTokens.of(context);
    final name = device.remoteName ?? '本机';
    return Semantics(
      button: true,
      label: '切换设备，当前：$name',
      excludeSemantics: true,
      child: TextButton(
        key: const ValueKey('session-device'),
        onPressed: device.open,
        style: TextButton.styleFrom(
          foregroundColor: palette.ink,
          backgroundColor: palette.surface,
          shape: const StadiumBorder(),
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontSize: tokens.text.label,
            fontWeight: FontWeight.w600,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              device.remoteName == null
                  ? Icons.phone_android_rounded
                  : Icons.computer_rounded,
              size: 15,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                name,
                key: const ValueKey('session-device-name'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(Icons.expand_more_rounded, size: 17, color: palette.inkFaint),
          ],
        ),
      ),
    );
  }

  /// Plugin web panels, one row each, between 新建会话 and the list. The
  /// section exists only when the local host publishes a panel. A long
  /// registry scrolls inside its own few rows so the list keeps its room.
  Widget _panelShortcuts(BuildContext context, VoidCallback dismissDrawer) {
    final palette = DshPalette.of(context);
    final tokens = DshTokens.of(context);
    final strings = DshChatStrings.of(context);
    final target = MediaQuery.textScalerOf(context).scale(tokens.text.label) > 20
        ? DshDisplayScope.minTargetOf(context)
        : drawerTarget;
    final style = _rowStyle(context).copyWith(
      minimumSize: WidgetStatePropertyAll(Size(0, target)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
      textStyle: WidgetStatePropertyAll(
        Theme.of(context).textTheme.labelLarge
            ?.copyWith(fontSize: tokens.text.label, fontWeight: FontWeight.w400),
      ),
    );
    return Semantics(
      key: const ValueKey('web-panel-shortcuts'),
      container: true,
      explicitChildNodes: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    key: const ValueKey('web-panels-toggle'),
                    style: style,
                    onPressed: () => _saveLayout(WebPanelLayout(
                      ids: _layout.ids,
                      collapsed: !_layout.collapsed,
                    )),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            strings.webPanels,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.inkFaint,
                              fontSize: tokens.text.meta,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Icon(_layout.collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded,
                            size: 18, color: palette.inkFaint),
                      ],
                    ),
                  ),
                ),
                if (_panels.length > 1)
                  TextButton(
                    key: const ValueKey('web-panels-all'),
                    style: style.copyWith(
                      foregroundColor: WidgetStatePropertyAll(palette.ice),
                    ),
                    onPressed: _openingPanel == null ? () => _showPanels(dismissDrawer) : null,
                    child: Text('${strings.allPanels} (${_panels.length})'),
                  ),
              ],
            ),
            if (!_layout.collapsed)
              ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.sizeOf(context).height - target * 8)
                    .clamp(target, target * _panelLimit),
              ),
              child: SingleChildScrollView(
                key: const ValueKey('web-panel-shortcuts-scroll'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final row in _panels.take(_panelLimit))
                      Semantics(
                        button: true,
                        label: strings.openWebPanel(row.label),
                        excludeSemantics: true,
                        child: TextButton(
                          key: ValueKey('web-panel-${row.id}'),
                          onPressed: _openingPanel == null
                              ? () => unawaited(_openPanel(row, dismissDrawer))
                              : null,
                          style: style,
                          child: Row(
                            children: [
                              Icon(
                                Icons.dashboard_outlined,
                                size: 16,
                                color: palette.inkSoft,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  row.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (_openingPanel == row.id)
                                SizedBox.square(
                                  dimension: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: palette.inkFaint,
                                  ),
                                )
                              else
                                Icon(
                                  Icons.open_in_new_rounded,
                                  size: 14,
                                  color: palette.inkFaint,
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The search field that stands in for the list's heading while searching:
  /// it opens focused, filters by title as you type, and 取消 puts the heading
  /// back with the full list.
  Widget _searchLine(BuildContext context) {
    final palette = DshPalette.of(context);
    final tokens = DshTokens.of(context);
    final target = DshDisplayScope.minTargetOf(context);
    final inset = (target - 38) / 2;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 6, 0),
      child: Row(
        children: [
          Expanded(
            child: Stack(
              children: [
                // Only inset the paint; the field keeps the full hit area.
                Positioned.fill(
                  top: inset,
                  bottom: inset,
                  child: DecoratedBox(
                    key: const ValueKey('sessions-search-surface'),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(tokens.radius.pill),
                    ),
                  ),
                ),
                TextField(
                  key: const ValueKey('sessions-search'),
                  controller: _search,
                  focusNode: _searchFocus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  textAlignVertical: TextAlignVertical.center,
                  onSubmitted: (_) => _searchFocus.unfocus(),
                  style: TextStyle(
                    fontSize: tokens.text.label,
                    color: palette.ink,
                  ),
                  decoration: InputDecoration(
                    hintText: '搜索会话标题',
                    hintStyle: TextStyle(
                      fontSize: tokens.text.label,
                      color: palette.inkFaint,
                    ),
                    isDense: true,
                    filled: false,
                    contentPadding: EdgeInsets.symmetric(vertical: inset + 3),
                    prefixIconConstraints: BoxConstraints(
                      minWidth: 38,
                      minHeight: target,
                    ),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 17,
                      color: palette.inkFaint,
                    ),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            key: const ValueKey('sessions-search-clear'),
                            tooltip: '清除搜索',
                            icon: const Icon(Icons.cancel_rounded, size: 17),
                            color: palette.inkFaint,
                            onPressed: _search.clear,
                          ),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            key: const ValueKey('sessions-search-close'),
            onPressed: _closeSearch,
            style: TextButton.styleFrom(
              foregroundColor: palette.inkSoft,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: Size(0, target),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text('取消', style: TextStyle(fontSize: tokens.text.label)),
          ),
        ],
      ),
    );
  }

  Widget _frame(BuildContext context, {required Widget child}) {
    final palette = DshPalette.of(context);
    if (widget.onCollapse != null) {
      return Material(
        key: const ValueKey('session-sidebar'),
        color: palette.paperDeep,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: palette.line)),
          ),
          child: child,
        ),
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    return Drawer(
      width: width < 420 ? width * 0.84 : 320,
      backgroundColor: palette.paperDeep,
      shape: const RoundedRectangleBorder(),
      child: child,
    );
  }
}

/// The 新建会话 icon: a slanted pencil leaving a small wavy stroke, drawn
/// here rather than taken from the icon font. It follows the button's
/// foreground colour; the stroke under it is the accent blue while the
/// button is enabled.
class NewSessionPencil extends StatelessWidget {
  const NewSessionPencil({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color ?? DshPalette.of(context).ink;
    final enabled = color.a > .6;
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size.square(size),
        painter: _PencilPainter(
          ink: color,
          accent: enabled ? DshPalette.of(context).sendBlue : color,
        ),
      ),
    );
  }
}

class _PencilPainter extends CustomPainter {
  const _PencilPainter({required this.ink, required this.accent});

  final Color ink;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    // Drawn on a 24 by 24 grid.
    canvas.scale(size.width / 24);
    final pen = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final body = Path()
      ..moveTo(14.6, 4.6)
      ..lineTo(19.3, 9.3)
      ..lineTo(10.1, 18.4)
      ..lineTo(5.3, 19.1)
      ..lineTo(5.9, 14.2)
      ..close();
    canvas.drawPath(body, pen);
    canvas.drawLine(const Offset(12.4, 6.8), const Offset(17.1, 11.5), pen);
    final wave = Path()
      ..moveTo(12.6, 20.2)
      ..cubicTo(14.0, 18.6, 15.2, 21.4, 16.7, 19.9)
      ..cubicTo(17.9, 18.7, 19.0, 20.6, 20.4, 19.6);
    canvas.drawPath(
      wave,
      pen
        ..color = accent
        ..strokeWidth = 2.1,
    );
  }

  @override
  bool shouldRepaint(_PencilPainter old) =>
      old.ink != ink || old.accent != accent;
}
