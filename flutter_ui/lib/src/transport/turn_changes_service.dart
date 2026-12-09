import '../model/workspace_changes.dart';
import 'dsh_rpc_connection.dart';
import 'native_action_transport.dart';

/// What can be shown for one announced turn change.
class TurnChangesView {
  const TurnChangesView({this.live, this.recorded = const []});

  /// The Host's own summary, with comparisons available per file. Null once
  /// the Host no longer serves it: it keeps summaries only while the session
  /// stays loaded, so an engine restart drops them.
  final WorkspaceChangeSummary? live;

  /// The same turn's files as the rewind snapshot recorded them, which
  /// survives a restart but has no line comparison.
  final List<RecordedFile> recorded;

  bool get expired => live == null;

  /// How many files changed, as far as anything still says.
  int get fileCount => live?.total ?? recorded.length;
}

abstract class TurnChangesSource {
  Future<TurnChangesView> load(WorkspaceChangesRef ref);

  /// One listed file's comparison; null once the Host no longer serves it.
  Future<FileComparison?> compare(WorkspaceChangesRef ref, int index);
}

/// Reads the Host's workspace-changes routes for one session, falling back
/// to the rewind snapshot's file list when the summary is gone.
class NativeTurnChanges implements TurnChangesSource {
  NativeTurnChanges({required this.rpc, required this.sessionId});

  final DshRpcConnection rpc;
  final String sessionId;
  final _views = <int, Future<TurnChangesView>>{};

  static const _invalid = DshRpcException(
    'connection/protocol',
    'Invalid change summary',
  );

  @override
  Future<TurnChangesView> load(WorkspaceChangesRef ref) {
    final cached = _views[ref.seq];
    if (cached != null) return cached;
    final future = _load(ref);
    _views[ref.seq] = future;
    // A failed read is not remembered: the next look may succeed.
    future.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_views[ref.seq], future)) _views.remove(ref.seq);
      },
    );
    return future;
  }

  Future<TurnChangesView> _load(WorkspaceChangesRef ref) async {
    final raw = await rpc.getJson('changes.summary', {
      'sessionId': sessionId,
      'seq': ref.seq.toString(),
    });
    if (raw != null) {
      final summary = WorkspaceChangeSummary.fromJson(raw);
      if (summary == null) throw _invalid;
      return TurnChangesView(live: summary);
    }
    return TurnChangesView(recorded: await _recorded(ref.turn));
  }

  Future<List<RecordedFile>> _recorded(int turn) async {
    try {
      final rows = await NativeMessageActions(
        rpc,
        sessionId: sessionId,
      ).listTurnChanges();
      for (final row in rows) {
        if (row.turn == turn) return row.paths;
      }
    } on Object {
      // The fallback is a courtesy; without it the card still says files
      // changed and that the details are gone.
    }
    return const [];
  }

  @override
  Future<FileComparison?> compare(WorkspaceChangesRef ref, int index) async {
    final raw = await rpc.getJson('changes.diff', {
      'sessionId': sessionId,
      'seq': ref.seq.toString(),
      'index': index.toString(),
    });
    if (raw == null) return null;
    return FileComparison.fromJson(raw) ?? (throw _invalid);
  }
}
