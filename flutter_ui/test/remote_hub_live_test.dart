import 'dart:io';

import 'package:dsh_native_chat/src/bridge/engine_sessions_native.dart';
import 'package:dsh_native_chat/src/model/engine_workspace.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final env = Platform.environment;
  test('live Hub: sign in, list, follow, create and reopen on a new peer', () async {
    final origin = RemoteHubLogin.originOf(env['DSH_HUB_URL']!);
    expect(origin.host, '127.0.0.1');
    final login = await RemoteHubLogin.start(origin, env['DSH_HUB_USER']!, env['DSH_HUB_PASSWORD']!);
    final device = await login.verify(env['DSH_HUB_TOTP']!);
    final first = device.open();
    addTearDown(first.close);
    final sessions = EngineSessionService(first);
    final id = env['DSH_HUB_SESSION']!;
    expect((await sessions.list()).map((s) => s.id), contains(id));
    final groups = EngineWorkspaceCatalog()..accept(await sessions.followWorkspaces().first);
    final group = groups.workspaces.singleWhere((w) => w.id == env['DSH_HUB_WORKSPACE']);
    final created = await sessions.createSession(workspace: group);
    await first.close();
    final second = device.open();
    addTearDown(second.close);
    final reopened = EngineSessionService(second);
    expect((await reopened.list()).map((s) => s.id), containsAll([id, created.id]));
    final frame = await second.follow('session/follow', {
      'request': {
        'address': {'kind':'session','sessionId':created.id},
        'maxMessages':500,
        'turnWindow':{'minMessages':50,'minTurns':2},
        'assistantStream':true, 'activate':true,
      },
    }).first;
    expect(frame['type'], 'snapshot');
    expect((frame['header'] as Map)['id'], created.id);
  }, skip: env['DSH_HUB_SESSION'] == null ? 'Requires an isolated Hub fixture' : false);
}
