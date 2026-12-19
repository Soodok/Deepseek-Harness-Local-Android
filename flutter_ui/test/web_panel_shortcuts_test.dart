import 'dart:async';

import 'package:dsh_native_chat/src/bridge/web_panel_shortcuts.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final messenger = binding.defaultBinaryMessenger;
  const panel = {'id': 'tools', 'label': '工具', 'order': 3};
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('only the current listing can launch a panel by ID', () async {
    final opened = <Object?>[];
    var withdrawn = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listWebPanelShortcuts') {
        return withdrawn ? [] : [panel];
      }
      expect(call.method, 'openWebPanelShortcut');
      opened.add(call.arguments);
      return !withdrawn;
    });
    final provider = NativeWebPanelShortcuts(isCurrent: () => true);
    expect(await provider.openShortcut('tools'), isFalse);
    expect((await provider.listShortcuts()).single.label, '工具');
    expect(await provider.openShortcut('https://example.org'), isFalse);
    expect(await provider.openShortcut('tools'), isTrue);
    withdrawn = true;
    expect(await provider.openShortcut('tools'), isFalse);
    expect(await provider.listShortcuts(), isEmpty);
    expect(await provider.openShortcut('tools'), isFalse);
    expect(opened, [
      {'id': 'tools'},
      {'id': 'tools'},
    ]);
  });

  test(
    'switching devices invalidates a late local response and old IDs',
    () async {
      var current = true;
      final next = Completer<List<Object>>();
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return calls == 1 ? [panel] : await next.future;
      });
      final provider = NativeWebPanelShortcuts(isCurrent: () => current);
      await provider.listShortcuts();
      final pending = provider.listShortcuts();
      current = false;
      next.complete([panel]);
      expect(await pending, isEmpty);
      expect(await provider.openShortcut('tools'), isFalse);
      expect(await provider.listShortcuts(), isEmpty);
      expect(calls, 2);
    },
  );

  test('preview hosts without a channel have no shortcuts', () async {
    final provider = NativeWebPanelShortcuts(isCurrent: () => true);
    expect(await provider.listShortcuts(), isEmpty);
    expect(await provider.openShortcut('tools'), isFalse);
  });
}
