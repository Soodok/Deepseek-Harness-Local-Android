import 'package:material_ui/material_ui.dart';

import '../model/engine_session.dart';
import '../model/engine_workspace.dart';
import '../theme/dsh_theme.dart';
import 'interaction_haptics.dart';
import 'overflow_title.dart';
import 'row_entrance.dart';
import 'session_time.dart';
import '../theme/dsh_tokens.dart';

/// How tall the drawer's small buttons are (a row's …, a group's +). Rows
/// and group headings are as tall as their buttons, so this sets the list's
/// rhythm.
///
/// A deliberate exception to the 48dp floor (DshDisplayScope.minTargetOf): at
/// 48 every row stood 50 apart and the list read sparse next to other chat
/// clients. The row itself is the main target and spans the full width; its
/// menu also opens on a long press, so the … can be 40 like the row.
const double drawerTarget = 40;

/// The buttons' width: narrower than tall, so titles keep the room.
const double _drawerButtonWidth = 40;

/// One line of the session list.
@immutable
sealed class SessionListEntry {
  const SessionListEntry();
}

/// A plain section title: 置顶, a day, or 搜索结果.
final class SessionSectionEntry extends SessionListEntry {
  const SessionSectionEntry(this.label, this.id);

  final String label;

  /// Stable across rebuilds; keys the heading.
  final String id;
}

/// A workspace (or the 未分组 group, [workspace] null) with how many live
/// sessions it holds.
final class SessionWorkspaceEntry extends SessionListEntry {
  const SessionWorkspaceEntry(
    this.workspace,
    this.count, {
    this.collapsed = false,
  });

  final EngineWorkspace? workspace;
  final int count;
  final bool collapsed;

  /// What the 未分组 group folds under in the collapsed set.
  static const ungroupedId = 'ungrouped';

  String get id => workspace?.id ?? ungroupedId;
}

final class SessionRowEntry extends SessionListEntry {
  const SessionRowEntry(this.session, {this.pinned = false});

  final EngineSession session;
  final bool pinned;
}

/// What the list shows, in order.
///
/// - Archive view: the archived sessions only, as the host orders them.
/// - A search: the matching sessions of the current view, flat, under one
///   result heading.
/// - Otherwise: pinned sessions first (most recently pinned first), then each
///   workspace with its members in host order, then the remaining sessions
///   under day headings. A session appears once, in the first place it fits.
List<SessionListEntry> sessionListEntries({
  required List<EngineSession> sessions,
  List<EngineWorkspace> workspaces = const [],
  Set<String> archived = const {},
  List<String> pinned = const [],
  Set<String> collapsed = const {},
  bool showArchived = false,
  String query = '',
  String Function(EngineSession)? nameOf,
  required DateTime now,
}) {
  final name = nameOf ?? (row) => row.displayName;
  final inView = [
    for (final row in sessions)
      if (archived.contains(row.id) == showArchived) row,
  ];
  final needle = query.trim().toLowerCase();
  final pinnedSet = pinned.toSet();
  if (needle.isNotEmpty) {
    final hits = [
      for (final row in inView)
        if (name(row).toLowerCase().contains(needle)) row,
    ];
    return [
      SessionSectionEntry('搜索结果 · ${hits.length}', 'section-search'),
      for (final row in hits)
        SessionRowEntry(
          row,
          pinned: !showArchived && pinnedSet.contains(row.id),
        ),
    ];
  }
  if (showArchived) return [for (final row in inView) SessionRowEntry(row)];

  final byId = {for (final row in inView) row.id: row};
  final listed = <String>{};
  final entries = <SessionListEntry>[];
  final pinnedRows = [
    for (final id in pinned)
      if (byId[id] case final row? when listed.add(id)) row,
  ];
  if (pinnedRows.isNotEmpty) {
    entries.add(const SessionSectionEntry('置顶', 'section-pinned'));
    for (final row in pinnedRows) {
      entries.add(SessionRowEntry(row, pinned: true));
    }
  }
  for (final workspace in workspaces) {
    final members = [
      for (final id in workspace.sessionIds)
        if (byId[id] case final row? when listed.add(id)) row,
    ];
    // A pinned member is shown above the groups but still belongs here, so
    // it counts: the header says how big the workspace is, not how many rows
    // happen to sit under it.
    final count = workspace.sessionIds.where(byId.containsKey).toSet().length;
    final folded = collapsed.contains(workspace.id);
    entries.add(SessionWorkspaceEntry(workspace, count, collapsed: folded));
    if (!folded) {
      for (final row in members) {
        entries.add(SessionRowEntry(row));
      }
    }
  }
  final rest = [
    for (final row in inView)
      if (!listed.contains(row.id)) row,
  ];
  if (workspaces.isNotEmpty && rest.isNotEmpty) {
    final folded = collapsed.contains(SessionWorkspaceEntry.ungroupedId);
    entries.add(SessionWorkspaceEntry(null, rest.length, collapsed: folded));
    if (folded) return entries;
  }
  // Sessions arrive newest first; a day heading goes in front of each run.
  SessionAge? section;
  for (final row in rest) {
    final age = sessionAge(row.updatedAt, now);
    if (age != section) {
      section = age;
      entries.add(SessionSectionEntry(age.label, 'age-${age.name}'));
    }
    entries.add(SessionRowEntry(row));
  }
  return entries;
}

/// A row action from the session menu.
enum SessionAction { pin, unpin, archive, unarchive }

class SessionSectionHeading extends StatelessWidget {
  const SessionSectionHeading({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      child: Text(
        label,
        style: TextStyle(
          color: palette.inkFaint,
          fontSize: DshTokens.of(context).text.meta,
          fontWeight: FontWeight.w600,
          letterSpacing: .3,
        ),
      ),
    );
  }
}

class SessionWorkspaceHeading extends StatelessWidget {
  const SessionWorkspaceHeading({
    super.key,
    required this.entry,
    required this.onToggle,
    required this.onCreate,
  });

  final SessionWorkspaceEntry entry;

  /// Null when the group cannot fold.
  final VoidCallback? onToggle;
  final VoidCallback? onCreate;

  /// The folder icon and the gap after it; a group's rows indent by both.
  static const double iconSize = 17, iconGap = 8;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final workspace = entry.workspace;
    final label = workspace?.title ?? '未分组';
    final id = entry.id;
    final calm = MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('workspace-collapse-$id'),
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
          onTap: onToggle,
          child: Padding(
            // The folder icon sits on the section headings' left edge.
            padding: const EdgeInsets.only(left: 12),
            child: Row(
              children: [
                Icon(
                  workspace == null
                      ? Icons.inbox_outlined
                      : entry.collapsed
                      ? Icons.folder_outlined
                      : Icons.folder_open_outlined,
                  size: iconSize,
                  color: palette.inkFaint,
                ),
                const SizedBox(width: iconGap),
                // The name takes all the room the buttons leave, on one line,
                // so every group's + and chevron line up on the right.
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          key: ValueKey('workspace-title-$id'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.inkSoft,
                            fontSize: DshTokens.of(context).text.meta,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${entry.count}',
                        style: TextStyle(
                          color: palette.inkFaint,
                          fontSize: DshTokens.of(context).text.meta,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: ValueKey('new-session-workspace-$id'),
                  tooltip: '在「$label」新建会话',
                  icon: const Icon(Icons.add_rounded, size: 18),
                  color: palette.inkFaint,
                  onPressed: onCreate,
                  padding: EdgeInsets.zero,
                  style: IconButton.styleFrom(
                    fixedSize: Size(_drawerButtonWidth, drawerTarget),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                if (onToggle != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: AnimatedRotation(
                      turns: entry.collapsed ? -.25 : 0,
                      duration: calm
                          ? Duration.zero
                          : DshTokens.of(context).motion.base,
                      curve: DshTokens.of(context).motion.enter,
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 18,
                        color: palette.inkFaint,
                      ),
                    ),
                  )
                else
                  // Room of the chevron, so 未分组's + lines up with the rest.
                  const SizedBox(width: 26),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One session: accent bar when open, title, and when it last moved (or that
/// it runs). The row menu (… or a long press) pins and archives.
class SessionRow extends StatefulWidget {
  const SessionRow({
    super.key,
    required this.session,
    required this.name,
    required this.current,
    required this.pinned,
    required this.archived,
    required this.now,
    required this.onOpen,
    required this.actions,
    required this.onAction,
    this.withClock = false,
    this.dayKnown = false,
    this.highlight = '',
  });

  final EngineSession session;
  final String name;
  final bool current, pinned, archived;

  /// Whether another visible row has the same name: the time then gives the
  /// time of day, the one thing left to tell them apart.
  final bool withClock;

  /// Whether the heading above already names the row's day (昨天).
  final bool dayKnown;

  /// The search text; where the title contains it, that part is marked.
  final String highlight;
  final DateTime now;
  final VoidCallback? onOpen;

  /// What the menu offers; empty hides it.
  final List<SessionAction> actions;
  final ValueChanged<SessionAction>? onAction;

  @override
  State<SessionRow> createState() => _SessionRowState();
}

class _SessionRowState extends State<SessionRow> {
  final _menu = GlobalKey<PopupMenuButtonState<SessionAction>>();

  /// The title; while searching, the matched part is marked and the title
  /// holds still, so the match stays where the eye found it.
  Widget _title(BuildContext context, TextStyle style) {
    final name = widget.name;
    final needle = widget.highlight.toLowerCase();
    final at = needle.isEmpty ? -1 : name.toLowerCase().indexOf(needle);
    if (at < 0) return OverflowTitle(text: name, style: style);
    final palette = DshPalette.of(context);
    final end = at + needle.length;
    return Text.rich(
      key: ValueKey('session-match-${widget.session.id}'),
      TextSpan(
        style: style,
        children: [
          TextSpan(text: name.substring(0, at)),
          TextSpan(
            text: name.substring(at, end),
            style: TextStyle(
              color: palette.ink,
              fontWeight: FontWeight.w700,
              backgroundColor: palette.sendBlue.withValues(alpha: .16),
            ),
          ),
          TextSpan(text: name.substring(end)),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      softWrap: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final row = widget.session;
    final current = widget.current;
    final calm = MediaQuery.disableAnimationsOf(context);
    final time = sessionTimeLabel(
      row.updatedAt,
      widget.now,
      withClock: widget.withClock,
      dayKnown: widget.dayKnown,
    );
    // The time is secondary to the title: smaller and lighter, so the eye
    // reads the titles first.
    final faint = TextStyle(
      color: palette.inkFaint.withValues(alpha: .72),
      fontSize: DshTokens.of(context).text.caption,
    );
    // The … stays in place while an action runs elsewhere, only disabled.
    final hasMenu = widget.actions.isNotEmpty;
    final menu = hasMenu ? widget.onAction : null;
    return Padding(
      padding: EdgeInsets.zero,
      child: AnimatedContainer(
        duration: calm ? Duration.zero : DshTokens.of(context).motion.base,
        curve: DshTokens.of(context).motion.enter,
        decoration: BoxDecoration(
          color: current ? palette.surface : Colors.transparent,
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
        ),
        child: Material(
          color: Colors.transparent,
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  key: ValueKey('session-row-${row.id}'),
                  borderRadius: BorderRadius.circular(
                    DshTokens.of(context).radius.sm,
                  ),
                  onTap: widget.onOpen,
                  onLongPress: menu == null
                      ? null
                      : () => _menu.currentState?.showButtonMenu(),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 6, 8),
                    child: Row(
                      children: [
                        // The open session's accent; it fades across when
                        // another session is opened.
                        AnimatedOpacity(
                          duration: calm
                              ? Duration.zero
                              : DshTokens.of(context).motion.base,
                          opacity: current ? 1 : 0,
                          child: Container(
                            key: ValueKey('session-current-bar-${row.id}'),
                            width: 3,
                            height: 18,
                            decoration: BoxDecoration(
                              color: palette.sendBlue,
                              borderRadius: BorderRadius.circular(
                                DshTokens.of(context).radius.xs,
                              ),
                            ),
                          ),
                        ),
                        // Padding, bar and gap add up to the section
                        // headings' inset, so every title starts on their
                        // left edge.
                        const SizedBox(width: 5),
                        Expanded(
                          child: _title(
                            context,
                            TextStyle(
                              color: current ? palette.ink : palette.inkSoft,
                              fontSize: DshTokens.of(context).text.body,
                              fontWeight: current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        if (widget.pinned)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Icon(
                              Icons.push_pin_rounded,
                              key: ValueKey('session-pinned-${row.id}'),
                              size: 13,
                              color: palette.inkFaint,
                            ),
                          ),
                        // Running says so in place of the time, so every row
                        // keeps one line and the title stays on its edge.
                        if (row.running)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                BreathingDot(
                                  key: ValueKey('session-running-${row.id}'),
                                  color: palette.ice,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '运行中',
                                  style: faint.copyWith(color: palette.ice),
                                ),
                              ],
                            ),
                          )
                        else if (time != null)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: Text(
                              time,
                              key: ValueKey('session-time-${row.id}'),
                              style: faint,
                            ),
                          ),
                        if (!row.openable)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Tooltip(
                              message: '该会话需要先在 Web 完成迁移',
                              child: Icon(
                                Icons.lock_clock_outlined,
                                size: 15,
                                color: palette.inkFaint,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (hasMenu)
                PopupMenuButton<SessionAction>(
                  key: _menu,
                  tooltip: '会话操作',
                  enabled: menu != null,
                  padding: EdgeInsets.zero,
                  style: IconButton.styleFrom(
                    fixedSize: Size(_drawerButtonWidth, drawerTarget),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    key: ValueKey('session-archive-menu-${row.id}'),
                    size: 20,
                    color: palette.inkFaint,
                  ),
                  onSelected: (action) => menu?.call(action),
                  itemBuilder: (_) => [
                    for (final action in widget.actions)
                      PopupMenuItem(
                        key: ValueKey('session-action-${action.name}'),
                        value: action,
                        child: Row(
                          children: [
                            Icon(switch (action) {
                              SessionAction.pin => Icons.push_pin_outlined,
                              SessionAction.unpin => Icons.push_pin_rounded,
                              SessionAction.archive => Icons.archive_outlined,
                              SessionAction.unarchive =>
                                Icons.unarchive_outlined,
                            }, size: 18),
                            const SizedBox(width: 10),
                            Text(switch (action) {
                              SessionAction.pin => '置顶会话',
                              SessionAction.unpin => '取消置顶',
                              SessionAction.archive => '归档会话',
                              SessionAction.unarchive => '取消归档',
                            }),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The catalogue rows plus their loading, empty and failure states.
///
/// A failure keeps the retry entry instead of rendering an empty success: an
/// unreadable catalogue is reported as such.
class SessionList extends StatefulWidget {
  const SessionList({
    super.key,
    required this.sessions,
    required this.currentSessionId,
    required this.currentTitle,
    required this.loading,
    required this.error,
    required this.onOpen,
    required this.onRetry,
    required this.catalog,
    required this.online,
    required this.onCreate,
    required this.onSetArchived,
    required this.onSetPinned,
    required this.actionPending,
    required this.onNavigate,
    required this.showArchived,
    required this.query,
    required this.now,
  });

  final List<EngineSession> sessions;
  final String? currentSessionId;
  final String currentTitle;
  final bool loading;
  final String? error;
  final ValueChanged<EngineSession>? onOpen;
  final VoidCallback? onRetry;
  final EngineWorkspaceCatalog? catalog;
  final bool online;
  final ValueChanged<EngineWorkspace?>? onCreate;
  final Future<void> Function(EngineSession row, bool archived)? onSetArchived;
  final Future<void> Function(EngineSession row, bool pinned)? onSetPinned;
  final bool actionPending;
  final VoidCallback onNavigate;
  final bool showArchived;
  final String query;
  final DateTime Function() now;

  @override
  State<SessionList> createState() => _SessionListState();
}

class _SessionListState extends State<SessionList> {
  final _collapsed = <String>{};

  /// Groups just folded whose rows are still shrinking away, and groups just
  /// opened whose rows are still growing in. Both clear once the rows settle.
  final _folding = <String>{}, _unfolding = <String>{};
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
  void didUpdateWidget(SessionList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final moved =
        oldWidget.showArchived != widget.showArchived ||
        (oldWidget.query.isEmpty != widget.query.isEmpty);
    if (moved && _list.hasClients) _list.jumpTo(0);
  }

  String _name(EngineSession row) =>
      row.id == widget.currentSessionId && (row.title ?? '').trim().isEmpty
      ? widget.currentTitle
      : row.displayName;

  List<SessionAction> _actions(bool pinned, bool archived) => [
    if (widget.onSetPinned != null && !archived)
      pinned ? SessionAction.unpin : SessionAction.pin,
    if (widget.onSetArchived != null)
      archived ? SessionAction.unarchive : SessionAction.archive,
  ];

  void _act(EngineSession row, SessionAction action) => switch (action) {
    SessionAction.pin => widget.onSetPinned?.call(row, true),
    SessionAction.unpin => widget.onSetPinned?.call(row, false),
    SessionAction.archive => widget.onSetArchived?.call(row, true),
    SessionAction.unarchive => widget.onSetArchived?.call(row, false),
  };

  void _toggle(String id) {
    InteractionHaptics.workspaceToggled();
    setState(() {
      final calm = MediaQuery.disableAnimationsOf(context);
      if (_collapsed.remove(id)) {
        _folding.remove(id);
        if (!calm) _unfolding.add(id);
      } else {
        _collapsed.add(id);
        _unfolding.remove(id);
        if (!calm) _folding.add(id);
      }
    });
  }

  void _settle(String id) {
    if (!mounted || !(_folding.contains(id) || _unfolding.contains(id))) {
      return;
    }
    setState(() {
      _folding.remove(id);
      _unfolding.remove(id);
    });
  }

  Widget _note(String text, {Key? key}) => Padding(
    key: key,
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
    child: Text(
      text,
      style: TextStyle(
        color: DshPalette.of(context).inkFaint,
        fontSize: DshTokens.of(context).text.meta,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final error = widget.error;
    final catalog = widget.catalog;
    final workspaces = catalog?.workspaces ?? const <EngineWorkspace>[];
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
              style: TextStyle(
                color: palette.bad,
                fontSize: DshTokens.of(context).text.meta,
                height: 1.5,
              ),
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
    final searching = widget.query.trim().isNotEmpty;
    if (widget.sessions.isEmpty &&
        workspaces.isEmpty &&
        catalog?.ready != true &&
        !widget.showArchived &&
        !searching) {
      return Align(
        alignment: Alignment.topLeft,
        child: _note(widget.loading ? '正在读取会话…' : '还没有会话，新建一个就开始吧'),
      );
    }
    final archived = catalog?.archived ?? const <String>{};
    final now = widget.now();
    // A folding group keeps its rows until they have shrunk away; only its
    // heading reads as folded already.
    final entries = [
      for (final entry in sessionListEntries(
        sessions: widget.sessions,
        workspaces: workspaces,
        archived: archived,
        pinned: catalog?.pinned ?? const [],
        collapsed: _collapsed.difference(_folding),
        showArchived: widget.showArchived,
        query: widget.query,
        nameOf: _name,
        now: now,
      ))
        if (entry is SessionWorkspaceEntry && _folding.contains(entry.id))
          SessionWorkspaceEntry(entry.workspace, entry.count, collapsed: true)
        else
          entry,
    ];
    final rows = entries.whereType<SessionRowEntry>().length;
    final hasHiddenSessions = entries.whereType<SessionWorkspaceEntry>().any(
      (group) => group.count > 0,
    );
    final showEmpty = rows == 0 && !hasHiddenSessions;
    final showStaleError = error != null && widget.sessions.isNotEmpty;
    // Rows listed under the 昨天 heading, which already names their day.
    final yesterday = <String>{};
    String? heading;
    for (final entry in entries) {
      switch (entry) {
        case SessionSectionEntry(:final id):
          heading = id;
        case SessionWorkspaceEntry():
          heading = null;
        case SessionRowEntry(:final session)
            when heading == 'age-${SessionAge.yesterday.name}':
          yesterday.add(session.id);
        case SessionRowEntry():
      }
    }
    final seen = <String>{}, repeated = <String>{};
    for (final entry in entries.whereType<SessionRowEntry>()) {
      final name = _name(entry.session);
      if (!seen.add(name)) repeated.add(name);
    }
    final create = widget.online ? widget.onCreate : null;
    // Everything after the first workspace heading belongs to a group; the
    // pinned section above them does not.
    var inGroups = false;
    final grouped = [
      for (final entry in entries)
        inGroups = inGroups || entry is SessionWorkspaceEntry,
    ];
    // The group each line sits in, so its rows fold with it.
    String? group;
    final groupOf = [
      for (final entry in entries)
        group = entry is SessionWorkspaceEntry ? entry.id : group,
    ];
    // Keyed by what they hold: the list matches lines by position, and a row
    // that opens into another's old slot must not take over its settled state.
    Widget folds(int index, String line, Widget child) {
      final id = groupOf[index];
      if (id == null || entries[index] is SessionWorkspaceEntry) return child;
      return _Fold(
        key: ValueKey('fold-$line'),
        open: !_collapsed.contains(id),
        grow: _unfolding.contains(id),
        onSettled: () => _settle(id),
        child: child,
      );
    }

    return ListView.builder(
      key: const ValueKey('session-rows'),
      controller: _list,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      itemCount:
          entries.length + (showEmpty ? 1 : 0) + (showStaleError ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= entries.length) {
          final afterEntries = index - entries.length;
          if (showStaleError && afterEntries == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    error,
                    key: const ValueKey('sessions-error'),
                    style: TextStyle(
                      color: palette.bad,
                      fontSize: DshTokens.of(context).text.meta,
                    ),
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
          if (showEmpty && afterEntries == (showStaleError ? 1 : 0)) {
            return _note(
              searching
                  ? '没有匹配的会话'
                  : widget.showArchived
                  ? '没有已归档的会话'
                  : '没有未归档的会话',
              key: const ValueKey('sessions-empty'),
            );
          }
          return const SizedBox.shrink();
        }
        switch (entries[index]) {
          case SessionSectionEntry(:final label, :final id):
            return folds(
              index,
              id,
              _inGroup(
                grouped[index],
                SessionSectionHeading(
                  key: ValueKey('session-$id'),
                  label: label,
                ),
              ),
            );
          case final SessionWorkspaceEntry entry:
            final workspace = entry.workspace;
            return SessionWorkspaceHeading(
              key: ValueKey('session-workspace-${workspace?.id ?? '-'}'),
              entry: entry,
              onToggle: () => _toggle(entry.id),
              onCreate: create == null
                  ? null
                  : () {
                      widget.onNavigate();
                      create(workspace);
                    },
            );
          case SessionRowEntry(session: final row, :final pinned):
            final isArchived = archived.contains(row.id);
            final actions = _actions(pinned, isArchived);
            return folds(
              index,
              'session-${row.id}',
              _inGroup(
                grouped[index],
                RowEntrance(
                  key: ValueKey('entrance-session-${row.id}'),
                  animate: _entering,
                  delay: Duration(milliseconds: 24 * index.clamp(0, 8)),
                  child: SessionRow(
                    session: row,
                    name: _name(row),
                    withClock: repeated.contains(_name(row)),
                    dayKnown: yesterday.contains(row.id),
                    highlight: widget.query.trim(),
                    current: row.id == widget.currentSessionId,
                    pinned: pinned,
                    archived: isArchived,
                    now: now,
                    onOpen: widget.onOpen == null || !row.openable || isArchived
                        ? null
                        : () {
                            widget.onNavigate();
                            widget.onOpen!(row);
                          },
                    actions: actions,
                    onAction: !widget.online || widget.actionPending
                        ? null
                        : (action) => _act(row, action),
                  ),
                ),
              ),
            );
        }
      },
    );
  }

  /// Rows and day headings inside a workspace group start under the group's
  /// name (past its folder icon and gap), so the nesting reads at a glance.
  static const _groupIndent =
      SessionWorkspaceHeading.iconSize + SessionWorkspaceHeading.iconGap;

  Widget _inGroup(bool grouped, Widget child) => grouped
      ? Padding(
          padding: const EdgeInsets.only(left: _groupIndent),
          child: child,
        )
      : child;
}

/// A small dot that breathes while its session runs; still under reduced
/// motion.
class BreathingDot extends StatefulWidget {
  const BreathingDot({super.key, required this.color});

  final Color color;

  @override
  State<BreathingDot> createState() => _BreathingDotState();
}

class _BreathingDotState extends State<BreathingDot>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: DshTokens.of(context).motion.breathe,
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

/// A line of a group that is folding or opening: it shrinks away (or grows
/// in) and fades with the chevron's turn, instead of vanishing a frame
/// before it. Rows that were already there start settled.
class _Fold extends StatefulWidget {
  const _Fold({
    super.key,
    required this.open,
    required this.grow,
    required this.onSettled,
    required this.child,
  });

  final bool open;

  /// Built open but starting from nothing: the group was just opened.
  final bool grow;

  /// Called once the line reaches [open].
  final VoidCallback onSettled;
  final Widget child;

  @override
  State<_Fold> createState() => _FoldState();
}

class _FoldState extends State<_Fold> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.open && !widget.grow ? 1 : 0,
  );
  late CurvedAnimation _curve;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = DshTokens.of(context).motion;
    _controller
      ..duration = motion.base
      ..reverseDuration = motion.exitOf(motion.base);
    _curve = CurvedAnimation(
      parent: _controller,
      curve: motion.enter,
      reverseCurve: motion.exitReverse,
    );
    if (_started) return;
    _started = true;
    _run();
  }

  @override
  void didUpdateWidget(_Fold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open != widget.open) _run();
  }

  void _run() {
    final target = widget.open ? 1.0 : 0.0;
    if (_controller.value == target) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onSettled();
      });
      return;
    }
    final run = widget.open ? _controller.forward() : _controller.reverse();
    run.whenCompleteOrCancel(() {
      if (mounted) widget.onSettled();
    });
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    sizeFactor: _curve,
    alignment: AlignmentDirectional.topStart,
    child: FadeTransition(opacity: _curve, child: widget.child),
  );
}
