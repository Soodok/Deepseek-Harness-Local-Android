import 'dart:async';
import 'dart:typed_data';

enum ComposerPermission {
  readOnly('read-only', '只读', '读取项目；写入与受限操作需要确认'),
  workspaceWrite('workspace-write', '工作区写入', '允许修改当前工作区，范围外操作需要确认'),
  fullAccess('danger-full-access', '完全访问', '允许访问工作区之外的文件和执行命令');

  const ComposerPermission(this.wireValue, this.label, this.description);
  final String wireValue;
  final String label;
  final String description;
}

enum OfficialModelSource {
  account('deepseek-account', 'DeepSeek 账号'),
  apiKey('deepseek-official', 'DeepSeek API Key');

  const OfficialModelSource(this.id, this.label);
  final String id, label;

  static OfficialModelSource? fromId(String id) =>
      values.where((source) => source.id == id).firstOrNull;
}

class ComposerModel {
  const ComposerModel(
    this.id,
    this.label,
    this.description, {
    this.efforts = const [],
    this.group,
    this.providerId,
    this.defaultEffort,
  });
  final String id;
  final String label;
  final String description;
  final List<ComposerModelEffort> efforts;

  /// The provider group the engine lists this model under, when it groups
  /// its catalog.
  final String? group;
  final String? providerId;

  /// The effort the engine uses when none is chosen.
  final String? defaultEffort;
}

class ComposerModelEffort {
  const ComposerModelEffort(this.id, this.label);
  final String id;
  final String label;
}

class PromptAttachment {
  PromptAttachment({
    required this.id,
    required this.name,
    required Uint8List bytes,
  }) : bytes = Uint8List.fromList(bytes).asUnmodifiableView();
  final String id;
  final String name;
  final Uint8List bytes;
}

class PromptSubmission {
  PromptSubmission({
    required this.text,
    required this.modelId,
    required this.permission,
    this.reasoningEffort,
    this.applyModel = true,
    this.applyPermission = true,
    this.modelRevision = 0,
    this.permissionRevision = 0,
    this.steer = false,
    this.requestId,
    List<PromptAttachment> attachments = const [],
  }) : attachments = List.unmodifiable(attachments);
  final String text;
  final String? modelId;
  final String? reasoningEffort;
  final ComposerPermission permission;

  /// False means inherit the Host value, even when a display value was captured.
  final bool applyModel;
  final bool applyPermission;
  final int modelRevision;
  final int permissionRevision;
  final List<PromptAttachment> attachments;

  /// Delivered into the running turn (DSH `mode: 'steer'`) instead of
  /// waiting for the next one.
  final bool steer;

  /// Stable delivery identity for one logical send. Changing the mode of a
  /// retry must not make a second inbox item on the Host.
  final String? requestId;

  static int _lastTicket = 0;
  static String nextRequestId() {
    final now = DateTime.now().microsecondsSinceEpoch;
    _lastTicket = now > _lastTicket ? now : _lastTicket + 1;
    return 'native-q-$_lastTicket';
  }

  /// The same message, delivered as an interjection.
  PromptSubmission asSteer() => _delivery(requestId, true);
  PromptSubmission withRequestId(String id) => _delivery(id, steer);

  PromptSubmission _delivery(String? id, bool steering) => PromptSubmission(
    text: text,
    modelId: modelId,
    permission: permission,
    reasoningEffort: reasoningEffort,
    applyModel: applyModel,
    applyPermission: applyPermission,
    modelRevision: modelRevision,
    permissionRevision: permissionRevision,
    steer: steering,
    requestId: id,
    attachments: attachments,
  );

  String get displayText => [
    if (text.isNotEmpty) text,
    for (final file in attachments) '附件：' + file.name,
  ].join(String.fromCharCode(10));
}

/// Session values are independent of catalog defaults and explicit draft overrides.
class ComposerConfiguration {
  const ComposerConfiguration({
    this.modelId,
    this.modelLabel,
    this.reasoningEffort,
    this.permissionPreset,
  });

  final String? modelId;
  final String? modelLabel;
  final String? reasoningEffort;
  final String? permissionPreset;
  ComposerPermission? get permission => ComposerPermission.values
      .where((mode) => mode.wireValue == permissionPreset)
      .firstOrNull;
}

/// Optional read capability for transports whose configuration is owned by a Host.
abstract interface class SessionComposerTransport {
  ComposerConfiguration get composerConfiguration;
  Stream<ComposerConfiguration> get composerConfigurationChanges;
}

abstract interface class ModelCatalogTransport {
  Future<void> loadModelCatalog();
}

/// Explicit restrictions advertised by transports with partial composer support.
abstract interface class ComposerCapabilities {
  bool get supportsAttachments;
  bool get permissionCatalogReady;
  List<ComposerPermission> get permissions;
}

/// A refused or unconfirmed immediate permission write.
///
/// [code] names the reason so a surface can say what actually happened instead
/// of claiming the choice was saved: the Host never advertised the preset,
/// refused the command, answered without the same value, was still busy with a
/// previous write, or the connection changed underneath the write.
class SessionPermissionException implements Exception {
  const SessionPermissionException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'SessionPermissionException(' + code + '): ' + message;
}

/// Optional transport capability: write the permission of the bound session
/// right away, without creating a prompt or a turn.
///
/// The composer keeps owning its own draft selection; only surfaces that must
/// persist a choice immediately (the permission settings page) use this. An
/// implementation has to stay inside the session it is bound to, refuse
/// presets the Host does not advertise, and resolve only after the Host reads
/// back the same preset — a receipt alone is not proof.
abstract interface class SessionPermissionTransport {
  Future<void> applySessionPermission(ComposerPermission mode);

  /// Re-reads the Host's current values. A surface that just reopened must not
  /// present its previous copy as if it had been confirmed again.
  Future<void> refreshSessionPermission();
}

/// Marks a transport whose Host accepts DSH's `steer` delivery: a message sent
/// while a turn runs joins that turn at its next step.
abstract interface class SteeringTransport {}

/// Optional transport capability. A transport must implement this before the
/// composer enables model selection, tool policy or binary attachments.
abstract interface class ComposerTransport {
  List<ComposerModel> get models;
  Future<void> sendSubmission(PromptSubmission submission);
}
