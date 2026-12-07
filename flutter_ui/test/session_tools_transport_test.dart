import 'package:dsh_native_chat/src/model/session_tools.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/native_session_transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dsh_rpc_connection_test.dart' show LoopbackDshHost, RpcRequest;
import 'dsh_session_projection_test.dart' show snapshot, user;

Map<String, Object?> _args(RpcRequest r) =>
    Map<String, Object?>.from((r.envelope['payload'] as Map)['args'] as Map);

Map<String, Object?> _openArgs(Map<String, Object?> frame) =>
    Map<String, Object?>.from((frame['payload'] as Map)['args'] as Map);

void main() {
  late LoopbackDshHost host;
  late NativeSessionTransport transport;
  late Map<String, Object?> commandResult;

  setUp(() async {
    host = LoopbackDshHost();
    await host.start();
    transport = NativeSessionTransport(
      rpc: DshRpcConnection(webUrl: host.webUrl),
      sessionId: 'parent',
    );
    commandResult = {'kind': 'success', 'text': 'No compactable history yet.'};
    host.onCall = (r) async => switch (r.endpoint) {
      'session/state' => {
        'cursor': 0,
        'active': true,
        'running': false,
        'queue': [],
        'pendingInput': [],
      },
      'session/projections' => {
        'kind': 'sequenced',
        'asOfSeq': 0,
        'values': {'subagentCatalog': []},
      },
      'session/events' => {
        'cursor': 0,
        'records': [user(0, 'history')],
        'hasMore': false,
      },
      'commands/execute' => {'commandId': 'c1', 'result': commandResult},
      'job/kill' => {'outcome': 'already-finished'},
      _ => null,
    };
    host.onFrame = (r) {
      if (r.frame['type'] != 'open') return;
      switch (r.frame['endpoint']) {
        case 'session/follow':
          host.item(r, snapshot(0, [user(0, 'initial')]));
        case 'job/list':
          host.item(r, {
            'type': 'rows',
            'jobs': [
              {
                'id': 'j1',
                'kind': 'bash',
                'label': 'npm run dev',
                'status': 'running',
                'startedAt': 1700000000000,
                'output': {'total': 120, 'earliest': 0},
              },
              {'label': 'no id, dropped'},
            ],
          });
        case 'job/follow':
          host.item(r, {
            'type': 'opened',
            'job': {'id': 'j1', 'status': 'running'},
            'from': 40,
          });
          host.item(r, {
            'type': 'output',
            'chunks': [
              {'at': 40, 'text': 'ready '},
              {'at': 46, 'text': 'on :3000\n'},
            ],
            'next': 55,
          });
          host.item(r, {
            'type': 'status',
            'job': {'id': 'j1', 'status': 'completed'},
          });
          host.end(r);
      }
    };
  });

  tearDown(() async {
    await transport.close();
    await host.close();
  });

  test('/compact runs as a command on this session', () async {
    commandResult = {
      'kind': 'success',
      'text': 'Compacted 4 history items (~1200 tokens).',
    };
    final result = await transport.compactContext();
    final call = host.requests.singleWhere(
      (r) => r.endpoint == 'commands/execute',
    );
    expect(_args(call), {
      'agentId': 'parent',
      'line': '/compact',
      'submittedAttachments': <Object?>[],
    });
    expect(result.ok, isTrue);
    expect(result.message, '已压缩 4 条历史，约 1200 tokens。');

    commandResult = {
      'kind': 'error',
      'text':
          'Compaction is unavailable because this process has an active '
          'compaction, or the agent is not idle.',
    };
    final busy = await transport.compactContext();
    expect(busy.ok, isFalse);
  });

  test('the job roster is watched for this session', () async {
    final jobs = await transport.watchJobs().first.timeout(
      const Duration(seconds: 4),
    );
    final open = host.frames.firstWhere(
      (f) => f.frame['type'] == 'open' && f.frame['endpoint'] == 'job/list',
    );
    expect(_openArgs(open.frame), {
      'request': {'sessionId': 'parent'},
    });
    expect(jobs, hasLength(1));
    expect(jobs.single.label, 'npm run dev');
    expect(jobs.single.status, BackgroundJobStatus.running);
  });

  test('a job\'s output is read from the given offset to the end', () async {
    final text = await transport
        .followJobOutput('j1', from: 40)
        .toList()
        .timeout(const Duration(seconds: 4));
    final open = host.frames.firstWhere(
      (f) => f.frame['type'] == 'open' && f.frame['endpoint'] == 'job/follow',
    );
    expect(_openArgs(open.frame), {
      'request': {'sessionId': 'parent', 'jobId': 'j1', 'from': 40},
    });
    // Only output frames carry text; opened and status frames do not.
    expect(text, ['ready on :3000\n']);
  });

  test('stopping a job asks the engine and reads its answer', () async {
    expect(await transport.stopJob('j1'), JobStopOutcome.alreadyFinished);
    final call = host.requests.singleWhere((r) => r.endpoint == 'job/kill');
    expect(_args(call), {
      'request': {'sessionId': 'parent', 'jobId': 'j1'},
    });
  });
}
