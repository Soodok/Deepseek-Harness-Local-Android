import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_native_chat/src/bridge/host_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('initial settings ignores an unrelated non-map host reply', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => true);

    expect(await HostBridge.consumeInitialSettings(), isNull);
  });

  test('settings background ignores an unrelated non-map host reply', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => true);

    expect(await HostBridge.settingsBackground('Get'), isNull);
  });

  test(
    'initial settings preserves destination and optional search query',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'consumeInitialSettings');
        return {'destination': 'plugins', 'query': 'dsh-pet-bridge'};
      });

      expect(await HostBridge.consumeInitialSettings(), {
        'destination': 'plugins',
        'query': 'dsh-pet-bridge',
      });
    },
  );
}
