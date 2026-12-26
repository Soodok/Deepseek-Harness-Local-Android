import 'dart:async';

import 'package:flutter/foundation.dart';

import '../model/chat_model.dart';
import '../model/composer_model.dart';
import '../transport/dsh_transport.dart';
import 'chat_reducer.dart';
import 'chat_state.dart';
import 'session_prompt_queue.dart';

class ChatController extends ChangeNotifier {
  ChatController(this.transport, {SessionPromptQueue? queue})
    : _queue = queue ?? SessionPromptQueue() {
    _queue.addListener(_syncQueue);
    _syncQueue();
    if (transport is SessionComposerTransport) {
      _permission = ComposerPermission.readOnly;
      _restoreComposerConfiguration(
        (transport as SessionComposerTransport).composerConfiguration,
        notify: false,
      );
    } else if (models.isNotEmpty) {
      _modelId = models.first.id;
    }
  }

  final DshTransport transport;
  ChatState _state = ChatState.empty();
  StreamSubscription<ChatEvent>? _eventsSubscription;
  StreamSubscription<ComposerConfiguration>? _configurationSubscription;
  bool _modelChanged = false;
  bool _permissionChanged = false;
  String? _configurationError;
  bool _started = false;
  bool _disposed = false;
  bool _resyncInFlight = false;
  bool _permissionWriteInFlight = false;
  String? _permissionWriteError;
  String? _pendingAction;
  bool _stopInFlight = false;
  bool actionBusy(String requestId) =>
      _pendingAction == requestId || _stopInFlight;

  ChatState get state => _state;
  bool get loadingAttachmentMarker => _queue.loadingMarker;
  bool get needsAttachmentReselection => _queue.needsReselection;
  bool get attachmentMarkerSaveFailed => _queue.markerSaveFailed;
  void acknowledgeAttachmentSelection() => _queue.acknowledgeReselection();
  final SessionPromptQueue _queue;
  List<PromptSubmission> get queuedSubmissions => _queue.items;
  String? get queueNotice => _queue.notice;
  bool get queueRestoreFailed => _queue.restorationFailed;
  int get unreadablePrompts => _queue.unreadable;
  bool get hasReceipt => _queue.hasReceipt;
  bool get invalidReceipt => _queue.invalidReceipt;
  Future<void> retryQueueRestore() => _queue.retryRestore();
  Future<void> forgetReceipt() => _queue.forgetReceipt();
  Future<void> get queueReady => _queue.ready;
  bool canRemoveQueued(PromptSubmission item) =>
      !_disposed && _queue.canRemove(item);
  void removeQueued(PromptSubmission item) {
    if (!_disposed) _queue.remove(item);
  }

  String? _modelId;
  String? _reasoningEffort;
  ComposerPermission _permission = ComposerPermission.workspaceWrite;
  List<ComposerModel> get models => transport is ComposerTransport
      ? List.unmodifiable((transport as ComposerTransport).models)
      : const [];

  Future<void>? loadModelCatalog() {
    final current = transport;
    return current is ModelCatalogTransport
        ? (current as ModelCatalogTransport).loadModelCatalog()
        : null;
  }

  bool get supportsComposerOptions => transport is ComposerTransport;
  bool get supportsAttachments =>
      supportsComposerOptions &&
      (transport is! ComposerCapabilities ||
          (transport as ComposerCapabilities).supportsAttachments);
  bool supportsPermission(ComposerPermission mode) {
    if (!supportsComposerOptions || transport is! ComposerCapabilities)
      return supportsComposerOptions;
    final capabilities = transport as ComposerCapabilities;
    return !capabilities.permissionCatalogReady ||
        capabilities.permissions.contains(mode);
  }

  bool get supportsStructuredQuestions =>
      transport is StructuredQuestionTransport;
  String? get selectedModelId => _modelId;
  String? get selectedReasoningEffort => _reasoningEffort;
  String get modelLabel =>
      models.where((m) => m.id == _modelId).firstOrNull?.label ??
      (transport is SessionComposerTransport
          ? (transport as SessionComposerTransport)
                .composerConfiguration
                .modelLabel
          : null) ??
      (supportsComposerOptions ? '当前会话模型' : '模型未接入');
  ComposerPermission get permission => _permission;
  String? get configurationError => _configurationError;
  bool get permissionKnown => _configurationError == null;

  /// The permission the Host currently holds for this session, which is not
  /// the same thing as the draft selection used by the next send.
  ComposerPermission? get sessionPermission =>
      transport is SessionComposerTransport
      ? (transport as SessionComposerTransport).composerConfiguration.permission
      : null;

  /// True while an immediate settings write runs; the page stays disabled so a
  /// second tap cannot queue a second command.
  bool get permissionWriteInFlight => _permissionWriteInFlight;

  /// Why the last immediate write did not take effect, in product language.
  String? get permissionWriteError => _permissionWriteError;

  bool get canApplySessionPermission =>
      transport is SessionPermissionTransport && !_permissionWriteInFlight;

  /// Re-reads the Host value. A reopened page shows the Host's answer, not the
  /// copy it happened to keep; an unreadable Host keeps the previous value and
  /// the row then says the value is unknown.
  Future<void> refreshSessionConfiguration() async {
    if (_disposed || transport is! SessionPermissionTransport) return;
    final peer = transport as SessionPermissionTransport;
    try {
      await peer.refreshSessionPermission();
    } on Object {
      // A failed read is not a permission change; the row already reports an
      // unknown value instead of guessing.
    }
  }

  /// Drops a message from an earlier attempt. Opening the page again shows the
  /// Host value, not a failure the reader already dealt with.
  void clearPermissionWriteError() {
    if (_permissionWriteError == null) return;
    _permissionWriteError = null;
    if (!_disposed) notifyListeners();
  }

  /// Persists the choice for the session itself (settings page), leaving the
  /// composer's next-send selection untouched.
  Future<bool> applySessionPermission(ComposerPermission mode) async {
    if (_disposed) return false;
    if (transport is! SessionPermissionTransport) {
      _permissionWriteError = '当前引擎不支持立即修改会话权限，请使用 Web 版。';
      if (!_disposed) notifyListeners();
      return false;
    }
    final peer = transport as SessionPermissionTransport;
    if (_permissionWriteInFlight) return false;
    if (!supportsPermission(mode)) {
      _permissionWriteError = '当前引擎未提供此权限模式，请使用 Web 版查看。';
      if (!_disposed) notifyListeners();
      return false;
    }
    _permissionWriteInFlight = true;
    _permissionWriteError = null;
    notifyListeners();
    var applied = false;
    try {
      await peer.applySessionPermission(mode);
      applied = true;
      // Host and draft now agree, so the next send inherits instead of
      // repeating the same preset; a differing draft still applies on send.
      if (_permission == mode) _permissionChanged = false;
      if (peer is SessionComposerTransport && !_disposed) {
        _restoreComposerConfiguration(
          (peer as SessionComposerTransport).composerConfiguration,
        );
      }
    } on SessionPermissionException catch (error) {
      _permissionWriteError = error.code == 'permission/unconfirmed'
          ? '权限未生效：宿主回读的仍是其它模式。'
          : error.message;
    } on Object catch (error) {
      _permissionWriteError = '权限未生效：' + error.toString();
    } finally {
      _permissionWriteInFlight = false;
      if (!_disposed) notifyListeners();
    }
    return applied;
  }

  String get permissionLabel {
    if (permissionKnown) return _permission.label;
    return switch (_state.status) {
      ChatStatus.connecting || ChatStatus.reconnecting => '读取中',
      ChatStatus.error => '暂不可用',
      _ => '未知 · 请确认',
    };
  }

  int _modelRevision = 0;
  int _permissionRevision = 0;
  // Pending submissions may outlive this controller and its draft selections.
  static int _nextSelectionRevision = 0;
  List<PromptAttachment> get attachments => _queue.files;
  static const maxFiles = 5;
  static const maxAttachmentBytes = 20 * 1024 * 1024;
  void selectModel(String id, {String? reasoningEffort}) {
    final model = models.where((m) => m.id == id).firstOrNull;
    if (model == null) throw ArgumentError.value(id, 'model');
    if (reasoningEffort != null &&
        !model.efforts.any((effort) => effort.id == reasoningEffort)) {
      throw ArgumentError.value(reasoningEffort, 'reasoningEffort');
    }
    if (_modelId == id && reasoningEffort == null) {
      reasoningEffort = model.efforts
          .where((effort) => effort.id == _reasoningEffort)
          .firstOrNull
          ?.id;
    }
    _modelId = id;
    _reasoningEffort = reasoningEffort;
    _modelChanged = true;
    _modelRevision = ++_nextSelectionRevision;
    if (!_disposed) notifyListeners();
  }

  void selectPermission(ComposerPermission mode) {
    if (!supportsPermission(mode))
      throw const TransportException('当前引擎未提供此权限模式，请使用 Web 版查看');
    _permission = mode;
    _permissionChanged = true;
    _permissionRevision = ++_nextSelectionRevision;
    if (transport is SessionComposerTransport) {
      _restoreComposerConfiguration(
        (transport as SessionComposerTransport).composerConfiguration,
      );
    } else if (!_disposed) {
      notifyListeners();
    }
  }

  void addAttachments(List<PromptAttachment> files) {
    if (_disposed) return;
    if (!supportsAttachments) throw const TransportException('当前引擎尚未接入附件');
    final next = [...attachments, ...files];
    if (next.length > maxFiles ||
        next.fold<int>(0, (sum, f) => sum + f.bytes.length) >
            maxAttachmentBytes) {
      throw const TransportException('最多选择5个文件，总大小不超过20MB');
    }
    if (next.map((f) => f.id).toSet().length != next.length)
      throw ArgumentError('附件标识重复');
    _queue.replaceFiles(next);
  }

  void removeAttachment(String id) {
    if (!_disposed) _queue.replaceFiles(attachments.where((f) => f.id != id));
  }

  static bool _hasSession(ChatStatus status) => switch (status) {
    ChatStatus.ready ||
    ChatStatus.streaming ||
    ChatStatus.waitingAction => true,
    ChatStatus.connecting ||
    ChatStatus.reconnecting ||
    ChatStatus.error => false,
  };

  bool get canSend =>
      !_queue.restorationFailed &&
      !_queue.loadingMarker && !_queue.needsReselection && !_queue.submitting &&
      permissionKnown &&
      !_permissionWriteInFlight &&
      _hasSession(_state.status);

  bool get isBusy =>
      _state.status == ChatStatus.streaming ||
      _state.status == ChatStatus.waitingAction;

  /// A stop request is only offered while a turn actually runs, and it cannot
  /// be sent twice: the second click would cancel a turn that already ended.
  bool get canStop => isBusy && !_stopInFlight;

  /// True from the click until the transport answered; the button stays
  /// disabled so a double tap cannot send two cancels.
  bool get stopInFlight => _stopInFlight;

  String? get queuedDispatchError {
    final queued = _queue.first;
    if (queued == null || transport is! SessionComposerTransport) return null;
    if (!queued.applyPermission &&
        (transport as SessionComposerTransport)
                .composerConfiguration
                .permission ==
            null) {
      return '队首消息继承的会话权限未知。请先在 Web 确认权限，或发送当前明确选择权限的新消息。';
    }
    if (queued.applyPermission && !supportsPermission(queued.permission))
      return '队首消息选择的权限暂不可用，请重试连接或打开 Web。';
    return null;
  }

  /// Whether a message can join the running turn now (DSH steering).
  bool get canSteer =>
      !_queue.restorationFailed && isBusy && transport is SteeringTransport;

  bool get canDispatchQueued =>
      !_queue.restorationFailed &&
      !_queue.submitting && !_queue.loadingMarker && !_queue.sending &&
      _queue.first != null &&
      queuedDispatchError == null &&
      _state.status == ChatStatus.ready;

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    if (transport is SessionComposerTransport) {
      final session = transport as SessionComposerTransport;
      _configurationSubscription = session.composerConfigurationChanges.listen(
        _restoreComposerConfiguration,
      );
      _restoreComposerConfiguration(session.composerConfiguration);
    }
    _eventsSubscription = transport.events.listen(
      _onEvent,
      onError: (Object error, StackTrace stack) => _setError(error.toString()),
    );
    _setState(_state.copyWith(status: ChatStatus.connecting, clearError: true));
    try {
      await transport.connect();
    } on Object catch (error) {
      _setError(error.toString());
    }
  }

  // A file provider can issue a fresh handle for exactly the same bytes.
  bool _sameFiles(List<PromptAttachment> before, List<PromptAttachment> after) {
    if (before.length != after.length) return false;
    for (var i = 0; i < before.length; i++) {
      if (before[i].name != after[i].name ||
          !listEquals(before[i].bytes, after[i].bytes)) return false;
    }
    return true;
  }

  /// Sends [text]. While a turn runs it waits for the next turn, unless
  /// [steer] asks to join the running one and the Host supports that.
  Future<bool> sendPrompt(String text, {bool steer = false}) async {
    if (!canSend || _disposed) return false;
    final steering = steer && canSteer;
    final pending = _queue.unconfirmedDraft;
    // A replacement controller starts with revision zero. It has not made
    // a new choice, even if the old screen explicitly selected one.
    final retry =
        pending != null &&
        pending.text == text.trim() &&
        (_modelRevision == 0 || pending.modelRevision == _modelRevision) &&
        (_permissionRevision == 0 ||
            pending.permissionRevision == _permissionRevision) &&
        _sameFiles(pending.attachments, attachments);
    // Keep today's selection and delivery mode. Never reapply a permission
    // captured by a controller that is no longer on screen.
    var submission = PromptSubmission(
      text: text.trim(),
      requestId: retry ? pending.requestId : PromptSubmission.nextRequestId(),
      modelId: _modelId,
      reasoningEffort: _reasoningEffort,
      permission: _permission,
      applyModel: transport is! SessionComposerTransport || _modelChanged,
      applyPermission:
          transport is! SessionComposerTransport || _permissionChanged,
      modelRevision: _modelRevision,
      permissionRevision: _permissionRevision,
      steer: steering,
      attachments: attachments,
    );
    if (submission.text.isEmpty && submission.attachments.isEmpty) return false;
    // A different send ends the old retry. A later identical sentence may be
    // a new instruction and must receive a new host request id.
    final attempt = _queue.startAttempt(retry: retry);
    final queued =
        !retry &&
        !submission.steer &&
        (_queue.sending ||
            _state.status == ChatStatus.streaming ||
            _state.status == ChatStatus.waitingAction);
    final durable = _queue.tracksDelivery;
    if (durable) _queue.setSubmitting(true);
    var prepared = false;
    var replay = retry;
    try {
      if (durable) {
        final requested = submission.requestId!;
        final id = await _queue.prepare(
          submission,
          // After a process restart there is no in-memory draft to compare.
          // Native checks the text and ordered file contents before reusing an id.
          retry: pending == null || retry,
          queueOnly: queued,
        );
        if (id != requested) {
          replay = true;
          submission = submission.withRequestId(id);
        }
        prepared = true;
      }
      if (queued) {
        if (!await _queue.enqueue(submission)) {
          _setState(_state.copyWith(error: '待发消息保存失败，原草稿已保留。'));
          return false;
        }
      } else {
        // A host switch while preparing the receipt must not dispatch into a
        // stale transport. Keep the draft and receipt for a manual retry.
        if (_disposed) return false;
        await _dispatch(submission);
        _queue.recordAttempt(attempt);
        _clearPromptNotice();
      }
      if (durable) await _queue.complete(submission.requestId);
      if (submission.attachments.isNotEmpty) {
        _queue.replaceFiles(attachments.where(
          (file) => !submission.attachments.contains(file),
        ));
      }
      if (!_disposed) notifyListeners();
      return true;
    } on PromptOutcomeUnknown {
      _queue.recordAttempt(attempt, unconfirmed: submission);
      _setState(_state.copyWith(error: PromptOutcomeUnknown.notice));
      return false;
    } on Object catch (error) {
      if (durable && !prepared) {
        _setState(_state.copyWith(error: '无法保存发送编号，消息未发出，原草稿已保留。'));
        return false;
      }
      // A failed retry says nothing about the first attempt's delivery.
      if (durable && !queued && !replay && !_disposed) {
        await _queue.complete(submission.requestId);
      }
      _setError(error.toString());
      return false;
    } finally {
      if (durable) _queue.setSubmitting(false);
    }
  }

  Future<void> _dispatch(PromptSubmission submission) async {
    if (transport is ComposerTransport) {
      await (transport as ComposerTransport).sendSubmission(submission);
      if (transport is SessionComposerTransport && !_disposed) {
        if (submission.applyModel &&
            _modelRevision == submission.modelRevision) {
          _modelChanged = false;
        }
        if (submission.applyPermission &&
            _permissionRevision == submission.permissionRevision) {
          _permissionChanged = false;
        }
        _restoreComposerConfiguration(
          (transport as SessionComposerTransport).composerConfiguration,
        );
      }
    } else {
      if (submission.attachments.isNotEmpty ||
          submission.modelId != null ||
          submission.permission != ComposerPermission.workspaceWrite) {
        throw const TransportException('当前引擎不支持模型、附件和权限参数');
      }
      await transport.sendPrompt(submission.text);
    }
  }

  void _syncQueue() => _setState(
    _state.copyWith(
      queuedPrompts: _queue.items.map((s) => s.displayText).toList(),
    ),
  );
  Future<void> queuePrompt(String text) async {
    if (text.trim().isEmpty || _disposed) return;
    _queue.startAttempt();
    final saved = await _queue.enqueue(
      PromptSubmission(
        text: text.trim(),
        requestId: PromptSubmission.nextRequestId(),
        modelId: _modelId,
        reasoningEffort: _reasoningEffort,
        permission: _permission,
        applyModel: transport is! SessionComposerTransport || _modelChanged,
        applyPermission:
            transport is! SessionComposerTransport || _permissionChanged,
        modelRevision: _modelRevision,
        permissionRevision: _permissionRevision,
      ),
    );
    if (!saved) _setState(_state.copyWith(error: '待发消息保存失败。'));
  }

  Future<void> sendNextQueued() async {
    if (!canDispatchQueued || _disposed) return;
    final submission = _queue.begin();
    if (submission == null) return;
    _queue.startAttempt();
    try {
      await _dispatch(_queue.dispatchAttempt(submission));
      await _queue.finish(submission);
      _clearPromptNotice();
    } on PromptOutcomeUnknown {
      await _queue.finish(
        submission,
        error: PromptOutcomeUnknown.notice,
        retainSteerAttempt: true,
      );
    } on Object catch (error) {
      await _queue.finish(submission, error: error.toString());
    }
  }

  /// Moves the first queued message into the running turn.
  Future<void> steerNextQueued() async {
    if (!canSteer || _disposed) return;
    final submission = _queue.begin();
    if (submission == null) return;
    _queue.startAttempt();
    final attempt = _queue.steerAttempt(submission);
    try {
      await _dispatch(attempt);
      await _queue.finish(submission);
      _clearPromptNotice();
    } on PromptOutcomeUnknown {
      await _queue.finish(
        submission,
        error: PromptOutcomeUnknown.notice,
        retainSteerAttempt: true,
      );
    } on Object catch (error) {
      await _queue.finish(submission, error: error.toString());
    }
  }

  void _clearPromptNotice() {
    if (_state.error == PromptOutcomeUnknown.notice) {
      _setState(_state.copyWith(clearError: true));
    }
  }

  Future<void> stop() async {
    if (_disposed || _stopInFlight) return;
    _stopInFlight = true;
    notifyListeners();
    try {
      await transport.stop();
    } on Object catch (error) {
      // A refused cancel does not prove the turn ended. Keep the running state
      // (so the same slot can retry) and surface the reason, instead of
      // pretending the turn finished or that the connection dropped.
      if (!_disposed) _setState(_state.copyWith(error: error.toString()));
    } finally {
      _stopInFlight = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> approve(String requestId) async {
    if (_state.approval?.requestId != requestId) return;
    await _submitAction(requestId, () => transport.approve(requestId));
  }

  bool get canRejectApproval => transport is ApprovalRejectionTransport;

  Future<void> rejectApproval(String requestId) async {
    final peer = transport;
    if (_state.approval?.requestId != requestId ||
        peer is! ApprovalRejectionTransport)
      return;
    await _submitAction(
      requestId,
      () => (peer as ApprovalRejectionTransport).rejectApproval(requestId),
    );
  }

  Future<void> answer(String requestId, String answer) async {
    final value = answer.trim();
    if (value.isEmpty || _state.question?.requestId != requestId) return;
    await _submitAction(requestId, () => transport.answer(requestId, value));
  }

  Future<void> answerQuestion(String requestId, QuestionAnswer answer) async {
    if (_state.question?.requestId != requestId ||
        (transport is! StructuredQuestionTransport &&
            answer.selected.isEmpty &&
            answer.custom.trim().isEmpty))
      return;
    await _submitAction(
      requestId,
      () => transport is StructuredQuestionTransport
          ? (transport as StructuredQuestionTransport).answerQuestion(
              requestId,
              answer,
            )
          : transport.answer(requestId, answer.plainText),
    );
  }

  Future<void> _submitAction(
    String requestId,
    Future<void> Function() action,
  ) async {
    if (_disposed || _pendingAction != null || _stopInFlight) return;
    final generation = _state.generation;
    _pendingAction = requestId;
    notifyListeners();
    try {
      await action();
    } on Object catch (error) {
      if (!_disposed &&
          generation == _state.generation &&
          _pendingAction == requestId) {
        _pendingAction = null;
        _setError(error.toString());
      }
    }
  }

  Future<void> reconnect() async {
    if (_disposed || _resyncInFlight) return;
    _setState(
      _state.copyWith(status: ChatStatus.reconnecting, clearError: true),
    );
    try {
      await transport.reconnect();
    } on Object catch (error) {
      _setError(error.toString());
    }
  }

  void _restoreComposerConfiguration(
    ComposerConfiguration configuration, {
    bool notify = true,
  }) {
    if (_disposed) return;
    if (!_modelChanged) {
      _modelId = configuration.modelId;
      _reasoningEffort = configuration.reasoningEffort;
    }
    final previousError = _configurationError;
    if (!_permissionChanged) {
      _permission = configuration.permission ?? ComposerPermission.readOnly;
    }
    _configurationError =
        !_permissionChanged && configuration.permission == null
        ? '当前会话工具权限为 ' +
              (configuration.permissionPreset ?? '未知') +
              '，原生端无法回显；请显式选择权限或使用 Web 版。'
        : null;
    final next = previousError != null && _state.error == previousError
        ? _state.copyWith(clearError: true)
        : _state;
    _state = _withConfigurationError(next);
    if (notify) notifyListeners();
  }

  ChatState _withConfigurationError(ChatState state) {
    final error = _configurationError;
    if (error == null) return state;
    if (!_hasSession(state.status)) {
      return state.error == error ? state.copyWith(clearError: true) : state;
    }
    return state.error == null ? state.copyWith(error: error) : state;
  }

  void _onEvent(ChatEvent event) {
    final next = ChatReducer.apply(_state, event);
    if (identical(next, _state)) return;
    _setState(next);
    if (next.needsResync) unawaited(_resync());
  }

  Future<void> _resync() async {
    if (_resyncInFlight || _disposed) return;
    _resyncInFlight = true;
    try {
      await transport.reconnect();
    } on Object catch (error) {
      _setError(error.toString());
    } finally {
      _resyncInFlight = false;
    }
  }

  void _setError(String message) {
    _setState(_state.copyWith(status: ChatStatus.error, error: message));
  }

  void _setState(ChatState next) {
    if (_disposed) return;
    if (next.generation != _state.generation ||
        (_pendingAction != next.approval?.requestId &&
            _pendingAction != next.question?.requestId))
      _pendingAction = null;
    _state = _withConfigurationError(next);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _queue.removeListener(_syncQueue);
    unawaited(_eventsSubscription?.cancel());
    unawaited(_configurationSubscription?.cancel());
    unawaited(transport.close());
    super.dispose();
  }
}
