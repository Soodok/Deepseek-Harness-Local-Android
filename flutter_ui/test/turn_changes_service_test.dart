import 'package:dsh_native_chat/src/model/workspace_changes.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/native_action_transport.dart';
import 'package:dsh_native_chat/src/transport/turn_changes_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dsh_rpc_connection_test.dart' show LoopbackDshHost;

void main() {
  late LoopbackDshHost host;
  late DshRpcConnection rpc;
  late NativeTurnChanges changes;
  const ref = WorkspaceChangesRef(seq: 98, turn: 5);

  setUp(() async {
    host = LoopbackDshHost();
    await host.start();
    rpc = DshRpcConnection(webUrl: host.webUrl);
    changes = NativeTurnChanges(rpc: rpc, sessionId: 'session-1');
  });
  tearDown(() async {
    await rpc.close();
    await host.close();
  });

  Map<String, Object?> summary() => {
    'turn': 5,
    'files': [
      {'path': 'b.txt', 'display': 'b.txt', 'added': 2, 'deleted': 0},
    ],
    'total': 1,
    'added': 2,
    'deleted': 0,
  };

  test('a served summary is read by session and seq, once', () async {
    host.onGet = (uri) => (200, summary());
    final view = await changes.load(ref);
    expect(view.expired, isFalse);
    expect(view.live!.files.single.path, 'b.txt');
    expect(view.fileCount, 1);
    final get = host.gets.single;
    expect(get.uri.path, '/mount/api/changes.summary');
    expect(get.uri.queryParameters, {'sessionId': 'session-1', 'seq': '98'});
    // Rebuilding the transcript asks again; the Host is not asked again.
    await changes.load(ref);
    expect(host.gets, hasLength(1));
  });

  test('a summary the Host dropped falls back to the rewind record', () async {
    host.onGet = (_) => (404, null);
    host.onCall = (call) async {
      expect(call.endpoint, 'turnRewind/list');
      return {
        'ok': true,
        'value': {
          'turns': [
            {
              'turn': 4,
              'files': 1,
              'paths': [
                {'path': 'old.txt', 'status': 'modified'},
              ],
            },
            {
              'turn': 5,
              'files': 1,
              'paths': [
                {'path': 'b.txt', 'status': 'created'},
              ],
            },
          ],
        },
      };
    };
    final view = await changes.load(ref);
    expect(view.expired, isTrue);
    expect(view.recorded, [
      const RecordedFile('b.txt', RecordedFileStatus.created),
    ]);
    expect(view.fileCount, 1);
  });

  test('without either record the view is empty, not an error', () async {
    host.onGet = (_) => (404, null);
    host.failure = {'code': 'gone', 'message': 'gone', 'details': {}};
    final view = await changes.load(ref);
    expect(view.expired, isTrue);
    expect(view.recorded, isEmpty);
  });

  test(
    'a malformed summary is an error and is asked again next time',
    () async {
      host.onGet = (_) => (200, {'turn': 5});
      await expectLater(changes.load(ref), throwsA(isA<DshRpcException>()));
      host.onGet = (_) => (200, summary());
      expect((await changes.load(ref)).live, isNotNull);
      expect(host.gets, hasLength(2));
    },
  );

  test('a comparison is read by its index; a dropped one is null', () async {
    host.onGet = (uri) => uri.path.endsWith('changes.diff')
        ? (
            200,
            {
              'kind': 'text',
              'path': 'b.txt',
              'display': 'b.txt',
              'before': false,
              'after': true,
              'hunks': [
                {
                  'oldStart': 1,
                  'oldLines': 0,
                  'newStart': 1,
                  'newLines': 1,
                  'lines': ['+x'],
                },
              ],
            },
          )
        : (404, null);
    final diff = await changes.compare(ref, 0);
    expect(diff!.existedBefore, isFalse);
    expect(host.gets.single.uri.queryParameters, {
      'sessionId': 'session-1',
      'seq': '98',
      'index': '0',
    });
    host.onGet = (_) => (404, null);
    expect(await changes.compare(ref, 0), isNull);
  });
}
