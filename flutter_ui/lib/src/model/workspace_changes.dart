/// The files one top-level turn changed, as the Host's workspace-changes
/// service announced them with a `workspace/changes` session event.
///
/// The event itself carries only the turn number; the summary and each file's
/// comparison are read from the Host by the event's sequence number, and the
/// Host keeps them only while the session stays loaded.
class WorkspaceChangesRef {
  const WorkspaceChangesRef({required this.seq, required this.turn});

  /// Sequence number of the announcing event: the key the Host serves by.
  final int seq;
  final int turn;

  @override
  bool operator ==(Object other) =>
      other is WorkspaceChangesRef && other.seq == seq && other.turn == turn;

  @override
  int get hashCode => Object.hash(seq, turn);
}

class ChangedFile {
  const ChangedFile({
    required this.path,
    required this.display,
    required this.added,
    required this.deleted,
    this.binary = false,
    this.oversized = false,
  });

  /// Durable path, relative to the working directory when inside it.
  final String path;

  /// Shortened path for reading.
  final String display;
  final int added;
  final int deleted;
  final bool binary;
  final bool oversized;

  static ChangedFile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    final display = raw['display'];
    final added = raw['added'];
    final deleted = raw['deleted'];
    if (path is! String || path.isEmpty) return null;
    if (added is! int || deleted is! int || added < 0 || deleted < 0) {
      return null;
    }
    return ChangedFile(
      path: path,
      display: display is String && display.isNotEmpty ? display : path,
      added: added,
      deleted: deleted,
      binary: raw['binary'] == true,
      oversized: raw['oversized'] == true,
    );
  }
}

class WorkspaceChangeSummary {
  const WorkspaceChangeSummary({
    required this.turn,
    required this.files,
    required this.total,
    required this.added,
    required this.deleted,
  });

  final int turn;

  /// Listed files, in the Host's order. The Host caps the list; [total]
  /// counts every changed file.
  final List<ChangedFile> files;
  final int total;
  final int added;
  final int deleted;

  /// More files changed than the Host listed.
  bool get truncated => total > files.length;

  /// Null when the payload is not a summary: a partial one is never shown.
  static WorkspaceChangeSummary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final turn = raw['turn'];
    final files = raw['files'];
    final total = raw['total'];
    final added = raw['added'];
    final deleted = raw['deleted'];
    if (turn is! int || files is! List) return null;
    if (total is! int || added is! int || deleted is! int) return null;
    final parsed = <ChangedFile>[];
    for (final file in files) {
      final entry = ChangedFile.fromJson(file);
      if (entry == null) return null;
      parsed.add(entry);
    }
    if (total < parsed.length) return null;
    return WorkspaceChangeSummary(
      turn: turn,
      files: List.unmodifiable(parsed),
      total: total,
      added: added,
      deleted: deleted,
    );
  }
}

enum DiffLineKind { context, added, deleted }

class DiffLine {
  const DiffLine(this.kind, this.text, {this.oldNumber, this.newNumber});
  final DiffLineKind kind;
  final String text;
  final int? oldNumber;
  final int? newNumber;
}

class DiffHunk {
  const DiffHunk({
    required this.oldStart,
    required this.oldLines,
    required this.newStart,
    required this.newLines,
    required this.lines,
  });

  final int oldStart;
  final int oldLines;
  final int newStart;
  final int newLines;

  /// Unified-diff body lines, each led by ' ', '+' or '-'.
  final List<String> lines;

  /// The body with line numbers for each side. A line the unified format
  /// marks as "no newline at end of file" ('\') is not content and is dropped.
  List<DiffLine> get numbered {
    var oldLine = oldStart;
    var newLine = newStart;
    final out = <DiffLine>[];
    for (final line in lines) {
      if (line.isEmpty) continue;
      final text = line.substring(1);
      switch (line[0]) {
        case '+':
          out.add(DiffLine(DiffLineKind.added, text, newNumber: newLine++));
        case '-':
          out.add(DiffLine(DiffLineKind.deleted, text, oldNumber: oldLine++));
        case ' ':
          out.add(
            DiffLine(
              DiffLineKind.context,
              text,
              oldNumber: oldLine++,
              newNumber: newLine++,
            ),
          );
      }
    }
    return out;
  }

  static DiffHunk? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final oldStart = raw['oldStart'];
    final oldLines = raw['oldLines'];
    final newStart = raw['newStart'];
    final newLines = raw['newLines'];
    final lines = raw['lines'];
    if (oldStart is! int || oldLines is! int) return null;
    if (newStart is! int || newLines is! int || lines is! List) return null;
    if (lines.any((line) => line is! String)) return null;
    return DiffHunk(
      oldStart: oldStart,
      oldLines: oldLines,
      newStart: newStart,
      newLines: newLines,
      lines: List.unmodifiable(lines.cast<String>()),
    );
  }
}

enum FileComparisonKind { text, binary, oversized }

class FileComparison {
  const FileComparison({
    required this.kind,
    required this.path,
    required this.display,
    this.existedBefore = true,
    this.existsAfter = true,
    this.hunks = const [],
    this.coarse = false,
  });

  final FileComparisonKind kind;
  final String path;
  final String display;

  /// False for a file the turn created.
  final bool existedBefore;

  /// False for a file the turn deleted.
  final bool existsAfter;
  final List<DiffHunk> hunks;

  /// The line comparison ran out of time; the Host fell back to listing the
  /// whole old text as removed and the whole new text as added.
  final bool coarse;

  static FileComparison? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    final display = raw['display'];
    if (path is! String || path.isEmpty) return null;
    final shown = display is String && display.isNotEmpty ? display : path;
    switch (raw['kind']) {
      case 'binary':
        return FileComparison(
          kind: FileComparisonKind.binary,
          path: path,
          display: shown,
        );
      case 'oversized':
        return FileComparison(
          kind: FileComparisonKind.oversized,
          path: path,
          display: shown,
        );
      case 'text':
        final hunks = raw['hunks'];
        if (hunks is! List) return null;
        final parsed = <DiffHunk>[];
        for (final hunk in hunks) {
          final entry = DiffHunk.fromJson(hunk);
          if (entry == null) return null;
          parsed.add(entry);
        }
        return FileComparison(
          kind: FileComparisonKind.text,
          path: path,
          display: shown,
          existedBefore: raw['before'] != false,
          existsAfter: raw['after'] != false,
          hunks: List.unmodifiable(parsed),
          coarse: raw['coarse'] == true,
        );
    }
    return null;
  }
}
