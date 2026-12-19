part of 'settings_detail_pages.dart';

/// Built-in routes are projections, never rows in the custom provider config.
class _OfficialProviders extends StatefulWidget {
  const _OfficialProviders({
    super.key,
    required this.service,
    required this.chat,
  });

  final OfficialKeySettings service;
  final ChatController? chat;

  @override
  State<_OfficialProviders> createState() => _OfficialProvidersState();
}

class _OfficialProvidersState extends State<_OfficialProviders> {
  late Future<bool> _account;
  late Future<OfficialKeyStatus> _key;

  @override
  void initState() {
    super.initState();
    _read();
  }

  void _read() {
    _account = widget.service.officialAccountConfigured();
    _key = widget.service.officialKeyStatus();
  }

  Future<void> _manage(OfficialKeyStatus status) async {
    final result = await showSettingsDialog<OfficialKeyStatus>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _OfficialKeyDialog(service: widget.service, status: status),
    );
    if (!mounted || result == null) return;
    setState(() {
      _key = Future.value(result);
    });
    try {
      await widget.chat?.loadModelCatalog();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('模型目录刷新失败，请稍后重新读取。')),
        );
      }
    }
  }

  Widget _route(OfficialModelSource source, {OfficialKeyStatus? status}) {
    final chat = widget.chat;
    final models = chat?.models.where((m) => m.providerId == source.id);
    final selected = models?.where((m) => m.id == chat?.selectedModelId).firstOrNull;
    return ListTile(
      key: ValueKey('provider-builtin-${source.id}'),
      leading: Icon(
        source == OfficialModelSource.account
            ? Icons.account_circle_outlined
            : Icons.key_rounded,
        color: DshPalette.of(context).sendBlue,
      ),
      title: Text(source.label),
      subtitle: Text([
        if (status == null) '已登录' else if (status.stored) '已保存' else '环境提供',
        '官方模型',
        if (selected != null) selected.label,
      ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
      onTap: chat == null
          ? null
          : () => showModelSelector(context, chat, source: source),
      trailing: status != null && status.writable
          ? IconButton(
              key: const ValueKey('provider-official-key-manage'),
              tooltip: '管理官方 API Key',
              onPressed: () => _manage(status),
              icon: const Icon(Icons.edit_outlined),
            )
          : chat == null ? null : const Icon(Icons.chevron_right_rounded),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _account,
    builder: (context, account) => FutureBuilder<OfficialKeyStatus>(
      future: _key,
      builder: (context, key) {
        final status = key.data;
        final rows = <Widget>[
          if (account.data == true) _route(OfficialModelSource.account),
          if (status != null && status.configured)
            _route(OfficialModelSource.apiKey, status: status)
          else if (status != null && status.writable)
            ListTile(
              key: const ValueKey('provider-official-key-manage'),
              leading: const Icon(Icons.key_outlined),
              title: const Text('填写 DeepSeek API Key'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _manage(status),
            ),
          if (account.hasError || key.hasError)
            ListTile(
              title: const Text('部分官方渠道状态未能读取'),
              trailing: IconButton(
                tooltip: '刷新官方渠道',
                onPressed: () => setState(_read),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ),
        ];
        if (rows.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: SettingsGroup(children: rows),
        );
      },
    ),
  );
}

class _OfficialKeyDialog extends StatefulWidget {
  const _OfficialKeyDialog({required this.service, required this.status});
  final OfficialKeySettings service;
  final OfficialKeyStatus status;

  @override
  State<_OfficialKeyDialog> createState() => _OfficialKeyDialogState();
}

class _OfficialKeyDialogState extends State<_OfficialKeyDialog> {
  final _input = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _submit({bool remove = false}) async {
    if (_saving) return;
    if (remove) {
      final confirmed = await showSettingsDialog<bool>(
        context: context,
        builder: (_) => const SettingsConfirmDialog(
          title: '移除官方 API Key？',
          danger: true,
          message: '仅移除本机保存的密钥，不会退出 DeepSeek 账号。',
          confirmKey: ValueKey('provider-official-key-confirm'),
          confirmLabel: '移除',
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = remove
          ? await widget.service.removeOfficialKey()
          : await widget.service.saveOfficialKey(_input.text);
      if (mounted) Navigator.of(context).pop(result);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is ArgumentError ? '请检查 API Key 格式' : '未能确认更改，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: SettingsDialogSurface(
      title: 'DeepSeek API Key',
      actions: [
        if (widget.status.stored)
          IconButton(
            key: const ValueKey('provider-official-key-remove'),
            tooltip: '移除密钥',
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: _saving ? null : () => _submit(remove: true),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('provider-official-key-save'),
          onPressed: _saving ? null : () => _submit(),
          child: Text(widget.status.stored ? '更新' : '保存'),
        ),
      ],
      child: Flexible(
        child: SingleChildScrollView(
          child: TextField(
            key: const ValueKey('provider-official-key-input'),
            controller: _input,
            enabled: !_saving,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              hintText: widget.status.stored ? '输入新密钥' : '输入官方密钥',
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ),
      ),
    ),
  );
}
