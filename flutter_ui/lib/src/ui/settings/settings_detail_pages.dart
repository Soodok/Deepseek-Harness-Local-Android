import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../bridge/host_bridge.dart';
import '../../model/composer_model.dart';
import '../../model/settings_model.dart';
import '../../state/chat_controller.dart';
import '../../state/settings_controller.dart';
import '../../transport/dsh_rpc_connection.dart';
import '../../theme/dsh_tokens.dart';
import '../../theme/display_scale.dart';
import '../../theme/dsh_theme.dart';
import '../chat_strings.dart';
import '../composer_sheets.dart';
import '../manual_ssh_page.dart';
import '../model_picker.dart' show effortFor;
import 'model_partners.dart';
import 'appearance_extras_page.dart';
import 'connection_settings_pages.dart';
import 'settings_background.dart';
import 'settings_page.dart';
import 'settings_scope.dart';
import 'system_permissions_page.dart';
import 'settings_ui.dart';

part 'official_model_providers.dart';

class PersonalizationPage extends StatelessWidget {
  const PersonalizationPage({super.key});
  @override
  Widget build(BuildContext context) {
    final appearance = DshAppearance.maybeOf(context);
    final colors = DshPalette.of(context);
    final size = DshDisplayScope.sizeOf(context);
    final onSizeChanged = DshDisplayScope.onChangedOf(context);
    final settings = SettingsScope.preferencesOf(context);
    return _SettingsDetail(
      title: '个性化主题',
      children: [
        const _SectionTitle('显示大小'),
        _SettingsGroup(
          children: [
            for (final option in DshDisplaySize.values)
              ListTile(
                key: ValueKey('settings-display-' + option.wireValue),
                // The canvas paints 52 logical units as 46.8dp at the compact
                // size, so the row asks for a real 48dp target instead.
                minTileHeight: DshDisplayScope.atLeastTarget(context, 52),
                // Unsupported here: the whole group is disabled (38%), not
                // three tappable rows above a note saying they do nothing.
                enabled: onSizeChanged != null,
                title: Text(option.label),
                subtitle: Text(_displayHint(option)),
                trailing: Icon(
                  size == option
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: size == option ? colors.ice : colors.inkFaint,
                ),
                onTap: onSizeChanged == null
                    ? null
                    : () => onSizeChanged(option),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SettingsSpace.xs,
            SettingsSpace.s,
            SettingsSpace.xs,
            0,
          ),
          child: Text(
            // Plain product language: what changes for the reader, not how the
            // canvas is implemented. A disabled group cannot promise a switch
            // that this environment does not have.
            onSizeChanged == null
                ? '当前环境不支持调整显示大小。'
                : '调整文字和控件大小，不影响系统设置；仍遵循系统字体大小。',
            style: TextStyle(
              color: colors.inkSoft,
              fontSize: SettingsType.caption,
              height: SettingsType.lineHeight,
            ),
          ),
        ),
        const SizedBox(height: 24),
        const _SectionTitle('外观模式'),
        _SettingsGroup(
          children: [
            for (final mode in ThemeMode.values)
              ListTile(
                key: ValueKey('settings-theme-' + mode.name),
                minTileHeight: DshDisplayScope.atLeastTarget(context, 52),
                title: Text(switch (mode) {
                  ThemeMode.system => '跟随系统',
                  ThemeMode.light => '浅色',
                  ThemeMode.dark => '深色',
                }),
                trailing: Icon(
                  appearance?.mode == mode
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: appearance?.mode == mode
                      ? colors.ice
                      : colors.inkFaint,
                ),
                onTap: appearance == null
                    ? null
                    : () => appearance.onChanged(mode),
              ),
          ],
        ),
        const SizedBox(height: 24),
        const _SectionTitle('自然配色'),
        LayoutBuilder(
          builder: (context, constraints) => Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final mood in DshMood.values)
                SizedBox(
                  width: (constraints.maxWidth - 12) / 2,
                  child: Material(
                    color: appearance?.mood == mood
                        ? colors.ice.withValues(alpha: .08)
                        : colors.surfaceRaised,
                    // Selected palette: accent outline + check, like every
                    // other selection on the settings pages.
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(SettingsRadius.l),
                      side: appearance?.mood == mood
                          ? BorderSide(color: colors.ice, width: 2)
                          : BorderSide(color: colors.line.withValues(alpha: .42)),
                    ),
                    child: InkWell(
                      key: ValueKey('settings-mood-' + mood.name),
                      borderRadius: BorderRadius.circular(
                        DshTokens.of(context).radius.md,
                      ),
                      onTap: appearance == null
                          ? null
                          : () => appearance.onMoodChanged?.call(mood),
                      child: Padding(
                        padding: const EdgeInsets.all(SettingsSpace.l),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                for (final color in [
                                  DshPalette.colorsFor(
                                    mood,
                                    Brightness.light,
                                  ).paper,
                                  DshPalette.colorsFor(
                                    mood,
                                    Brightness.dark,
                                  ).surface,
                                  DshPalette.colorsFor(
                                    mood,
                                    Brightness.light,
                                  ).ice,
                                ])
                                  Container(
                                    width: 24,
                                    height: 24,
                                    margin: const EdgeInsets.only(right: 8),
                                    decoration: BoxDecoration(
                                      color: color,
                                      shape: BoxShape.circle,
                                      border: Border.all(color: colors.line),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              children: [
                                Text(
                                  mood.label,
                                  style: TextStyle(
                                    color: colors.ink,
                                    fontSize: DshTokens.of(context)
                                        .text
                                        .cardTitle,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (appearance?.mood == mood)
                                  Icon(
                                    Icons.check_rounded,
                                    color: colors.ice,
                                    size: 20,
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(
          '配色会同时应用到对话、子代理和设置。界面会遵循系统的减少动效与高对比度设置。',
          style: TextStyle(
            color: colors.inkSoft,
            fontSize: DshTokens.of(context).text.label,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 24),
        if (settings?.onIndexLayoutChanged != null) ...[
          const _SectionTitle('设置目录'),
          _SettingsGroup(
            children: [
              ListTile(
                key: const ValueKey('settings-index-appearance'),
                leading: Icon(_indexLayoutIcon(settings!.indexLayout)),
                title: const Text('首页布局'),
                subtitle: Text(settings.indexLayout.label),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push<void>(
                  SettingsPageRoute(builder: (_) => const _IndexLayoutPage()),
                ),
              ),
              if (settings.background case final background?)
                ListTile(
                  key: const ValueKey('settings-background-entry'),
                  leading: const Icon(Icons.wallpaper_outlined),
                  title: const Text('设置背景'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push<void>(
                    SettingsPageRoute(
                      builder: (_) => _SettingsBackgroundPage(background),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 24),
        ],
        const _SectionTitle('网页界面'),
        _SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.web_outlined),
              title: const Text('Web 外观'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                SettingsPageRoute(
                  builder: (_) => const WebShellAppearancePage(),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

IconData _indexLayoutIcon(SettingsIndexLayout layout) => switch (layout) {
  SettingsIndexLayout.list => Icons.view_list_outlined,
  SettingsIndexLayout.grid => Icons.grid_view_outlined,
  SettingsIndexLayout.collapse => Icons.view_agenda_outlined,
};

class _IndexLayoutPage extends StatelessWidget {
  const _IndexLayoutPage();

  @override
  Widget build(BuildContext context) {
    final settings = SettingsScope.preferencesOf(context);
    return _SettingsDetail(
      title: '设置首页布局',
      children: [
        _SettingsGroup(
          children: [
            for (final layout in SettingsIndexLayout.values)
              ListTile(
                key: ValueKey('settings-index-layout-${layout.name}'),
                leading: Icon(_indexLayoutIcon(layout)),
                title: Text(layout.label),
                subtitle: Text(switch (layout) {
                  SettingsIndexLayout.list => '每项显示名称和说明',
                  SettingsIndexLayout.grid => '两列图标入口',
                  SettingsIndexLayout.collapse => '按需展开各分组',
                }),
                selected: settings?.indexLayout == layout,
                trailing: Icon(
                  settings?.indexLayout == layout
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                onTap: settings?.onIndexLayoutChanged == null
                    ? null
                    : () => settings!.onIndexLayoutChanged!(layout),
              ),
          ],
        ),
      ],
    );
  }
}

class _SettingsBackgroundPage extends StatefulWidget {
  const _SettingsBackgroundPage(this.background);

  final SettingsBackgroundController background;

  @override
  State<_SettingsBackgroundPage> createState() =>
      _SettingsBackgroundPageState();
}

class _SettingsBackgroundPageState extends State<_SettingsBackgroundPage> {
  double? _alphaDraft;

  Future<void> _change(String action, [Map<String, Object?>? values]) async {
    final ok = await widget.background.run(action, values);
    if (!mounted) return;
    if (_alphaDraft != null) setState(() => _alphaDraft = null);
    if (!ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法保存设置背景，请重试。')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.background;
    final colors = DshPalette.of(context);
    return ListenableBuilder(
      listenable: background,
      builder: (context, _) {
        final alpha = _alphaDraft ?? background.alpha.toDouble();
        final hasPhoto = background.photo != null;
        return _SettingsDetail(
          title: '设置背景',
          children: [
            AspectRatio(
              aspectRatio: 2.2,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  DshTokens.of(context).radius.sm,
                ),
                child: ColoredBox(
                  color: colors.paperDeep,
                  child: hasPhoto
                      ? SettingsBackgroundImage(
                          key: const ValueKey('settings-background-preview'),
                          background: background,
                          alpha: alpha / 100,
                        )
                      : Icon(Icons.wallpaper_outlined, color: colors.inkSoft),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (background.busy) const LinearProgressIndicator(),
            if (!background.busy && !background.supported)
              TextButton(
                onPressed: () => _change('Get'),
                child: const Text('重新读取背景设置'),
              ),
            if (background.supported)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('settings-background-choose'),
                    onPressed: background.busy ? null : () => _change('Pick'),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(hasPhoto ? '更换图片' : '选择图片'),
                  ),
                  if (hasPhoto)
                    TextButton.icon(
                      onPressed: background.busy
                          ? null
                          : () => _change('Clear'),
                      icon: const Icon(Icons.restore_rounded),
                      label: const Text('恢复默认'),
                    ),
                ],
              ),
            if (hasPhoto) ...[
              const SizedBox(height: 16),
              _SectionTitle('图片强度 ${alpha.round()}%'),
              Slider(
                label: '${alpha.round()}%',
                max: 100,
                divisions: 20,
                value: alpha,
                onChanged: background.busy
                    ? null
                    : (value) => setState(() => _alphaDraft = value),
                onChangeEnd: (value) =>
                    _change('Set', {'alpha': value.round()}),
              ),
              // Blur strength with the same four steps as Android (it was a
              // switch that wrote 50, so the two apps could not agree).
              const SizedBox(height: SettingsSpace.s),
              _SectionTitle('柔化图片'),
              SegmentedButton<int>(
                key: const ValueKey('settings-background-blur'),
                showSelectedIcon: false,
                segments: [
                  for (final (value, label) in [
                    (0, '关'),
                    (25, '轻'),
                    (50, '中'),
                    (75, '强'),
                  ])
                    ButtonSegment(value: value, label: Text(label)),
                ],
                selected: {
                  settingsBlurPresets.reduce(
                    (a, b) => (background.blur - a).abs() <=
                            (background.blur - b).abs()
                        ? a
                        : b,
                  ),
                },
                onSelectionChanged: background.busy
                    ? null
                    : (value) => _change('Set', {'blur': value.first}),
              ),
            ],
          ],
        );
      },
    );
  }
}

class ModelConfigurationPage extends StatelessWidget {
  const ModelConfigurationPage({
    super.key,
    required this.controller,
    this.providers,
  });
  final ChatController? controller;
  final ModelProviderSettings? providers;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller ?? const AlwaysStoppedAnimation(0),
    builder: (context, _) => _SettingsDetail(
      title: '模型配置',
      children: [
        if (controller case final chat?) ...[
          _SectionTitle([
            chat.transport.isFixture ? '当前会话 · 演示模型' : '当前会话模型',
            if (chat.models.isNotEmpty) '${chat.models.length} 个可选',
          ].join(' · ')),
          _CurrentModel(chat: chat),
          const SizedBox(height: 24),
        ],
        const _SectionTitle('本机服务提供商'),
        if (providers case final OfficialKeySettings official
            when official.supportsOfficialProviders)
          _OfficialProviders(
            key: ObjectKey(official),
            service: official,
            chat: controller,
          ),
        if (providers case final service?)
          _ProviderSettings(service: service, chat: controller)
        else
          const ListTile(title: Text('当前引擎不提供模型配置接口')),
      ],
    ),
  );
}

class _CurrentModel extends StatelessWidget {
  const _CurrentModel({required this.chat});
  final ChatController chat;

  @override
  Widget build(BuildContext context) {
    final models = chat.models;
    final active = models
        .where((m) => m.id == chat.selectedModelId)
        .firstOrNull;
    final effort = active == null
        ? null
        : effortFor(active, chat.selectedReasoningEffort);
    final palette = DshPalette.of(context);
    final text = DshTokens.of(context).text;
    final details = [
      ?active?.group,
      if (effort != null) '推理强度 · ${effort.label}',
      if (effort == null) '点此切换模型',
    ];
    return _SettingsGroup(
      children: [
        ListTile(
          key: ValueKey('settings-model-${active?.id ?? 'unselected'}'),
          minTileHeight: 84,
          leading: CircleAvatar(
            backgroundColor: palette.sendBlue.withValues(alpha: .1),
            foregroundColor: palette.sendBlue,
            child: const Icon(Icons.auto_awesome_rounded, size: 21),
          ),
          title: Text(
            active?.label ?? (models.isEmpty ? '暂无可用模型' : '选择模型'),
            style: TextStyle(
              color: palette.ink,
              fontSize: text.cardTitle,
              fontWeight: text.strong,
            ),
          ),
          subtitle: Text(
            models.isEmpty ? '登录账号或添加服务商后刷新' : details.join('  ·  '),
            style: TextStyle(
              color: palette.inkSoft,
              fontSize: text.label,
              height: 1.5,
            ),
          ),
          trailing: Icon(
            models.isEmpty ? Icons.refresh_rounded : Icons.unfold_more_rounded,
            color: palette.sendBlue,
          ),
          onTap: () =>
              showModelSelector(context, chat, allowConfiguration: false),
        ),
      ],
    );
  }
}

class _ProviderSettings extends StatefulWidget {
  const _ProviderSettings({required this.service, this.chat});
  final ModelProviderSettings service;
  final ChatController? chat;

  @override
  State<_ProviderSettings> createState() => _ProviderSettingsState();
}

class _ProviderSettingsState extends State<_ProviderSettings> {
  late Future<ProviderSettingsSnapshot?> _snapshot;

  @override
  void initState() {
    super.initState();
    _snapshot = widget.service.loadModelProviders();
  }

  @override
  void didUpdateWidget(covariant _ProviderSettings oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      _removeError = null;
      _snapshot = widget.service.loadModelProviders();
    }
  }

  bool _removing = false;
  String? _removeError;

  void _reload() {
    final next = widget.service.loadModelProviders();
    final chat = widget.chat;
    unawaited(chat?.loadModelCatalog()?.catchError((Object _) {
      if (mounted && chat == widget.chat) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('模型目录刷新失败，请稍后重新读取。')),
        );
      }
    }));
    setState(() {
      _snapshot = next;
    });
  }

  Future<void> _openForm(
    ProviderSettingsSnapshot snapshot, [
    ModelProviderProfile? profile,
  ]) async {
    final changed = await showProviderForm(
      context,
      service: widget.service,
      snapshot: snapshot,
      profile: profile,
    );
    if (mounted && changed) _reload();
  }

  Future<void> _remove(ProviderSettingsSnapshot snapshot, String route) async {
    final confirmed = await showSettingsDialog<bool>(
      context: context,
      builder: (_) => SettingsConfirmDialog(
        title: '移除服务提供商？',
        message: '将从模型目录移除「' + route + '」，保留已保存的 API Key。',
        confirmKey: const ValueKey('provider-confirm-remove'),
        confirmLabel: '移除',
        danger: true,
      ),
    );
    if (!mounted || confirmed != true || _removing) return;
    setState(() {
      _removing = true;
      _removeError = null;
    });
    try {
      await widget.service.removeModelProvider(snapshot, route);
    } on Object catch (error) {
      if (!mounted) return;
      _removeError =
          error is DshRpcException && error.code == 'settings/conflict'
          ? '配置已在其他端更新，未移除服务提供商。'
          : '引擎未确认移除，请核对刷新后的列表。';
    } finally {
      if (mounted) {
        _removing = false;
        _reload();
      }
    }
  }

  @override
  Widget build(
    BuildContext context,
  ) => FutureBuilder<ProviderSettingsSnapshot?>(
    future: _snapshot,
    builder: (context, state) {
      if (state.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator();
      }
      if (state.hasError) {
        return ListTile(
          title: const Text('未能读取服务提供商'),
          trailing: IconButton(
            tooltip: '重新读取',
            icon: const Icon(Icons.refresh),
            onPressed: _reload,
          ),
        );
      }
      final snapshot = state.data;
      if (snapshot == null) return const ListTile(title: Text('引擎未启用自定义提供商'));
      final colors = DshPalette.of(context);
      final text = DshTokens.of(context).text;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingsGroup(
            children: [
              if (_removeError case final error?)
                Semantics(
                  liveRegion: true,
                  child: ListTile(title: Text(error)),
                ),
              if (snapshot.writable)
                ListTile(
                  key: const ValueKey('provider-add'),
                  minTileHeight: 62,
                  leading: Icon(
                    Icons.add_circle_outline_rounded,
                    color: colors.sendBlue,
                  ),
                  title: Text(
                    '添加服务提供商',
                    style: TextStyle(
                      color: colors.sendBlue,
                      fontSize: text.body,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: snapshot.providers.isEmpty
                      ? Text(
                          '填写 API 地址和密钥，自动发现或手动添加模型',
                          style: TextStyle(fontSize: text.label),
                        )
                      : null,
                  onTap: _removing ? null : () => _openForm(snapshot),
                ),
              for (final profile in snapshot.providers)
                ListTile(
                  key: ValueKey('provider-edit-' + profile.route),
                  contentPadding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  title: Text(
                    profile.route,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: text.body,
                      fontWeight: text.strong,
                    ),
                  ),
                  subtitle: _ProviderSummary(profile: profile),
                  onTap: !snapshot.writable || _removing
                      ? null
                      : () => _openForm(snapshot, profile),
                  trailing: !snapshot.writable
                      ? null
                      : IconButton(
                          key: ValueKey('provider-remove-' + profile.route),
                          tooltip: '移除 ' + profile.route,
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            color: colors.inkSoft,
                            size: 20,
                          ),
                          onPressed: _removing
                              ? null
                              : () => _remove(snapshot, profile.route),
                        ),
                ),
              if (!snapshot.writable) const ListTile(title: Text('引擎配置为只读')),
            ],
          ),
          if (snapshot.writable && !_removing)
            ModelPartnersEntry(service: widget.service, onSaved: _reload),
        ],
      );
    },
  );
}

class _ProviderSummary extends StatelessWidget {
  const _ProviderSummary({required this.profile});
  final ModelProviderProfile profile;

  @override
  Widget build(BuildContext context) {
    final endpoint = Uri.tryParse(profile.baseUrl);
    final host = endpoint == null || endpoint.host.isEmpty
        ? null
        : '${endpoint.host}${endpoint.hasPort ? ':${endpoint.port}' : ''}';
    final colors = DshPalette.of(context);
    final text = DshTokens.of(context).text;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (host != null)
            Text(
              host,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: text.label, color: colors.inkSoft),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                providerProtocolLabel(profile.api),
                style: TextStyle(color: colors.inkSoft, fontSize: text.meta),
              ),
              Text(
                '${profile.models.length} 个模型',
                style: TextStyle(color: colors.sendBlue, fontSize: text.meta),
              ),
              if (profile.credentialRef != null)
                Tooltip(
                  message: '已关联密钥',
                  child: Icon(
                    Icons.key_rounded,
                    color: colors.inkSoft,
                    size: 16,
                  ),
                ),
            ],
          ),
          if (profile.models.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                profile.models.join('、'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: text.meta, color: colors.inkSoft),
              ),
            ),
        ],
      ),
    );
  }
}

Future<bool> showProviderForm(
  BuildContext context, {
  required ModelProviderSettings service,
  required ProviderSettingsSnapshot snapshot,
  ModelProviderProfile? profile,
  ModelProviderProfile? preset,
}) async =>
    // A full page, not a dialog: the form outgrows one screen (protocol,
    // address, key, model discovery, model list) and a dialog could only
    // scroll inside itself. Back closes it; there is one close path.
    await Navigator.of(context).push<bool>(
      SettingsPageRoute<bool>(
        builder: (_) => _ProviderForm(
          service: service,
          snapshot: snapshot,
          profile: profile,
          preset: preset,
        ),
      ),
    ) ??
    false;

class _ProviderForm extends StatefulWidget {
  const _ProviderForm({
    required this.service,
    required this.snapshot,
    this.profile,
    this.preset,
  });
  final ModelProviderSettings service;
  final ProviderSettingsSnapshot snapshot;
  final ModelProviderProfile? profile;
  final ModelProviderProfile? preset;

  @override
  State<_ProviderForm> createState() => _ProviderFormState();
}

String _newProviderCredentialRef() {
  final random = Random.secure();
  final suffix = List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join().toUpperCase();
  return 'DSH_NATIVE_${suffix}_API_KEY';
}

class _ProviderFormState extends State<_ProviderForm> {
  final _route = TextEditingController();
  final _url = TextEditingController();
  final _models = TextEditingController();
  final _key = TextEditingController();
  late String _api;
  String? _error, _discoveryStatus, _savedRef;
  bool _saving = false;
  bool _discovering = false;
  bool _conflict = false;

  bool get _busy => _saving || _discovering;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile ?? widget.preset;
    _api = profile?.api ?? ModelProviderProfile.protocols.first;
    if (profile != null) {
      _route.text = profile.route;
      if (widget.preset != null) {
        final routes = widget.snapshot.providers.map((p) => p.route).toSet();
        for (var i = 2; routes.contains(_route.text); i++) {
          _route.text = '${profile.route}-$i';
        }
      }
      _url.text = profile.baseUrl;
      _models.text = widget.profile?.models.join(', ') ?? '';
    }
  }

  @override
  void dispose() {
    for (final controller in [_route, _url, _models, _key]) {
      controller.dispose();
    }
    super.dispose();
  }

  List<String> _draftModels() {
    final original = widget.profile?.models;
    if (original != null && _models.text == original.join(', '))
      return original;
    return _models.text
        .split(RegExp(r'[,\r\n，]'))
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList();
  }

  String? _endpointError(String url, String key) {
    final endpoint = Uri.tryParse(url);
    if (endpoint == null ||
        !['https', 'http'].contains(endpoint.scheme) ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment) {
      return '请输入有效的服务地址，不包含账号、查询参数或片段。';
    }
    if (key.isNotEmpty &&
        endpoint.scheme == 'http' &&
        !['127.0.0.1', '::1', 'localhost'].contains(endpoint.host)) {
      return '含 API Key 的非回环服务必须使用 HTTPS。';
    }
    return null;
  }

  Future<void> _discover() async {
    if (_busy || _conflict || _savedRef != null) return;
    final url = _url.text.trim(), key = _key.text.trim();
    final error = _endpointError(url, key);
    setState(() {
      _error = error;
      _discoveryStatus = null;
      _discovering = error == null;
    });
    if (error != null) return;
    try {
      final ids = await widget.service.discoverProviderModels(
        baseUrl: url,
        api: _api,
        apiKey: key.isEmpty ? null : key,
        provider: widget.profile?.baseUrl == url && widget.profile?.api == _api
            ? widget.profile?.route
            : null,
      );
      if (!mounted) return;
      final existing = _draftModels();
      final seen = existing.toSet();
      final added = ids.where(seen.add).toList();
      if (added.isNotEmpty) _models.text = [...existing, ...added].join(', ');
      setState(
        () => _discoveryStatus = ids.isEmpty
            ? '服务未返回模型。'
            : '发现 ' +
                  ids.length.toString() +
                  ' 个模型，新增 ' +
                  added.length.toString() +
                  ' 个。',
      );
    } on Object {
      if (mounted) setState(() => _error = '未能发现模型，请核对服务地址、协议和 API Key。');
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Future<void> _save() async {
    if (_busy || _conflict) return;
    final previous = widget.profile;
    final route = previous?.route ?? _route.text.trim();
    final url = previous != null && _url.text == previous.baseUrl
        ? previous.baseUrl
        : _url.text.trim();
    final models = _draftModels();
    if (previous == null &&
        (!ModelProviderProfile.routePattern.hasMatch(route) ||
            OfficialModelSource.fromId(route) != null ||
            widget.snapshot.providers.any((p) => p.route == route) ||
            models.isEmpty)) {
      setState(() => _error = '请输入未使用的小写标识和至少一个模型 ID。');
      return;
    }
    if (models.toSet().length != models.length) {
      setState(() => _error = '模型 ID 不能重复。');
      return;
    }
    final key = _key.text.trim();
    final error = previous == null || url != previous.baseUrl || key.isNotEmpty
        ? _endpointError(url, key)
        : null;
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    if (_savedRef != null && key.isEmpty) {
      setState(() => _error = '请输入 API Key，或关闭并保留已保存的提供商。');
      return;
    }
    final newRef =
        _savedRef ?? (key.isEmpty ? null : _newProviderCredentialRef());
    setState(() {
      _saving = true;
      _error = null;
      _discoveryStatus = null;
    });
    try {
      if (_savedRef == null) {
        final profile = ModelProviderProfile(
          route: route,
          api: _api,
          baseUrl: url,
          models: models,
          credentialRef: newRef ?? previous?.credentialRef,
        );
        if (previous == null) {
          await widget.service.addModelProvider(widget.snapshot, profile);
        } else {
          await widget.service.updateModelProvider(widget.snapshot, profile);
        }
        _savedRef = newRef;
      }
      if (newRef != null) await widget.service.setModelProviderKey(newRef, key);
      if (!mounted) return;
      _key.clear();
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      final code = error is DshRpcException ? error.code : null;
      setState(() {
        _conflict = code == 'settings/conflict';
        _error = _savedRef != null
            ? '提供商已保存，但 API Key 未确认。可以重试。'
            : switch (code) {
                'settings/conflict' => '配置已在其他端更新，请关闭后重新打开。',
                'settings/provider-destination' =>
                  '原有授权不能用在新地址或协议上。请使用新密钥，或另建服务提供商。',
                _ => '引擎未确认保存，请检查配置后重试。',
              };
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(
    String id,
    String label,
    TextEditingController controller, {
    bool secret = false,
    bool locked = false,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      key: ValueKey('provider-' + id),
      controller: controller,
      enabled: !_busy && !_conflict && !locked && (secret || _savedRef == null),
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      minLines: id == 'models' ? 2 : 1,
      maxLines: id == 'models' ? 4 : 1,
      keyboardType: id == 'models'
          ? TextInputType.multiline
          : id == 'url'
          ? TextInputType.url
          : TextInputType.text,
      textInputAction: id == 'models'
          ? TextInputAction.newline
          : TextInputAction.next,
      decoration: _decoration(label, hint),
    ),
  );

  InputDecoration _decoration(String label, [String? hint]) => InputDecoration(
    labelText: label,
    hintText: hint,
    hintMaxLines: 1,
    filled: true,
    fillColor: DshPalette.of(context).ink.withValues(alpha: .04),
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
      borderSide: BorderSide.none,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
      borderSide: BorderSide(color: DshPalette.of(context).sendBlue),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final editing = widget.profile != null;
    final colors = DshPalette.of(context);
    void close() =>
        Navigator.of(context).pop(_savedRef != null || _conflict);
    return PopScope(
      canPop: !_saving && _savedRef == null && !_conflict,
      onPopInvokedWithResult: (didPop, _) {
        // System back after a save or conflict still reports the change.
        if (!didPop && !_saving) close();
      },
      child: Scaffold(
        key: const ValueKey('settings-provider-form'),
        backgroundColor: colors.paper,
        appBar: AppBar(
          // Full-screen form pattern: close at the start, save at the bottom.
          leading: IconButton(
            tooltip: '关闭',
            onPressed: _saving ? null : close,
            icon: const Icon(Icons.close_rounded),
          ),
          title: Text(editing ? '编辑服务提供商' : '添加服务提供商'),
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(
            SettingsSpace.page,
            SettingsSpace.s,
            SettingsSpace.page,
            SettingsSpace.l,
          ),
          child: FilledButton(
            key: const ValueKey('provider-save'),
            onPressed: _busy || _conflict ? null : _save,
            child: Text(_saving ? '保存中…' : '保存'),
          ),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: SettingsSpace.maxWidth,
              ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                SettingsSpace.page,
                SettingsSpace.s,
                SettingsSpace.page,
                SettingsSpace.xl,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.preset != null)
                    const Padding(
                      padding: EdgeInsets.only(bottom: SettingsSpace.l),
                      child: Text('来自合作中转站广告。请核对服务地址，再填写该站的 API Key。'),
                    ),
                  _field(
                    'route',
                    '提供商标识',
                    _route,
                    locked: editing,
                    hint: '小写字母开头，如 my-api',
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: _api,
                    decoration: _decoration('接口协议'),
                    borderRadius: BorderRadius.circular(
                      DshTokens.of(context).radius.md,
                    ),
                    dropdownColor: DshPalette.of(context).surface,
                    isExpanded: true,
                    items: [
                      if (!ModelProviderProfile.protocols.contains(_api))
                        DropdownMenuItem(
                          value: _api,
                          child: Text(
                            providerProtocolLabel(_api),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      for (final api in ModelProviderProfile.protocols)
                        DropdownMenuItem(
                          value: api,
                          child: Text(
                            providerProtocolLabel(api),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: _busy || _conflict || _savedRef != null
                        ? null
                        : (api) {
                            if (api != null) setState(() => _api = api);
                          },
                  ),
                  const SizedBox(height: 12),
                  _field(
                    'url',
                    '服务地址',
                    _url,
                    hint: 'https://api.example.com/v1',
                  ),
                  _field(
                    'key',
                    editing ? '新 API Key（留空保留原值）' : 'API Key（可选）',
                    _key,
                    secret: true,
                  ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      ValueListenableBuilder(
                        valueListenable: _models,
                        builder: (context, _, _) => Text(
                          '已填 ${_draftModels().length} 个模型',
                          style: TextStyle(
                            color: DshPalette.of(context).inkSoft,
                            fontSize: DshTokens.of(context).text.label,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('provider-discover'),
                        onPressed: _busy || _conflict || _savedRef != null
                            ? null
                            : _discover,
                        icon: const Icon(Icons.search_rounded),
                        label: Text(_discovering ? '发现中…' : '发现模型'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  _field('models', '模型 ID', _models, hint: '用逗号或换行分隔'),
                  if (_discoveryStatus case final status?)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Semantics(liveRegion: true, child: Text(status)),
                    ),
                  if (_error case final error?)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The line under「当前会话访问范围」. An unsupported engine must say so rather
/// than show the composer's local default as if the Host held it.
String _sessionPermissionLine(ChatController controller) {
  if (controller.transport is! SessionPermissionTransport)
    return '当前引擎不支持在此修改，请使用 Web 版';
  final current = controller.sessionPermission;
  if (!controller.permissionKnown || current == null) return '宿主当前权限未知，请确认后再修改';
  return current.label;
}

/// A row that cannot write must say why instead of silently doing nothing.
void _explainUnavailablePermission(
  BuildContext context,
  ChatController controller,
) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        controller.transport is SessionPermissionTransport
            ? '正在写入权限，请稍候。'
            : '当前引擎不支持在原生设置里立即修改会话权限，请使用 Web 版。',
      ),
    ),
  );
}

class PermissionsSettingsPage extends StatefulWidget {
  const PermissionsSettingsPage({super.key, required this.controller});
  final ChatController? controller;
  @override
  State<PermissionsSettingsPage> createState() =>
      _PermissionsSettingsPageState();
}

class _PermissionsSettingsPageState extends State<PermissionsSettingsPage> {
  @override
  void initState() {
    super.initState();
    // This page answers "what does the Host hold now", so a reopened page asks
    // again instead of repeating whatever this session remembered.
    unawaited(widget.controller?.refreshSessionConfiguration());
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AnimatedBuilder(
      animation: controller ?? const AlwaysStoppedAnimation(0),
      builder: (context, _) => _SettingsDetail(
        title: '权限管理',
        children: [
          if (controller != null) ...[
            const _SectionTitle('对话工具'),
            _SettingsGroup(
              children: [
                ListTile(
                  key: const ValueKey('settings-session-permission'),
                  minTileHeight: 60,
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('当前会话访问范围'),
                  // This row states the value the Host holds now, not the draft the
                  // composer would apply on the next send.
                  subtitle: Text(_sessionPermissionLine(controller)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: controller.permissionWriteInFlight
                      ? null
                      : controller.canApplySessionPermission
                      ? () => showSessionPermissionSelector(context, controller)
                      : () =>
                            _explainUnavailablePermission(context, controller),
                ),
              ],
            ),
            if (controller.permissionWriteError case final error?)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
                child: Semantics(
                  key: const ValueKey('settings-session-permission-error'),
                  container: true,
                  liveRegion: true,
                  child: Text(
                    '上次修改未生效：' + error,
                    style: TextStyle(
                      color: DshPalette.of(context).bad,
                      fontSize: DshTokens.of(context).text.label,
                      height: 1.55,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 24),
          ],
          const _SectionTitle('Android 权限与能力'),
          _SettingsGroup(
            children: [
              ListTile(
                minTileHeight: 60,
                leading: const Icon(Icons.phonelink_lock_rounded),
                title: const Text('应用权限中心'),
                subtitle: const Text('系统权限、设备能力与引擎权限'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push<void>(
                  SettingsPageRoute(
                    builder: (_) => const SystemPermissionsPage(),
                  ),
                ),
              ),
            ],
          ),
          if (controller != null) ...[
            const SizedBox(height: 20),
            Text(
              '会话工具范围与手机系统权限分别生效。',
              style: TextStyle(
                color: DshPalette.of(context).inkSoft,
                fontSize: DshTokens.of(context).text.label,
                height: 1.6,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 本机引擎、Remote Hub 和手机能力共享分别从宿主读取状态。
class ConnectionsPage extends StatefulWidget {
  const ConnectionsPage({super.key});
  @override
  State<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends State<ConnectionsPage> {
  HostInfo? _host;
  bool _read = false;
  Timer? _hostPoll;
  int _hostRequest = 0;

  @override
  void initState() {
    super.initState();
    _readHost();
  }

  @override
  void dispose() {
    _hostPoll?.cancel();
    super.dispose();
  }

  Future<void> _readHost({int attempts = 30}) async {
    _hostPoll?.cancel();
    final request = ++_hostRequest;
    final info = await HostBridge.readEngineInfo();
    if (!mounted || request != _hostRequest) return;
    setState(() {
      _host = info;
      _read = true;
    });
    // The bundle change is applied before the restarted engine is healthy.
    if (attempts > 0 &&
        const {'Starting', 'Installing', 'Backoff'}.contains(info?.state)) {
      _hostPoll = Timer(const Duration(seconds: 2), () {
        unawaited(_readHost(attempts: attempts - 1));
      });
    }
  }

  String get _engineLine {
    final host = _host;
    if (!_read) return '正在读取引擎报告…';
    if (host == null) return '未检测到本机引擎报告，连接状态未知。';
    if (!host.runtimeResolved) {
      return '引擎正在检测运行环境 · 宿主状态：' + host.state;
    }
    return '引擎运行环境：' + host.runtimeLabel + ' · 宿主状态：' + _stateLabel(host.state);
  }

  /// The Host reports a supervisor state class name. Show what it means to a
  /// reader, and keep unknown states unknown instead of guessing.
  static String _stateLabel(String state) => switch (state) {
    'Healthy' => '运行中',
    'Starting' || 'Installing' => '启动中',
    'SafeMode' => '安全模式',
    'Degraded' => '降级运行',
    'Backoff' => '等待重试',
    'Failed' => '启动失败',
    'Stopped' || 'Idle' => '未运行',
    'preview' => '预览',
    _ => state.trim().isEmpty ? '未知' : state,
  };

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final target = DshDisplayScope.atLeastTarget(context, 60);
    return _SettingsDetail(
      title: '连接与远程',
      // 按用户意图分四组（契约要求），各自的开关、地址、密码互不共用：
      // 连接其他设备的工作区 / 让其他设备连接本机 / 浏览器查看本机 WebUI /
      // 电脑控制手机；最后是与意图无关的「高级」。
      children: [
        const _SectionTitle('连接其他设备的工作区'),
        _SettingsGroup(
          children: [
            ListTile(
              key: const ValueKey('connections-native'),
              minTileHeight: target,
              leading: Icon(Icons.memory_rounded, color: colors.inkSoft),
              title: const Text('本机引擎'),
              subtitle: Semantics(
                key: const ValueKey('connections-status'),
                container: true,
                liveRegion: true,
                child: Text(_engineLine),
              ),
              trailing: IconButton(
                key: const ValueKey('connections-refresh'),
                tooltip: '重新读取引擎状态',
                onPressed: _read ? _readHost : null,
                icon: const Icon(Icons.refresh_rounded),
              ),
              onTap: null,
            ),
            ListTile(
              key: const ValueKey('connections-ssh'),
              minTileHeight: target,
              leading: Icon(Icons.terminal_rounded, color: colors.inkSoft),
              title: const Text('手动 SSH'),
              subtitle: const Text('验证主机指纹后使用密码连接'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push<void>(
                SettingsPageRoute(builder: (_) => const ManualSshPage()),
              ),
            ),
          ],
        ),
        SizedBox(height: _SettingsGroup.gapOf(context)),
        RemoteHubSettingsSection(onEngineChanged: _readHost),
        SizedBox(height: _SettingsGroup.gapOf(context)),
        const ConnectionSharingSettingsSection(),
        SizedBox(height: _SettingsGroup.gapOf(context)),
        const _SectionTitle('高级'),
        _SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('运行时下载代理'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push<void>(
                SettingsPageRoute(
                  builder: (_) => const RuntimeDownloadSettingsPage(),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> showLinuxSettings(BuildContext context) => Navigator.of(context)
    .push<void>(SettingsPageRoute(builder: (_) => const LinuxSettingsPage()));

class LanguageSettingsPage extends StatefulWidget {
  const LanguageSettingsPage({super.key});

  @override
  State<LanguageSettingsPage> createState() => _LanguageSettingsPageState();
}

class _LanguageSettingsPageState extends State<LanguageSettingsPage> {
  static const _languages = {
    'zh': '简体中文',
    'zh-TW': '繁體中文（台灣）',
    'en': 'English',
    'de': 'Deutsch',
    'pt': 'Português',
    'th': 'ไทย',
    'ru': 'Русский',
  };
  late final Future<String?> _initial = HostBridge.readLocale();
  String? _current;
  bool _saving = false;

  Future<void> _select(String code) async {
    setState(() => _saving = true);
    final saved = await HostBridge.writeLocale(code);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (saved) _current = code;
    });
    if (saved) {
      DshChatLocale.maybeOf(context)?.onLanguageChanged?.call(code);
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('语言保存失败，请重试。')));
    }
  }

  @override
  Widget build(BuildContext context) => _SettingsDetail(
    title: '语言',
    children: [
      FutureBuilder<String?>(
        future: _initial,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          final current = _current ?? snapshot.data;
          // The same unavailable row the container page shows.
          if (current == null) {
            return const _SettingsGroup(
              children: [ListTile(title: Text('当前无法更改应用语言。'))],
            );
          }
          return _SettingsGroup(
            children: [
              for (final language in _languages.entries)
                ListTile(
                  key: ValueKey('settings-language-${language.key}'),
                  title: Text(language.value),
                  trailing: language.key == current
                      ? const Icon(Icons.check_rounded)
                      : null,
                  selected: language.key == current,
                  onTap: _saving || language.key == current
                      ? null
                      : () => _select(language.key),
                ),
            ],
          );
        },
      ),
    ],
  );
}

class LinuxSettingsPage extends StatefulWidget {
  const LinuxSettingsPage({super.key});

  @override
  State<LinuxSettingsPage> createState() => _LinuxSettingsPageState();
}

class _LinuxSettingsPageState extends State<LinuxSettingsPage> {
  LinuxSettingsSnapshot? _snapshot;
  String? _error;
  String? _selectedId;
  bool _loading = true;
  bool _installing = false;
  bool _restartRequested = false;
  String? _installPhase;
  int _installAttempt = 0;
  Timer? _installPoll;

  @override
  void dispose() {
    _installPoll?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load(followStartup: true));
  }

  Future<void> _load({
    String? retainSelection,
    bool followStartup = false,
  }) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final snapshot = await HostBridge.readLinuxSettings();
    if (!mounted) return;
    setState(() {
      _snapshot = snapshot;
      final preferred = retainSelection ?? snapshot?.activeId;
      _selectedId =
          snapshot?.options.any((option) => option.id == preferred) == true
          ? preferred
          : snapshot?.options.firstOrNull?.id;
      _loading = false;
    });
    if (followStartup &&
        snapshot?.linuxEnabled == true &&
        snapshot?.engineState == 'starting') {
      unawaited(_restart(requestRestart: false));
    }
  }

  Future<void> _install() async {
    final id = _selectedId;
    if (id == null || _installing) return;
    setState(() {
      _installing = true;
      _error = null;
      _installPhase = null;
    });
    final attempt = ++_installAttempt;
    _installPoll = Timer.periodic(const Duration(seconds: 1), (_) async {
      final phase = await HostBridge.readLinuxInstallPhase(id);
      if (!mounted || !_installing || attempt != _installAttempt) return;
      if (phase != null && phase != _installPhase) {
        setState(() => _installPhase = phase);
      }
    });
    final result = await HostBridge.installLinuxEnvironment(id);
    _installPoll?.cancel();
    if (!mounted) return;
    if (result?['ok'] != true) {
      final snapshot = await HostBridge.readLinuxSettings();
      if (!mounted) return;
      setState(() {
        _installing = false;
        _snapshot = snapshot ?? _snapshot;
        _error = '环境准备失败，请稍后重试。';
      });
      return;
    }
    setState(() {
      _installing = false;
      _restartRequested = false;
    });
    await _load(retainSelection: id);
    if (!mounted) return;
    final snapshot = _snapshot;
    if (snapshot == null || !snapshot.linuxEnabled || snapshot.activeId != id) {
      setState(() => _error = '未能确认环境已选用，请重试。');
      return;
    }
    if (snapshot.engineState == 'starting') {
      await _restart(requestRestart: false);
    } else if (snapshot.restartPending || snapshot.engineState == 'stopped') {
      await _restart();
    }
  }

  Future<void> _restart({bool requestRestart = true}) async {
    if (_restartRequested) return;
    setState(() {
      _restartRequested = true;
      _error = null;
    });
    if (!requestRestart || await HostBridge.restartLinuxEngine()) {
      for (var attempt = 0; attempt < 90; attempt++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (!mounted) return;
        final snapshot = await HostBridge.readLinuxSettings();
        if (!mounted) return;
        if (snapshot == null) continue;
        if (snapshot.engineState == 'failed' ||
            (!requestRestart && snapshot.engineState == 'stopped')) {
          setState(() => _snapshot = snapshot);
          break;
        }
        if (snapshot.restartPending || snapshot.engineState != 'ready') {
          continue;
        }
        setState(() {
          _restartRequested = false;
          _snapshot = snapshot;
        });
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _restartRequested = false;
      _error = '未能确认引擎已重启，请稍后重试。';
    });
  }

  String _stateText(LinuxEnvironmentOption option) {
    if (option.ready &&
        _snapshot?.linuxEnabled == true &&
        _snapshot?.activeId == option.id) {
      if (_restartRequested) {
        return '正在重启引擎';
      }
      if (_snapshot?.engineState == 'failed') return '启动失败';
      if (_snapshot?.restartPending == true) return '重启引擎后生效';
      return _snapshot?.engineState == 'ready' ? '当前环境' : '已选用';
    }
    if (option.ready) return '已准备好';
    return switch (option.state) {
      'not_deployed' => '尚未安装',
      'deploying' => '准备中',
      'broken' => '需要修复',
      'incomplete' => '尚未安装完成',
      _ => option.deployed ? '检查中' : '尚未安装',
    };
  }

  String _progressText(String name) => switch (_installPhase) {
    'downloading' => '正在下载 $name…',
    'extracting' => '正在解包 $name…',
    'checking' => '正在检查 $name…',
    _ => '正在准备 $name…',
  };

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final snapshot = _snapshot;
    final selected = snapshot?.options
        .where((option) => option.id == _selectedId)
        .firstOrNull;
    final isCurrent =
        selected != null &&
        selected.ready &&
        snapshot?.linuxEnabled == true &&
        snapshot?.activeId == selected.id;
    final needsStart = snapshot?.engineState == 'stopped';
    final canSwitch = !_loading && !_installing && !_restartRequested;
    final showStart =
        isCurrent && (snapshot?.restartPending == true || needsStart);
    final showInstall = selected != null && !isCurrent && !_loading;
    final showFooter =
        _installing ||
        _restartRequested ||
        showInstall ||
        showStart ||
        _error != null;
    return PopScope(
      canPop: !_installing,
      child: _SettingsDetail(
        title: '容器环境选择',
        bottom: showFooter
            ? ColoredBox(
                color: colors.surface,
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 728),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_installing || _restartRequested)
                            Semantics(
                              liveRegion: true,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  LinearProgressIndicator(
                                    key: _installing
                                        ? const ValueKey(
                                            'linux-install-progress',
                                          )
                                        : null,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    _installing
                                        ? _progressText(
                                            selected?.name ?? 'Linux',
                                          )
                                        : '正在启动所选环境…',
                                    style: TextStyle(color: colors.inkSoft),
                                  ),
                                ],
                              ),
                            )
                          else ...[
                            if (_error case final error?)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    error,
                                    style: TextStyle(color: colors.bad),
                                  ),
                                ),
                              ),
                            if (showInstall)
                              FilledButton.icon(
                                key: ValueKey('linux-install-${selected.id}'),
                                onPressed: _install,
                                icon: Icon(
                                  selected.ready
                                      ? Icons.check_rounded
                                      : Icons.download_rounded,
                                ),
                                label: Text(
                                  '${switch (selected.state) {
                                    _ when selected.ready => '使用',
                                    'incomplete' => '补全依赖并使用',
                                    'broken' => '修复并使用',
                                    _ => '安装并使用',
                                  }} ${selected.name}',
                                ),
                              )
                            else if (showStart)
                              FilledButton.icon(
                                onPressed: _restart,
                                icon: const Icon(Icons.restart_alt_rounded),
                                label: Text(needsStart ? '启动引擎' : '重启引擎'),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              )
            : null,
        children: [
          if (_loading)
            const _SettingsGroup(
              children: [
                ListTile(
                  key: ValueKey('linux-loading'),
                  title: Text('正在读取环境状态'),
                  subtitle: Text('请稍候'),
                ),
              ],
            )
          else if (snapshot == null || snapshot.options.isEmpty)
            const _SettingsGroup(
              children: [
                ListTile(
                  key: ValueKey('linux-unavailable'),
                  title: Text('Linux 环境不可用'),
                ),
              ],
            )
          else ...[
            // What is actually running, apart from what is selected: the
            // contract's `different` (the engine runs, but not in the chosen
            // container) used to be invisible.
            _SettingsGroup(
              children: [
                ListTile(
                  key: const ValueKey('linux-runtime-status'),
                  leading: Icon(
                    switch (snapshot.engineState) {
                      'ready' => Icons.check_circle_outline_rounded,
                      'failed' => Icons.error_outline_rounded,
                      'different' => Icons.swap_horiz_rounded,
                      'starting' => Icons.hourglass_top_rounded,
                      _ => Icons.pause_circle_outline_rounded,
                    },
                    color: switch (snapshot.engineState) {
                      'ready' => colors.good,
                      'failed' => colors.bad,
                      'different' => colors.warn,
                      _ => colors.inkSoft,
                    },
                  ),
                  title: Text(_runtimeLine(snapshot)),
                  subtitle: snapshot.restartPending
                      ? const Text('所选环境将在重启引擎后生效')
                      : null,
                ),
              ],
            ),
            const SizedBox(height: SettingsSpace.xl),
            const _SectionTitle('选择环境'),
            for (final option in snapshot.options)
              Padding(
                padding: const EdgeInsets.only(bottom: SettingsSpace.m),
                child: _LinuxEnvironmentTile(
                  key: ValueKey('linux-option-${option.id}'),
                  option: option,
                  status: _stateText(option),
                  selected: _selectedId == option.id,
                  onSelect: canSwitch
                      ? () => setState(() => _selectedId = option.id)
                      : null,
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _runtimeLine(LinuxSettingsSnapshot snapshot) {
    final active = snapshot.options
        .where((option) => option.id == snapshot.activeId)
        .firstOrNull
        ?.name;
    if (!snapshot.linuxEnabled) return '未启用 Linux 环境';
    final name = active ?? 'Linux';
    return switch (snapshot.engineState) {
      'ready' => '正在运行：$name',
      'starting' => '正在启动 $name',
      'failed' => '$name 启动失败',
      'different' => '引擎可用，但运行的不是所选的 $name',
      'stopped' => '引擎已停止',
      _ => '运行状态未知',
    };
  }
}

class _LinuxEnvironmentTile extends StatelessWidget {
  const _LinuxEnvironmentTile({
    super.key,
    required this.option,
    required this.status,
    required this.selected,
    required this.onSelect,
  });

  final LinuxEnvironmentOption option;
  final String status;
  final bool selected;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final accent = selected ? colors.ice : colors.inkSoft;
    return Semantics(
      label: [
        option.name,
        if (option.version.isNotEmpty) option.version,
        status,
      ].join('，'),
      excludeSemantics: true,
      checked: selected,
      inMutuallyExclusiveGroup: true,
      enabled: onSelect != null,
      onTap: onSelect,
      child: Material(
        color: selected ? colors.userWash : colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(SettingsRadius.l),
          side: BorderSide(
            color: selected ? colors.ice : colors.line,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsets.all(SettingsSpace.l),
            child: Row(
              children: [
                Icon(
                  option.id == 'ubuntu'
                      ? Icons.cloud_outlined
                      : Icons.landscape_outlined,
                  color: accent,
                ),
                const SizedBox(width: SettingsSpace.l),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        option.name,
                        style: TextStyle(
                          fontSize: DshTokens.of(context).text.cardTitle,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (option.version.isNotEmpty)
                        Text(
                          option.version,
                          style: TextStyle(
                            fontSize: SettingsType.supporting,
                            color: colors.inkSoft,
                          ),
                        ),
                      Text(
                        status,
                        style: TextStyle(
                          fontSize: SettingsType.supporting,
                          color: colors.inkSoft,
                        ),
                      ),
                      // The dependency problem the host reported, if any.
                      if (option.reason.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: SettingsSpace.xs),
                          child: Text(
                            option.reason.trim(),
                            style: TextStyle(
                              fontSize: SettingsType.caption,
                              color: colors.warn,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: accent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _displayHint(DshDisplaySize size) => switch (size) {
  DshDisplaySize.compact => '90%，默认大小，一屏看到更多',
  DshDisplaySize.standard => '100%，与系统显示大小一致',
  DshDisplaySize.relaxed => '110%，字与控件都更大',
};

typedef _SettingsDetail = SettingsDetailPage;

class SettingsDetailPage extends StatelessWidget {
  const SettingsDetailPage({
    super.key,
    required this.title,
    required this.children,
    this.actions,
    this.bottom,
  });
  final String title;
  final List<Widget> children;
  final List<Widget>? actions;
  final Widget? bottom;
  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    return SettingsTheme(
      child: Scaffold(
      backgroundColor: colors.paper,
      bottomNavigationBar: bottom,
      appBar: AppBar(
        title: Text(title),
        backgroundColor: colors.paper,
        foregroundColor: colors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        actions: actions,
      ),
      body: SettingsBackdrop(
        child: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: SettingsSpace.maxWidth,
              ),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  SettingsSpace.page,
                  SettingsSpace.s,
                  SettingsSpace.page,
                  SettingsSpace.xxl,
                ),
                children: groupSettingsRows(children),
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }
}

typedef _SectionTitle = SettingsSectionTitle;
typedef _SettingsGroup = SettingsGroup;

/// The one section title every settings page uses above a [SettingsGroup].
class SettingsSectionTitle extends StatelessWidget {
  const SettingsSectionTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      SettingsSpace.xs,
      0,
      SettingsSpace.xs,
      SettingsSpace.s,
    ),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: TextStyle(
          color: DshPalette.of(context).inkSoft,
          fontSize: SettingsType.section,
          fontWeight: FontWeight.w600,
          height: SettingsType.lineHeight,
        ),
      ),
    ),
  );
}

/// Whether [widget] is a bare settings row (a list tile of any kind).
bool isSettingsRow(Widget widget) =>
    widget is ListTile ||
    widget is SwitchListTile ||
    widget is CheckboxListTile ||
    widget is RadioListTile ||
    widget is ExpansionTile ||
    (widget is KeyedSubtree && isSettingsRow(widget.child));

/// Lays a flat list of page children out the way every settings page does.
/// Consecutive bare rows go into one [SettingsGroup] card (deeper pages used
/// to put them straight on the page background); a [Divider] between rows
/// starts a new card; anything else (section titles, notes, banners, cards
/// that are already grouped) stays as it is. Gaps follow the 4/8 grid:
/// 24 between cards, 8 under a title, 12 around free-standing content.
List<Widget> groupSettingsRows(List<Widget> children) {
  final out = <Widget>[];
  var rows = <Widget>[];
  var lastWasGroup = false;
  void gap(double height) {
    if (out.isNotEmpty) out.add(SizedBox(height: height));
  }

  void flush() {
    if (rows.isEmpty) return;
    gap(lastWasGroup ? SettingsSpace.xl : SettingsSpace.s);
    out.add(SettingsGroup(children: rows));
    rows = [];
    lastWasGroup = true;
  }

  for (final child in children) {
    if (child is Divider) {
      flush();
    } else if (isSettingsRow(child)) {
      rows.add(child);
    } else {
      flush();
      if (child is SettingsGroup) {
        gap(lastWasGroup ? SettingsSpace.xl : SettingsSpace.s);
        lastWasGroup = true;
      } else if (child is SizedBox && child.child == null) {
        // An explicit spacer keeps its own size.
        lastWasGroup = false;
      } else {
        gap(lastWasGroup ? SettingsSpace.m : SettingsSpace.s);
        lastWasGroup = false;
      }
      out.add(child);
    }
  }
  flush();
  return out;
}

/// Rows of one section on a rounded surface, divided by inset lines. Every
/// settings page puts its rows in one, so the pages read alike.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;

  /// The gap between one group and the next section title.
  static double gapOf(BuildContext context) => DshTokens.of(context).space.s24;

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SettingsRadius.l),
        side: BorderSide(color: colors.line.withValues(alpha: .42)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (int i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                indent: SettingsSpace.l,
                endIndent: SettingsSpace.l,
                color: colors.line.withValues(alpha: .5),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}
