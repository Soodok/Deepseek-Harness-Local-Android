import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../bridge/host_bridge.dart';
import '../model/settings_model.dart';
import '../model/tool_content.dart';
import 'header_card_panels.dart' show planCardLabel;

enum HeaderCardKind {
  search,
  runtime,
  newChat,
  sessions,
  settings,
  web,
  model,
  permission,
  page,
  prompt,
  subagents,
  plan,
  compact,
  jobs,
  style,
  theme,
}

/// A text the person saved to drop into the composer from the header.
@immutable
class HeaderPrompt {
  const HeaderPrompt({
    required this.id,
    required this.title,
    required this.text,
  });

  static const maxTitle = 24;
  static const maxText = 4000;
  static const maxCount = 20;

  final String id;

  /// The card face.
  final String title;
  final String text;

  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,40}$');

  /// Null for anything a saved layout should not carry.
  static HeaderPrompt? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], title = raw['title'], text = raw['text'];
    if (id is! String || title is! String || text is! String) return null;
    final name = title.trim();
    if (!_id.hasMatch(id)) return null;
    if (name.isEmpty || name.runes.length > maxTitle) return null;
    if (text.trim().isEmpty || text.runes.length > maxText) return null;
    return HeaderPrompt(id: id, title: name, text: text);
  }

  Map<String, String> toJson() => {'id': id, 'title': title, 'text': text};

  @override
  bool operator ==(Object other) =>
      other is HeaderPrompt &&
      other.id == id &&
      other.title == title &&
      other.text == text;

  @override
  int get hashCode => Object.hash(id, title, text);
}

/// Which cards the person placed in the deck, in their order, plus the prompt
/// cards they wrote and the card they last swiped to the front. Stored by the
/// Android host as one JSON string.
@immutable
class HeaderLayout {
  const HeaderLayout({
    this.ids = defaultIds,
    this.prompts = const [],
    this.front,
  });

  static const defaultIds = ['search', 'runtime', 'new'];
  static const defaults = HeaderLayout();
  static const _maxIds = 64;
  static const maxStorageLength = 65536;

  final List<String> ids;
  final List<HeaderPrompt> prompts;

  /// The placed card shown in front when the deck opens; null for the first.
  final String? front;

  /// Reads a stored layout, keeping only what is valid; with no usable card
  /// left it is the default layout.
  static HeaderLayout parse(Object? raw) {
    if (raw is! String) return defaults;
    final Object? root;
    try {
      root = jsonDecode(raw);
    } on FormatException {
      return defaults;
    }
    if (root is! Map) return defaults;
    final prompts = <HeaderPrompt>[];
    final rawPrompts = root['prompts'];
    if (rawPrompts is List) {
      for (final item in rawPrompts) {
        final prompt = HeaderPrompt.fromJson(item);
        if (prompt == null || prompts.any((p) => p.id == prompt.id)) continue;
        if (prompts.length == HeaderPrompt.maxCount) break;
        prompts.add(prompt);
      }
    }
    final ids = <String>[];
    final rawIds = root['ids'];
    if (rawIds is List) {
      for (final id in rawIds) {
        if (id is! String || ids.contains(id)) continue;
        if (!_known(id, prompts)) continue;
        if (ids.length == _maxIds) break;
        ids.add(id);
      }
    }
    final placed = ids.isEmpty ? defaultIds : ids;
    final rawFront = root['front'];
    final front = rawFront is String && placed.contains(rawFront)
        ? rawFront
        : null;
    if (ids.isEmpty) return HeaderLayout(prompts: prompts, front: front);
    return HeaderLayout(ids: ids, prompts: prompts, front: front);
  }

  static bool _known(String id, List<HeaderPrompt> prompts) {
    if (_fixedKinds.containsKey(id)) return true;
    if (id.startsWith('page:')) return _destination(id) != null;
    if (id.startsWith('prompt:')) {
      final key = id.substring('prompt:'.length);
      return prompts.any((p) => p.id == key);
    }
    return false;
  }

  String encode() => jsonEncode({
    'ids': ids,
    'prompts': [for (final p in prompts) p.toJson()],
    'front': ?front,
  });

  bool get fitsStorage => encode().length <= maxStorageLength;

  HeaderLayout copyWith({
    List<String>? ids,
    List<HeaderPrompt>? prompts,
    String? front,
  }) => HeaderLayout(
    ids: ids ?? this.ids,
    prompts: prompts ?? this.prompts,
    front: front ?? this.front,
  );

  @override
  bool operator ==(Object other) =>
      other is HeaderLayout &&
      listEquals(other.ids, ids) &&
      listEquals(other.prompts, prompts) &&
      other.front == front;

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(ids), Object.hashAll(prompts), front);
}

const _fixedKinds = {
  'search': HeaderCardKind.search,
  'runtime': HeaderCardKind.runtime,
  'new': HeaderCardKind.newChat,
  'sessions': HeaderCardKind.sessions,
  'settings': HeaderCardKind.settings,
  'web': HeaderCardKind.web,
  'model': HeaderCardKind.model,
  'permission': HeaderCardKind.permission,
  'compact': HeaderCardKind.compact,
  'jobs': HeaderCardKind.jobs,
  'style': HeaderCardKind.style,
  'theme': HeaderCardKind.theme,
};

/// Cards the deck adds by itself when there is something to show, in the
/// order they claim the front: a plan the AI just wrote comes first.
const headerLiveCardIds = ['plan', 'subagents'];

SettingsDestination? _destination(String id) =>
    SettingsDestination.values.where((d) => 'page:${d.name}' == id).firstOrNull;

/// One card in the header deck: what its face says and what it leads to.
@immutable
class HeaderCard {
  const HeaderCard({
    required this.id,
    required this.kind,
    required this.label,
    required this.icon,
    this.destination,
    this.prompt,
  });

  /// Stable across runs; the saved layout lists these.
  final String id;
  final HeaderCardKind kind;

  /// The text on the card face.
  final String label;
  final IconData icon;
  final SettingsDestination? destination;
  final HeaderPrompt? prompt;

  /// The kind's name, shown beside the face text in lists.
  String get title => switch (kind) {
    HeaderCardKind.search => '搜索',
    HeaderCardKind.runtime => '运行环境',
    HeaderCardKind.newChat => '新对话',
    HeaderCardKind.sessions => '会话',
    HeaderCardKind.settings => '设置',
    HeaderCardKind.web => '网页版',
    HeaderCardKind.model => '模型',
    HeaderCardKind.permission => '权限',
    HeaderCardKind.page => '设置页',
    HeaderCardKind.prompt => '提示词',
    HeaderCardKind.subagents => '子代理',
    HeaderCardKind.plan => '计划',
    HeaderCardKind.compact => '上下文',
    HeaderCardKind.jobs => '后台命令',
    HeaderCardKind.style => '外观',
    HeaderCardKind.theme => '深浅色',
  };

  @override
  bool operator ==(Object other) =>
      other is HeaderCard &&
      other.id == id &&
      other.kind == kind &&
      other.label == label &&
      other.icon == icon &&
      other.destination == destination &&
      other.prompt == prompt;

  @override
  int get hashCode => Object.hash(id, kind, label, icon, destination, prompt);
}

IconData _pageIcon(SettingsDestination destination) => switch (destination) {
  SettingsDestination.models => Icons.tune_rounded,
  SettingsDestination.plugins => Icons.extension_rounded,
  SettingsDestination.extensions => Icons.code_rounded,
  SettingsDestination.containers => Icons.layers_rounded,
  SettingsDestination.connections => Icons.cable_rounded,
  SettingsDestination.language => Icons.language_rounded,
  SettingsDestination.appearance => Icons.palette_rounded,
  SettingsDestination.instructions => Icons.edit_note,
  SettingsDestination.pet => Icons.pets_rounded,
  SettingsDestination.permissions => Icons.shield_outlined,
  SettingsDestination.diagnostics => Icons.monitor_heart_outlined,
  SettingsDestination.backup => Icons.backup_outlined,
  SettingsDestination.update => Icons.system_update_outlined,
  SettingsDestination.feedback => Icons.feedback_outlined,
  SettingsDestination.about => Icons.info_outline_rounded,
};

/// Every card the person can place on this surface. A card whose action the
/// surface cannot perform (no new-chat or web callback, a session that cannot
/// compact or list its jobs) is not offered.
List<HeaderCard> headerCardCatalog({
  required HostInfo host,
  required List<HeaderPrompt> prompts,
  required bool canStartNew,
  required bool canOpenWeb,
  bool canCompact = false,
  bool canWatchJobs = false,
  Brightness brightness = Brightness.light,
}) => [
  const HeaderCard(
    id: 'search',
    kind: HeaderCardKind.search,
    label: '搜索对话',
    icon: Icons.search_rounded,
  ),
  HeaderCard(
    id: 'runtime',
    kind: HeaderCardKind.runtime,
    label: host.runtimeLabel,
    icon: host.runtimeMode.startsWith('ssh_') || host.runtimeMode == 'remote'
        ? Icons.dns_outlined
        : Icons.terminal_rounded,
  ),
  if (canStartNew)
    const HeaderCard(
      id: 'new',
      kind: HeaderCardKind.newChat,
      label: '新对话',
      icon: Icons.add_comment_outlined,
    ),
  const HeaderCard(
    id: 'sessions',
    kind: HeaderCardKind.sessions,
    label: '会话列表',
    icon: Icons.forum_outlined,
  ),
  HeaderCard(
    id: 'settings',
    kind: HeaderCardKind.settings,
    label: host.runtimeMode == 'remote' ? '本机设置' : '设置',
    icon: Icons.settings_outlined,
  ),
  if (canOpenWeb)
    const HeaderCard(
      id: 'web',
      kind: HeaderCardKind.web,
      label: '网页版',
      icon: Icons.public_rounded,
    ),
  const HeaderCard(
    id: 'model',
    kind: HeaderCardKind.model,
    label: '切换模型',
    icon: Icons.auto_awesome_outlined,
  ),
  const HeaderCard(
    id: 'permission',
    kind: HeaderCardKind.permission,
    label: '权限',
    icon: Icons.verified_user_outlined,
  ),
  if (canCompact)
    const HeaderCard(
      id: 'compact',
      kind: HeaderCardKind.compact,
      label: '压缩上下文',
      icon: Icons.compress_rounded,
    ),
  if (canWatchJobs)
    const HeaderCard(
      id: 'jobs',
      kind: HeaderCardKind.jobs,
      label: '后台命令',
      icon: Icons.terminal_rounded,
    ),
  const HeaderCard(
    id: 'style',
    kind: HeaderCardKind.style,
    label: '外观',
    icon: Icons.palette_outlined,
  ),
  // The face says what a tap does, so it names the other mode.
  HeaderCard(
    id: 'theme',
    kind: HeaderCardKind.theme,
    label: brightness == Brightness.dark ? '切换浅色' : '切换深色',
    icon: brightness == Brightness.dark
        ? Icons.light_mode_outlined
        : Icons.dark_mode_outlined,
  ),
  for (final destination in SettingsDestination.values)
    HeaderCard(
      id: 'page:${destination.name}',
      kind: HeaderCardKind.page,
      label: host.runtimeMode == 'remote' ? '本机 · ${destination.title}' : destination.title,
      icon: _pageIcon(destination),
      destination: destination,
    ),
  for (final prompt in prompts)
    HeaderCard(
      id: 'prompt:${prompt.id}',
      kind: HeaderCardKind.prompt,
      label: prompt.title,
      icon: Icons.bolt_rounded,
      prompt: prompt,
    ),
];

/// The deck for this surface: the saved layout's cards that can be shown
/// here, in order, then the plan card while the AI has a plan and the
/// subagent card once a child has been observed.
List<HeaderCard> buildHeaderCards({
  required HeaderLayout layout,
  required HostInfo host,
  required bool canStartNew,
  required bool canOpenWeb,
  required int subagents,
  List<PlanStep> plan = const [],
  bool canCompact = false,
  bool canWatchJobs = false,
  Brightness brightness = Brightness.light,
}) {
  final catalog = {
    for (final card in headerCardCatalog(
      host: host,
      prompts: layout.prompts,
      canStartNew: canStartNew,
      canOpenWeb: canOpenWeb,
      canCompact: canCompact,
      canWatchJobs: canWatchJobs,
      brightness: brightness,
    ))
      card.id: card,
  };
  List<HeaderCard> pick(List<String> ids) => [
    for (final id in ids) ?catalog[id],
  ];
  final cards = pick(layout.ids);
  return [
    ...cards.isEmpty ? pick(HeaderLayout.defaultIds) : cards,
    if (plan.isNotEmpty)
      HeaderCard(
        id: 'plan',
        kind: HeaderCardKind.plan,
        label: planCardLabel(plan),
        icon: Icons.checklist_rounded,
      ),
    if (subagents > 0)
      HeaderCard(
        id: 'subagents',
        kind: HeaderCardKind.subagents,
        label: '$subagents 个子代理',
        icon: Icons.people_alt_outlined,
      ),
  ];
}

/// How many 32dp symbols (6dp apart) fit where one card would be.
int headerSymbolCount(double width, {double symbol = 32, double gap = 6}) =>
    ((width + gap) / (symbol + gap)).floor().clamp(1, 1 << 10);

/// The app-wide header choices, stored by the Android host.
class HeaderCardsScope extends InheritedWidget {
  const HeaderCardsScope({
    super.key,
    required this.symbols,
    required this.onChanged,
    required this.layout,
    required this.onLayoutChanged,
    this.onFrontChanged,
    required super.child,
  });

  final bool symbols;
  final ValueChanged<bool> onChanged;
  final HeaderLayout layout;
  final ValueChanged<HeaderLayout> onLayoutChanged;

  /// The person swiped another placed card to the front. Saved quietly: a
  /// lost write only means the deck opens on its first card next time.
  final ValueChanged<String>? onFrontChanged;

  static HeaderCardsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeaderCardsScope>();

  @override
  bool updateShouldNotify(HeaderCardsScope oldWidget) =>
      symbols != oldWidget.symbols ||
      onChanged != oldWidget.onChanged ||
      layout != oldWidget.layout ||
      onLayoutChanged != oldWidget.onLayoutChanged ||
      onFrontChanged != oldWidget.onFrontChanged;
}
