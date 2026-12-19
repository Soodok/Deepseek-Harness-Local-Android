import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../model/settings_model.dart';
import '../../theme/display_scale.dart';
import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../glass_panel.dart';
import 'settings_background.dart';
import 'settings_ui.dart';

export 'settings_ui.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.profile,
    required this.usage,
    required this.onLogin,
    required this.onLogout,
    required this.onOpen,
    required this.onRefresh,
    this.loading = false,
    this.busy = false,
    this.error,
    this.isDemo = false,
    this.onOpenUsage,
    this.layout = SettingsIndexLayout.list,
  });

  final AccountProfile? profile;
  final UsageHistory? usage;
  final VoidCallback onLogin, onLogout;
  final VoidCallback? onOpenUsage;
  final ValueChanged<SettingsDestination> onOpen;
  final Future<void> Function() onRefresh;
  final bool loading, busy, isDemo;
  final String? error;
  final SettingsIndexLayout layout;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _search = TextEditingController();
  String _query = '';
  String? _refreshError;
  DateTime? _selectedDate;
  bool _refreshing = false;
  int _attempt = 0;
  final _expandedGroups = <String>{};

  bool get _blocked => widget.busy || widget.loading || _refreshing;

  /// Opening a settings page never waits for the account or usage read (a
  /// slow engine used to grey out the whole directory while it refreshed);
  /// only an account change in flight holds the rows.
  bool get _directoryBlocked => widget.busy;

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile?.id != widget.profile?.id) {
      _attempt++;
      _refreshing = false;
      _refreshError = null;
      _selectedDate = null;
    }
  }

  @override
  void dispose() {
    _attempt++;
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_blocked) return;
    final attempt = ++_attempt;
    setState(() {
      _refreshing = true;
      _refreshError = null;
    });
    try {
      await widget.onRefresh();
    } catch (_) {
      if (mounted && attempt == _attempt) {
        setState(() => _refreshError = '刷新失败，请稍后重试');
      }
    } finally {
      if (mounted && attempt == _attempt) {
        setState(() => _refreshing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final query = _query.trim().toLowerCase();
    final matches = SettingsDestination.values
        .where(
          (destination) =>
              query.isEmpty || _settingsSearchText(destination).contains(query),
        )
        .toSet();
    return Scaffold(
      backgroundColor: colors.paper,
      body: SettingsBackdrop(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final inset = constraints.maxWidth < 600
                  ? SettingsSpace.page
                  : SettingsSpace.xl;
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: SettingsSpace.maxWidth,
                  ),
                  child: SingleChildScrollView(
                    key: const PageStorageKey('settings-scroll'),
                    padding: EdgeInsets.fromLTRB(
                      inset,
                      SettingsSpace.xs,
                      inset,
                      SettingsSpace.xxl,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: 56,
                          child: Row(
                            children: [
                              _action(
                                key: const ValueKey('settings-back'),
                                label: '返回',
                                onTap: () {
                                  Navigator.of(context).maybePop();
                                },
                                child: Icon(
                                  Icons.arrow_back_rounded,
                                  color: colors.ink,
                                ),
                              ),
                              const SizedBox(width: SettingsSpace.xs),
                              Semantics(
                                header: true,
                                child: Text(
                                  '设置',
                                  style: Theme.of(context).textTheme.titleLarge
                                      ?.copyWith(
                                        color: colors.ink,
                                        fontSize: SettingsType.title,
                                        fontWeight: FontWeight.w600,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: SettingsSpace.s),
                        _searchField(colors),
                        // While searching, the results come first: the
                        // account and usage cards step aside.
                        if (query.isEmpty) ...[
                          const SizedBox(height: SettingsSpace.l),
                          _profileSection(colors),
                        ],
                        if (matches.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: SettingsSpace.xxl,
                            ),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                '没有找到相关设置',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: colors.inkSoft),
                              ),
                            ),
                          ),
                        for (final group in _groups)
                          if (group.destinations.any(matches.contains))
                            _group(
                              group,
                              matches,
                              colors,
                              searching: query.isNotEmpty,
                            ),
                        // The token record used to sit above the directory
                        // and push the first setting to y≈610; it now closes
                        // the page as its own section, after every setting.
                        if (query.isEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              SettingsSpace.xs,
                              SettingsSpace.xl,
                              SettingsSpace.xs,
                              SettingsSpace.s,
                            ),
                            child: Semantics(
                              header: true,
                              child: Text(
                                '用量',
                                style: TextStyle(
                                  color: colors.inkSoft,
                                  fontSize: SettingsType.section,
                                  fontWeight: FontWeight.w600,
                                  height: SettingsType.lineHeight,
                                ),
                              ),
                            ),
                          ),
                          _usageSection(colors),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _searchField(DshColors colors) => TextField(
    key: const ValueKey('settings-search'),
    controller: _search,
    onChanged: (value) => setState(() => _query = value),
    textInputAction: TextInputAction.search,
    style: TextStyle(
      color: colors.ink,
      fontSize: DshTokens.of(context).text.body,
    ),
    decoration: InputDecoration(
      hintText: '搜索设置',
      hintStyle: TextStyle(color: colors.inkSoft),
      prefixIcon: Icon(Icons.search_rounded, color: colors.inkSoft),
      suffixIcon: _query.isEmpty
          ? null
          : _action(
              key: const ValueKey('settings-clear-search'),
              label: '清除搜索',
              onTap: () {
                _search.clear();
                setState(() => _query = '');
              },
              child: Icon(Icons.close_rounded, color: colors.inkSoft),
            ),
      filled: true,
      fillColor: colors.surfaceRaised,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.md),
        borderSide: BorderSide(color: colors.ice, width: 2),
      ),
    ),
  );

  Widget _profileSection(DshColors colors) {
    final profile = widget.profile;
    final name = profile == null
        ? (widget.loading ? '正在读取账号…' : '登录 DeepSeek')
        : (profile.displayName.trim().isEmpty
              ? 'DeepSeek 账户'
              : profile.displayName);
    final subtitle = profile == null
        ? (widget.loading ? '正在同步个人资料' : '连接账户，查看个人资料')
        : (profile.email.trim().isEmpty ? '已连接 DeepSeek 账户' : profile.email);
    return LayoutBuilder(
      builder: (context, constraints) {
        final logout = profile == null
            ? null
            : _action(
                key: const ValueKey('settings-logout'),
                label: '退出登录',
                enabled: !_blocked,
                onTap: () {
                  if (!_blocked) widget.onLogout();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.logout_rounded,
                        size: 16,
                        color: colors.inkSoft,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '退出',
                        style: TextStyle(
                          color: colors.inkSoft,
                          fontSize: DshTokens.of(context).text.meta,
                        ),
                      ),
                    ],
                  ),
                ),
              );
        final identity = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _avatar(colors, size: 40),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: DshTokens.of(context).text.body,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.inkSoft,
                        fontSize: DshTokens.of(context).text.meta,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              if (profile == null) ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.inkSoft,
                  size: 22,
                ),
              ] else ...[
                const SizedBox(width: 8),
                logout!,
              ],
            ],
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (profile == null)
              _action(
                key: const ValueKey('settings-login'),
                label: '$name，$subtitle',
                enabled: !_blocked,
                onTap: () {
                  if (!_blocked) widget.onLogin();
                },
                child: identity,
              )
            else
              identity,
          ],
        );
      },
    );
  }

  Widget _avatar(DshColors colors, {double size = 46}) {
    final uri = widget.profile?.avatarUrl;
    final valid =
        uri != null &&
        (uri.scheme.toLowerCase() == 'https' ||
            uri.scheme.toLowerCase() == 'http') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
    Widget fallback() => SizedBox.expand(
      key: const ValueKey('settings-avatar-fallback'),
      child: Icon(Icons.person_rounded, size: 26, color: colors.ice),
    );
    return Semantics(
      image: true,
      label: 'DeepSeek 个人资料头像',
      child: ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: colors.userWash,
            shape: BoxShape.circle,
          ),
          child: valid
              ? Image.network(
                  uri.toString(),
                  fit: BoxFit.cover,
                  width: size,
                  height: size,
                  cacheWidth: 156,
                  errorBuilder: (context, error, stackTrace) => fallback(),
                )
              : fallback(),
        ),
      ),
    );
  }

  Widget _usageSection(DshColors colors) {
    final history = widget.usage;
    final available = history != null && history.available;
    final end = _date(history?.through ?? DateTime.now());
    final start = DateTime(end.year, end.month, end.day - 83);
    final entries = <DateTime, TokenUsageDay>{};
    if (history != null && history.available) {
      final from = _date(history.from);
      for (final record in history.days) {
        final date = _date(record.date);
        if (date.isBefore(start) || date.isAfter(end) || date.isBefore(from))
          continue;
        final previous = entries[date];
        entries[date] = TokenUsageDay(
          date: date,
          inputTokens: (previous?.inputTokens ?? 0) + record.inputTokens,
          outputTokens: (previous?.outputTokens ?? 0) + record.outputTokens,
        );
      }
    }
    final selected =
        _selectedDate != null &&
            !_selectedDate!.isBefore(start) &&
            !_selectedDate!.isAfter(end)
        ? _selectedDate!
        : end;
    final record = entries[selected];
    final total = entries.values.fold<int>(
      0,
      (sum, day) => sum + day.totalTokens,
    );
    final peak = entries.values.fold<int>(
      1,
      (value, day) => math.max(value, day.totalTokens),
    );
    final error = _refreshError ?? widget.error;
    return Material(
      color: colors.surface,
      shape: DshPanelShape.row.copyWith(
        side: BorderSide(color: colors.line.withValues(alpha: .34)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'Token 记录',
                    style: TextStyle(
                      color: colors.ink,
                      fontSize: DshTokens.of(context).text.body,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                _action(
                  key: const ValueKey('settings-refresh'),
                  label: _refreshing || widget.loading
                      ? '正在刷新 Token 记录'
                      : '刷新 Token 记录',
                  enabled: !_blocked,
                  onTap: _refresh,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.refresh_rounded,
                          size: 18,
                          color: colors.inkSoft,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _refreshing || widget.loading ? '刷新中' : '刷新',
                          style: TextStyle(
                            color: colors.inkSoft,
                            fontSize: DshTokens.of(context).text.label,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (widget.onOpenUsage != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('official-usage'),
                  onPressed: widget.onOpenUsage,
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('DeepSeek 官方用量'),
                ),
              ),
            if (widget.isDemo)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: colors.userWash,
                    borderRadius: BorderRadius.circular(
                      DshTokens.of(context).radius.xs,
                    ),
                  ),
                  child: Text(
                    '演示数据',
                    style: TextStyle(
                      color: colors.inkSoft,
                      fontSize: DshTokens.of(context).text.meta,
                    ),
                  ),
                ),
              ),
            Text(
              available
                  ? '最近 12 周 · ${_compactSourceLabel(history.sourceLabel)}'
                  : '暂无 Token 记录',
              style: TextStyle(
                color: colors.inkSoft,
                fontSize: DshTokens.of(context).text.label,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 4),
            if (entries.isNotEmpty) ...[
              Text(
                _number(total),
                style: TextStyle(
                  color: colors.ink,
                  fontSize: DshTokens.of(context).text.panelTitle,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '已记录日的输入 + 输出',
                style: TextStyle(
                  color: colors.inkSoft,
                  fontSize: DshTokens.of(context).text.meta,
                ),
              ),
            ] else if (available)
              Text(
                '所选时段暂无记录',
                style: TextStyle(
                  color: colors.inkSoft,
                  fontSize: DshTokens.of(context).text.body,
                ),
              ),
            if (error != null && error.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: TextStyle(
                      color: colors.bad,
                      fontSize: DshTokens.of(context).text.meta,
                      height: 1.35,
                    ),
                  ),
                ),
              ),
            if (available) ...[
              const SizedBox(height: 8),
              _usageGrid(colors, entries, start, peak),
              const SizedBox(height: 4),
              _usageDetail(colors, selected, record),
              const SizedBox(height: 4),

              Wrap(
                spacing: 16,
                runSpacing: 8,
                children: [
                  _legend('无记录', colors.surfaceRaised, colors, outlined: true),
                  _legend('已记录 0', colors.line, colors),
                  _legend(
                    '低',
                    Color.lerp(colors.surface, colors.ice, 0.28)!,
                    colors,
                  ),
                  _legend('高', colors.ice, colors),
                ],
              ),
            ] else ...[
              const SizedBox(height: 12),
              Text(
                '连接账户或刷新后查看可用记录。未记录的日期不会计为零。',
                style: TextStyle(
                  color: colors.inkSoft,
                  fontSize: DshTokens.of(context).text.label,
                  height: 1.5,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _compactSourceLabel(String source) {
    final value = source.trim();
    if (value.contains('演示')) return '演示数据';
    if (value.contains('本地') || value.contains('主会话')) return '本地会话';
    if (value.contains('账号') || value.contains('账单')) return '账号用量';
    if (value.isEmpty) return '本地会话';
    return value.length <= 12 ? value : '${value.substring(0, 12)}…';
  }

  Color _usageColor(int? total, int peak, DshColors colors) => total == null
      ? colors.surfaceRaised
      : total == 0
      ? colors.line
      : Color.lerp(
          colors.surface,
          colors.ice,
          0.28 + 0.72 * (total / peak).clamp(0.0, 1.0),
        )!;

  /// A compact 12-week heatmap: weeks are columns, weekdays are rows.
  ///
  /// There is no expand button and no 576dp day panel any more. The cells are
  /// deliberately small so the whole card stays short; tapping one shows that
  /// day's numbers on a single inline line right below the grid. 84 cells at
  /// the full 48dp target would be taller than the rest of the page, so the
  /// cells trade target size for density - the totals, the legend and the
  /// inline readout carry the information a screen reader needs.
  Widget _usageGrid(
    DshColors colors,
    Map<DateTime, TokenUsageDay> entries,
    DateTime start,
    int peak,
  ) => Semantics(
    key: const ValueKey('settings-usage-overview'),
    container: true,
    label: '12 周 Token 热力图，点按格子查看当日用量',
    child: Align(
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int week = 0; week < 12; week++)
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (int day = 0; day < 7; day++)
                  Builder(
                    builder: (context) {
                      final date = DateTime(
                        start.year,
                        start.month,
                        start.day + week * 7 + day,
                      );
                      return _usageCell(
                        date,
                        entries[date],
                        _selectedDate == date,
                        peak,
                        colors,
                      );
                    },
                  ),
              ],
            ),
        ],
      ),
    ),
  );

  Widget _usageCell(
    DateTime date,
    TokenUsageDay? record,
    bool selected,
    int peak,
    DshColors colors,
  ) {
    final color = _usageColor(record?.totalTokens, peak, colors);
    final label = record == null
        ? '${_iso(date)}，暂无记录'
        : '${_iso(date)}，输入 ${_number(record.inputTokens)}，输出 ${_number(record.outputTokens)}，总量 ${_number(record.totalTokens)} Token';
    void select() => setState(() => _selectedDate = date);
    return Semantics(
      key: ValueKey('settings-usage-day-${_iso(date)}'),
      button: true,
      enabled: true,
      selected: selected,
      label: label,
      onTap: select,
      child: ExcludeSemantics(
        child: SizedBox(
          width: 15,
          height: 15,
          child: InkWell(
            onTap: select,
            borderRadius: BorderRadius.circular(
              DshTokens.of(context).radius.xs / 2,
            ),
            splashFactory: MediaQuery.disableAnimationsOf(context)
                ? NoSplash.splashFactory
                : null,
            child: Center(
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(
                    DshTokens.of(context).radius.xs / 2,
                  ),
                  border: Border.all(
                    color: selected ? colors.ink : colors.line,
                    width: selected ? 2 : 1,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One line for the selected day, always visible.
  ///
  /// The old panel took 48dp rows plus a bordered card; the same three numbers
  /// fit on a single line next to the date, which keeps the usage card short
  /// enough to sit above the rest of the page.
  Widget _usageDetail(
    DshColors colors,
    DateTime selected,
    TokenUsageDay? record,
  ) => Semantics(
    liveRegion: true,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          _iso(selected),
          style: TextStyle(
            color: colors.ink,
            fontSize: DshTokens.of(context).text.label,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: record == null
              ? Text(
                  '该日暂无记录',
                  style: TextStyle(
                    color: colors.inkSoft,
                    fontSize: DshTokens.of(context).text.meta,
                  ),
                )
              : Wrap(
                  spacing: 12,
                  children: [
                    Text(
                      '输入 ${_number(record.inputTokens)}',
                      style: TextStyle(
                        color: colors.inkSoft,
                        fontSize: DshTokens.of(context).text.meta,
                      ),
                    ),
                    Text(
                      '输出 ${_number(record.outputTokens)}',
                      style: TextStyle(
                        color: colors.inkSoft,
                        fontSize: DshTokens.of(context).text.meta,
                      ),
                    ),
                    Text(
                      '总量 ${_number(record.totalTokens)}',
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: DshTokens.of(context).text.meta,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
        ),
      ],
    ),
  );

  Widget _legend(
    String label,
    Color color,
    DshColors colors, {
    bool outlined = false,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      ExcludeSemantics(
        child: Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(
              DshTokens.of(context).radius.xs / 2,
            ),
            border: outlined ? Border.all(color: colors.line) : null,
          ),
        ),
      ),
      const SizedBox(width: 4),
      Text(
        label,
        style: TextStyle(
          color: colors.inkSoft,
          fontSize: DshTokens.of(context).text.meta,
        ),
      ),
    ],
  );

  Widget _group(
    _SettingsGroup group,
    Set<SettingsDestination> matches,
    DshColors colors, {
    required bool searching,
  }) {
    final rows = group.destinations.where(matches.contains).toList();
    final collapsible =
        !searching && widget.layout == SettingsIndexLayout.collapse;
    final expanded = !collapsible || _expandedGroups.contains(group.id);
    final title = Text(
      group.title,
      style: TextStyle(
        color: colors.inkSoft,
        fontSize: SettingsType.section,
        fontWeight: FontWeight.w600,
        height: SettingsType.lineHeight,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: SettingsSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (collapsible)
            Semantics(
              header: true,
              expanded: expanded,
              child: _action(
                key: ValueKey('settings-group-${group.id}'),
                label: group.title,
                onTap: () => setState(() {
                  if (!_expandedGroups.add(group.id)) {
                    _expandedGroups.remove(group.id);
                  }
                }),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      Expanded(child: title),
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        color: colors.inkSoft,
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(
                SettingsSpace.xs,
                0,
                SettingsSpace.xs,
                SettingsSpace.s,
              ),
              child: Semantics(header: true, child: title),
            ),
          if (expanded)
            LayoutBuilder(
              builder: (context, constraints) {
                final textScale =
                    MediaQuery.textScalerOf(context).scale(15) / 15;
                return !searching &&
                        widget.layout == SettingsIndexLayout.grid &&
                        constraints.maxWidth >= 280 * textScale.clamp(1, 2)
                    ? _directoryGrid(rows, colors)
                    : _directoryList(rows, colors);
              },
            ),
        ],
      ),
    );
  }

  Widget _directoryList(List<SettingsDestination> rows, DshColors colors) =>
      Material(
        color: colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SettingsRadius.l),
          side: BorderSide(color: colors.line.withValues(alpha: .42)),
        ),
        child: Column(
          children: [
            for (var index = 0; index < rows.length; index++) ...[
              _destination(rows[index], colors),
              if (index + 1 < rows.length)
                Padding(
                  // 16 margin + 40 icon chip + 16 gap: the line starts
                  // under the row title, not under the icon.
                  padding: const EdgeInsetsDirectional.only(start: 72),
                  child: Divider(
                    height: 1,
                    thickness: 0.5,
                    color: colors.line.withValues(alpha: .7),
                  ),
                ),
            ],
          ],
        ),
      );

  Widget _directoryGrid(List<SettingsDestination> rows, DshColors colors) {
    Widget cell(int index) => Expanded(
      child: index >= rows.length
          ? const SizedBox.shrink()
          : Material(
              color: colors.surface,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(SettingsRadius.l),
                side: BorderSide(color: colors.line.withValues(alpha: .42)),
              ),
              child: _destination(rows[index], colors, compact: true),
            ),
    );
    return Column(
      children: [
        for (var index = 0; index < rows.length; index += 2) ...[
          if (index > 0) const SizedBox(height: SettingsSpace.s),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                cell(index),
                // An odd last item takes the whole row instead of leaving
                // half of it empty.
                if (index + 1 < rows.length) ...[
                  const SizedBox(width: SettingsSpace.s),
                  cell(index + 1),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _destination(
    SettingsDestination destination,
    DshColors colors, {
    bool compact = false,
  }) {
    final (icon, tint) = switch (destination) {
      SettingsDestination.models => (Icons.tune_rounded, colors.terminal),
      SettingsDestination.plugins => (Icons.extension_rounded, colors.thought),
      SettingsDestination.extensions => (Icons.code_rounded, colors.edit),
      SettingsDestination.containers => (Icons.layers_rounded, colors.warn),
      SettingsDestination.connections => (Icons.cable_rounded, colors.ice),
      SettingsDestination.language => (Icons.language_rounded, colors.terminal),
      SettingsDestination.appearance => (Icons.palette_rounded, colors.thought),
      SettingsDestination.instructions => (Icons.edit_note, colors.edit),
      SettingsDestination.pet => (Icons.pets_rounded, colors.warn),
      SettingsDestination.permissions => (Icons.shield_outlined, colors.good),
      SettingsDestination.diagnostics => (Icons.monitor_heart_outlined, colors.terminal),
      SettingsDestination.backup => (Icons.backup_outlined, colors.warn),
      SettingsDestination.update => (Icons.system_update_outlined, colors.good),
      SettingsDestination.feedback => (Icons.feedback_outlined, colors.thought),
      SettingsDestination.about => (Icons.info_outline_rounded, colors.inkSoft),
    };
    return _action(
      key: ValueKey('settings-destination-${destination.name}'),
      label: '${destination.title}，${destination.subtitle}',
      enabled: !_directoryBlocked,
      onTap: () {
        if (!_directoryBlocked) widget.onOpen(destination);
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          // The destination row is a fixed 56 dp row: the 40 dp icon chip
          // and the two-line title block sit centred inside it, so the row
          // scales with the display-size canvas instead of growing with padding.
          padding: const EdgeInsets.symmetric(horizontal: SettingsSpace.l),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(SettingsRadius.m),
                ),
                child: Icon(icon, size: 22, color: tint),
              ),
              const SizedBox(width: SettingsSpace.l),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      destination.title,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: SettingsType.body,
                        height: SettingsType.lineHeight,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (!compact) ...[
                      const SizedBox(height: 2),
                      Text(
                        destination.subtitle,
                        style: TextStyle(
                          color: colors.inkSoft,
                          fontSize: SettingsType.supporting,
                          height: SettingsType.lineHeight,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: SettingsSpace.s),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 24,
                  color: colors.inkSoft,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _action({
    required Key key,
    required String label,
    required VoidCallback onTap,
    required Widget child,
    bool enabled = true,
  }) => Semantics(
    key: key,
    button: true,
    enabled: enabled,
    label: label,
    onTap: enabled ? onTap : null,
    child: ExcludeSemantics(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
          splashFactory: MediaQuery.disableAnimationsOf(context)
              ? NoSplash.splashFactory
              : null,
          child: ConstrainedBox(
            // The canvas scales what is painted; the tap target stays a real
            // 48dp on screen, so the compact size cannot arm a 43.2dp target.
            constraints: BoxConstraints(
              minHeight: DshDisplayScope.minTargetOf(context),
              minWidth: DshDisplayScope.minTargetOf(context),
            ),
            child: child,
          ),
        ),
      ),
    ),
  );
}

class _SettingsGroup {
  const _SettingsGroup(this.id, this.title, this.destinations);
  final String id;
  final String title;
  final List<SettingsDestination> destinations;
}

const _groups = [
  _SettingsGroup('runtime', '运行与能力', [
    SettingsDestination.models,
    SettingsDestination.plugins,
    SettingsDestination.extensions,
    SettingsDestination.containers,
    SettingsDestination.connections,
  ]),
  _SettingsGroup('appearance', '显示与个性化', [
    SettingsDestination.language,
    SettingsDestination.appearance,
    SettingsDestination.instructions,
    SettingsDestination.pet,
  ]),
  _SettingsGroup('system', '系统与数据', [
    SettingsDestination.permissions,
    SettingsDestination.diagnostics,
    SettingsDestination.backup,
  ]),
  _SettingsGroup('more', '更多', [
    SettingsDestination.update,
    SettingsDestination.feedback,
    SettingsDestination.about,
  ]),
];

String _settingsSearchText(SettingsDestination destination) {
  final terms = switch (destination) {
    SettingsDestination.models => '模型配置 模型 服务提供商 API Key API密钥 接口协议 服务地址 模型 ID',
    SettingsDestination.plugins => '插件管理 插件 社区插件 安装 更新',
    SettingsDestination.extensions => '扩展编译环境 编译器 SDK JDK Git Python',
    SettingsDestination.containers => '容器环境选择 容器 Linux Ubuntu Alpine 运行环境',
    SettingsDestination.connections =>
      '连接与远程 Remote Hub 远程控制 远程工作区 电脑 设备 账号 信任 SSH Windows Linux 主机 本机引擎 局域网 配对 下载代理',
    SettingsDestination.language => '语言 中文 English 应用显示语言',
    SettingsDestination.appearance => '个性化主题 外观 显示大小 深浅模式 配色 主题 设置目录 布局 网格 折叠',
    SettingsDestination.instructions => '自定义指令 用户提示词 对话偏好',
    SettingsDestination.pet => '悬浮桌宠 桌宠 权限 资源包',
    SettingsDestination.permissions => '权限管理 对话工具 系统权限 设备能力 工具访问范围',
    SettingsDestination.diagnostics => '诊断与日志 运行状态 日志 启动详情 健康体检 一键修复 重启',
    SettingsDestination.backup => '备份与恢复 本地设置 数据',
    SettingsDestination.update => '升级 检查更新 更新应用 APK 安装包 运行时',
    SettingsDestination.feedback => '反馈问题 报告 诊断信息 建议',
    SettingsDestination.about => '关于 版本 许可 项目说明',
  };
  return (destination.title + ' ' + destination.subtitle + ' ' + terms)
      .toLowerCase();
}

DateTime _date(DateTime value) => DateTime(value.year, value.month, value.day);
String _iso(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
String _number(int value) => value.toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
  (match) => '${match[1]},',
);
