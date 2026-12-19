import 'dart:async';
import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/display_scale.dart';

import '../model/chat_model.dart';
import '../state/message_actions.dart';
import '../transport/turn_changes_service.dart';
import '../theme/dsh_theme.dart';
import 'message_action_bar.dart';
import 'chat_shell.dart' show ChatLayout;
import 'execution_group.dart';
import 'conversation_search.dart';
import 'conversation_edge_blur.dart';
import 'file_delivery_card.dart';
import 'tool_run_card.dart';
import 'turn_notice_card.dart';
import 'turn_changes_card.dart';
import 'row_entrance.dart';
import 'turn_timeline.dart';
import 'assistant_rich_text.dart';
import 'design/dsh_transitions.dart';
import '../theme/dsh_tokens.dart';

/// The same lazy message and execution flow for parent and child conversations.
/// [conversationIdentity] resets disclosure only when the actual source changes.
class ConversationFlow extends StatefulWidget {
  const ConversationFlow({
    super.key,
    required this.conversationIdentity,
    required this.messages,
    this.tools = const [],
    this.leading = const [],
    this.trailing = const [],
    this.empty,
    this.hideDockContent = false,
    this.listKey = const ValueKey('conversation-list'),
    this.actions,
    this.editingMessageId,
    this.onFileTap,
    this.onFileShare,
    this.turnChanges,
    this.padding,
    this.edgeBlurInsets,
    this.historyPageSize,
    this.pendingApproval,
    this.searchRequest,
  });

  final Object? conversationIdentity;
  final List<ChatMessage> messages;
  final List<ToolRun> tools;
  final List<Widget> leading, trailing;
  final Widget? empty;
  final bool hideDockContent;
  final Key listKey;
  final int? historyPageSize;

  /// A newly pending approval opens the live end of this conversation.
  final (int, String)? pendingApproval;

  /// Bubble actions for this transcript. Null renders the rows without them,
  /// which is what a read-only surface (a subagent view, a preview) wants.
  final MessageActionBindings? actions;
  final FileDeliveryTap? onFileTap;
  final FileDeliveryShare? onFileShare;

  /// Reads the files a turn changed; null on a surface with no Host.
  final TurnChangesSource? turnChanges;

  /// The message currently open for editing, so exactly one bubble is marked.
  final String? editingMessageId;

  /// Room reserved for floating chrome above and below the transcript. The
  /// horizontal gutter stays whatever this layout computes.
  final EdgeInsets? padding;

  /// Insets reserved for floating chrome; the edge effect stays below controls.
  final EdgeInsets? edgeBlurInsets;

  /// Opens search from an entry outside the transcript. With one, the list
  /// draws no opener of its own over its first rows.
  final ConversationSearchRequest? searchRequest;

  @override
  State<ConversationFlow> createState() => _ConversationFlowState();
}

class _ConversationFlowState extends State<ConversationFlow> {
  final Set<String> _expanded = {};
  int _olderPages = 0;
  List<ChatMessage>? _indexedMessages;
  Set<String> _messageIds = const {};
  // The live tail is offset zero. A lazy list cannot reliably jump to an
  // estimated maxScrollExtent when the preceding rows have variable height.
  final _scroll = ScrollController();
  late bool _tailAnchored = widget.pendingApproval != null;
  final _search = TextEditingController();
  bool _searchOpen = false;
  String _query = '';
  List<ConversationSearchHit> _hits = const [];
  Key? _selectedHit;
  final _rowAnchors = <Key, GlobalKey>{};
  Map<Key, int> _rowIndices = const {};
  final _latestButtonKey = GlobalKey();
  Timer? _latestHintTimer;
  bool _awayFromLatest = false;
  bool _hasNewMessages = false;
  bool _metricsScheduled = false;
  bool _seeking = false;
  int _navigation = 0;
  String? _heldPageStartId;
  String? _heldPageEndId;

  /// The turn the person just started. Its title is held at the top of the
  /// screen and the answer grows below it without moving the reader; a
  /// trailing spacer gives the title room to reach the top while the turn is
  /// still shorter than the screen.
  String? _pinnedTurnId;
  final _spacerHeight = ValueNotifier<double>(0);
  final _spacerKey = GlobalKey();
  bool _spacerScheduled = false;
  int _pinRequest = 0;

  /// Row keys already shown in this conversation; anything else is new and
  /// enters with motion. The first build of a conversation, and history pages
  /// the reader asks for, arrive settled.
  final _knownRows = <Key>{};
  Set<Key> _freshRows = const {};
  bool _settleNextRows = true;

  /// Hides the single frame in which a tail-anchored list turns forward and
  /// has not yet been moved to the new turn.
  bool _landing = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scheduleReadingPosition);
    widget.searchRequest?.addListener(_openSearch);
  }

  void _openSearch() {
    if (!mounted || _searchOpen) return;
    setState(() {
      _searchOpen = true;
      _hideLatestHint();
    });
  }

  bool get _atLatest =>
      _olderPages == 0 &&
      _heldPageEndId == null &&
      _scroll.hasClients &&
      _scroll.position.hasContentDimensions &&
      (_tailAnchored
              ? _scroll.position.extentBefore
              : _scroll.position.extentAfter) <=
          80;

  void _scheduleReadingPosition() {
    if (_metricsScheduled) return;
    _metricsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsScheduled = false;
      if (!mounted || !_scroll.hasClients) return;
      final away = !_atLatest;
      if (away != _awayFromLatest || (!away && _hasNewMessages)) {
        setState(() {
          _awayFromLatest = away;
          if (away) {
            _showLatestHint();
          } else {
            _hasNewMessages = false;
            _hideLatestHint();
          }
        });
      }
    });
  }

  void _showLatestHint() {
    if (_searchOpen) return;
    _latestHintTimer?.cancel();
    _latestHintTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _latestHintTimer = null);
    });
  }

  void _hideLatestHint() {
    _latestHintTimer?.cancel();
    _latestHintTimer = null;
  }

  void _revealReasoning(BuildContext blockContext) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    final block = blockContext.findRenderObject();
    if (block is! RenderBox || !block.attached || !block.hasSize) return;
    final RenderObject? viewport = RenderAbstractViewport.maybeOf(block);
    if (viewport is! RenderBox || !viewport.hasSize) return;

    final button = _latestButtonKey.currentContext?.findRenderObject();
    final viewportBottom = viewport
        .localToGlobal(viewport.size.bottomLeft(Offset.zero))
        .dy;
    final bottomInset = widget.padding?.bottom ?? 0;
    // Expansion can make the latest button appear on the following frame.
    final visibleBottom = button is RenderBox && button.hasSize
        ? button.localToGlobal(Offset.zero).dy
        : viewportBottom - bottomInset - (_latestHintTimer == null ? 0 : 60);
    final blockBottom = block
        .localToGlobal(block.size.bottomLeft(Offset.zero))
        .dy;
    if (blockBottom <= visibleBottom) return;

    final distance = blockBottom - visibleBottom + 8;
    final delta = position.axisDirection == AxisDirection.up
        ? -distance
        : distance;
    final target = (position.pixels + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if ((target - position.pixels).abs() < .5) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      position.jumpTo(target);
    } else {
      unawaited(
        position.animateTo(
          target,
          duration: DshTokens.of(context).motion.base,
          curve: DshTokens.of(context).motion.enter,
        ),
      );
    }
  }

  void _resetSearch() {
    _navigation++;
    _seeking = false;
    _searchOpen = false;
    _query = '';
    _search.clear();
    _hits = const [];
    _selectedHit = null;
  }

  void _searchChanged(String value) {
    setState(() {
      _query = value.trim();
      _selectedHit = null;
      _seeking = false;
    });
    _queueSelectedHit();
  }

  void _queueSelectedHit() {
    final navigation = ++_navigation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && navigation == _navigation && _selectedHit != null) {
        unawaited(_locateHit(_selectedHit!));
      }
    });
  }

  void _moveHit(int direction) {
    if (_hits.isEmpty) return;
    final current = _hits.indexWhere((hit) => hit.rowKey == _selectedHit);
    final next = (current + direction) % _hits.length;
    setState(() => _selectedHit = _hits[next].rowKey);
    unawaited(_locateHit(_selectedHit!));
  }

  Future<void> _locateHit(Key key) async {
    final navigation = ++_navigation;
    setState(() => _seeking = true);
    await WidgetsBinding.instance.endOfFrame;
    // Walk overlapping viewport windows instead of estimating an absolute
    // offset from variable-height rows. Only ListView's visible/cache window
    // is built. A new query, drag, page, approval or conversation cancels it.
    while (true) {
      if (!mounted || navigation != _navigation || !_scroll.hasClients) return;
      final target = _rowAnchors[key]?.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(target, alignment: .15);
        if (mounted && navigation == _navigation)
          setState(() => _seeking = false);
        return;
      }
      final index = _rowIndices[key];
      final mountedIndices = [
        for (final entry in _rowAnchors.entries)
          if (entry.value.currentContext != null &&
              _rowIndices.containsKey(entry.key))
            _rowIndices[entry.key]!,
      ]..sort();
      if (index == null || mountedIndices.isEmpty) break;
      final position = _scroll.position;
      final direction = index < mountedIndices.first ? -1 : 1;
      final distance = position.viewportDimension * .8;
      var next = position.pixels + direction * distance;
      final boundaryIndex = direction < 0
          ? mountedIndices.first
          : mountedIndices.last;
      final boundaryKey = _rowIndices.entries
          .firstWhere((entry) => entry.value == boundaryIndex)
          .key;
      final boundary = _rowAnchors[boundaryKey]?.currentContext
          ?.findRenderObject();
      if (boundary != null && boundary.attached) {
        // Cross a very tall mounted row in one step, retaining an overlapping
        // window at its far edge so a small following hit cannot be skipped.
        final edge = RenderAbstractViewport.of(boundary)
            .getOffsetToReveal(boundary, direction > 0 ? 1 : 0)
            .offset;
        final beyond = edge + direction * distance;
        if (direction > 0 ? beyond > next : beyond < next) next = beyond;
      }
      final offset = next.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((offset - position.pixels).abs() < .5) break;
      _scroll.jumpTo(offset);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted && navigation == _navigation) setState(() => _seeking = false);
  }

  void _visitPage(int page) {
    final size = widget.historyPageSize;
    final allMessages = widget.messages;
    var nextHeldPageStartId = _heldPageStartId;
    var nextHeldPageEndId = _heldPageEndId;
    if (size != null && size > 0 && allMessages.isNotEmpty) {
      // Move one window from the boundary currently being read. Do not derive
      // the target from the current total: new tail messages may have arrived
      // since this window was frozen.
      final heldEnd = _heldPageEndId == null
          ? allMessages.length
          : allMessages.indexWhere((message) => message.id == _heldPageEndId) +
                1;
      final currentEnd = heldEnd > 0 ? heldEnd : allMessages.length;
      final heldStart = allMessages.indexWhere(
        (message) => message.id == _heldPageStartId,
      );
      final currentStart = heldStart >= 0
          ? heldStart
          : (currentEnd - size).clamp(0, currentEnd);
      final older = page > _olderPages;
      final nextEnd = older
          ? currentStart
          : (currentEnd + size).clamp(0, allMessages.length);
      final nextStart = older ? (nextEnd - size).clamp(0, nextEnd) : currentEnd;
      if (nextEnd > nextStart) {
        nextHeldPageStartId = allMessages[nextStart].id;
        nextHeldPageEndId = allMessages[nextEnd - 1].id;
      }
    }
    final navigation = ++_navigation;
    _settleNextRows = true;
    setState(() {
      _seeking = false;
      _olderPages = page;
      _heldPageStartId = nextHeldPageStartId;
      _heldPageEndId = nextHeldPageEndId;
      _awayFromLatest = true;
      _showLatestHint();
      _selectedHit = null;
    });
    // A page is a new chronological slice. Reset its viewport to the slice
    // start; otherwise ListView retains the old page's offset and may never
    // build the first message of the requested window.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          navigation == _navigation &&
          _scroll.hasClients &&
          !_tailAnchored) {
        _scroll.jumpTo(_scroll.position.minScrollExtent);
      }
    });
    if (_query.isNotEmpty) _queueSelectedHit();
  }

  void _goToLatest() {
    final navigation = ++_navigation;
    _clearPin();
    _settleNextRows = true;
    setState(() {
      _olderPages = 0;
      _tailAnchored = true;
      _heldPageStartId = null;
      _heldPageEndId = null;
      _awayFromLatest = false;
      _hasNewMessages = false;
      _hideLatestHint();
      _seeking = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && navigation == _navigation && _scroll.hasClients)
        _scroll.jumpTo(0);
    });
  }

  static Object? _entranceLabel(Key? key) => key is ValueKey ? key.value : key;

  void _clearPin() {
    _pinnedTurnId = null;
    _pinRequest++;
    _landing = false;
    _spacerHeight.value = 0;
  }

  double get _topInset => 8 + (widget.padding?.top ?? 0);
  double get _bottomInset => 24 + (widget.padding?.bottom ?? 0);

  /// Starts a turn: hold the current page so nothing above slides, turn a
  /// tail-anchored list forward, and move the title to the top.
  void _pinTurn(String id, List<ChatMessage> previous) {
    _heldPageStartId = null;
    _heldPageEndId = null;
    final size = widget.historyPageSize;
    if (size != null && previous.isNotEmpty) {
      final start = (previous.length - size).clamp(0, previous.length - 1);
      _heldPageStartId = previous[start].id;
    }
    _pinnedTurnId = id;
    _olderPages = 0;
    _hasNewMessages = false;
    _awayFromLatest = false;
    _hideLatestHint();
    if (_tailAnchored) {
      _tailAnchored = false;
      _landing = true;
    }
    final request = ++_pinRequest;
    _navigation++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_settlePin(id, request));
    });
  }

  Future<void> _settlePin(String id, int request) async {
    final key = ValueKey('message-' + id);
    for (var attempt = 0; attempt < 8; attempt++) {
      if (!mounted || request != _pinRequest || !_scroll.hasClients) return;
      final row = _rowAnchors[key]?.currentContext?.findRenderObject();
      if (row is RenderBox && row.attached) {
        _measureSpacer();
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || request != _pinRequest || !_scroll.hasClients) return;
        final current = _rowAnchors[key]?.currentContext?.findRenderObject();
        if (current is! RenderBox || !current.attached) continue;
        final position = _scroll.position;
        final target =
            (RenderAbstractViewport.of(current)
                        .getOffsetToReveal(current, 0)
                        .offset -
                    _topInset)
                .clamp(position.minScrollExtent, position.maxScrollExtent)
                .toDouble();
        if (_landing || MediaQuery.disableAnimationsOf(context)) {
          position.jumpTo(target);
          if (_landing) setState(() => _landing = false);
        } else if ((target - position.pixels).abs() >= .5) {
          await position.animateTo(
            target,
            duration: DshTokens.of(context).motion.slow,
            curve: DshTokens.of(context).motion.enter,
          );
        }
        return;
      }
      // The new title is at the end of the page; land there so it is built.
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted && _landing) setState(() => _landing = false);
  }

  void _scheduleSpacer() {
    if (_spacerScheduled) return;
    _spacerScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _spacerScheduled = false;
      if (mounted) _measureSpacer();
    });
  }

  /// Room below the pinned turn: exactly what lets its title reach the top,
  /// shrinking to nothing once the turn is a screen tall.
  void _measureSpacer() {
    final id = _pinnedTurnId;
    if (id == null || _tailAnchored || !_scroll.hasClients) return;
    final title = _rowAnchors[ValueKey('message-' + id)]?.currentContext
        ?.findRenderObject();
    final spacer = _spacerKey.currentContext?.findRenderObject();
    if (title is! RenderBox || !title.attached) return;
    if (spacer is! RenderBox || !spacer.attached) {
      // The end is not even built: the turn already runs past the screen.
      if (_spacerHeight.value != 0) _spacerHeight.value = 0;
      return;
    }
    final viewport = RenderAbstractViewport.of(title);
    final below =
        viewport.getOffsetToReveal(spacer, 0).offset -
        viewport.getOffsetToReveal(title, 0).offset;
    final usable =
        _scroll.position.viewportDimension - _topInset - _bottomInset;
    final height = (usable - below).clamp(0, double.infinity).toDouble();
    if ((height - _spacerHeight.value).abs() >= .5) {
      _spacerHeight.value = height;
    }
  }

  @override
  void didUpdateWidget(covariant ConversationFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.searchRequest, widget.searchRequest)) {
      oldWidget.searchRequest?.removeListener(_openSearch);
      widget.searchRequest?.addListener(_openSearch);
    }
    final changedConversation =
        oldWidget.conversationIdentity != widget.conversationIdentity;
    if (changedConversation) {
      _clearPin();
      _knownRows.clear();
      _settleNextRows = true;
      _expanded.clear();
      _olderPages = 0;
      _tailAnchored = false;
      _heldPageStartId = null;
      _heldPageEndId = null;
      _hasNewMessages = false;
      _awayFromLatest = false;
      _hideLatestHint();
      _resetSearch();
      _rowAnchors.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    } else {
      final oldTail = oldWidget.messages.lastOrNull;
      final tail = widget.messages.lastOrNull;
      final oldTool = oldWidget.tools.lastOrNull;
      final tool = widget.tools.lastOrNull;
      final changedTail =
          tail != null &&
          tail != oldTail &&
          widget.messages.length >= oldWidget.messages.length;
      final changedTool =
          tool != null &&
          (tool.id != oldTool?.id ||
              tool.status != oldTool?.status ||
              tool.detail != oldTool?.detail);
      final hadContent =
          oldWidget.messages.isNotEmpty || oldWidget.tools.isNotEmpty;
      final newestAsk = widget.messages
          .lastWhere(
            (m) => m.role == ChatRole.user,
            orElse: () =>
                const ChatMessage(id: '', role: ChatRole.user, text: ''),
          )
          .id;
      // Only an ask added to a transcript already on screen starts a turn; the
      // first load of a conversation keeps its own opening position.
      final newTurn =
          newestAsk.isNotEmpty &&
          oldWidget.messages.isNotEmpty &&
          !_searchOpen &&
          !oldWidget.messages.any((m) => m.id == newestAsk);
      if (newTurn) {
        _pinTurn(newestAsk, oldWidget.messages);
      } else if (_pinnedTurnId != null &&
          hadContent &&
          (changedTail || changedTool)) {
        // A pinned turn is being read in place: nothing scrolls. Once output
        // continues below the screen, offer the way down instead.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _pinnedTurnId == null || _atLatest) return;
          if (_hasNewMessages) return;
          setState(() {
            _hasNewMessages = true;
            _awayFromLatest = true;
            _showLatestHint();
          });
        });
      } else if (hadContent && (changedTail || changedTool)) {
        if (_atLatest && !_searchOpen) {
          // Ordinary updates keep the current scroll direction. Only an
          // explicit jump to latest or a pending approval changes the anchor.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _scroll.hasClients &&
                !_seeking &&
                !_scroll.position.isScrollingNotifier.value) {
              final target = _tailAnchored
                  ? 0.0
                  : _scroll.position.maxScrollExtent;
              if ((_scroll.offset - target).abs() >= .5) _scroll.jumpTo(target);
            }
          });
        } else {
          if (!_hasNewMessages) _showLatestHint();
          _hasNewMessages = true;
          // Freeze the page boundary while reading: appended messages must not
          // evict the first visible row from a 48-message window.
          final size = widget.historyPageSize;
          if (_heldPageEndId == null &&
              size != null &&
              widget.messages.length > size &&
              widget.messages.length > oldWidget.messages.length &&
              oldWidget.messages.isNotEmpty) {
            final end = oldWidget.messages.length;
            final start = (end - size).clamp(0, end);
            _heldPageStartId = oldWidget.messages[start].id;
            _heldPageEndId = oldWidget.messages[end - 1].id;
          }
        }
      }
    }
    final approval = widget.pendingApproval;
    if (approval != null &&
        (changedConversation || oldWidget.pendingApproval != approval)) {
      // A one-shot decision must be reachable at once; it outranks a pin.
      _clearPin();
      _olderPages = 0;
      _tailAnchored = true;
      _heldPageStartId = null;
      _heldPageEndId = null;
      _hasNewMessages = false;
      _hideLatestHint();
      _resetSearch();
      final conversation = widget.conversationIdentity;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _scroll.hasClients &&
            widget.conversationIdentity == conversation &&
            widget.pendingApproval == approval &&
            _scroll.offset != 0) {
          _scroll.jumpTo(0);
        }
      });
    }
  }

  @override
  void dispose() {
    widget.searchRequest?.removeListener(_openSearch);
    _navigation++;
    _hideLatestHint();
    _search.dispose();
    _scroll.dispose();
    _spacerHeight.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.messages.isEmpty &&
        widget.tools.isEmpty &&
        widget.leading.isEmpty &&
        widget.trailing.isEmpty &&
        widget.empty != null) {
      final empty = widget.empty!;
      final insets = widget.edgeBlurInsets;
      if (insets == null) return empty;
      return ConversationEdgeBlur(
        contentInsets: insets,
        showTop: false,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => FocusScope.of(context).unfocus(),
          child: empty,
        ),
      );
    }
    final activePlanId = widget.hideDockContent
        ? widget.tools
              .where((t) => t.content?.steps.isNotEmpty ?? false)
              .lastOrNull
              ?.id
        : null;
    final allMessages = widget.messages;
    final size = widget.historyPageSize;
    // The page counter records navigation intent; the held end ID is the
    // authoritative visible boundary. Never infer a reading page from the
    // current total, because appends may have changed it since the last frame.
    final page = _olderPages;
    final heldEnd = _heldPageEndId == null
        ? -1
        : allMessages.indexWhere((message) => message.id == _heldPageEndId);
    final end = heldEnd >= 0 ? heldEnd + 1 : allMessages.length;
    final heldStart = _heldPageStartId == null
        ? -1
        : allMessages.indexWhere((message) => message.id == _heldPageStartId);
    final start = heldStart >= 0 && heldStart < end
        ? heldStart
        : (size == null ? 0 : (end - size).clamp(0, end));
    final messages = start == 0 && end == allMessages.length
        ? allMessages
        : allMessages.sublist(start, end);
    if (!identical(_indexedMessages, allMessages)) {
      _indexedMessages = allMessages;
      _messageIds = allMessages.map((message) => message.id).toSet();
    }
    final ids = messages.map((m) => m.id).toSet();
    final byMessage = <String, List<ToolRun>>{};
    final unbound = <ToolRun>[];
    for (final tool in widget.tools) {
      final content = tool.content;
      if (widget.hideDockContent &&
          content != null &&
          (content.steps.isNotEmpty || content.agents.isNotEmpty) &&
          (content.steps.isEmpty || tool.id == activePlanId) &&
          tool.detail.isEmpty &&
          content.resources.isEmpty &&
          content.command == null &&
          content.edits.isEmpty &&
          content.reasoning.isEmpty) {
        continue;
      }
      if (tool.messageId != null && ids.contains(tool.messageId)) {
        byMessage.putIfAbsent(tool.messageId!, () => []).add(tool);
      } else if (end == allMessages.length &&
          !_messageIds.contains(tool.messageId)) {
        unbound.add(tool);
      }
    }

    // Derive identity before slicing, solely from complete message-order
    // boundaries. Tool arrival, filtering and the first visible tool cannot
    // change the identity of a surviving execution trace.
    final groupIdByMessage = <String, String>{};
    String? groupBoundaryId;
    for (final message in allMessages) {
      final fragment =
          message.role == ChatRole.assistant &&
          message.text.trim().isEmpty &&
          !message.isFinalAnswer;
      if (!fragment || groupBoundaryId == null) {
        groupBoundaryId = message.id;
      }
      groupIdByMessage[message.id] = 'message-' + groupBoundaryId;
    }

    // Turn numbers count the whole history so paging never renumbers a turn.
    final turnNumbers = <String, int>{};
    String? lastTurnId;
    var lastTurnIndex = -1;
    for (var i = 0; i < allMessages.length; i++) {
      final message = allMessages[i];
      if (message.role != ChatRole.user) continue;
      turnNumbers[message.id] = turnNumbers.length + 1;
      lastTurnId = message.id;
      lastTurnIndex = i;
    }
    final liveTurnId =
        lastTurnId != null &&
            (allMessages.skip(lastTurnIndex + 1).any((m) => m.isStreaming) ||
                widget.tools.any((t) => t.status == ToolStatus.running))
        ? lastTurnId
        : null;
    final searchHits = <Key, ConversationSearchHit>{};
    final matchingTools = <String>{};
    if (_query.isNotEmpty) {
      for (final message in messages) {
        final hit = ConversationSearchHit.forMessage(message, _query);
        if (hit != null) searchHits[hit.rowKey] = hit;
      }
      for (final tool in [
        ...byMessage.values.expand((tools) => tools),
        ...unbound,
      ]) {
        final hit = ConversationSearchHit.forTool(tool, _query);
        if (hit != null) {
          searchHits[hit.rowKey] = hit;
          matchingTools.add(tool.id);
        }
      }
    }

    // Descriptors are cheap; a widget is created only when its row is requested.
    final rows = <({Key? key, WidgetBuilder build})>[];
    for (final child in widget.leading) {
      rows.add((
        key: child.key == null ? null : ValueKey(('flow', child.key)),
        build: (_) => child,
      ));
    }
    void addMessage(
      ChatMessage message, {
      bool compactExecution = false,
      bool afterExecution = false,
      bool beforeExecution = false,
    }) {
      if (message.role == ChatRole.assistant &&
          message.text.trim().isEmpty &&
          message.reasoning.trim().isEmpty) {
        return;
      }
      final rowKey = ValueKey('message-' + message.id);
      rows.add((
        key: rowKey,
        build: (_) {
          final row = Opacity(
            opacity:
                widget.editingMessageId == null ||
                    widget.editingMessageId == message.id
                ? 1
                : .45,
            child: ConversationMessage(
              key: ValueKey((widget.conversationIdentity, message.id)),
              message: message,
              actions: widget.actions,
              onFileTap: widget.onFileTap,
              onFileShare: widget.onFileShare,
              turnChanges: widget.turnChanges,
              editing: widget.editingMessageId == message.id,
              compactExecution: compactExecution,
              afterExecution: afterExecution,
              beforeExecution: beforeExecution,
              turnNumber: turnNumbers[message.id],
              turnLive: liveTurnId == message.id,
            ),
          );
          // Step thoughts inside an execution trace hang on the timeline.
          if (!compactExecution) return row;
          return TimelineRail(
            key: ValueKey('timeline-rail-' + rowKey.value),
            node: TimelineNode.thought,
            child: row,
          );
        },
      ));
    }

    void addTools(Iterable<ToolRun> tools, {bool alone = false}) {
      for (final tool in tools) {
        // A lone call is not a trace: no rail line above and below one dot.
        if (alone) {
          rows.add((
            key: ValueKey('row-tool-' + tool.id),
            build: (_) => ToolRunCard(
              tool: tool,
              showPlan: tool.id != activePlanId,
              compact: true,
            ),
          ));
          continue;
        }
        rows.add((
          key: ValueKey('row-tool-' + tool.id),
          build: (_) => TimelineRail(
            key: ValueKey('timeline-rail-row-tool-' + tool.id),
            node: TimelineNode.forStatus(tool.status),
            child: ToolRunCard(
              tool: tool,
              showPlan: tool.id != activePlanId,
              compact: true,
            ),
          ),
        ));
      }
    }

    void addGroup(
      String id,
      List<ToolRun> tools, {
      List<ToolRun> leadingTools = const [],
      List<ChatMessage> fragments = const [],
    }) {
      // A lone call gets the same capsule as a group (name · time), so one
      // call and many read alike; it opens to the card, without a rail.
      final single = tools.length == 1 && fragments.isEmpty;
      final hasDisclosure = tools.length > 1 || single;
      if (hasDisclosure) {
        rows.add((
          key: ValueKey('execution-group-' + id),
          build: (_) => ExecutionGroupHeader(
            groupId: id,
            tools: tools,
            expanded: _expanded.contains(id),
            onToggle: () => setState(() {
              if (!_expanded.remove(id)) _expanded.add(id);
            }),
          ),
        ));
      }
      final expanded = !hasDisclosure || _expanded.contains(id);
      // A call-only assistant creates no transcript row: its tools can belong
      // to the preceding user or prose. Keep those before later step thoughts.
      addTools(
        leadingTools.where(
          (tool) => expanded || matchingTools.contains(tool.id),
        ),
        alone: single,
      );
      for (final message in fragments) {
        final messageKey = ValueKey('message-' + message.id);
        if (expanded || searchHits.containsKey(messageKey)) {
          addMessage(message, compactExecution: true);
        }
        addTools(
          (byMessage[message.id] ?? const []).where(
            (tool) => expanded || matchingTools.contains(tool.id),
          ),
          alone: single,
        );
      }
    }

    if (start > 0 || page > 0 || heldEnd >= 0) {
      rows.add((
        key: const ValueKey('history-navigation'),
        build: (_) => Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            if (start > 0)
              TextButton.icon(
                key: const ValueKey('history-older'),
                onPressed: () => _visitPage(page + 1),
                icon: const Icon(Icons.expand_less),
                label: const Text('更早消息'),
              ),
            if (page > 0 || heldEnd >= 0)
              TextButton.icon(
                key: const ValueKey('history-newer'),
                onPressed: () {
                  if (page > 0) {
                    _visitPage(page - 1);
                  } else if (heldEnd >= 0 && heldEnd + 1 < allMessages.length) {
                    // Advance one relative frozen slice before returning to
                    // the live tail; appends must not be skipped.
                    _visitPage(page);
                  } else {
                    _goToLatest();
                  }
                },
                icon: const Icon(Icons.expand_more),
                label: const Text('更新消息'),
              ),
          ],
        ),
      ));
    }
    final fragments = <ChatMessage>[];
    final leadingTools = <ToolRun>[];
    String stableGroupId(List<ToolRun> tools, List<ChatMessage> fragments) {
      for (final tool in tools) {
        final messageId = tool.messageId;
        final id = messageId == null ? null : groupIdByMessage[messageId];
        if (id != null) return id;
      }
      for (final message in fragments) {
        final id = groupIdByMessage[message.id];
        if (id != null) return id;
      }
      // This fallback only covers an unindexed transient row; normal projected
      // messages are assigned above from the complete chronological sequence.
      final firstId = tools.isEmpty
          ? fragments.first.id
          : tools.first.messageId!;
      return 'message-' + firstId;
    }

    bool flushExecution() {
      if (fragments.isEmpty && leadingTools.isEmpty) return false;
      final previousCount = rows.length;
      final tools = <ToolRun>[
        ...leadingTools,
        for (final message in fragments) ...?byMessage[message.id],
      ];
      addGroup(
        stableGroupId(tools, fragments),
        tools,
        leadingTools: leadingTools,
        fragments: fragments,
      );
      leadingTools.clear();
      fragments.clear();
      return rows.length != previousCount;
    }

    bool isExecutionFragment(ChatMessage message) =>
        message.role == ChatRole.assistant &&
        message.text.trim().isEmpty &&
        !message.isFinalAnswer;

    for (var index = 0; index < messages.length; index++) {
      final message = messages[index];
      if (isExecutionFragment(message)) {
        fragments.add(message);
        continue;
      }
      // Prose/final answers and every non-assistant role end the prior stack.
      // Their bound calls begin the next stack and may continue in later steps.
      final afterExecution = flushExecution();
      final boundTools = byMessage[message.id] ?? const <ToolRun>[];
      final following = index + 1 < messages.length
          ? messages[index + 1]
          : null;
      addMessage(
        message,
        afterExecution: afterExecution,
        beforeExecution:
            boundTools.isNotEmpty ||
            (following != null && isExecutionFragment(following)),
      );
      leadingTools.addAll(boundTools);
    }
    flushExecution();
    if (unbound.isNotEmpty) {
      addGroup('unbound-' + unbound.first.id, unbound, leadingTools: unbound);
    }
    if (_pinnedTurnId != null && !_tailAnchored) {
      rows.add((
        key: const ValueKey('turn-spacer'),
        build: (_) => ValueListenableBuilder<double>(
          valueListenable: _spacerHeight,
          builder: (_, height, _) => SizedBox(key: _spacerKey, height: height),
        ),
      ));
      _scheduleSpacer();
    }
    for (final child in widget.trailing) {
      rows.add((
        key: child.key == null ? null : ValueKey(('flow', child.key)),
        build: (_) => child,
      ));
    }
    _hits = [
      for (final row in rows)
        if (searchHits[row.key] != null) searchHits[row.key]!,
    ];
    if (!_hits.any((hit) => hit.rowKey == _selectedHit)) {
      _selectedHit = _hits.firstOrNull?.rowKey;
    }
    // Keep the tail anchor after settlement so withdrawing the card doesn't
    // send the reader back to the beginning of the visible page.
    final orderedRows = _tailAnchored ? rows.reversed.toList() : rows;
    final indices = <Key, int>{
      for (var i = 0; i < orderedRows.length; i++)
        if (orderedRows[i].key != null) orderedRows[i].key!: i,
    };
    _rowIndices = indices;
    _rowAnchors.removeWhere((key, _) => !indices.containsKey(key));
    if (_settleNextRows) {
      _settleNextRows = false;
      _freshRows = const {};
    } else {
      _freshRows = {
        for (final key in indices.keys)
          // The spacer is measured for pinning and has nothing to show.
          if (!_knownRows.contains(key) && key != const ValueKey('turn-spacer'))
            key,
      };
    }
    _knownRows.addAll(indices.keys);
    final gutter = ChatLayout.gutter(MediaQuery.sizeOf(context).width);
    final list = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) {
          _scheduleReadingPosition();
          if (_pinnedTurnId != null) _scheduleSpacer();
        }
        return false;
      },
      child: NotificationListener<ScrollStartNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 && notification.dragDetails != null) {
            _navigation++;
            // A hand on the list outranks a pin that has not finished moving.
            _pinRequest++;
            if (_landing) setState(() => _landing = false);
            if (_seeking || (_awayFromLatest && !_searchOpen)) {
              setState(() {
                _seeking = false;
                if (_awayFromLatest) _showLatestHint();
              });
            }
          }
          return false;
        },
        child: ListView.builder(
          key: widget.listKey,
          controller: _scroll,
          reverse: _tailAnchored,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.fromLTRB(
            gutter,
            8 + (_searchOpen ? 0 : (widget.padding?.top ?? 0)),
            gutter,
            24 + (widget.padding?.bottom ?? 0),
          ),
          itemCount: orderedRows.length,
          findChildIndexCallback: (key) => indices[key],
          itemBuilder: (context, index) => Center(
            key: orderedRows[index].key,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: ChatLayout.maxColumn),
              child: KeyedSubtree(
                key: orderedRows[index].key == null
                    ? null
                    : _rowAnchors.putIfAbsent(
                        orderedRows[index].key!,
                        () => GlobalKey(),
                      ),
                child: SizedBox(
                  width: double.infinity,
                  child: RowEntrance(
                    key: ValueKey(
                      'entrance-${_entranceLabel(orderedRows[index].key)}',
                    ),
                    animate: _freshRows.contains(orderedRows[index].key),
                    child: ConversationSearchHighlight(
                      hit: searchHits[orderedRows[index].key],
                      query: _query,
                      active: orderedRows[index].key == _selectedHit,
                      child: orderedRows[index].build(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // Constant tree: toggling a wrapper would remount the list and its offset.
    final transcript = Opacity(opacity: _landing ? 0 : 1, child: list);
    final transcriptContent = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusScope.of(context).unfocus(),
      child: widget.edgeBlurInsets == null
          ? transcript
          : ConversationEdgeBlur(
              contentInsets: _searchOpen
                  ? widget.edgeBlurInsets!.copyWith(top: 0)
                  : widget.edgeBlurInsets!,
              child: transcript,
            ),
    );
    final overlay = <Widget>[
      Positioned.fill(child: transcriptContent),
      // The collapsed opener sits above the transcript without claiming a
      // layout strip of its own, so a closed search costs no vertical space.
      if (!_searchOpen && widget.searchRequest == null)
        Positioned(
          top: (widget.padding?.top ?? 0) + 4,
          right: gutter,
          child: IconButton(
            key: const ValueKey('conversation-search-open'),
            tooltip: '搜索已加载消息',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: _openSearch,
            icon: const Icon(Icons.search),
          ),
        ),
      if (!_searchOpen && _latestHintTimer != null)
        Positioned(
          bottom: (widget.padding?.bottom ?? 0) + 12,
          left: gutter,
          right: gutter,
          child: Center(
            child: RowEntrance(
              animate: true,
              child: ConversationLatestButton(
                key: _latestButtonKey,
                hasNewMessages: _hasNewMessages,
                onPressed: _goToLatest,
              ),
            ),
          ),
        ),
    ];
    // An open search owns its own strip above the list instead of covering
    // transcript rows, and short screens scroll the bar inside that strip.
    return Column(
      children: [
        // The search strip opens and folds away with the design swap: its
        // height eases and it fades, so the transcript glides instead of
        // jumping.
        DshSwap(
          swapKey: _searchOpen,
          alignment: Alignment.topCenter,
          child: !_searchOpen
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: EdgeInsets.fromLTRB(
                    gutter,
                    (widget.padding?.top ?? 0) + 4,
                    gutter,
                    4,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: (MediaQuery.sizeOf(context).height / 3).clamp(
                        72,
                        double.infinity,
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: ConversationSearchBar(
                        controller: _search,
                        loadedCount: messages.length,
                        hitCount: _hits.length,
                        selectedIndex: _hits.indexWhere(
                          (hit) => hit.rowKey == _selectedHit,
                        ),
                        seeking: _seeking,
                        onChanged: _searchChanged,
                        onPrevious: () => _moveHit(-1),
                        onNext: () => _moveHit(1),
                        onClose: () {
                          FocusScope.of(context).unfocus();
                          setState(_resetSearch);
                        },
                      ),
                    ),
                  ),
                ),
        ),
        Expanded(
          key: const ValueKey('conversation-transcript'),
          child: Stack(fit: StackFit.expand, children: overlay),
        ),
      ],
    );
  }
}

class ConversationMessage extends StatelessWidget {
  const ConversationMessage({
    super.key,
    required this.message,
    this.actions,
    this.onFileTap,
    this.onFileShare,
    this.turnChanges,
    this.editing = false,
    this.compactExecution = false,
    this.afterExecution = false,
    this.beforeExecution = false,
    this.turnNumber,
    this.turnLive = false,
  });

  final ChatMessage message;
  final MessageActionBindings? actions;
  final FileDeliveryTap? onFileTap;
  final FileDeliveryShare? onFileShare;
  final TurnChangesSource? turnChanges;

  /// True for the message currently opened in the composer.
  final bool editing;

  /// Reasoning inside an execution stack has no ordinary answer margins.
  final bool compactExecution;
  final bool afterExecution, beforeExecution;

  /// The turn a user message opens, counted over the whole history.
  final int? turnNumber;

  /// True while the turn this user message opens is still running.
  final bool turnLive;

  @override
  Widget build(BuildContext context) {
    final notice = message.notice;
    if (message.role == ChatRole.notice && notice != null) {
      return TurnNoticeCard(notice: notice);
    }
    final changes = message.changes;
    if (changes != null) {
      return TurnChangesCapsule(ref: changes, source: turnChanges);
    }
    if (message.role == ChatRole.user) return _userBubble(context);
    if (message.role == ChatRole.steering) return _steering(context);
    return _answer(context);
  }

  /// A message the person slipped into the running turn: it reads as part of
  /// that turn's flow, marked 插话, never as a new turn title.
  Widget _steering(BuildContext context) {
    final palette = DshPalette.of(context);
    return Container(
      key: ValueKey('steering-' + message.id),
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
      decoration: BoxDecoration(
        color: palette.userWash.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(DshTokens.of(context).radius.sm),
        border: Border(left: BorderSide(color: palette.sendBlue, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bolt_rounded, size: 14, color: palette.sendBlue),
              const SizedBox(width: 4),
              Text(
                '插话',
                style: TextStyle(
                  color: palette.sendBlue,
                  fontSize: DshTokens.of(context).text.meta,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          SelectableText(
            message.text,
            style: TextStyle(
              color: palette.ink,
              fontSize: DshTokens.of(context).text.body,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  /// A person's own message opens a turn: a chat bubble on the right, at most
  /// 80% of the reading width. Tapping the bubble edits it, and the two icons
  /// below it copy or retract the whole Turn from here.
  Widget _userBubble(BuildContext context) {
    final palette = DshPalette.of(context);
    final bindings = actions;
    // Editing is only meaningful for a durable message: a row the Host has not
    // recorded cannot be rewound, so tapping it must not open a dead end.
    final canEdit = bindings != null && message.seq != null && !editing;
    final tokens = DshTokens.of(context);
    final radius = tokens.radius;
    // A chat bubble: tinted, card-rounded, with a small tail corner on the
    // side it was sent from.
    final bubble = Container(
      key: ValueKey('message-bubble-' + message.id),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.space.s12,
        vertical: tokens.space.s8,
      ),
      decoration: BoxDecoration(
        color: palette.userWash,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(radius.md),
          topRight: Radius.circular(radius.md),
          bottomLeft: Radius.circular(radius.md),
          bottomRight: Radius.circular(radius.xs),
        ),
        border: editing
            ? Border.all(color: palette.ice.withValues(alpha: .55))
            : null,
      ),
      child: _FoldedUserText(
        id: message.id,
        text: message.text,
        // Without action buttons (a sub-agent's transcript) nothing else
        // copies the ask, so a long press selects it; with them a tap edits.
        selectable: bindings == null,
        style: TextStyle(
          color: palette.ink,
          fontSize: tokens.text.body,
          height: 1.45,
        ),
      ),
    );
    final number = turnNumber;
    return Padding(
      padding: EdgeInsets.only(
        top: afterExecution ? tokens.space.s8 : tokens.space.s16,
        // With actions this space sits between the bubble and its icons;
        // without them it is the gap above a capsule, matched to the gap
        // below it (see _answer).
        bottom: beforeExecution && bindings != null ? 2 : 6,
      ),
      // The turn number is no longer drawn, but a screen reader still hears
      // where each turn starts.
      child: Semantics(
        container: true,
        label: number == null ? null : '回合 $number',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // At most 80% of the reading width, so a long ask still reads as
            // sent from the right and never meets the answer's edge.
            FractionallySizedBox(
              widthFactor: .8,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  // The live marker sits beside the bubble, on its line, so
                  // a turn starting or finishing never moves a pinned row.
                  if (turnLive) ...[
                    TurnTitleMeta(
                      messageId: message.id,
                      number: null,
                      live: true,
                    ),
                    SizedBox(width: tokens.space.s8),
                  ],
                  Flexible(
                    child: canEdit
                        ? Semantics(
                            button: true,
                            hint: '编辑消息',
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => bindings.edit(message),
                              child: bubble,
                            ),
                          )
                        : bubble,
                  ),
                ],
              ),
            ),
            if (bindings != null)
              UserMessageActions(
                keySuffix: '-' + message.id,
                copied: bindings.wasCopied(message.id),
                onCopy: () => bindings.copy(message),
                // Copy needs only the text; retracting needs the Host's seq.
                onRetract: message.seq == null || bindings.isBusy(message.id)
                    ? null
                    : () => bindings.retract(message),
              ),
          ],
        ),
      ),
    );
  }

  /// An answer: the five actions appear once the Turn has actually finished, so
  /// a running answer never shows a button that would act on a partial result.
  Widget _answer(BuildContext context) {
    final bindings = actions;
    final files = message.role == ChatRole.assistant
        ? extractFileDeliveries(message.text)
        : <FileDelivery>[];
    final settled =
        bindings != null &&
        message.isFinalAnswer &&
        !message.isStreaming &&
        (message.messageId ?? '').isNotEmpty;
    return Padding(
      padding: compactExecution
          ? EdgeInsets.zero
          : EdgeInsets.only(
              // Equal on both sides of an execution stack, so a folded
              // capsule sits midway between the prose around it.
              top: afterExecution ? 6 : 22,
              bottom: beforeExecution ? 6 : 12,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (message.reasoning.trim().isNotEmpty)
            _MessageBlock(
              key: ValueKey(('reasoning', message.id)),
              part: (
                text: message.reasoning,
                label: message.isStreaming && message.text.trim().isEmpty
                    ? '正在思考'
                    : '思考过程',
                id: 'message-reasoning-' + message.id,
              ),
            ),
          if (message.text.trim().isNotEmpty ||
              message.reasoning.trim().isEmpty)
            _MessageText(key: ValueKey(('body', message.id)), message: message),
          for (final file in files)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: FileDeliveryCard(
                file: file,
                onFileTap: onFileTap,
                onFileShare: onFileShare,
              ),
            ),
          if (message.isStreaming && !compactExecution)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: RepaintBoundary(child: _StreamingMark()),
            ),
          if (settled)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: AssistantMessageActions(
                keySuffix: '-' + message.id,
                copied: bindings.wasCopied(message.id),
                rating: bindings.ratingOf(message.messageId),
                busy: bindings.isBusy(message.id),
                onCopy: () => bindings.copy(message),
                onLike: () => bindings.like(message),
                onDislike: () => bindings.dislike(message),
                onRegenerate: bindings.regenerate == null
                    ? null
                    : () => bindings.regenerate!(message),
                onShare: () => bindings.share(message),
              ),
            ),
        ],
      ),
    );
  }
}

typedef _MessagePart = ({String text, String? label, String? id});

/// Parsing is retained when tool/status updates rebuild an unchanged message.
/// A user message's text, folded to a preview when it runs past
/// [_foldedLines], so a pasted log does not fill the screen. Copy still takes
/// the whole message; only the display folds.
class _FoldedUserText extends StatefulWidget {
  const _FoldedUserText({
    required this.id,
    required this.text,
    required this.style,
    required this.selectable,
  });

  final String id, text;
  final TextStyle style;
  final bool selectable;

  @override
  State<_FoldedUserText> createState() => _FoldedUserTextState();
}

/// The same preview length as other long content in the transcript.
const _foldedLines = 12;

class _FoldedUserTextState extends State<_FoldedUserText> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: widget.style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: _foldedLines,
        )..layout(maxWidth: box.maxWidth);
        final long = painter.didExceedMaxLines;
        painter.dispose();
        final lines = long && !_open ? _foldedLines : null;
        final plain = Text(
          widget.text,
          style: widget.style,
          maxLines: lines,
          overflow: lines == null ? null : TextOverflow.ellipsis,
        );
        final text = widget.selectable ? SelectionArea(child: plain) : plain;
        if (!long) return text;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            text,
            Semantics(
              expanded: _open,
              child: TextButton(
                key: ValueKey('message-bubble-more-' + widget.id),
                onPressed: () => setState(() => _open = !_open),
                style: TextButton.styleFrom(
                  minimumSize: DshDisplayScope.targetSize(context, width: 0),
                  padding: EdgeInsets.zero,
                  alignment: Alignment.centerLeft,
                  foregroundColor: DshPalette.of(context).inkSoft,
                  textStyle: TextStyle(
                    fontSize: DshTokens.of(context).text.label,
                  ),
                ),
                child: Text(_open ? '收起' : '展开全文'),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MessageText extends StatefulWidget {
  const _MessageText({super.key, required this.message});
  final ChatMessage message;
  @override
  State<_MessageText> createState() => _MessageTextState();
}

class _MessageTextState extends State<_MessageText> {
  late List<_MessagePart> _parts;
  late Widget _body;

  @override
  void initState() {
    super.initState();
    _parts = _parseMessage(widget.message);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _body = _buildBody(context);
  }

  @override
  void didUpdateWidget(covariant _MessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.text != widget.message.text ||
        oldWidget.message.role != widget.message.role ||
        oldWidget.message.isStreaming != widget.message.isStreaming) {
      _parts = _parseMessage(widget.message);
      _body = _buildBody(context);
    }
  }

  @override
  Widget build(BuildContext context) => _body;

  Widget _buildBody(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final part in _parts)
        if (part.label == null)
          AssistantRichText(
            markdown: part.text.isEmpty && widget.message.isStreaming
                ? '…'
                : part.text,
          )
        else
          _MessageBlock(key: ValueKey(part.id), part: part),
    ],
  );
}

List<_MessagePart> _parseMessage(ChatMessage message) {
  final text = message.text;
  if (message.role != ChatRole.assistant) {
    return [(text: text, label: null, id: null)];
  }
  final trimmed = text.trim();
  if (message.isStreaming &&
      RegExp(r'^\s*(?:\{\s*"|\[\s*(?:\{|\[|"|-?\d|true|false|null))')
          .hasMatch(trimmed)) {
    return [
      (text: text, label: 'JSON', id: 'message-structured-' + message.id),
    ];
  }
  if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
      (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
    try {
      final value = jsonDecode(trimmed);
      if (value is Map || value is List) {
        return [
          (text: text, label: 'JSON', id: 'message-structured-' + message.id),
        ];
      }
    } on FormatException {
      // Bracketed prose and incomplete JSON remain readable as ordinary text.
    }
  }
  final tick = String.fromCharCode(96);
  final opening = RegExp(
    '^ {0,3}(' + tick + r'{3,}|~{3,})([^\r\n]*)\r?\n',
    multiLine: true,
  );
  final parts = <_MessagePart>[];
  var position = 0;
  var index = 0;
  while (position < text.length) {
    final matches = opening.allMatches(text, position);
    if (matches.isEmpty) break;
    final start = matches.first;
    final marker = start.group(1)!;
    // Mixed marker characters cannot form one fenced block.
    final closing = RegExp(
      '^ {0,3}' +
          RegExp.escape(marker[0]) +
          '{' +
          marker.length.toString() +
          r',}[\t ]*\r?$',
      multiLine: true,
    );
    final ends = closing.allMatches(text, start.end);
    final end = ends.isEmpty ? null : ends.first;
    if (start.start > position) {
      var prose = text.substring(position, start.start).trimRight();
      if (index > 0) prose = prose.trimLeft();
      if (prose.isNotEmpty) {
        parts.add((text: prose, label: null, id: null));
      }
    }
    final language = start.group(2)!.trim();
    if (language == 'chart') {
      final chartEnd = end?.end;
      if (chartEnd == null) {
        parts.add((text: text.substring(start.start), label: null, id: null));
        position = text.length;
        break;
      }
      parts.add((
        text: text.substring(start.start, chartEnd),
        label: null,
        id: null,
      ));
      position = chartEnd;
      continue;
    }
    parts.add((
      text: text.substring(start.end, end?.start ?? text.length),
      label: language.isEmpty ? '代码' : '代码 · ' + language,
      id: 'message-code-' + message.id + '-' + index.toString(),
    ));
    index++;
    position = end?.end ?? text.length;
  }
  if (position < text.length) {
    final prose = index > 0
        ? text.substring(position).trimLeft()
        : text.substring(position);
    if (prose.isNotEmpty) parts.add((text: prose, label: null, id: null));
  }
  return parts.isEmpty ? [(text: text, label: null, id: null)] : parts;
}

class _MessageBlock extends StatefulWidget {
  const _MessageBlock({super.key, required this.part});
  final _MessagePart part;
  @override
  State<_MessageBlock> createState() => _MessageBlockState();
}

class _MessageBlockState extends State<_MessageBlock> {
  bool _expanded = false;
  bool _copying = false;

  void _toggleReasoning() {
    setState(() => _expanded = !_expanded);
    if (!_expanded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      context
          .findAncestorStateOfType<_ConversationFlowState>()
          ?._revealReasoning(context);
    });
  }

  Future<void> _copy() async {
    if (_copying) return;
    setState(() => _copying = true);
    var label = '已复制';
    try {
      await Clipboard.setData(ClipboardData(text: widget.part.text));
    } catch (_) {
      label = '复制失败，请重试。';
    }
    if (!mounted) return;
    setState(() => _copying = false);
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(label)));
  }

  @override
  Widget build(BuildContext context) {
    final part = widget.part;
    final isReasoning = part.id!.startsWith('message-reasoning-');
    if (isReasoning) return _buildReasoning(context, part);
    final isJson = part.id!.startsWith('message-structured-');
    final prefix = isJson ? 'message-structured' : 'message-code';
    final suffix = part.id!.substring(prefix.length + 1);
    final colors = DshPalette.of(context);
    final preview = _messagePreview(part.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                expanded: _expanded,
                child: TextButton.icon(
                  key: ValueKey(prefix + '-toggle-' + suffix),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  style: TextButton.styleFrom(
                    minimumSize: DshDisplayScope.targetSize(context, width: 0),
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    foregroundColor: colors.inkSoft,
                  ),
                  icon: Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 17,
                  ),
                  label: Text(
                    part.label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: DshTokens.of(context).text.label,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: ValueKey(prefix + '-copy-' + suffix),
              tooltip: '复制完整内容',
              constraints: BoxConstraints.tight(
                DshDisplayScope.targetSize(context),
              ),
              onPressed: _copying ? null : _copy,
              icon: const Icon(Icons.copy_rounded, size: 16),
            ),
          ],
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  preview,
                  maxLines: 12,
                  style: TextStyle(
                    color: colors.inkSoft,
                    fontFamily: 'monospace',
                    fontSize: DshTokens.of(context).text.mono,
                    height: 1.45,
                  ),
                ),
                if (isJson || preview.length < part.text.length)
                  TextButton(
                    key: ValueKey(prefix + '-full-' + suffix),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => _MessageContentPage(part: part),
                      ),
                    ),
                    style: TextButton.styleFrom(
                      minimumSize: DshDisplayScope.targetSize(context),
                    ),
                    child: const Text('查看完整内容'),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildReasoning(BuildContext context, _MessagePart part) {
    final id = part.id!;
    final suffix = id.substring('message-reasoning-'.length);
    final colors = DshPalette.of(context);
    final rowHeight = DshDisplayScope.executionRowHeightOf(context);
    final actionWidth = DshDisplayScope.minTargetOf(context);
    final summary = _expanded
        ? ''
        : _messagePreview(part.text, maxLines: 1).trim().replaceAll('**', '');
    Widget action(
      String name,
      String tooltip,
      IconData glyph,
      VoidCallback? tap,
    ) => IconButton(
      key: ValueKey('message-reasoning-$name-$suffix'),
      tooltip: tooltip,
      icon: Icon(glyph, size: 16),
      color: colors.inkSoft,
      style: IconButton.styleFrom(
        fixedSize: Size(actionWidth, rowHeight),
        minimumSize: Size(actionWidth, rowHeight),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
      ),
      onPressed: tap,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                expanded: _expanded,
                child: TextButton(
                  key: ValueKey('message-reasoning-toggle-$suffix'),
                  onPressed: _toggleReasoning,
                  style: TextButton.styleFrom(
                    minimumSize: Size(0, rowHeight),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.standard,
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    foregroundColor: colors.inkSoft,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 17,
                        color: colors.thought,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          part.label!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: DshTokens.of(context).text.meta,
                          ),
                        ),
                      ),
                      if (!_expanded) ...[
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: DshTokens.of(context).text.meta,
                              color: colors.inkFaint,
                            ),
                          ),
                        ),
                      ] else
                        const Spacer(),
                      Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            action(
              'copy',
              '复制思考过程',
              Icons.copy_rounded,
              _copying ? null : _copy,
            ),
          ],
        ),
        if (_expanded)
          _ReasoningViewport(
            key: ValueKey('message-reasoning-content-$suffix'),
            text: part.text,
          ),
      ],
    );
  }
}

class _ReasoningViewport extends StatefulWidget {
  const _ReasoningViewport({super.key, required this.text});

  final String text;

  @override
  State<_ReasoningViewport> createState() => _ReasoningViewportState();
}

class _ReasoningViewportState extends State<_ReasoningViewport> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _lines = <String>[];
  int _completedEnd = 0;

  @override
  void initState() {
    super.initState();
    _indexLines();
  }

  @override
  void didUpdateWidget(covariant _ReasoningViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text == widget.text) return;
    _lines.removeLast();
    if (!widget.text.startsWith(oldWidget.text)) {
      _lines.clear();
      _completedEnd = 0;
    }
    _indexLines();
  }

  void _indexLines() {
    final text = widget.text;
    var start = _completedEnd;
    for (var index = start; index < text.length; index++) {
      final unit = text.codeUnitAt(index);
      if (unit == 10) {
        final end = index > start && text.codeUnitAt(index - 1) == 13
            ? index - 1
            : index;
        _lines.add(text.substring(start, end));
        start = index + 1;
      } else if (index - start >= 1024 && (unit & 0xfc00) != 0xdc00) {
        // Bound layout work even when the model streams one unbroken line.
        _lines.add(text.substring(start, index));
        start = index;
      }
    }
    _completedEnd = start;
    _lines.add(text.substring(start));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = DshPalette.of(context);
    final style = TextStyle(
      color: colors.inkSoft,
      fontSize: DshTokens.of(context).text.meta,
      height: 1.3,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (MediaQuery.sizeOf(context).height * .3).clamp(96, 192),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceRaised.withValues(alpha: .45),
          borderRadius: BorderRadius.circular(DshTokens.of(context).radius.xs),
        ),
        child: Scrollbar(
          controller: _scroll,
          child: ListView.builder(
            controller: _scroll,
            primary: false,
            reverse: true,
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(0, 3, 8, 3),
            itemCount: _lines.length,
            itemBuilder: (context, index) {
              final line = _lines[_lines.length - 1 - index];
              return Text(line.isEmpty ? '\u00a0' : line, style: style);
            },
          ),
        ),
      ),
    );
  }
}

String _messagePreview(String text, {int maxLines = 12}) {
  var end = text.length.clamp(0, 1200);
  var lines = 0;
  for (var i = 0; i < end; i++) {
    if (text.codeUnitAt(i) == 10 && ++lines == maxLines) {
      end = i;
      break;
    }
  }
  if (end > 0 &&
      end < text.length &&
      (text.codeUnitAt(end - 1) & 0xfc00) == 0xd800)
    end--;
  return text.substring(0, end);
}

class _MessageContentPage extends StatelessWidget {
  const _MessageContentPage({required this.part});
  final _MessagePart part;
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(part.label!)),
      body: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: (part.text.length / 1200).ceil(),
        itemBuilder: (context, index) {
          var start = index * 1200;
          var end = ((index + 1) * 1200).clamp(0, part.text.length);
          if (start > 0 && (part.text.codeUnitAt(start - 1) & 0xfc00) == 0xd800)
            start--;
          if (end < part.text.length &&
              (part.text.codeUnitAt(end - 1) & 0xfc00) == 0xd800)
            end--;
          return SelectableText(
            part.text.substring(start, end),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: DshTokens.of(context).text.mono,
              height: 1.5,
            ),
          );
        },
      ),
    );
  }
}

class _StreamingMark extends StatelessWidget {
  const _StreamingMark();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 11,
      height: 11,
      child: CircularProgressIndicator(
        strokeWidth: 1.4,
        color: DshPalette.of(context).ice,
      ),
    );
  }
}
