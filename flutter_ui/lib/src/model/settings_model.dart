enum SettingsDestination {
  models('模型配置', '模型与服务提供商'),
  plugins('插件管理', '管理工具与功能插件'),
  extensions('扩展编译环境', '编译器、SDK 与命令行工具'),
  containers('容器环境选择', '本机运行环境与 Linux 发行版'),
  connections('连接与远程', 'Remote Hub、设备配对与局域网'),
  language('语言', '应用显示语言'),
  appearance('个性化主题', '配色、深浅模式与显示'),
  instructions('自定义指令', '应用到所有对话的个人指令'),
  pet('悬浮桌宠', '桌宠开关、权限与资源包'),
  permissions('权限管理', '应用权限与工具访问范围'),
  diagnostics('诊断与日志', '查看运行状态与日志'),
  backup('备份与恢复', '管理本地设置与数据'),
  update('升级', '应用版本、运行时更新与下载偏好'),
  feedback('反馈问题', '预览诊断信息并提交反馈'),
  about('关于', '版本、许可与项目说明');

  const SettingsDestination(this.title, this.subtitle);
  final String title, subtitle;
}

enum SettingsIndexLayout {
  list('列表'),
  grid('网格'),
  collapse('折叠分组');

  const SettingsIndexLayout(this.label);
  final String label;

  static SettingsIndexLayout fromWire(String? value) =>
      values.where((layout) => layout.name == value).firstOrNull ?? list;
}

class LinuxEnvironmentOption {
  const LinuxEnvironmentOption({
    required this.id,
    required this.name,
    required this.version,
    required this.state,
    required this.deployed,
    this.reason = '',
  });

  final String id;
  final String name;
  final String version;
  final String state;
  final bool deployed;
  final String reason;

  bool get ready => state == 'ready' && deployed;

  factory LinuxEnvironmentOption.fromMap(Map<Object?, Object?> raw) {
    return LinuxEnvironmentOption(
      id: raw['id'] is String ? raw['id'] as String : '',
      name: raw['name'] is String ? raw['name'] as String : '',
      version: raw['version'] is String ? raw['version'] as String : '',
      state: raw['state'] is String ? raw['state'] as String : 'unknown',
      deployed: raw['deployed'] == true,
      reason: raw['reason'] is String ? raw['reason'] as String : '',
    );
  }
}

class LinuxSettingsSnapshot {
  const LinuxSettingsSnapshot({
    required this.activeId,
    required this.linuxEnabled,
    required this.options,
    this.restartPending = false,
    this.engineState = '',
  });

  final String activeId;
  final bool linuxEnabled;
  final bool restartPending;
  final String engineState;
  final List<LinuxEnvironmentOption> options;

  factory LinuxSettingsSnapshot.fromMap(Map<Object?, Object?> raw) {
    final options = raw['options'] is List
        ? (raw['options'] as List)
              .whereType<Map>()
              .map(
                (option) => LinuxEnvironmentOption.fromMap(
                  Map<Object?, Object?>.from(option),
                ),
              )
              .where((option) => option.id == 'alpine' || option.id == 'ubuntu')
              .toList(growable: false)
        : const <LinuxEnvironmentOption>[];
    return LinuxSettingsSnapshot(
      activeId: raw['active'] is String ? raw['active'] as String : '',
      linuxEnabled: raw['linuxEnabled'] == true,
      restartPending: raw['restartPending'] == true,
      engineState: raw['engineState'] is String
          ? raw['engineState'] as String
          : '',
      options: options,
    );
  }
}

typedef ProviderSettingsSnapshot = ({
  int revision,
  bool writable,
  List<ModelProviderProfile> providers,
});

class ModelProviderProfile {
  const ModelProviderProfile({
    required this.route,
    required this.api,
    required this.baseUrl,
    required this.models,
    this.credentialRef,
  });

  static const protocols = <String>[
    'openai-completions',
    'openai-responses',
    'anthropic-messages',
  ];
  static final routePattern = RegExp(r'^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$');
  final String route, api, baseUrl;
  final List<String> models;
  final String? credentialRef;
}

class AccountProfile {
  const AccountProfile({
    required this.id,
    required this.displayName,
    this.email = '',
    this.avatarUrl,
  });
  final String id, displayName, email;
  final Uri? avatarUrl;
}

class TokenUsageDay {
  const TokenUsageDay({
    required this.date,
    required this.inputTokens,
    required this.outputTokens,
  });
  final DateTime date;
  final int inputTokens, outputTokens;
  int get totalTokens => inputTokens + outputTokens;
}

class UsageHistory {
  UsageHistory({
    required List<TokenUsageDay> days,
    required this.from,
    required this.through,
    this.sourceLabel = '本机会话',
    this.available = true,
  }) : days = List.unmodifiable(days);
  final List<TokenUsageDay> days;
  final DateTime from, through;
  final String sourceLabel;
  final bool available;
}
