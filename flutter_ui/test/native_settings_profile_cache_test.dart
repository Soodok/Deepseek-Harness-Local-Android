import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_native_chat/src/transport/native_settings_service.dart';

import 'native_settings_service_test.dart' show FakeRpc;

/// The Host-side account snapshot is a best-effort cache: it must be written
/// when the engine reports a profile or a sign-out, but a cache failure must
/// never turn a confirmed engine result into an error for the caller.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  NativeSettingsService service(FakeRpc rpc) => NativeSettingsService(
    rpc: rpc,
    callbackOrigin: Uri.parse('http://127.0.0.1:1234'),
    openBrowser: (_) async => true,
  );

  test('profile and sign-out are mirrored into the host cache', () async {
    final writes = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeCachedAccountProfile') writes.add(call.arguments);
      return true;
    });
    final rpc = FakeRpc()
      ..state = {...FakeRpc().state, 'status': 'credential-stored'}
      ..profile = {
        'status': 'ready',
        'value': {'id': 'u1', 'name': '昵称', 'contact': 'a***@mail.com'},
      };
    final s = service(rpc);
    await s.loadProfile();
    await pumpEventQueue();
    await s.signOut();
    expect(writes, hasLength(2));
    expect(writes.first, containsPair('displayName', '昵称'));
    expect(writes.last, isNull);
    await s.close();
  });

  test('a failing cache write does not fail a confirmed sign-out', () async {
    // A malformed host reply makes the typed channel call throw a TypeError,
    // which HostBridge does not translate into `false`.
    messenger.setMockMethodCallHandler(channel, (call) async => 'unexpected');
    final rpc = FakeRpc();
    final s = service(rpc);
    await expectLater(s.signOut(), completes);
    expect(rpc.calls.map((c) => c.endpoint), contains('account/signOut'));
    await s.close();
  });

  test('a failing cache write does not surface from a profile load', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => 'unexpected');
    final rpc = FakeRpc()
      ..state = {...FakeRpc().state, 'status': 'credential-stored'}
      ..profile = {
        'status': 'ready',
        'value': {'id': 'u1', 'name': '昵称', 'contact': ''},
      };
    final s = service(rpc);
    final profile = await s.loadProfile();
    await pumpEventQueue();
    expect(profile?.displayName, '昵称');
    await s.close();
  });
}
