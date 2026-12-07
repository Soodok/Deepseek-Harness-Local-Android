import 'subagent_model.dart';

/// Structured UI output, independent of an engine wire schema.
enum StepState { pending, running, completed, failed, cancelled }

enum AgentState { running, waiting, completed, failed, cancelled }

enum ResourceKind { image, link, file }

class PlanStep {
  const PlanStep({
    required this.id,
    required this.title,
    this.status = StepState.pending,
  });
  final String id;
  final String title;
  final StepState status;
}

class AgentTask {
  const AgentTask({
    required this.id,
    required this.name,
    required this.task,
    this.status = AgentState.running,
    this.detail = '',
    this.address,
  });
  final SubagentAddress? address;
  final String id;
  final String name;
  final String task;
  final AgentState status;
  final String detail;
}

class OutputResource {
  const OutputResource({
    required this.id,
    required this.title,
    required this.uri,
    required this.kind,
    this.description = '',
    this.mediaType = '',
    this.byteSize,
    this.assetPath,
  });
  final String id;
  final String title;
  final String uri;
  final ResourceKind kind;
  final String description;
  final String mediaType;
  final int? byteSize;
  final String? assetPath;
  Uri? get openableUri {
    final value = Uri.tryParse(uri);
    return value != null &&
            (value.scheme == 'http' || value.scheme == 'https') &&
            value.host.isNotEmpty &&
            value.userInfo.isEmpty
        ? value
        : null;
  }
}

class CommandResult {
  const CommandResult({
    required this.command,
    this.cwd = '',
    this.stdout = '',
    this.stderr = '',
    this.exitCode,
  });
  final String command, cwd, stdout, stderr;
  final int? exitCode;

  /// A shell call as DSH records it. Typed `meta` fields win; otherwise the
  /// output is read back from the rendered result [text] the way the DSH
  /// shell package does (`parseExitStatus`): stdout, an optional `[stderr]`
  /// section, then status markers, one per line. No exit marker means a
  /// clean exit, except for a command moved to the background (no exit code
  /// yet) or a killed one, which keeps its signal line and has none. [failed]
  /// marks an infrastructure failure, whose text is not command output.
  factory CommandResult.fromDsh({
    required String command,
    String cwd = '',
    Map<String, Object?>? meta,
    String text = '',
    bool failed = false,
  }) {
    final typedOut = meta?['stdout'];
    final typedErr = meta?['stderr'];
    final typedExit = meta?['exitCode'];
    final metaCwd = meta?['cwd'];
    final where = cwd.isNotEmpty ? cwd : (metaCwd is String ? metaCwd : '');
    if (typedOut is String ||
        typedErr is String ||
        typedExit is int ||
        failed ||
        text.isEmpty) {
      return CommandResult(
        command: command,
        cwd: where,
        stdout: typedOut is String ? typedOut : '',
        stderr: typedErr is String ? typedErr : '',
        exitCode: typedExit is int ? typedExit : null,
      );
    }
    var body = text;
    int? exitCode = 0;
    final exit = RegExp(r'\n\[exit code: (\d+)\]$').firstMatch(body);
    if (RegExp(r'\n\[killed by signal: [^\]\n]+\]$').hasMatch(body)) {
      exitCode = null;
    } else if (exit != null) {
      exitCode = int.parse(exit.group(1)!);
      body = body.substring(0, exit.start);
    } else if (body.contains('[still running after ')) {
      exitCode = null;
    }
    var stdout = body, stderr = '';
    if (body.startsWith('[stderr]\n')) {
      stdout = '';
      stderr = body.substring('[stderr]\n'.length);
    } else {
      final at = body.indexOf('\n[stderr]\n');
      if (at >= 0) {
        stdout = body.substring(0, at);
        stderr = body.substring(at + '\n[stderr]\n'.length);
      }
    }
    if (stdout == '(no output)') stdout = '';
    return CommandResult(
      command: command,
      cwd: where,
      stdout: stdout,
      stderr: stderr,
      exitCode: exitCode,
    );
  }
}

class CodeEdit {
  const CodeEdit({
    required this.path,
    this.before = '',
    this.after = '',
    this.unifiedDiff = '',
    this.language = '',
  });
  final String path, before, after, unifiedDiff, language;
}

class ToolContent {
  ToolContent({
    required this.title,
    this.reasoning = '',
    this.command,
    List<CodeEdit> edits = const [],
    List<PlanStep> steps = const [],
    List<AgentTask> agents = const [],
    List<OutputResource> resources = const [],
  }) : edits = List.unmodifiable(edits),
       steps = List.unmodifiable(steps),
       agents = List.unmodifiable(agents),
       resources = List.unmodifiable(resources);
  final String title;
  final String reasoning;
  final CommandResult? command;
  final List<CodeEdit> edits;
  final List<PlanStep> steps;
  final List<AgentTask> agents;
  final List<OutputResource> resources;
}
