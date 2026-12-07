import 'package:flutter/foundation.dart' show immutable;

/// Where one background job stands, as the engine's job registry reports it.
enum BackgroundJobStatus {
  running,
  stopping,
  completed,
  failed,
  killed,
  unknown,
}

/// One background job a session can see (engine `job/list` row).
@immutable
class BackgroundJob {
  const BackgroundJob({
    required this.id,
    required this.label,
    required this.status,
    this.kind = '',
    this.progress,
    this.detail,
    this.startedAt,
    this.finishedAt,
    this.outputTotal = 0,
    this.outputEarliest = 0,
  });

  final String id;

  /// For a shell job, the command text.
  final String label;
  final BackgroundJobStatus status;
  final String kind;

  /// The job's live progress line, while it runs.
  final String? progress;

  /// Why it ended, once it has.
  final String? detail;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  /// Absolute byte offsets of the retained output.
  final int outputTotal;
  final int outputEarliest;

  bool get active =>
      status == BackgroundJobStatus.running ||
      status == BackgroundJobStatus.stopping;

  /// Null for a row without an id; unknown statuses are kept, not dropped.
  static BackgroundJob? fromWire(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final label = raw['label'];
    final output = raw['output'];
    DateTime? at(Object? value) =>
        value is int ? DateTime.fromMillisecondsSinceEpoch(value) : null;
    int offset(Object? value) => value is int && value >= 0 ? value : 0;
    String? text(Object? value) =>
        value is String && value.trim().isNotEmpty ? value : null;
    return BackgroundJob(
      id: id,
      label: text(label) ?? id,
      kind: raw['kind'] is String ? raw['kind'] as String : '',
      status: switch (raw['status']) {
        'running' => BackgroundJobStatus.running,
        'stopping' => BackgroundJobStatus.stopping,
        'completed' => BackgroundJobStatus.completed,
        'failed' => BackgroundJobStatus.failed,
        'killed' => BackgroundJobStatus.killed,
        _ => BackgroundJobStatus.unknown,
      },
      progress: text(raw['progress']),
      detail: text(raw['detail']),
      startedAt: at(raw['startedAt']),
      finishedAt: at(raw['finishedAt']),
      outputTotal: output is Map ? offset(output['total']) : 0,
      outputEarliest: output is Map ? offset(output['earliest']) : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BackgroundJob &&
      other.id == id &&
      other.label == label &&
      other.status == status &&
      other.kind == kind &&
      other.progress == progress &&
      other.detail == detail &&
      other.startedAt == startedAt &&
      other.finishedAt == finishedAt &&
      other.outputTotal == outputTotal &&
      other.outputEarliest == outputEarliest;

  @override
  int get hashCode => Object.hash(
    id,
    label,
    status,
    kind,
    progress,
    detail,
    startedAt,
    finishedAt,
    outputTotal,
    outputEarliest,
  );
}

/// What a stop request achieved.
enum JobStopOutcome { requested, alreadyFinished }

/// The answer to one `/compact` run.
@immutable
class CompactionResult {
  const CompactionResult({required this.ok, required this.message});

  final bool ok;

  /// Already in the reader's language.
  final String message;
}

/// A session that can compact its history on demand (engine `/compact`).
abstract interface class ContextCompactionTransport {
  Future<CompactionResult> compactContext();
}

/// A session that can list, read and stop its background jobs (engine `job`
/// namespace).
abstract interface class BackgroundJobTransport {
  /// The whole visible set on listen, then again after each change.
  Stream<List<BackgroundJob>> watchJobs();

  /// Output text from the absolute byte offset [from]; ends once the job has
  /// settled and its output is drained.
  Stream<String> followJobOutput(String jobId, {int from = 0});

  Future<JobStopOutcome> stopJob(String jobId);
}

/// Puts the engine's `/compact` answer into the reader's language. Unknown
/// texts pass through unchanged rather than being guessed at.
CompactionResult describeCompaction({
  required bool success,
  required String? text,
}) {
  final raw = text?.trim() ?? '';
  if (success) {
    if (raw == 'No compactable history yet.') {
      return const CompactionResult(ok: true, message: '暂时没有可压缩的历史。');
    }
    final done = RegExp(r'^Compacted (\d+) history items? \(~(\d+) tokens\)\.$')
        .firstMatch(raw);
    if (done != null) {
      return CompactionResult(
        ok: true,
        message: '已压缩 ${done[1]} 条历史，约 ${done[2]} tokens。',
      );
    }
    return CompactionResult(ok: true, message: raw.isEmpty ? '已压缩。' : raw);
  }
  for (final (prefix, message) in _compactionFailures) {
    if (raw.startsWith(prefix)) {
      return CompactionResult(ok: false, message: message);
    }
  }
  return CompactionResult(ok: false, message: raw.isEmpty ? '压缩失败。' : raw);
}

/// The engine's fixed failure texts (dsh-command-compact), by leading words.
const _compactionFailures = [
  ('Compaction is unavailable', 'AI 正在运行或已有压缩在进行，请等它空闲后再试。'),
  ('Compaction cancelled', '压缩已取消。'),
  (
    'The history selected for compaction changed',
    '压缩期间历史发生了变化，未作替换；本次尝试已记入会话日志。',
  ),
  ('Compaction could not produce', '没能生成有用的摘要；本次尝试已记入会话日志。'),
  ('Compaction did not finish cleanly', '压缩没有完整结束，部分历史可能已变化；请先查看会话再重试。'),
  ('Compaction finished, but', '压缩已完成，但会话未能保存。'),
  ('Usage: /compact', '宿主拒绝了这次压缩请求。'),
];
