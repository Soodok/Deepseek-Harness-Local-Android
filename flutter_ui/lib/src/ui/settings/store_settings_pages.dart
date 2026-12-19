import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/dsh_theme.dart';
import '../../theme/dsh_tokens.dart';
import '../chat_strings.dart';
import 'settings_background.dart';
import 'settings_page.dart';
import 'settings_ui.dart';

class PluginSettingsPage extends StatelessWidget {
  const PluginSettingsPage({super.key, this.initialSearch = ''});

  final String initialSearch;

  @override
  Widget build(BuildContext context) =>
      _StorePage(kind: _StoreKind.plugin, initialSearch: initialSearch);
}

class ExtensionSettingsPage extends StatelessWidget {
  const ExtensionSettingsPage({super.key});

  @override
  Widget build(BuildContext context) =>
      const _StorePage(kind: _StoreKind.extension);
}

enum _StoreKind {
  plugin('Plugin'),
  extension('Extension');

  const _StoreKind(this.wire);
  final String wire;
}

enum _StoreAction {
  install,
  installMissing,
  update,
  remove,
  reinstall,
  activate,
  deactivate,
  selectVersion,
  enablePlugin,
  disablePlugin,
  restorePlugins;

  static _StoreAction? parse(Object? value) =>
      values.where((action) => action.name == value).firstOrNull;
}

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

enum _PluginSort { nameAsc, nameDesc, recent }

class _StoreVersion {
  const _StoreVersion(this.id, this.label, this.installed);

  final String id;
  final String label;
  final bool installed;

  static List<_StoreVersion> parse(Object? raw) => [
    if (raw is List)
      for (final value in raw.whereType<Map>())
        if (value['id'] case final String id)
          _StoreVersion(
            id,
            _text(value['label']) ?? id,
            value['installed'] == true,
          ),
  ];
}

class _StoreItem {
  _StoreItem(Map raw, this.id)
    : name = _text(raw['name']) ?? id,
      description = _text(raw['description']),
      category = _text(raw['category']),
      author = _text(raw['author']),
      repository = _text(raw['repository']),
      homepage = _text(raw['homepage']),
      size = _text(raw['size']),
      updatedAt = switch (raw['updatedAt']) {
        final int ms when ms > 0 && ms <= 8640000000000000 =>
          DateTime.fromMillisecondsSinceEpoch(ms),
        _ => null,
      },
      builtin = raw['builtin'] == true,
      status = _text(raw['status']),
      note = _text(raw['note']),
      installed = raw['installed'] == true,
      installedVersion = _text(raw['installedVersion']),
      version = _text(raw['version']),
      versions = _StoreVersion.parse(raw['versions']),
      selectedVersion = switch (raw['selectedVersion']) {
        final String selected => selected,
        _ => null,
      },
      actions = switch (raw['actions']) {
        final List actions => actions.map(_StoreAction.parse).nonNulls.toList(),
        _ => const [],
      };

  final String id;
  final String name;
  final String? category, author, repository, homepage, size;
  final DateTime? updatedAt;
  final String? description, status, note, installedVersion, version;
  final bool installed, builtin;
  final List<_StoreAction> actions;
  final List<_StoreVersion> versions;
  final String? selectedVersion;

  String? get versionLine {
    if (installedVersion case final current?) {
      if (actions.contains(_StoreAction.update) && version != null) {
        return '$current \u2192 $version';
      }
      return current;
    }
    return version;
  }
}

class _StoreTask {
  _StoreTask(Map raw)
    : state = _text(raw['state']),
      stage = _text(raw['stage']),
      error = _text(raw['error']),
      progress = switch (raw['progress']) {
        final num value when value.isFinite && value > 0 && value <= 1 =>
          value.toDouble(),
        _ => null,
      };

  final String? state, stage, error;
  final double? progress;

  bool get running => state == 'queued' || state == 'running';

  static Map<String, _StoreTask> parse(Object? raw) => {
    if (raw is Map)
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is Map)
          entry.key as String: _StoreTask(entry.value as Map),
  };
}

class _StoreSnapshot {
  _StoreSnapshot(Map raw)
    : items = [
        if (raw['items'] case final List items)
          for (final row in items.whereType<Map>())
            if (_text(row['id']) case final id?) _StoreItem(row, id),
      ],
      categories = {
        if (raw['categories'] case final List entries)
          for (final row in entries.whereType<Map>())
            if (row['id'] case final String id when id.trim().isNotEmpty)
              id: _text(row['label']) ?? id,
      },
      tasks = _StoreTask.parse(raw['tasks']),
      error = _text(raw['error']),
      mode = _text(raw['mode']),
      recovery = _text(raw['recovery']);

  final List<_StoreItem> items;
  final Map<String, String> categories;
  final Map<String, _StoreTask> tasks;
  final String? error, mode, recovery;
}

class _StoreConfirmation {
  const _StoreConfirmation(this.token, this.title, this.message, this.label);

  final String token, title, message, label;

  static _StoreConfirmation? parse(Object? raw) {
    if (raw == null) return null;
    if (raw
        case {
          'token': final String token,
          'title': final String title,
          'message': final String message,
          'label': final String label,
        }
        when token.isNotEmpty) {
      return _StoreConfirmation(token, title, message, label);
    }
    throw const FormatException('Invalid store confirmation');
  }
}

class _StoreReceipt {
  _StoreReceipt(Map raw)
    : ok = raw['ok'] == true,
      empty = raw['empty'] == true,
      error = _text(raw['error']),
      notice = _text(raw['notice']),
      confirmation = _StoreConfirmation.parse(raw['confirmation']);

  final bool ok, empty;
  final String? error, notice;
  final _StoreConfirmation? confirmation;
}

class _StoreBridge {
  const _StoreBridge(this.kind);

  static const _channel = MethodChannel('app.dsh.mobile/native_chat');
  final _StoreKind kind;

  Future<Map> _call(String suffix, [Map<String, Object?>? args]) async {
    final raw = await _channel.invokeMethod<Object?>(
      'store${kind.wire}$suffix',
      args,
    );
    if (raw is Map) return raw;
    throw const FormatException('Invalid store response');
  }

  Future<_StoreSnapshot> list({
    required String query,
    required bool installed,
    required bool checkUpdates,
    required bool refresh,
    required String category,
    required _PluginSort sort,
  }) async => _StoreSnapshot(
    await _call('List', {
      if (kind == _StoreKind.plugin) ...{
        'query': query,
        'installed': installed,
        'checkUpdates': checkUpdates,
        'refresh': refresh,
        'category': category,
        'sort': switch (sort) {
          _PluginSort.nameAsc => 'NAME_ASC',
          _PluginSort.nameDesc => 'NAME_DESC',
          _PluginSort.recent => 'RECENT',
        },
      },
    }),
  );

  Future<Map<String, _StoreTask>> tasks() async =>
      _StoreTask.parse(await _call('Tasks'));

  Future<({String title, String message})> checkExtensions() async {
    final raw = await _call('Check');
    if (raw case {
      'title': final String title,
      'message': final String message,
    }) {
      return (title: title, message: message);
    }
    throw const FormatException('Invalid extension check response');
  }

  Future<_StoreReceipt> act(
    _StoreAction action,
    String id, {
    String? version,
    String? token,
  }) async => _StoreReceipt(
    await _call('Action', {
      'id': id,
      'action': action.name,
      'version': ?version,
      'token': ?token,
    }),
  );
}

class _StorePage extends StatefulWidget {
  const _StorePage({required this.kind, this.initialSearch = ''});
  final _StoreKind kind;
  final String initialSearch;

  @override
  State<_StorePage> createState() => _StorePageState();
}

class _StorePageState extends State<_StorePage> {
  late final TextEditingController _search;
  final _scroll = ScrollController();
  final _pending = <String, _StoreAction>{};
  final _confirming = <String>{};
  final _errors = <String, String>{};
  List<_StoreItem> _items = const [];
  Map<String, String> _categories = const {};
  Map<String, _StoreTask> _tasks = const {};
  String _category = '';
  _PluginSort _sort = _PluginSort.nameAsc;
  String? _error, _mode, _recovery, _checkError, _batchNotice;
  Timer? _debounce, _poll;
  int _request = 0;
  bool _installed = false, _loading = true, _polling = false;
  bool _checkingExtensions = false;
  bool get _plugins => widget.kind == _StoreKind.plugin;
  bool get _batchInstalling => !_plugins && _pending.containsKey('');
  _StoreBridge get _bridge => _StoreBridge(widget.kind);

  String _label(String zh, String en) =>
      DshChatStrings.of(context).languageCode == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _search = TextEditingController(text: widget.initialSearch.trim());
    unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _poll?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool refresh = false, bool checkUpdates = false}) async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _bridge.list(
        query: _search.text.trim(),
        installed: _installed,
        checkUpdates: checkUpdates,
        refresh: refresh,
        category: _installed ? '' : _category,
        sort: _sort,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _items = result.items;
        _categories = result.categories;
        if (!_categories.containsKey(_category)) _category = '';
        _tasks = result.tasks;
        _mode = result.mode;
        _recovery = result.recovery;
        _error = result.error;
      });
      _schedulePoll();
    } catch (error) {
      if (mounted && request == _request) {
        setState(() => _error = _errorText(error));
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _schedulePoll() {
    if (_poll?.isActive == true || _polling) return;
    if (!_hasWork) return;
    _poll = Timer(const Duration(seconds: 1), _pollTasks);
  }

  bool get _hasWork =>
      _pending.keys.any((id) => !_confirming.contains(id)) ||
      _tasks.entries.any(
        (entry) => entry.value.running && !_confirming.contains(entry.key),
      );

  Future<void> _pollTasks() async {
    if (!_hasWork) return;
    _polling = true;
    final request = _request;
    try {
      final tasks = await _bridge.tasks();
      if (!mounted || request != _request) return;
      final finished = _tasks.entries.any(
        (entry) =>
            entry.value.running &&
            !_pending.containsKey(entry.key) &&
            tasks[entry.key]?.running != true,
      );
      setState(() => _tasks = tasks);
      if (finished) await _load();
    } catch (error) {
      if (mounted && request == _request) {
        setState(() => _error = _errorText(error));
      }
    } finally {
      _polling = false;
      if (mounted) _schedulePoll();
    }
  }

  String _errorText(Object error) => switch (error) {
    PlatformException(:final message, :final code) => _text(message) ?? code,
    MissingPluginException() => _label(
      '此平台无法管理商店项目。',
      'Store management is unavailable.',
    ),
    _ => _label('无法读取商店数据。', 'Could not read store data.'),
  };

  void _changeView(bool installed) {
    if (installed == _installed) return;
    _debounce?.cancel();
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _installed = installed;
      if (_plugins) {
        _search.clear();
        _items = const [];
      }
    });
    if (_plugins) unawaited(_load(checkUpdates: installed));
  }

  void _searchChanged(String value) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _debounce?.cancel();
    if (!_plugins || _installed) {
      setState(() {});
      return;
    }
    _request++;
    setState(() {
      _items = const [];
      _error = null;
      _loading = true;
    });
    _debounce = Timer(DshWaits.searchDebounce, _load);
  }

  void _changeFilter({String? category, _PluginSort? sort}) {
    _debounce?.cancel();
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      if (category != null) _category = category;
      if (sort != null) _sort = sort;
      _items = const [];
    });
    unawaited(_load());
  }

  Future<void> _checkExtensions() async {
    if (_checkingExtensions || _batchInstalling) return;
    setState(() {
      _checkingExtensions = true;
      _checkError = null;
    });
    final ({String title, String message}) report;
    try {
      report = await _bridge.checkExtensions();
    } catch (error) {
      if (mounted) setState(() => _checkError = _errorText(error));
      return;
    } finally {
      if (mounted) setState(() => _checkingExtensions = false);
    }
    if (mounted) {
      await _showStoreDialog(report.title, SelectableText(report.message));
    }
  }

  Future<void> _act(_StoreAction action, String id, {String? version}) async {
    if (_batchInstalling ||
        _pending.containsKey(id) ||
        _tasks[id]?.running == true) {
      return;
    }
    setState(() {
      _errors.remove(id);
      _pending[id] = action;
      if (action == _StoreAction.installMissing) _batchNotice = null;
    });
    _schedulePoll();
    try {
      var reply = await _bridge.act(action, id, version: version);
      while (reply.confirmation != null) {
        if (!mounted) return;
        final confirmation = reply.confirmation!;
        final cancelLabel = _label('取消', 'Cancel');
        final message = action == _StoreAction.installMissing
            ? [
                confirmation.message,
                _label(
                  '需要单独确认的扩展请逐项安装。',
                  'Install extensions that require individual confirmation from their own rows.',
                ),
              ].join('\n\n')
            : confirmation.message;
        setState(() => _confirming.add(id));
        final accepted = await showSettingsDialog<bool>(
          context: context,
          builder: (dialog) => SettingsDialogSurface(
            title: confirmation.title,
            actions: [
              TextButton(
                key: const ValueKey('store-cancel'),
                onPressed: () => Navigator.of(dialog).pop(false),
                child: Text(cancelLabel),
              ),
              FilledButton(
                key: const ValueKey('store-confirm'),
                onPressed: () => Navigator.of(dialog).pop(true),
                child: Text(confirmation.label),
              ),
            ],
            child: Flexible(child: SingleChildScrollView(child: Text(message))),
          ),
        );
        if (!mounted || accepted != true) return;
        setState(() => _confirming.remove(id));
        _schedulePoll();
        reply = await _bridge.act(
          action,
          id,
          version: version,
          token: confirmation.token,
        );
      }
      if (!mounted) return;
      if (reply.ok) {
        if (action == _StoreAction.installMissing) {
          setState(() {
            _batchNotice = reply.empty
                ? _label(
                    '没有可批量安装的扩展。',
                    'No extensions are eligible for batch installation.',
                  )
                : reply.notice;
          });
        }
        _debounce?.cancel();
        await _load();
      } else {
        setState(() {
          _errors[id] = reply.error ?? _label('操作失败。', 'Operation failed.');
        });
        if (action == _StoreAction.installMissing) await _load();
      }
    } catch (error) {
      if (mounted) setState(() => _errors[id] = _errorText(error));
    } finally {
      if (mounted) {
        setState(() {
          _pending.remove(id);
          _confirming.remove(id);
        });
        if (_hasWork) {
          _schedulePoll();
        } else {
          _poll?.cancel();
        }
      }
    }
  }

  String _actionLabel(_StoreAction action) => switch (action) {
    _StoreAction.install => _label('安装', 'Install'),
    _StoreAction.installMissing => _label('安装缺失扩展', 'Install missing'),
    _StoreAction.update => _label('更新', 'Update'),
    _StoreAction.remove => _label('卸载', 'Uninstall'),
    _StoreAction.reinstall => _label('重新安装', 'Reinstall'),
    _StoreAction.activate => _label('激活', 'Activate'),
    _StoreAction.deactivate => _label('停用', 'Deactivate'),
    _StoreAction.selectVersion => _label('选择版本', 'Select version'),
    _StoreAction.enablePlugin => _label('启用插件', 'Enable plugin'),
    _StoreAction.disablePlugin => _label('停用插件', 'Disable plugin'),
    _StoreAction.restorePlugins => _label('恢复插件', 'Restore plugins'),
  };

  String _sortLabel(_PluginSort sort) => switch (sort) {
    _PluginSort.nameAsc => _label('名称 A\u2013Z', 'Name A\u2013Z'),
    _PluginSort.nameDesc => _label('名称 Z\u2013A', 'Name Z\u2013A'),
    _PluginSort.recent => _label('最近更新', 'Recently updated'),
  };

  Future<void> _showStoreDialog(String title, Widget child, {Key? key}) =>
      showSettingsDialog<void>(
        context: context,
        builder: (dialog) => SettingsDialogSurface(
          key: key,
          title: title,
          actions: [
            TextButton(
              key: const ValueKey('store-detail-close'),
              onPressed: () => Navigator.of(dialog).pop(),
              child: Text(_label('关闭', 'Close')),
            ),
          ],
          child: Flexible(child: SingleChildScrollView(child: child)),
        ),
      );

  void _showPluginDetail(_StoreItem item) {
    FocusScope.of(context).unfocus();
    final category = item.category;
    final fields = <(String, String)>[
      (_label('软件包', 'Package'), item.id),
      if (category != null)
        (_label('分类', 'Category'), _categories[category] ?? category),
      if (item.versionLine case final version?)
        (_label('版本', 'Version'), version),
      if (item.builtin) (_label('来源', 'Source'), _label('内置', 'Built in')),
      if (item.author case final author?) (_label('作者', 'Author'), author),
      if (item.repository case final repository?)
        (_label('仓库', 'Repository'), repository),
      if (item.homepage case final homepage?)
        (_label('主页', 'Homepage'), homepage),
      if (item.size case final size?) (_label('解包大小', 'Unpacked size'), size),
      if (item.updatedAt case final updatedAt?)
        (
          _label('最近更新', 'Updated'),
          MaterialLocalizations.of(context).formatCompactDate(updatedAt),
        ),
    ];
    unawaited(
      _showStoreDialog(
        item.name,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (item.description case final description?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SelectableText(description),
              ),
            for (final (label, value) in fields)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: Theme.of(context).textTheme.labelMedium),
                    SelectableText(value),
                  ],
                ),
              ),
          ],
        ),
        key: const ValueKey('store-plugin-detail'),
      ),
    );
  }

  List<_StoreItem> get _visibleItems {
    if (_plugins && !_installed) return _items;
    final query = _search.text.trim().toLowerCase();
    return _items.where((item) {
      if (_installed && !item.installed) return false;
      return query.isEmpty ||
          [
            item.id,
            item.name,
            item.description ?? '',
          ].any((value) => value.toLowerCase().contains(query));
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final items = _visibleItems;
    final title = _plugins
        ? _label('插件', 'Plugins')
        : _label('扩展', 'Extensions');
    return Scaffold(
      backgroundColor: colors.paper,
      appBar: AppBar(
        title: Text(
          title,
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(color: colors.ink, fontWeight: FontWeight.w600),
        ),
        backgroundColor: colors.paper,
        foregroundColor: colors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: [
          IconButton(
            tooltip: _label('刷新', 'Refresh'),
            onPressed: _loading
                ? null
                : () => _load(
                    refresh: true,
                    checkUpdates: _plugins && _installed,
                  ),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SettingsBackdrop(
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView.builder(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                itemCount: items.length + 1,
                itemBuilder: (context, index) => index == 0
                    ? _controls(items.isEmpty, colors)
                    : _row(items[index - 1], colors),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls(bool empty, DshColors colors) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('store-search'),
          controller: _search,
          onChanged: _searchChanged,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) {
            if (_debounce?.isActive != true) return;
            _debounce?.cancel();
            unawaited(_load());
          },
          decoration: InputDecoration(
            hintText: _label('搜索', 'Search'),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: _label('清除搜索', 'Clear search'),
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      _search.clear();
                      _searchChanged('');
                    },
                  ),
            filled: true,
            fillColor: colors.surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(
                DshTokens.of(context).radius.sm,
              ),
              borderSide: BorderSide(color: colors.line),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              key: const ValueKey('store-market'),
              label: Text(_label('市场', 'Market')),
              selected: !_installed,
              onSelected: (_) => _changeView(false),
            ),
            ChoiceChip(
              key: const ValueKey('store-installed'),
              label: Text(_label('已安装', 'Installed')),
              selected: _installed,
              onSelected: (_) => _changeView(true),
            ),
            if (_plugins && _installed)
              TextButton(
                onPressed: _loading ? null : () => _load(checkUpdates: true),
                child: Text(_label('检查更新', 'Check for updates')),
              ),
            if (_mode case final mode?) Text(mode),
          ],
        ),
        if (_plugins)
          Row(
            children: [
              Expanded(
                child: !_installed && _categories.isNotEmpty
                    ? DropdownButton<String>(
                        key: const ValueKey('store-category'),
                        borderRadius: BorderRadius.circular(
                          DshTokens.of(context).radius.md,
                        ),
                        dropdownColor: DshPalette.of(context).surface,
                        value: _category,
                        isExpanded: true,
                        items: [
                          DropdownMenuItem(
                            value: '',
                            child: Text(_label('全部分类', 'All categories')),
                          ),
                          for (final entry in _categories.entries)
                            DropdownMenuItem(
                              value: entry.key,
                              child: Text(
                                entry.value,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null && value != _category) {
                            _changeFilter(category: value);
                          }
                        },
                      )
                    : const SizedBox.shrink(),
              ),
              PopupMenuButton<_PluginSort>(
                key: const ValueKey('store-sort'),
                tooltip: '${_label('排序', 'Sort')} \u00b7 ${_sortLabel(_sort)}',
                icon: const Icon(Icons.sort_rounded),
                initialValue: _sort,
                onSelected: (value) {
                  if (_sort != value) _changeFilter(sort: value);
                },
                itemBuilder: (context) => [
                  for (final sort in _PluginSort.values)
                    PopupMenuItem(value: sort, child: Text(_sortLabel(sort))),
                ],
              ),
            ],
          )
        else ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('store-check-all'),
                onPressed: _checkingExtensions || _batchInstalling
                    ? null
                    : _checkExtensions,
                icon: const Icon(Icons.fact_check_outlined),
                label: Text(_label('检测全部', 'Check all')),
              ),
              OutlinedButton.icon(
                key: const ValueKey('store-install-missing'),
                onPressed: _checkingExtensions || _batchInstalling
                    ? null
                    : () => _act(_StoreAction.installMissing, ''),
                icon: const Icon(Icons.download_rounded),
                label: Text(_actionLabel(_StoreAction.installMissing)),
              ),
            ],
          ),
          if (_checkingExtensions ||
              (_batchInstalling && !_confirming.contains('')))
            const LinearProgressIndicator(),
          if (_checkError case final error?) _message(error, colors.bad),
          if (_errors[''] case final error?) _message(error, colors.bad),
          if (_batchNotice case final notice?) _message(notice, colors.inkSoft),
        ],
        if (_recovery case final recovery?) ...[
          _message(recovery, colors.inkSoft),
          TextButton(
            onPressed: _pending.containsKey('')
                ? null
                : () => _act(_StoreAction.restorePlugins, ''),
            child: Text(_actionLabel(_StoreAction.restorePlugins)),
          ),
          if (_errors[''] case final error?) _message(error, colors.bad),
        ],
        if (_loading) const LinearProgressIndicator(),
        if (_error case final error?) _message(error, colors.bad),
        if (!_loading && empty && _error == null)
          _message(_label('没有匹配项目', 'No matching items'), colors.inkSoft),
      ],
    ),
  );

  Widget _message(String message, Color color) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Semantics(
      liveRegion: true,
      child: SelectableText(message, style: TextStyle(color: color)),
    ),
  );

  Widget _row(_StoreItem item, DshColors colors) {
    final task = _tasks[item.id];
    final pending = _pending[item.id];
    final busy = task?.running == true || pending != null;
    final error = _errors[item.id] ?? task?.error;
    final statusParts = [
      if (!_plugins) ?item.category,
      item.status ??
          (item.installed
              ? _label('已安装', 'Installed')
              : _label('未安装', 'Not installed')),
      ?item.versionLine,
    ];
    return Padding(
      key: ValueKey('store-item-${item.id}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
          side: BorderSide(color: colors.line.withValues(alpha: .42)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      item.name,
                      style: TextStyle(
                        color: colors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_plugins)
                    IconButton(
                      key: ValueKey('store-detail-${item.id}'),
                      tooltip: _label('插件详情', 'Plugin details'),
                      icon: const Icon(Icons.info_outline_rounded),
                      onPressed: () => _showPluginDetail(item),
                    ),
                ],
              ),
              if (_plugins && item.name != item.id)
                Text(item.id, style: TextStyle(color: colors.inkSoft)),
              if (item.description case final description?)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    description,
                    style: TextStyle(color: colors.inkSoft),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  statusParts.join(' \u00b7 '),
                  style: TextStyle(color: colors.inkSoft),
                ),
              ),
              if (item.note case final note?) _message(note, colors.inkSoft),
              if (busy && !_confirming.contains(item.id)) ...[
                _message(
                  task?.running == true
                      ? task?.stage ?? _label('正在处理', 'Working')
                      : '${_actionLabel(pending!)}\u2026',
                  colors.inkSoft,
                ),
                LinearProgressIndicator(
                  key: ValueKey('store-progress-${item.id}'),
                  value: task?.running == true ? task?.progress : null,
                ),
              ] else if (!busy) ...[
                if (error != null) _message(error, colors.bad),
                if (item.versions.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final version in item.versions)
                        ChoiceChip(
                          label: Text(
                            version.installed
                                ? '${version.label} \u2713'
                                : version.label,
                          ),
                          selected: version.id == item.selectedVersion,
                          onSelected: _batchInstalling
                              ? null
                              : (_) => _act(
                                  _StoreAction.selectVersion,
                                  item.id,
                                  version: version.id,
                                ),
                        ),
                    ],
                  ),
                if (item.actions.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final action in item.actions)
                        OutlinedButton(
                          key: ValueKey('store-${action.name}-${item.id}'),
                          onPressed: _batchInstalling
                              ? null
                              : () => _act(
                                  action,
                                  item.id,
                                  version: action == _StoreAction.update
                                      ? item.version
                                      : null,
                                ),
                          child: Text(_actionLabel(action)),
                        ),
                    ],
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
