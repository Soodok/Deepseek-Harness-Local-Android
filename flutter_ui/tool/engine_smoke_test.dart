// Run with DSH_TEST_ENGINE pointing to an extracted runtime's dsh/lib/bin.js.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_native_chat/src/bridge/engine_sessions_native.dart';
import 'package:dsh_native_chat/src/transport/dsh_rpc_connection.dart';
import 'package:dsh_native_chat/src/transport/native_action_transport.dart';
import 'package:dsh_native_chat/src/transport/native_session_transport.dart';
import 'package:dsh_native_chat/src/transport/native_settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('native client interoperates with an isolated DSH host', () async {
    final env = Platform.environment;
    final bin = File(env['DSH_TEST_ENGINE']!).absolute;
    final patch = env['DSH_TEST_PATCH'] == null
        ? null
        : File(env['DSH_TEST_PATCH']!).absolute;
    final dir = await Directory.systemTemp.createTemp('dsh-native-smoke-');
    await Directory('${dir.path}/home').create(recursive: true);
    final host = await Process.start('node', [
      '--expose-internals',
      bin.path,
      '--profile',
      'web',
      if (patch != null) ...['--patch', patch.path],
      '--host',
      '127.0.0.1',
      '--port',
      '0',
      '--no-open',
    ], workingDirectory: dir.path, includeParentEnvironment: false, environment: {
      for (final key in ['PATH', 'SystemRoot', 'WINDIR'])
        if (env[key] != null) key: env[key]!,
      for (final key in ['HOME', 'USERPROFILE', 'TMP', 'TEMP']) key: dir.path,
      'DSH_HOME': '${dir.path}/home',
    });
    addTearDown(() async {
      host.kill();
      await host.exitCode;
      await dir.delete(recursive: true);
    });
    final ready = Completer<String>();
    for (final output in [host.stdout, host.stderr]) {
      output.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        final match = RegExp(r'http://127\.0\.0\.1:\d+/\?token=[\w.~-]+').firstMatch(line);
        if (match != null && !ready.isCompleted) ready.complete(match[0]);
        if (!line.contains('token') && !line.contains('http')) print(line);
      });
    }
    unawaited(host.exitCode.then((code) {
      if (!ready.isCompleted) ready.completeError(StateError('DSH exited $code'));
    }));
    final url = await ready.future.timeout(const Duration(seconds: 45));
    final rpc = DshRpcConnection(webUrl: url);
    addTearDown(rpc.close);
    await rpc.connect();
    final sessions = EngineSessionService(rpc);
    expect(await sessions.list(), isEmpty);
    expect(await sessions.listAgentPresets(), isNotEmpty);
    await sessions.followWorkspaces().first.timeout(const Duration(seconds: 5));
    final id = await sessions.createBlank();
    print('session/create ok');
    final settings = NativeSettingsService(
      rpc: rpc,
      callbackOrigin: Uri.parse(url).resolve('/'),
      openBrowser: (_) async => false,
    );
    expect(await settings.loadProfile(), isNull);
    expect(await settings.loadModelProviders(), isNotNull);
    print('account and settings ok');
    final session = NativeSessionTransport(
      rpc: rpc, sessionId: id, enableInteractions: true, activateBlankSession: true,
    );
    addTearDown(session.close);
    final events = session.events.listen((event) {});
    addTearDown(events.cancel);
    await session.connect();
    expect(await session.readHistory(), isEmpty);
    await session.refreshCapabilities();
    print('session/follow ok, models ${session.models.length}, permissions ${session.permissions.length}, catalog error ${session.capabilityError}');
    if (patch != null) {
      expect(await NativeMessageActions(rpc, sessionId: id).listTurnChanges(), isEmpty);
    }
    expect(await sessions.setSessionPinned(id, true), contains(id));
    expect(await sessions.setSessionPinned(id, false), isNot(contains(id)));
    expect(await sessions.setSessionArchived(id, true), contains(id));
    expect(await sessions.setSessionArchived(id, false), isNot(contains(id)));
    print('pin/archive round trip ok');
    expect(session.capabilityError, isNull);
    expect(session.permissions, isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
