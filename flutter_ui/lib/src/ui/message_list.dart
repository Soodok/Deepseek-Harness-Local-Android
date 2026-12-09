import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../model/engine_agent_preset.dart';
import '../model/engine_workspace.dart';
import 'native_workspace_picker.dart';
import '../state/chat_controller.dart';
import '../state/message_actions.dart';
import '../transport/turn_changes_service.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import 'action_cards.dart';
import 'chat_strings.dart';
import 'conversation_flow.dart';
import 'conversation_search.dart';
import 'file_delivery_card.dart';
import 'glass_panel.dart';
import 'interaction_haptics.dart';
import 'design/dsh_floating_panel.dart';
import '../theme/dsh_tokens.dart';

const _whaleViewBox = Size(56.2, 41.36);
const _welcomeWhaleYScale = .84;
const _welcomeBrand = Size(252, 156);
const _welcomeGreetingSize = 32.0;
const _welcomeGreetingHeight = 1.2;
const _welcomeScrollPadding = EdgeInsets.fromLTRB(18, 10, 18, 16);
const _welcomeModeVerticalGap = 24.0;
const _welcomeModeGap = 2.0;
final _welcomeModeDuration = DshTokens.standard.motion.base;
const _welcomeBuiltInPresetIds = {'standard', 'ptc', 'minimal', 'cordis'};

class MessageList extends StatelessWidget {
  const MessageList({
    super.key,
    required this.controller,
    this.actions,
    this.editingMessageId,
    this.onFileTap,
    this.onFileShare,
    this.turnChanges,
    this.padding,
    this.edgeBlurInsets,
    this.onStarter,
    this.agentPresets = const [],
    this.selectedAgentPresetId,
    this.onSelectAgentPreset,
    this.workspaceOptions = const [],
    this.selectedWorkspaceId,
    this.onSelectWorkspace,
    this.onRetryWorkspace,
    this.workspaceStatus,
    this.workspaceConfirmed = false,
    this.now = DateTime.now,
    this.searchRequest,
  });
  final ChatController controller;

  /// Bubble actions, or null on a surface with no Host records behind it.
  final MessageActionBindings? actions;
  final String? editingMessageId;
  final FileDeliveryTap? onFileTap;
  final FileDeliveryShare? onFileShare;

  /// Reads the files a turn changed; null on a surface with no Host.
  final TurnChangesSource? turnChanges;

  /// Room reserved for floating chrome; forwarded straight to the list.
  final EdgeInsets? padding;
  final EdgeInsets? edgeBlurInsets;
  final ValueChanged<String>? onStarter;
  final List<EngineAgentPreset> agentPresets;
  final String? selectedAgentPresetId;
  final Future<bool> Function(String)? onSelectAgentPreset;
  final List<EngineWorkspace> workspaceOptions;
  final String? selectedWorkspaceId;
  final Future<bool> Function(String?)? onSelectWorkspace;
  final VoidCallback? onRetryWorkspace;
  final String? workspaceStatus;

  /// Whether the persisted default workspace was actually read back. A null
  /// selection only means Home once this is true, so the picker never paints a
  /// check mark for a value it has not confirmed.
  final bool workspaceConfirmed;
  final DateTime Function() now;

  /// Search opened from the shell's top bar.
  final ConversationSearchRequest? searchRequest;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    final approval = state.approval;
    return ConversationFlow(
      conversationIdentity: controller,
      messages: state.messages,
      tools: state.tools,
      hideDockContent: true,
      historyPageSize: 48,
      // Confirmations with a one-shot decision must be immediately reachable.
      pendingApproval: approval != null && controller.canRejectApproval
          ? (state.generation, approval.requestId)
          : null,
      actions: actions,
      editingMessageId: editingMessageId,
      onFileTap: onFileTap,
      onFileShare: onFileShare,
      turnChanges: turnChanges,
      padding: padding,
      edgeBlurInsets: edgeBlurInsets,
      searchRequest: searchRequest,
      empty:
          state.approval == null && state.question == null && !state.needsResync
          ? _EmptyConversation(
              padding: padding ?? EdgeInsets.zero,
              presets: agentPresets,
              selected: selectedAgentPresetId,
              onSelect: onSelectAgentPreset,
              workspaceOptions: workspaceOptions,
              selectedWorkspaceId: selectedWorkspaceId,
              onSelectWorkspace: onSelectWorkspace,
              onRetryWorkspace: onRetryWorkspace,
              workspaceStatus: workspaceStatus,
              workspaceConfirmed: workspaceConfirmed,
              now: now,
            )
          : null,
      trailing: [
        if (approval != null)
          Padding(
            key: ValueKey((state.generation, approval.requestId)),
            padding: const EdgeInsets.only(top: 12),
            child: ApprovalCard(
              request: approval,
              busy: controller.actionBusy(approval.requestId),
              onApprove: () => controller.approve(approval.requestId),
              onStop: controller.stop,
              onReject: controller.canRejectApproval
                  ? () => controller.rejectApproval(approval.requestId)
                  : null,
            ),
          ),
        if (state.needsResync)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              '正在重新同步消息…',
              style: TextStyle(
                color: DshPalette.of(context).inkSoft,
                fontSize: DshTokens.of(context).text.label,
              ),
            ),
          ),
      ],
    );
  }
}

const _greetings = [
  '夜深了，想聊点什么？',
  '把眼前的事理一理',
  '还有什么想弄明白？',
  '有个想法要记下来吗？',
  '安静的时候，适合整理思路',
  '给新的一天起个头',
  '早安，今天想做什么？',
  '从一件小事开始',
  '今天想解决什么？',
  '来推敲一个新想法',
  '现在适合专心做一件事',
  '上午还有什么要处理？',
  '午安，想轻松聊一会儿吗？',
  '下午从哪里开始？',
  '把思路变成一个计划',
  '有个问题值得深挖吗？',
  '离收工还有一会儿',
  '把手头的事收个尾',
  '傍晚好，今天有什么新发现？',
  '想把今天的点子整理一下吗？',
  '晚上好，聊聊接下来的计划',
  '从一个好问题开始',
  '把未完的想法接起来',
  '睡前有件事想弄明白吗？',
];

class _EmptyConversation extends StatefulWidget {
  const _EmptyConversation({
    required this.padding,
    required this.presets,
    required this.selected,
    required this.onSelect,
    required this.workspaceOptions,
    required this.selectedWorkspaceId,
    required this.onSelectWorkspace,
    required this.onRetryWorkspace,
    required this.workspaceStatus,
    required this.workspaceConfirmed,
    required this.now,
  });

  final EdgeInsets padding;
  final List<EngineAgentPreset> presets;
  final String? selected;
  final Future<bool> Function(String)? onSelect;
  final List<EngineWorkspace> workspaceOptions;
  final String? selectedWorkspaceId;
  final Future<bool> Function(String?)? onSelectWorkspace;
  final VoidCallback? onRetryWorkspace;
  final String? workspaceStatus;
  final bool workspaceConfirmed;
  final DateTime Function() now;

  @override
  State<_EmptyConversation> createState() => _EmptyConversationState();
}

class _EmptyConversationState extends State<_EmptyConversation> {
  late Set<String> _enabledThirdPartyIds;

  @override
  void initState() {
    super.initState();
    _enabledThirdPartyIds = _defaultEnabledThirdPartyIds(widget.presets);
  }

  @override
  void didUpdateWidget(covariant _EmptyConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    final currentIds = _thirdPartyPresets(widget.presets)
        .map((preset) => preset.id)
        .toSet();
    _enabledThirdPartyIds
      ..retainAll(currentIds)
      ..addAll(
        currentIds.difference(
          _thirdPartyPresets(oldWidget.presets)
              .map((preset) => preset.id)
              .toSet(),
        ),
      );
    final selected = widget.selected;
    if (selected != null && currentIds.contains(selected)) {
      _enabledThirdPartyIds.add(selected);
    }
  }

  List<EngineAgentPreset> _thirdPartyPresets(List<EngineAgentPreset> presets) =>
      presets
          .where((preset) => !_welcomeBuiltInPresetIds.contains(preset.id))
          .toList(growable: false);

  Set<String> _defaultEnabledThirdPartyIds(List<EngineAgentPreset> presets) =>
      _thirdPartyPresets(presets)
          .where((preset) => preset.broken == null)
          .map((preset) => preset.id)
          .toSet();

  List<EngineAgentPreset> _visiblePresets() {
    final enabled = widget.presets
        .where((preset) {
          if (_welcomeBuiltInPresetIds.contains(preset.id)) return true;
          return _enabledThirdPartyIds.contains(preset.id);
        })
        .toList(growable: false);
    if (enabled.length <= 4) return enabled;
    final selected = enabled.indexWhere(
      (preset) => preset.id == widget.selected,
    );
    return [...enabled.take(3), enabled[selected >= 4 ? selected : 3]];
  }

  bool _showMore(List<EngineAgentPreset> thirdParty) {
    final visible = _visiblePresets();
    return thirdParty.isNotEmpty &&
        (widget.presets.length > visible.length ||
            _enabledThirdPartyIds.length < thirdParty.length);
  }

  @override
  Widget build(BuildContext context) {
    final activePreset = widget.presets
        .where((preset) => preset.id == widget.selected)
        .firstOrNull;
    return LayoutBuilder(
      builder: (context, bounds) {
        final strings = DshChatStrings.of(context);
        final availableHeight = math.max(
          0.0,
          bounds.maxHeight -
              widget.padding.vertical -
              _welcomeScrollPadding.vertical,
        );
        // The keyboard is already reserved in padding.bottom. Keep the
        // intro anchored to the full viewport and let short views scroll.
        final introHeight =
            bounds.maxHeight -
            widget.padding.top -
            MediaQuery.viewPaddingOf(context).bottom;
        final introTop = (introHeight * .31 - 12).clamp(72.0, 320.0);
        final contentWidth = math.min(
          420.0,
          math.max(
            0.0,
            bounds.maxWidth -
                widget.padding.horizontal -
                _welcomeScrollPadding.horizontal,
          ),
        );
        final hasMode = widget.presets.isNotEmpty || widget.selected != null;
        final hasWorkspace = widget.onSelectWorkspace != null;
        final brandWidth = math.min(_welcomeBrand.width, contentWidth * .9);
        final brandHeight =
            brandWidth * _welcomeBrand.height / _welcomeBrand.width;
        final whaleColor = Theme.of(context).brightness == Brightness.light
            ? Colors.black
            : Colors.white;
        return Padding(
          padding: widget.padding,
          child: SingleChildScrollView(
            key: const ValueKey('welcome-scroll-viewport'),
            padding: _welcomeScrollPadding,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: availableHeight),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    top: 7,
                    left: 0,
                    right: 0,
                    height: brandHeight,
                    child: IgnorePointer(
                      child: Center(
                        child: SizedBox(
                          key: const ValueKey('welcome-brand'),
                          width: brandWidth,
                          height: brandHeight,
                          child: RepaintBoundary(
                            child: CustomPaint(
                              painter: _DeepSeekWhalePainter(whaleColor),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      width: contentWidth,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: availableHeight),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(height: introTop),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 320),
                              child: _HourlyGreeting(now: widget.now),
                            ),
                            if (hasMode) ...[
                              const SizedBox(height: _welcomeModeVerticalGap),
                              _agentPresetPicker(
                                context,
                                width: contentWidth,
                                strings: strings,
                                activePreset: activePreset,
                              ),
                            ],
                            if (hasWorkspace) ...[
                              SizedBox(
                                height: hasMode ? 12 : _welcomeModeVerticalGap,
                              ),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 264,
                                ),
                                child: _workspacePicker(),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _agentPresetPicker(
    BuildContext context, {
    required double width,
    required DshChatStrings strings,
    required EngineAgentPreset? activePreset,
  }) {
    final palette = DshPalette.of(context);
    final visible = _visiblePresets();
    final thirdParty = _thirdPartyPresets(widget.presets);
    final showMore = _showMore(thirdParty);
    final optionCount = visible.length + (showMore ? 1 : 0);
    final segmentWidth = optionCount <= 3 ? 88.0 : 66.0;
    final textScale =
        MediaQuery.textScalerOf(context).scale(kWelcomePickerTextSize) /
        kWelcomePickerTextSize;
    final selectedIndex = visible.indexWhere(
      (preset) => preset.id == widget.selected,
    );
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _welcomeModeDuration;
    return SizedBox(
      width: math.min(
        width,
        8 + optionCount * segmentWidth * math.max(1, textScale),
      ),
      child: Tooltip(
        message: strings.selectAgentMode,
        child: Semantics(
          container: true,
          label: strings.agentModeSemantics(
            widget.selected,
            activePreset?.label,
          ),
          child: KeyedSubtree(
            key: const ValueKey('welcome-agent-preset'),
            child: Material(
              type: MaterialType.transparency,
              child: Container(
                key: const ValueKey('welcome-agent-capsule'),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: welcomePickerFill(palette),
                  borderRadius: BorderRadius.circular(kWelcomePickerRadius),
                ),
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final optionWidth = optionCount == 0
                        ? 0.0
                        : math.max(
                            0.0,
                            (bounds.maxWidth -
                                    (optionCount - 1) * _welcomeModeGap) /
                                optionCount,
                          );
                    return Stack(
                      children: [
                        if (selectedIndex >= 0)
                          AnimatedPositionedDirectional(
                            duration: duration,
                            curve: DshTokens.of(context).motion.enter,
                            start:
                                selectedIndex * (optionWidth + _welcomeModeGap),
                            top: 4,
                            bottom: 4,
                            width: optionWidth,
                            child: IgnorePointer(
                              key: const ValueKey('welcome-agent-indicator'),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color:
                                      Theme.of(context).brightness ==
                                          Brightness.light
                                      ? palette.surface
                                      : Color.lerp(
                                          palette.surfaceRaised,
                                          palette.ink,
                                          .18,
                                        ),
                                  borderRadius: BorderRadius.circular(
                                    kWelcomePickerRadius - 4,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            for (
                              var index = 0;
                              index < visible.length;
                              index++
                            ) ...[
                              if (index > 0)
                                const SizedBox(width: _welcomeModeGap),
                              Expanded(
                                child: _agentPresetOption(
                                  context,
                                  visible[index],
                                  strings: strings,
                                  duration: duration,
                                ),
                              ),
                            ],
                            if (showMore) ...[
                              if (visible.isNotEmpty)
                                const SizedBox(width: _welcomeModeGap),
                              Expanded(
                                child: _morePresetOption(
                                  context,
                                  strings: strings,
                                  duration: duration,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _agentPresetOption(
    BuildContext context,
    EngineAgentPreset preset, {
    required DshChatStrings strings,
    required Duration duration,
  }) {
    final palette = DshPalette.of(context);
    final chosen = preset.id == widget.selected;
    return Semantics(
      button: true,
      selected: chosen,
      label: strings.agentPresetLabel(preset.id, preset.label),
      child: InkWell(
        key: ValueKey('welcome-agent-option-${preset.id}'),
        borderRadius: BorderRadius.circular(kWelcomePickerRadius - 4),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        onTap: widget.onSelect == null || preset.broken != null
            ? null
            : () async {
                final ok = await widget.onSelect!(preset.id);
                if (!context.mounted) return;
                if (ok) {
                  InteractionHaptics.modeSelected();
                } else {
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(content: Text(strings.agentModeSwitchFailed)),
                  );
                }
              },
        child: Container(
          constraints: BoxConstraints(
            minHeight: DshDisplayScope.minTargetOf(context),
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: AnimatedDefaultTextStyle(
            duration: duration,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: kWelcomePickerTextSize,
              fontWeight: chosen ? FontWeight.w700 : FontWeight.w500,
              color: chosen ? palette.ink : palette.inkSoft,
            ),
            child: Text(strings.agentPresetShortLabel(preset.id, preset.label)),
          ),
        ),
      ),
    );
  }

  Widget _morePresetOption(
    BuildContext context, {
    required DshChatStrings strings,
    required Duration duration,
  }) {
    final palette = DshPalette.of(context);
    return Semantics(
      button: true,
      label: strings.moreAgentModes,
      child: InkWell(
        key: const ValueKey('welcome-agent-option-more'),
        borderRadius: BorderRadius.circular(kWelcomePickerRadius - 4),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        onTap: () => _showThirdPartyModes(context, strings),
        child: Container(
          constraints: BoxConstraints(
            minHeight: DshDisplayScope.minTargetOf(context),
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: AnimatedDefaultTextStyle(
            duration: duration,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: kWelcomePickerTextSize,
              fontWeight: FontWeight.w500,
              color: palette.inkSoft,
            ),
            child: Text(strings.moreAgentModes),
          ),
        ),
      ),
    );
  }

  Future<void> _showThirdPartyModes(
    BuildContext context,
    DshChatStrings strings,
  ) async {
    final thirdParty = _thirdPartyPresets(widget.presets);
    if (thirdParty.isEmpty) return;
    await showDshBottomPanel<void>(
      context,
      builder: (sheetContext) {
        var enabledIds = Set<String>.of(_enabledThirdPartyIds);
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) => FloatingSheetInsets(
            child: GlassPanel(
              key: const ValueKey('welcome-agent-more-sheet'),
              radius: 24,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      strings.thirdPartyAgentModes,
                      style: TextStyle(
                        fontSize: DshTokens.of(context).text.cardTitle,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final preset in thirdParty)
                      _thirdPartyPresetRow(
                        sheetContext,
                        preset,
                        enabled: enabledIds.contains(preset.id),
                        onEnabledChanged: (enabled) {
                          setSheetState(() {
                            if (enabled) {
                              enabledIds.add(preset.id);
                            } else {
                              enabledIds.remove(preset.id);
                            }
                          });
                          setState(() {
                            if (enabled) {
                              _enabledThirdPartyIds.add(preset.id);
                            } else {
                              _enabledThirdPartyIds.remove(preset.id);
                            }
                          });
                        },
                        strings: strings,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _thirdPartyPresetRow(
    BuildContext sheetContext,
    EngineAgentPreset preset, {
    required bool enabled,
    required ValueChanged<bool> onEnabledChanged,
    required DshChatStrings strings,
  }) {
    final palette = DshPalette.of(sheetContext);
    final selectable = preset.broken == null && widget.onSelect != null;
    return Semantics(
      container: true,
      label: strings.agentPresetLabel(preset.id, preset.label),
      child: Row(
        key: ValueKey('welcome-agent-more-row-${preset.id}'),
        children: [
          Expanded(
            child: InkWell(
              key: ValueKey('welcome-agent-more-option-${preset.id}'),
              borderRadius: BorderRadius.circular(
                DshTokens.of(context).radius.sm,
              ),
              onTap: !selectable
                  ? null
                  : () async {
                      if (!enabled) {
                        onEnabledChanged(true);
                      }
                      final ok = await widget.onSelect!(preset.id);
                      if (!sheetContext.mounted) return;
                      if (ok) {
                        InteractionHaptics.modeSelected();
                        Navigator.of(sheetContext).pop();
                      } else {
                        ScaffoldMessenger.maybeOf(sheetContext)?.showSnackBar(
                          SnackBar(
                            content: Text(strings.agentModeSwitchFailed),
                          ),
                        );
                      }
                    },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 13,
                ),
                child: Text(
                  strings.agentPresetLabel(preset.id, preset.label),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selectable ? palette.ink : palette.inkSoft,
                  ),
                ),
              ),
            ),
          ),
          Checkbox(
            key: ValueKey('welcome-agent-more-enabled-${preset.id}'),
            value: enabled,
            onChanged: preset.broken != null
                ? null
                : (value) {
                    onEnabledChanged(value == true);
                    InteractionHaptics.modeSelected();
                  },
          ),
        ],
      ),
    );
  }

  Widget _workspacePicker() => NativeWorkspacePicker(
    workspaces: widget.workspaceOptions,
    selected: widget.selectedWorkspaceId,
    confirmed: widget.workspaceConfirmed,
    onSelect: widget.onSelectWorkspace!,
    onRetry: widget.onRetryWorkspace,
    status: widget.workspaceStatus,
    compact: true,
  );
}

// Whale path adapted from app/src/main/res/drawable/ic_launcher_foreground.xml.
class _DeepSeekWhalePainter extends CustomPainter {
  const _DeepSeekWhalePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Optical adjustment for the welcome watermark only, not the launcher.
    final visualHeight = _whaleViewBox.height * _welcomeWhaleYScale;
    final scale = math.min(
      size.width / _whaleViewBox.width,
      size.height / visualHeight,
    );
    canvas.translate(
      (size.width - _whaleViewBox.width * scale) / 2,
      (size.height - visualHeight * scale) / 2,
    );
    canvas.scale(scale, scale * _welcomeWhaleYScale);
    final path = Path()
      ..moveTo(55.6128, 3.4712)
      ..relativeCubicTo(-.5953, -.2917, -.8517, .2642, -1.1998, .5466)
      ..relativeCubicTo(-.1191, .0911, -.2198, .2095, -.3206, .3188)
      ..relativeCubicTo(-.8701, .9292, -1.8867, 1.5398, -3.2148, 1.4668)
      ..relativeCubicTo(-1.9417, -.1094, -3.5995, .5012, -5.065, 1.9863)
      ..relativeCubicTo(-.3114, -1.8313, -1.3463, -2.9248, -2.9217, -3.6262)
      ..relativeCubicTo(-.8242, -.3645, -1.6577, -.729, -2.2348, -1.5217)
      ..relativeCubicTo(-.403, -.5647, -.5129, -1.1934, -.7144, -1.813)
      ..relativeCubicTo(-.1283, -.3735, -.2565, -.7563, -.687, -.8201)
      ..relativeCubicTo(-.4671, -.0728, -.6503, .3188, -.8335, .647)
      ..relativeCubicTo(-.7327, 1.3394, -1.0166, 2.8154, -.9892, 4.3096)
      ..relativeCubicTo(.0641, 3.3621, 1.4838, 6.0406, 4.3047, 7.9449)
      ..relativeCubicTo(.3206, .2187, .403, .4372, .3023, .7563)
      ..relativeCubicTo(-.1924, .656, -.4214, 1.2937, -.6228, 1.9497)
      ..relativeCubicTo(-.1283, .4192, -.3207, .5103, -.7694, .3279)
      ..relativeCubicTo(-1.5479, -.6467, -2.8852, -1.6035, -4.0667, -2.7605)
      ..relativeCubicTo(-2.0058, -1.9407, -3.8193, -4.0818, -6.0815, -5.7583)
      ..relativeCubicTo(-.5312, -.3918, -1.0625, -.7561, -1.6121, -1.1025)
      ..relativeCubicTo(-2.3081, -2.2412, .3023, -4.0818, .9068, -4.3003)
      ..relativeCubicTo(.6319, -.2278, .2198, -1.0115, -1.8227, -1.0022)
      ..relativeCubicTo(-2.0425, .009, -3.9109, .6924, -6.2922, 1.6035)
      ..relativeCubicTo(-.348, .1367, -.7145, .2368, -1.09, .3188)
      ..relativeCubicTo(-2.1615, -.4099, -4.4055, -.5012, -6.7502, -.2368)
      ..relativeCubicTo(-4.4147, .4919, -7.9408, 2.5784, -10.5328, 6.1409)
      ..cubicTo(.1914, 13.1289, -.5413, 17.9941, .3563, 23.0691)
      ..relativeCubicTo(.9434, 5.3481, 3.6727, 9.7761, 7.8676, 13.2385)
      ..relativeCubicTo(4.3506, 3.5896, 9.3606, 5.3481, 15.0758, 5.011)
      ..relativeCubicTo(3.4713, -.2004, 7.3364, -.665, 11.6961, -4.355)
      ..relativeCubicTo(1.099, .5467, 2.2531, .7652, 4.1674, .9292)
      ..relativeCubicTo(1.4746, .1367, 2.8943, -.0728, 3.9933, -.3005)
      ..relativeCubicTo(1.7219, -.3645, 1.6029, -1.959, .9801, -2.2505)
      ..relativeCubicTo(-5.0466, -2.3506, -3.9385, -1.394, -4.9459, -2.1685)
      ..relativeCubicTo(2.5645, -3.0339, 6.4297, -6.1865, 7.9409, -16.4001)
      ..relativeCubicTo(.119, -.8108, .0183, -1.3211, 0, -1.9771)
      ..relativeCubicTo(-.0092, -.4008, .0824, -.5556, .5404, -.6013)
      ..relativeCubicTo(1.2639, -.1458, 2.4912, -.4919, 3.6178, -1.1115)
      ..relativeCubicTo(3.2698, -1.7857, 4.5886, -4.7195, 4.9, -8.2364)
      ..relativeCubicTo(.0459, -.5376, -.0091, -1.0935, -.577, -1.3757)
      ..close()
      ..moveTo(27.119, 35.123)
      ..relativeCubicTo(-4.8909, -3.8447, -7.263, -5.1113, -8.2431, -5.0566)
      ..relativeCubicTo(-.9159, .0547, -.751, 1.1025, -.5496, 1.7859)
      ..relativeCubicTo(.2107, .6741, .4855, 1.1389, .8701, 1.731)
      ..relativeCubicTo(.2656, .3918, .4489, .9748, -.2655, 1.4123)
      ..relativeCubicTo(-1.5754, .9749, -4.314, -.3281, -4.4423, -.3918)
      ..relativeCubicTo(-3.1872, -1.877, -5.8525, -4.3553, -7.7302, -7.7444)
      ..relativeCubicTo(-1.8135, -3.262, -2.8667, -6.7605, -3.0408, -10.4961)
      ..relativeCubicTo(-.0458, -.9019, .2198, -1.221, 1.1174, -1.3848)
      ..relativeCubicTo(1.1815, -.2187, 2.3997, -.2644, 3.5812, -.0913)
      ..relativeCubicTo(4.9918, .729, 9.2415, 2.9612, 12.8043, 6.4963)
      ..relativeCubicTo(2.0333, 2.0135, 3.572, 4.419, 5.1566, 6.7696)
      ..relativeCubicTo(1.6852, 2.4963, 3.4987, 4.8745, 5.8068, 6.8242)
      ..relativeCubicTo(.8151, .6833, 1.4654, 1.2026, 2.0882, 1.5854)
      ..relativeCubicTo(-1.8775, .2095, -5.01, .2552, -7.1532, -1.4397)
      ..close()
      ..moveTo(29.4637, 20.0442)
      ..relativeCubicTo(0, -.4009, .3206, -.7197, .7237, -.7197)
      ..relativeCubicTo(.0916, 0, .174, .018, .2473, .0453)
      ..relativeCubicTo(.1008, .0366, .1924, .0913, .2656, .1731)
      ..relativeCubicTo(.1283, .1277, .2015, .3098, .2015, .5012)
      ..relativeCubicTo(0, .4009, -.3205, .7197, -.7234, .7197)
      ..relativeCubicTo(-.4029, 0, -.7145, -.3188, -.7145, -.7197)
      ..close()
      ..moveTo(36.7452, 23.7798)
      ..relativeCubicTo(-.4671, .1914, -.9342, .3552, -1.383, .3735)
      ..relativeCubicTo(-.6961, .0364, -1.4563, -.2461, -1.8684, -.5923)
      ..relativeCubicTo(-.6411, -.5376, -1.0991, -.8381, -1.2914, -1.7766)
      ..relativeCubicTo(-.0825, -.4009, -.0367, -1.0205, .0367, -1.3757)
      ..relativeCubicTo(.1648, -.7654, -.0184, -1.2573, -.5587, -1.7039)
      ..relativeCubicTo(-.4397, -.3645, -.9984, -.4646, -1.6121, -.4646)
      ..relativeCubicTo(-.229, 0, -.4395, -.1003, -.5953, -.1823)
      ..relativeCubicTo(-.2565, -.1275, -.467, -.4464, -.2656, -.8382)
      ..relativeCubicTo(.0641, -.1274, .3756, -.4373, .4489, -.4919)
      ..relativeCubicTo(.8335, -.4739, 1.7952, -.3189, 2.6836, .0364)
      ..relativeCubicTo(.8244, .3371, 1.4472, .9567, 2.3447, 1.8313)
      ..relativeCubicTo(.9159, 1.0568, 1.0807, 1.3486, 1.6028, 2.1411)
      ..relativeCubicTo(.4123, .6196, .7878, 1.2573, 1.0442, 1.9863)
      ..relativeCubicTo(.1557, .4556, -.0458, .8291, -.5862, 1.0569)
      ..close();
    final paint = Paint()
      ..shader =
          LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              color.withValues(alpha: .085),
              color.withValues(alpha: .035),
              color.withValues(alpha: 0),
            ],
            stops: const [0, .7, 1],
          ).createShader(
            Rect.fromLTWH(0, 0, _whaleViewBox.width, _whaleViewBox.height),
          );
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _DeepSeekWhalePainter oldDelegate) =>
      oldDelegate.color != color;
}

class _HourlyGreeting extends StatefulWidget {
  const _HourlyGreeting({required this.now});

  final DateTime Function() now;

  @override
  State<_HourlyGreeting> createState() => _HourlyGreetingState();
}

class _HourlyGreetingState extends State<_HourlyGreeting>
    with WidgetsBindingObserver {
  Timer? _timer;
  late int _hour;
  bool _foreground = false;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    _hour = widget.now().hour;
    _refresh();
  }

  @override
  void didUpdateWidget(covariant _HourlyGreeting oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.now != oldWidget.now) _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _refresh();
  }

  void _refresh() {
    _timer?.cancel();
    _timer = null;
    if (!_foreground) return;
    final now = widget.now();
    if (_hour != now.hour) setState(() => _hour = now.hour);
    final intoHour = Duration(
      minutes: now.minute,
      seconds: now.second,
      milliseconds: now.millisecond,
      microseconds: now.microsecond,
    );
    _timer = Timer(const Duration(hours: 1) - intoHour, _refresh);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
    _greetings[_hour],
    key: const ValueKey('welcome-greeting'),
    textAlign: TextAlign.center,
    style: TextStyle(
      fontSize: _welcomeGreetingSize,
      height: _welcomeGreetingHeight,
      color: DshPalette.of(context).ink,
    ),
  );
}
