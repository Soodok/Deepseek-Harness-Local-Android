import 'package:material_ui/material_ui.dart';

import '../model/engine_session.dart';
import '../model/engine_workspace.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'chat_strings.dart';
import 'overflow_title.dart';
import 'row_entrance.dart';
import 'session_time.dart';
import 'settings/account_footer.dart';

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
    this.archivePending = false,
    required super.child,
  });

  final EngineWorkspaceCatalog catalog;
  final bool online;
  final String? error;
  final ValueChanged<EngineWorkspace?>? onCreate;
  final Future<void> Function(EngineSession row, bool archived)? onSetArchived;
  final bool archivePending;

  static SessionWorkspaceScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionWorkspaceScope>();

  @override
  bool updateShouldNotify(SessionWorkspaceScope oldWidget) => true;
}

/// Session navigation over the Host's real Session catalogue.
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

  @override
  void didUpdateWidget(covariant SessionDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentSessionId != widget.currentSessionId) {
      _showArchived = false;
    }
  }

  @override
  Widget build(BuildContext context) {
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
    return _frame(
      context,
      child: SafeArea(
        right: widget.onCollapse == null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 品牌标题固定且克制；当前会话名称保留在列表首行，避免重复占据顶部。
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: OverflowTitle(
                      key: const ValueKey('drawer-title'),
                      text: 'DSH Mobile',
                      style: TextStyle(
                        color: DshPalette.of(context).ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: widget.onCollapse == null
                        ? strings.closeSessionDrawer
                        : strings.hideSessionSidebar,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: widget.onCollapse ?? dismissDrawer,
                  ),
                ],
              ),
            ),
            if (widget.isFixture)
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
                child: Text(
                  '本机演示 · 尚未连接真实引擎',
                  style: TextStyle(
                    color: DshPalette.of(context).inkFaint,
                    fontSize: 12,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextButton.icon(
                onPressed: widget.onNewSession == null
                    ? null
                    : () async {
                        if (!await widget.onNewSession!() || !mounted) return;
                        if (_showArchived) {
                          setState(() => _showArchived = false);
                        }
                        dismissDrawer();
                      },
                style: TextButton.styleFrom(
                  alignment: Alignment.centerLeft,
                  foregroundColor: DshPalette.of(context).ink,
                  disabledForegroundColor: DshPalette.of(context).inkFaint,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 12,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                icon: const Icon(Icons.edit_note_rounded, size: 21),
                label: const Text('新建会话'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 4, 22, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _showArchived ? '已归档会话' : '会话',
                      style: TextStyle(
                        color: DshPalette.of(context).inkFaint,
                        fontSize: 12,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  if (widget.onRefreshSessions != null)
                    SizedBox(
                      height: DshDisplayScope.atLeastTarget(context, 30),
                      child: TextButton(
                        key: const ValueKey('sessions-refresh'),
                        onPressed: widget.sessionsLoading
                            ? null
                            : widget.onRefreshSessions,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(
                          widget.sessionsLoading ? '刷新中…' : '刷新',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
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
                    color: DshPalette.of(context).bad,
                    fontSize: 12,
                  ),
                ),
              ),
            Expanded(
              child: _SessionList(
                sessions: widget.sessions,
                currentSessionId: widget.currentSessionId,
                currentTitle: title,
                loading: widget.sessionsLoading,
                error: widget.sessionsError,
                onOpen: widget.onOpenSession,
                onRetry: widget.onRefreshSessions,
                workspaceScope: workspaces,
                onNavigate: dismissDrawer,
                showArchived: _showArchived,
                onToggleArchived: () =>
                    setState(() => _showArchived = !_showArchived),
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

/// The catalogue rows plus their loading, empty, and failure states.
///
/// A failure keeps the retry entry instead of rendering an empty success: an
/// unreadable catalogue is reported as such.
class _SessionList extends StatefulWidget {
  const _SessionList({
    required this.sessions,
    required this.currentSessionId,
    required this.currentTitle,
    required this.loading,
    required this.error,
    required this.onOpen,
    required this.onRetry,
    required this.workspaceScope,
    required this.onNavigate,
    required this.showArchived,
    required this.onToggleArchived,
    required this.now,
  });

  final List<EngineSession> sessions;
  final String? currentSessionId;
  final String currentTitle;
  final bool loading;
  final String? error;
  final ValueChanged<EngineSession>? onOpen;
  final VoidCallback? onRetry;
  final SessionWorkspaceScope? workspaceScope;
  final VoidCallback onNavigate;
  final bool showArchived;
  final VoidCallback onToggleArchived;
  final DateTime Function() now;

  @override
  State<_SessionList> createState() => _SessionListState();
}

class _SessionListState extends State<_SessionList> {
  final _collapsed = <String>{};
  final _list = ScrollController();

  /// Rows built in the list's first frame rise in one after another; rows
  /// that arrive later (a new session, a scroll) appear settled.
  bool _entering = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _entering = false);
  }

  @override
  void dispose() {
    _list.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_SessionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showArchived != widget.showArchived && _list.hasClients) {
      _list.jumpTo(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final error = widget.error;
    if (error != null && widget.sessions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              error,
              key: const ValueKey('sessions-error'),
              style: TextStyle(color: palette.bad, fontSize: 12.5, height: 1.5),
            ),
            if (widget.onRetry != null)
              TextButton(
                key: const ValueKey('sessions-retry'),
                onPressed: widget.loading ? null : widget.onRetry,
                child: const Text('重试'),
              ),
          ],
        ),
      );
    }
    final scope = widget.workspaceScope;
    final showArchived = widget.showArchived;
    final workspaces = scope?.catalog.workspaces ?? const <EngineWorkspace>[];
    if (widget.sessions.isEmpty &&
        workspaces.isEmpty &&
        scope?.catalog.ready != true &&
        !showArchived) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 8),
        child: Text(
          widget.loading ? '正在读取会话…' : '还没有会话，新建一个就开始吧',
          style: TextStyle(color: palette.inkFaint, fontSize: 12.5),
        ),
      );
    }
    final byId = {for (final row in widget.sessions) row.id: row};
    final archived = scope?.catalog.archived ?? const <String>{};
    final listed = <String>{};
    final now = widget.now();
    final entries =
        <
          ({
            EngineWorkspace? workspace,
            EngineSession? session,
            SessionAge? age,
          })
        >[];
    if (showArchived) {
      entries.addAll(
        widget.sessions
            .where((row) => archived.contains(row.id))
            .map((row) => (workspace: null, session: row, age: null)),
      );
    } else {
      for (final workspace in workspaces) {
        entries.add((workspace: workspace, session: null, age: null));
        final collapsed = _collapsed.contains(workspace.id);
        for (final id in workspace.sessionIds) {
          final session = byId[id];
          if (session != null && !archived.contains(id) && listed.add(id)) {
            if (!collapsed) {
              entries.add((workspace: null, session: session, age: null));
            }
          }
        }
      }
      final ungrouped = widget.sessions.where(
        (row) => !archived.contains(row.id) && !listed.contains(row.id),
      );
      if (workspaces.isNotEmpty && ungrouped.isNotEmpty) {
        entries.add((workspace: null, session: null, age: null));
      }
      // Ungrouped sessions arrive newest first; a day heading goes in front
      // of each run. Workspace groups are already one level of structure.
      SessionAge? section;
      for (final row in ungrouped) {
        final age = sessionAge(row.updatedAt, now);
        if (age != section) {
          section = age;
          entries.add((workspace: null, session: null, age: age));
        }
        entries.add((workspace: null, session: row, age: null));
      }
    }
    final showToggle = scope?.catalog.ready == true || showArchived;
    return ListView.builder(
      key: const ValueKey('session-rows'),
      controller: _list,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      itemCount: (entries.isEmpty ? 1 : entries.length) + (showToggle ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0 && showToggle) {
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              key: const ValueKey('sessions-archived-toggle'),
              onPressed: widget.onToggleArchived,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                showArchived ? '返回会话' : '查看归档',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          );
        }
        if (entries.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(10),
            child: Text(
              showArchived ? '没有已归档的会话' : '没有未归档的会话',
              style: TextStyle(color: palette.inkFaint, fontSize: 12.5),
            ),
          );
        }
        final entryIndex = index - (showToggle ? 1 : 0);
        final entry = entries[entryIndex];
        final row = entry.session;
        if (entry.age case final age?) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(10, 14, 10, 4),
            child: Text(
              age.label,
              key: ValueKey('session-age-${age.name}'),
              style: TextStyle(
                color: palette.inkFaint,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          );
        }
        if (row == null) {
          final workspace = entry.workspace;
          final label = workspace?.title ?? '未分组';
          final create = scope?.online == true ? scope?.onCreate : null;
          final workspaceId = workspace?.id ?? 'ungrouped';
          final collapsed =
              workspace != null && _collapsed.contains(workspace.id);
          return Material(
            color: Colors.transparent,
            child: InkWell(
              key: ValueKey('workspace-collapse-' + workspaceId),
              onTap: workspace == null
                  ? null
                  : () => setState(() {
                      if (collapsed) {
                        _collapsed.remove(workspace.id);
                      } else {
                        _collapsed.add(workspace.id);
                      }
                    }),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    Icon(
                      collapsed
                          ? Icons.chevron_right_rounded
                          : Icons.expand_more_rounded,
                      size: 18,
                      color: palette.inkFaint,
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.inkFaint,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: ValueKey('new-session-workspace-' + workspaceId),
                      tooltip: '在「' + label + '」新建会话',
                      icon: const Icon(Icons.add_rounded, size: 18),
                      onPressed: create == null
                          ? null
                          : () {
                              widget.onNavigate();
                              create(workspace);
                            },
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        final current = row.id == widget.currentSessionId;
        final isArchived = archived.contains(row.id);
        final name = current && (row.title ?? '').trim().isEmpty
            ? widget.currentTitle
            : row.displayName;
        final calm = MediaQuery.disableAnimationsOf(context);
        final time = sessionTimeLabel(row.updatedAt, now);
        final faint = TextStyle(color: palette.inkFaint, fontSize: 11.5);
        return RowEntrance(
          key: ValueKey('entrance-session-' + row.id),
          animate: _entering,
          delay: Duration(milliseconds: 24 * entryIndex.clamp(0, 8)),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Material(
              color: current ? palette.surface : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      key: ValueKey('session-row-' + row.id),
                      borderRadius: BorderRadius.circular(9),
                      onTap:
                          widget.onOpen == null || !row.openable || isArchived
                          ? null
                          : () {
                              widget.onNavigate();
                              widget.onOpen!(row);
                            },
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 9, 10, 9),
                        child: Row(
                          children: [
                            // The open session's accent; it fades across when
                            // another session is opened.
                            AnimatedOpacity(
                              duration: calm
                                  ? Duration.zero
                                  : const Duration(milliseconds: 220),
                              opacity: current ? 1 : 0,
                              child: Container(
                                key: ValueKey('session-current-bar-' + row.id),
                                width: 3,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: palette.sendBlue,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      if (row.running)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            right: 6,
                                          ),
                                          child: _BreathingDot(
                                            key: ValueKey(
                                              'session-running-' + row.id,
                                            ),
                                            color: palette.ice,
                                          ),
                                        ),
                                      Expanded(
                                        child: OverflowTitle(
                                          text: name,
                                          style: TextStyle(
                                            color: current
                                                ? palette.ink
                                                : palette.inkSoft,
                                            fontSize: 14,
                                            fontWeight: current
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ),
                                      if (time != null)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            left: 8,
                                          ),
                                          child: Text(
                                            time,
                                            key: ValueKey(
                                              'session-time-${row.id}',
                                            ),
                                            style: faint,
                                          ),
                                        ),
                                      if (!row.openable)
                                        Tooltip(
                                          message: '该会话需要先在 Web 完成迁移',
                                          child: Icon(
                                            Icons.lock_clock_outlined,
                                            size: 15,
                                            color: palette.inkFaint,
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (row.running)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(
                                        '运行中',
                                        style: faint.copyWith(
                                          color: palette.ice,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (scope?.onSetArchived case final setArchived?)
                    PopupMenuButton<bool>(
                      key: ValueKey('session-archive-menu-' + row.id),
                      tooltip: '会话操作',
                      enabled: scope!.online && !scope.archivePending,
                      icon: const Icon(Icons.more_horiz_rounded, size: 20),
                      onSelected: (value) => setArchived(row, value),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: !isArchived,
                          child: Text(isArchived ? '取消归档' : '归档会话'),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A small dot that breathes while its session runs; still under reduced
/// motion.
class _BreathingDot extends StatefulWidget {
  const _BreathingDot({super.key, required this.color});

  final Color color;

  @override
  State<_BreathingDot> createState() => _BreathingDotState();
}

class _BreathingDotState extends State<_BreathingDot>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller
        ..stop()
        ..value = 1;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween<double>(begin: .35, end: 1).animate(_controller),
    child: SizedBox(
      width: 8,
      height: 8,
      child: DecoratedBox(
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    ),
  );
}
