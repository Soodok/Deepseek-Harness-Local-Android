import 'package:material_ui/material_ui.dart';

import '../model/engine_session.dart';
import '../model/engine_workspace.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'chat_strings.dart';
import 'session_list.dart';
import 'settings/account_footer.dart';
import '../theme/dsh_tokens.dart';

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
/// Top to bottom: a search box beside the new-session button, the section
/// line (count, refresh, archive), the list, then the few entries that do not
/// belong to "which session am I in" and the account footer.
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

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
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
    return _frame(
      context,
      child: SafeArea(
        right: widget.onCollapse == null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Line one: where you are (live or archived, how many) and the
            // list's own actions.
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 10, 6, 0),
              child: Row(
                children: [
                  // On a narrow drawer or with large text the heading gives
                  // way first; the actions keep their full touch targets.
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
                              color: palette.ink,
                              fontSize: DshTokens.of(context).text.cardTitle,
                              fontWeight: FontWeight.w700,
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
                  if (showToggle)
                    TextButton(
                      key: const ValueKey('sessions-archived-toggle'),
                      onPressed: () =>
                          setState(() => _showArchived = !_showArchived),
                      style: TextButton.styleFrom(
                        foregroundColor: palette.inkSoft,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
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
                                // A zero count is noise; the entry stays so
                                // the archive is always one tap away.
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
                          : widget.onRefreshSessions,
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
            // Line two: find one, or start one.
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
              child: Row(
                children: [
                  Expanded(child: _searchField(context)),
                  const SizedBox(width: 8),
                  TextButton.icon(
                    key: const ValueKey('drawer-new-session'),
                    // A plain action beside the search field: one filled box
                    // on the line is enough, and the field is the one to fill.
                    style: TextButton.styleFrom(
                      foregroundColor: palette.ink,
                      disabledForegroundColor: palette.inkFaint,
                      minimumSize: Size(
                        0,
                        DshDisplayScope.atLeastTarget(context, 42),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          DshTokens.of(context).radius.md,
                        ),
                      ),
                      textStyle: TextStyle(
                        fontSize: DshTokens.of(context).text.label,
                        fontWeight: FontWeight.w600,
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
                            _search.clear();
                            dismissDrawer();
                          },
                    icon: const Icon(Icons.edit_square, size: 17),
                    label: const Text('新建会话'),
                  ),
                ],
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
            if (widget.onOpenSettings != null)
              AccountFooter(
                onOpenSettings: () {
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

  /// Filters the current view (live or archived) by title as you type.
  Widget _searchField(BuildContext context) {
    final palette = DshPalette.of(context);
    return SizedBox(
      height: DshDisplayScope.atLeastTarget(context, 42),
      child: TextField(
        key: const ValueKey('sessions-search'),
        controller: _search,
        textInputAction: TextInputAction.search,
        style: TextStyle(
          fontSize: DshTokens.of(context).text.label,
          color: palette.ink,
        ),
        decoration: InputDecoration(
          hintText: '搜索会话',
          hintStyle: TextStyle(
            fontSize: DshTokens.of(context).text.label,
            color: palette.inkFaint,
          ),
          isDense: true,
          filled: true,
          fillColor: palette.surface,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 19,
            color: palette.inkFaint,
          ),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('sessions-search-clear'),
                  tooltip: '清除搜索',
                  icon: const Icon(Icons.close_rounded, size: 17),
                  color: palette.inkFaint,
                  onPressed: _search.clear,
                ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(
              DshTokens.of(context).radius.md,
            ),
            borderSide: BorderSide.none,
          ),
        ),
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
