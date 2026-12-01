import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

import '../model/composer_model.dart';
import '../state/chat_controller.dart';
import 'attachment_picker.dart';

const sharedDraftChannel = MethodChannel('app.dsh.mobile/shared_draft');

class SharedDraftFile {
  const SharedDraftFile(this.id, this.name, this.path, this.size, this.confirmed);
  final String id, name, path;
  final int size;
  final bool confirmed;

  factory SharedDraftFile.fromWire(Object? raw) {
    if (raw case {
      'id': String id,
      'name': String name,
      'path': String path,
      'size': int size,
      'confirmed': bool confirmed,
    } when id.isNotEmpty && name.isNotEmpty && path.startsWith('/') && size >= 0) {
      return SharedDraftFile(id, name, path, size, confirmed);
    }
    throw const FormatException('Invalid shared file');
  }
}

Future<void> importSharedDraft({
  required ChatController controller,
  required bool Function() current,
  required List<SharedDraftFile> rows,
  required Future<Uint8List> Function(SharedDraftFile) read,
  required Future<void> Function(String) confirm,
  bool Function(String)? removed,
}) async {
  for (final file in rows) {
    if (!current()) return;
    final id = 'shared:${file.id}';
    bool consumed() => removed?.call(file.id) == true ||
        controller.queuedSubmissions.any((item) => item.attachments.any((a) => a.id == id));
    if (consumed()) continue;
    if (!controller.attachments.any((item) => item.id == id)) {
      if (controller.attachments.length >= ChatController.maxFiles ||
          file.size > AttachmentPicker.remainingBytes(controller.attachments)) {
        throw const FormatException('草稿附件已满，请移除附件后重试。');
      }
      final bytes = await read(file);
      if (!current()) return;
      if (consumed()) continue;
      if (bytes.length != file.size) throw const FormatException('分享文件读取不完整。');
      controller.addAttachments([PromptAttachment(id: id, name: file.name, bytes: bytes)]);
    }
    if (current() && !file.confirmed && controller.attachments.any((item) => item.id == id)) {
      await confirm(file.id);
    }
  }
}

Future<Uint8List> readSharedDraftFile(SharedDraftFile file) => XFile(file.path).readAsBytes();
