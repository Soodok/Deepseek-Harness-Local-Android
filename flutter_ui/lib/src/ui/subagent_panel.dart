import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../model/chat_model.dart';
import '../model/model_display.dart';
import '../model/subagent_model.dart';
import '../model/tool_content.dart';
import '../state/chat_controller.dart';
import '../state/subagent_controller.dart';
import '../theme/display_scale.dart';
import '../theme/dsh_theme.dart';
import '../transport/dsh_transport.dart';
import 'chat_shell.dart' show ChatLayout;
import 'composer_surface.dart';
import 'conversation_flow.dart';
import 'glass_panel.dart';
import 'interaction_haptics.dart';
import 'floating_conversation_layout.dart';
import 'overflow_title.dart';
import 'sheet_chrome.dart';

TextStyle _meta(BuildContext context) => TextStyle(
  color: DshPalette.of(context).inkSoft,
  fontSize: 12.5,
  height: 1.4,
);
TextStyle _body(BuildContext context) =>
    TextStyle(color: DshPalette.of(context).ink, fontSize: 15, height: 1.55);

/// Opens the subagent catalog observed by the parent conversation.
///
/// Agents are read only from the tool contents of the parent state. A later
/// entry with the same id, or the same parent/child session pair, replaces
/// the earlier entry while keeping its list position. The mode is not part of
/// the identity.
Future<void> showSubagentPanel(
  BuildContext context, {
  required ChatController controller,
}) {
  final navigator = Navigator.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: FloatingSheetInsets.constraints,
    builder: (_) =>
        _SubagentSheet(controller: controller, parentNavigator: navigator),
  );
}

bool _hasSession(SubagentAddress? address) =>
    address != null &&
    address.parentSessionId.isNotEmpty &&
    address.childSessionId.isNotEmpty &&
    address.parentSessionId != address.childSessionId;

/// Deduplicated agents in first-seen order; later observations win.
List<AgentTask> collectSubagents(ChatController controller) {
  final slots = <int, AgentTask>{};
  final byId = <String, int>{};
  final byAddress = <(String, String), int>{};
  var nextSlot = 0;
  for (final tool in controller.state.tools) {
    for (final agent in tool.content?.agents ?? const <AgentTask>[]) {
      final address = agent.address;
      final pair = _hasSession(address)
          ? (address!.parentSessionId, address.childSessionId)
          : null;
      final matches = <int>{
        if (byId[agent.id] case final int slot) slot,
        if (pair != null && byAddress[pair] != null) byAddress[pair]!,
      };
      final slot = matches.isEmpty
          ? nextSlot++
          : matches.reduce((a, b) => a < b ? a : b);
      for (final merged in matches.where((value) => value != slot)) {
        slots.remove(merged);
        byId.updateAll((_, value) => value == merged ? slot : value);
        byAddress.updateAll((_, value) => value == merged ? slot : value);
      }
      slots[slot] = agent;
      byId[agent.id] = slot;
      if (pair != null) byAddress[pair] = slot;
    }
  }
  return slots.values.toList(growable: false);
}

String? _unavailableReason(DshTransport transport, AgentTask agent) {
  if (transport is! SubagentTransport) return '不可用：当前连接不支持子会话。';
  if (!_hasSession(agent.address)) return '不可用：缺少完整子会话地址。';
  return null;
}

class _SubagentSheet extends StatelessWidget {
  const _SubagentSheet({
    required this.controller,
    required this.parentNavigator,
  });

  final ChatController controller;
  final NavigatorState parentNavigator;

  @override
  Widget build(BuildContext context) {
    return FloatingSheetInsets(
      child: GlassPanel(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .8,
          ),
          child: AnimatedBuilder(
            animation: controller,
            builder: (context, _) {
              final agents = collectSubagents(controller);
              final running = agents
                  .where((a) => a.status == AgentState.running)
                  .length;
              return ListView.builder(
                key: const ValueKey('subagent-panel'),
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                itemCount: agents.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SheetHeader(
                          title: agents.isEmpty
                              ? '子智能体'
                              : running > 0
                              ? '子智能体 · $running 个运行中'
                              : '子智能体 · ${agents.length} 个',
                          subtitle: controller.transport.isFixture
                              ? 'fixture 演示：以下是演示子会话，不连接真实子智能体。'
                              : '查看工作进展，或进入独立对话。',
                          onClose: () => Navigator.of(context).pop(),
                        ),
                        if (agents.isEmpty) _EmptyAgents(controller: controller),
                      ],
                    );
                  }
                  final agent = agents[index - 1];
                  final address = agent.address;
                  final reason = _unavailableReason(
                    controller.transport,
                    agent,
                  );
                  return _RiseIn(
                    order: index - 1,
                    child: _AgentRow(
                    key: ValueKey<Object>(
                      _hasSession(address)
                          ? (address!.parentSessionId, address.childSessionId)
                          : agent.id,
                    ),
                    agent: agent,
                    unavailableReason: reason,
                    onOpen: reason == null ? () => _open(context, agent) : null,
                  ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  void _open(BuildContext sheetContext, AgentTask agent) {
    final transport = controller.transport;
    if (transport is! SubagentTransport || !_hasSession(agent.address)) return;
    // Remove the catalog route so back returns to the parent conversation.
    Navigator.of(sheetContext).pop();
    unawaited(
      parentNavigator.push(
        MaterialPageRoute<void>(
          builder: (_) => SubagentChatPage(
            agent: agent,
            service: transport as SubagentTransport,
          ),
        ),
      ),
    );
  }
}

class _AgentRow extends StatelessWidget {
  const _AgentRow({
    super.key,
    required this.agent,
    required this.onOpen,
    this.unavailableReason,
  });

  final AgentTask agent;
  final VoidCallback? onOpen;
  final String? unavailableReason;

  @override
  Widget build(BuildContext context) {
    final palette = DshPalette.of(context);
    final color = _statusColor(palette, agent.status);
    return Padding(
      key: ValueKey('subagent-' + agent.id),
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: palette.ink.withValues(alpha: .03),
        shape: DshPanelShape.row,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                agent.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.ink,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                  height: 1.35,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            StatusPill(
                              label: _statusLabel(agent.status),
                              color: color,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        _Labelled(
                          label: '任务',
                          child: Text(
                            agent.task,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: _body(context).copyWith(fontSize: 14),
                          ),
                        ),
                        if (agent.detail.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: _Labelled(
                              label: '进展',
                              child: Text(
                                agent.detail,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: _meta(context),
                              ),
                            ),
                          ),
                        if (unavailableReason != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              unavailableReason!,
                              style: _meta(context).copyWith(
                                color: palette.inkFaint,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              ExpansionTile(
                key: ValueKey('subagent-expand-' + agent.id),
                tilePadding: EdgeInsets.zero,
                dense: true,
                shape: const Border(),
                collapsedShape: const Border(),
                title: Text('工作详情', style: _meta(context)),
                trailing: TextButton.icon(
                  key: ValueKey('subagent-open-' + agent.id),
                  style: TextButton.styleFrom(
                    minimumSize: DshDisplayScope.targetSize(context),
                  ),
                  onPressed: onOpen,
                  icon: const Icon(Icons.chat_bubble_outline, size: 17),
                  label: const Text('进入对话'),
                ),
                childrenPadding: const EdgeInsets.only(bottom: 10, right: 8),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(agent.task, style: _body(context)),
                  if (agent.detail.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(agent.detail, style: _body(context)),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyAgents extends StatelessWidget {
  const _EmptyAgents({required this.controller});

  final ChatController controller;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
    child: Column(
      children: [
        Text(
          controller.transport.isFixture
              ? '演示：当前会话还没有子智能体'
              : '当前会话还没有子智能体',
          style: _body(context).copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          '对话中派出的子智能体会出现在这里。',
          textAlign: TextAlign.center,
          style: _meta(context),
        ),
      ],
    ),
  );
}

Color _statusColor(DshColors palette, AgentState state) => switch (state) {
  AgentState.running => palette.sendBlue,
  AgentState.waiting => palette.warn,
  AgentState.completed => palette.good,
  AgentState.failed => palette.bad,
  AgentState.cancelled => palette.inkFaint,
};

/// A short grey caption in front of a line, so the reader knows whether it
/// is the job the agent was given or what it last reported.
class _Labelled extends StatelessWidget {
  const _Labelled({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 2, right: 8),
        child: Text(
          label,
          style: _meta(context).copyWith(
            color: DshPalette.of(context).inkFaint,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      Expanded(child: child),
    ],
  );
}

/// A card's first appearance: it rises a few points and fades in, each one
/// a beat after the card above it, so the list settles in order.
class _RiseIn extends StatelessWidget {
  const _RiseIn({required this.order, required this.child});

  final int order;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final delay = (order.clamp(0, 5)) * 45;
    final total = 240 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: Curves.easeOutCubic),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 12 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

String _statusLabel(AgentState state) => switch (state) {
  AgentState.running => '运行中',
  AgentState.waiting => '等待中',
  AgentState.completed => '已完成',
  AgentState.failed => '失败',
  AgentState.cancelled => '已取消',
};

String _receiptLabel(String delivery) => switch (delivery) {
  'queue' || 'queued' => '已排队',
  'delivered' => '已送达',
  _ => '回执状态：' + delivery,
};

Widget _bar(BuildContext context, String title, {bool busy = false}) => Padding(
  padding: EdgeInsets.fromLTRB(
    ChatLayout.gutter(MediaQuery.sizeOf(context).width) - 2,
    8,
    ChatLayout.gutter(MediaQuery.sizeOf(context).width) - 2,
    8,
  ),
  child: Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: ChatLayout.maxColumn),
      child: GlassPanel(
        radius: 24,
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('subagent-back'),
              tooltip: '返回母会话',
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.arrow_back),
            ),
            Expanded(
              child: OverflowTitle(
                text: title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (busy)
              const Padding(
                key: ValueKey('subagent-busy'),
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              const SizedBox(width: 16),
          ],
        ),
      ),
    ),
  ),
);

/// Independent child conversation. Message text comes only from the
/// subagent read/watch results; a delivery receipt is shown separately.
class SubagentChatPage extends StatefulWidget {
  const SubagentChatPage({
    super.key,
    required this.agent,
    required this.service,
  });

  final AgentTask agent;
  final SubagentTransport service;

  @override
  State<SubagentChatPage> createState() => _SubagentChatPageState();
}

class _SubagentChatPageState extends State<SubagentChatPage> {
  SubagentController? _child;
  final _input = TextEditingController();
  final _focusNode = FocusNode();
  int _draftVersion = 0;
  String _draftText = '';

  @override
  void initState() {
    super.initState();
    _input.addListener(_draftChanged);
    _bind();
  }

  @override
  void didUpdateWidget(SubagentChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agent.address != widget.agent.address ||
        !identical(oldWidget.service, widget.service)) {
      _unbind();
      final previous = oldWidget.agent.address;
      final next = widget.agent.address;
      final sameSession =
          _hasSession(previous) &&
          _hasSession(next) &&
          previous!.parentSessionId == next!.parentSessionId &&
          previous.childSessionId == next.childSessionId;
      if (!sameSession || !identical(oldWidget.service, widget.service)) {
        _input.removeListener(_draftChanged);
        _input.clear();
        _draftText = '';
        _draftVersion++;
        _input.addListener(_draftChanged);
      }
      _bind();
    }
  }

  void _bind() {
    final address = widget.agent.address;
    if (!_hasSession(address)) return;
    final child = SubagentController(
      service: widget.service,
      address: address!,
    );
    _child = child;
    // start() notifies synchronously; listen afterwards so no setState runs
    // while this State is still initialising or updating.
    unawaited(child.start());
    child.addListener(_changed);
  }

  void _unbind() {
    _child?.removeListener(_changed);
    _child?.dispose();
    _child = null;
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _draftChanged() {
    if (_input.text == _draftText) return;
    _draftText = _input.text;
    _draftVersion++;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _unbind();
    _input.removeListener(_draftChanged);
    _input.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final child = _child;
    if (child == null) return;
    final version = _draftVersion;
    final ok = await child.send(_input.text);
    if (!mounted || !identical(child, _child)) return;
    // A child conversation has its own receipt: only an accepted send ticks, so
    // a refused, empty, repeated or failed one stays silent. A late answer for a
    // page that already switched children never reaches here.
    if (ok) InteractionHaptics.sendAccepted();
    if (ok) {
      if (version == _draftVersion) _input.clear();
      if (_focusNode.hasFocus) _focusNode.unfocus();
    } else {
      _focusNode.requestFocus();
    }
  }

  String? get _restriction {
    final address = widget.agent.address;
    if (!_hasSession(address)) return '不可用：缺少完整子会话地址，未发送任何内容。';
    return switch (address!.mode) {
      SubagentMode.continuable => null,
      SubagentMode.oneShot => '只读：一次性子智能体不能继续发送消息。',
      SubagentMode.unknown => '只读：无法确认子会话可继续，已禁止发送。',
    };
  }

  @override
  Widget build(BuildContext context) {
    final child = _child;
    final restriction = _restriction;
    final service = widget.service;
    final fixture =
        service is DshTransport && (service as DshTransport).isFixture;
    final messages = child?.conversation?.messages ?? const <SubagentMessage>[];
    final showStop = child != null && (child.canStop || child.stopping);
    final stopButton = showStop
        ? ComposerActionButton(
            stopKey: const ValueKey('subagent-stop'),
            sendKey: const ValueKey('subagent-stop-unavailable'),
            running: true,
            canStop: child.canStop,
            stopInFlight: child.stopping,
            canSend: false,
            sendInFlight: false,
            hasContent: false,
            onSend: () {},
            onStop: child.stop,
          )
        : null;
    final busy =
        child != null &&
        (child.loading || child.sending || child.conversation?.running == true);
    final flowMessages = messages
        .map(
          (message) => ChatMessage(
            id: message.id,
            role: switch (message.role) {
              'user' => ChatRole.user,
              'assistant' => ChatRole.assistant,
              _ => ChatRole.system,
            },
            text: message.text,
            isStreaming: message.isStreaming,
          ),
        )
        .toList(growable: false);
    // The child's own model, display only; abbreviation never touches the id.
    final modelLabel = child?.conversation?.modelLabel;
    final header = <Widget>[
      if (fixture) Text('fixture 演示：以下为演示子会话内容。', style: _meta(context)),
      Text(
        child?.conversation == null
            ? _statusLabel(widget.agent.status)
            : child!.conversation!.running
            ? '运行中'
            : restriction == null
            ? '可继续对话'
            : '历史对话',
        style: _meta(context),
      ),
      if (modelLabel != null)
        Padding(
          key: const ValueKey('subagent-model-readonly'),
          padding: const EdgeInsets.only(top: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ComposerModelPill(
              label: displayModelLabel(modelLabel),
              semanticLabel: modelLabel,
              onPressed: null,
              enabled: false,
            ),
          ),
        ),
      if (child != null && child.loading && child.conversation == null)
        Padding(
          key: ValueKey('subagent-loading'),
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text('正在读取子会话…', style: _meta(context)),
        ),
      if (child?.error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                child!.error!,
                style: TextStyle(color: DshPalette.of(context).bad),
              ),
              TextButton(
                key: const ValueKey('subagent-retry'),
                style: TextButton.styleFrom(
                  minimumSize: DshDisplayScope.targetSize(context),
                ),
                onPressed: child.loading ? null : child.start,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
    ];
    final receipt = child?.lastReceipt;
    return Scaffold(
      backgroundColor: DshPalette.of(context).paper,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, viewport) => FloatingConversationLayout(
            header: _bar(context, widget.agent.name, busy: busy),
            composer: ComposerViewport(
              availableHeight: viewport.maxHeight,
              scrollKey: const ValueKey('subagent-composer-scroll'),
              child: restriction == null && child != null
                  ? ComposerSurface(
                      textController: _input,
                      inputKey: const ValueKey('subagent-input'),
                      focusNode: _focusNode,
                      hintText: '发给' + widget.agent.name,
                      controls: [
                        const Spacer(),
                        ?stopButton,
                        if (stopButton == null || _input.text.trim().isNotEmpty)
                          ComposerActionButton(
                            sendKey: const ValueKey('subagent-send'),
                            stopKey: const ValueKey('subagent-stop'),
                            running: child.sending || child.conversation?.running == true,
                            canStop: false,
                            stopInFlight: false,
                            canSend: child.canSend,
                            sendInFlight: child.sending,
                            hasContent: _input.text.trim().isNotEmpty,
                            onSend: _send,
                            onStop: () {},
                            busyLabel: child.sending ? '发送中' : '排队到下一轮',
                            noStopLabel: '当前连接未提供子会话停止操作',
                          ),
                      ],
                    )
                  : GlassPanel(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                restriction ?? '子会话不可用。',
                                style: _body(context),
                              ),
                            ),
                            ?stopButton,
                          ],
                        ),
                      ),
                    ),
            ),
            transcriptBuilder: (context, insets) => ConversationFlow(
              conversationIdentity: child,
              listKey: const ValueKey('subagent-messages'),
              messages: flowMessages,
              tools: child?.conversation?.tools ?? const [],
              leading: header,
              padding: insets,
              edgeBlurInsets: insets,
              trailing: [
                if (receipt != null)
                  Padding(
                    key: const ValueKey('subagent-receipt'),
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _receiptLabel(receipt.delivery),
                      style: _meta(context),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
