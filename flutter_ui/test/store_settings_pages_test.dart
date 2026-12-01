import 'dart:async';

import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/chat_strings.dart';
import 'package:dsh_native_chat/src/ui/settings/store_settings_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Finder _key(String value) => find.byKey(ValueKey(value));

Map<String, Object?> _item(
  String id, {
  required List<String> actions,
  String? installedVersion,
  String? version,
}) => {
  'id': id,
  'name': id,
  'installed': installedVersion != null,
  'installedVersion': ?installedVersion,
  'version': ?version,
  'actions': actions,
};

void _mock(Future<Object?> Function(MethodCall) handler) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, handler);
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
}

Future<void> _pump(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(320, 680);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    DshChatLocale(
      languageCode: 'en',
      child: MaterialApp(theme: DshTheme.dark(), home: page),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('plugin deep link applies its search on the first request', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    _mock((call) async {
      calls.add(call);
      return {
        'items': [
          _item('dsh-pet-bridge', actions: ['install']),
        ],
      };
    });

    await _pump(
      tester,
      const PluginSettingsPage(initialSearch: 'dsh-pet-bridge'),
    );

    final search = tester.widget<TextField>(_key('store-search'));
    expect(search.controller?.text, 'dsh-pet-bridge');
    expect(calls.single.method, 'storePluginList');
    expect(calls.single.arguments['query'], 'dsh-pet-bridge');
    expect(calls.single.arguments['installed'], isFalse);
    expect(_key('store-item-dsh-pet-bridge'), findsOneWidget);
  });

  testWidgets('plugin search and installed view load the appropriate data', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    _mock((call) async {
      calls.add(call);
      final args = call.arguments as Map;
      return {
        'items': [
          if (args['installed'] == true)
            _item(
              'existing',
              installedVersion: '1.0.0',
              version: '2.0.0',
              actions: ['update', 'remove'],
            )
          else if (args['query'] == 'one')
            _item('one', actions: ['install'])
          else
            _item('other', actions: ['install']),
        ],
      };
    });

    await _pump(tester, const PluginSettingsPage());
    expect(find.text('other'), findsOneWidget);

    await tester.enterText(_key('store-search'), 'one');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(_key('store-item-one'), findsOneWidget);
    expect(_key('store-item-other'), findsNothing);
    expect(calls.last.method, 'storePluginList');
    expect(calls.last.arguments['query'], 'one');

    await tester.tap(_key('store-installed'));
    await tester.pumpAndSettle();
    expect(find.text('existing'), findsOneWidget);
    expect(find.textContaining('2.0.0'), findsOneWidget);
    expect(calls.last.arguments['installed'], isTrue);
  });

  testWidgets(
    'plugin category and sort refine search and retain catalog detail',
    (tester) async {
      final calls = <MethodCall>[];
      _mock((call) async {
        calls.add(call);
        expect(call.method, 'storePluginList');
        final args = call.arguments as Map;
        return {
          'categories': [
            {'id': 'tools', 'label': 'Tools'},
            {'id': 'ui', 'label': 'Interface'},
          ],
          'items': [
            if (args['category'] != 'tools')
              _item('extra', actions: ['install']),
            {
              ..._item('@acme/tool', actions: ['install'], version: '2.0.0'),
              'name': 'Acme Tool',
              'description': 'Catalog description',
              'category': 'tools',
              'author': 'Acme',
              'repository': 'https://example.org/acme/tool',
              'homepage': 'https://example.org/tool',
              'size': '14 KB',
            },
          ],
        };
      });
      await _pump(tester, const PluginSettingsPage());
      await tester.enterText(_key('store-search'), 'tool');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(_key('store-category'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tools').last);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['category'], 'tools');
      expect(calls.last.arguments['query'], 'tool');
      expect(_key('store-item-extra'), findsNothing);

      await tester.tap(_key('store-sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Recently updated'));
      await tester.pumpAndSettle();
      expect(calls.last.arguments['sort'], 'RECENT');
      expect(calls.last.arguments['category'], 'tools');

      final listCalls = calls.length;
      await tester.tap(_key('store-detail-@acme/tool'));
      await tester.pumpAndSettle();
      final detail = _key('store-plugin-detail');
      for (final value in [
        'Catalog description',
        '@acme/tool',
        'Tools',
        '2.0.0',
        'Acme',
        'https://example.org/acme/tool',
        'https://example.org/tool',
        '14 KB',
      ]) {
        expect(
          find.descendant(of: detail, matching: find.text(value)),
          findsOneWidget,
        );
      }
      expect(calls, hasLength(listCalls));
      await tester.tap(_key('store-detail-close'));
      await tester.pumpAndSettle();
      expect(_key('store-install-@acme/tool'), findsOneWidget);
    },
  );

  testWidgets(
    'plugin confirmation must be accepted before retrying a mutation',
    (tester) async {
      final actions = <Map>[];
      _mock((call) async {
        if (call.method == 'storePluginList') {
          return {
            'items': [
              _item('tool', actions: ['install']),
            ],
          };
        }
        expect(call.method, 'storePluginAction');
        final args = call.arguments as Map;
        actions.add(args);
        if (args['token'] == 'one-use-token') {
          return {'error': 'Registry unreachable'};
        }
        return {
          'confirmation': {
            'token': 'one-use-token',
            'title': 'Native code',
            'message': 'This plugin requires native code.',
            'label': 'Install anyway',
          },
        };
      });
      await _pump(tester, const PluginSettingsPage());

      await tester.tap(_key('store-install-tool'));
      await tester.pumpAndSettle();
      expect(find.text('This plugin requires native code.'), findsOneWidget);
      await tester.tap(_key('store-cancel'));
      await tester.pumpAndSettle();
      expect(actions, hasLength(1));
      expect(actions.single['token'], isNull);

      await tester.tap(_key('store-install-tool'));
      await tester.pumpAndSettle();
      await tester.tap(_key('store-confirm'));
      await tester.pumpAndSettle();
      expect(actions, hasLength(3));
      expect(actions.last['token'], 'one-use-token');
      expect(find.text('Registry unreachable'), findsOneWidget);
    },
  );

  testWidgets(
    'extension task progress survives opening the page mid-download',
    (tester) async {
      var complete = false;
      _mock((call) async {
        final task = {
          'state': complete ? 'done' : 'running',
          'progress': complete ? 1.0 : 0.42,
          'stage': complete ? 'Done' : 'Downloading packages',
        };
        return switch (call.method) {
          'storeExtensionList' => {
            'items': [
              _item(
                'Python',
                installedVersion: complete ? '3.12' : null,
                actions: complete ? ['activate', 'remove'] : ['install'],
              ),
            ],
            'tasks': {'Python': task},
          },
          'storeExtensionTasks' => {'Python': task},
          _ => throw StateError(call.method),
        };
      });
      await _pump(tester, const ExtensionSettingsPage());
      final progress = _key('store-progress-Python');
      expect(tester.widget<LinearProgressIndicator>(progress).value, 0.42);
      expect(find.text('Downloading packages'), findsOneWidget);
      expect(_key('store-install-Python'), findsNothing);

      complete = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(progress, findsNothing);
      expect(_key('store-activate-Python'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'extension check all reports health without requesting an install',
    (tester) async {
      final calls = <String>[];
      _mock((call) async {
        calls.add(call.method);
        return switch (call.method) {
          'storeExtensionList' => {'items': []},
          'storeExtensionCheck' => {
            'title': 'Extension health check',
            'message': 'Python: missing executables',
          },
          _ => throw StateError(call.method),
        };
      });
      await _pump(tester, const ExtensionSettingsPage());
      await tester.tap(_key('store-check-all'));
      await tester.pumpAndSettle();
      expect(find.text('Extension health check'), findsOneWidget);
      expect(find.text('Python: missing executables'), findsOneWidget);
      expect(calls, ['storeExtensionList', 'storeExtensionCheck']);
    },
  );

  testWidgets(
    'extension install missing confirms the batch and refreshes tasks',
    (tester) async {
      final actions = <Map>[];
      var queued = false;
      _mock((call) async {
        if (call.method == 'storeExtensionList') {
          return {
            'items': [
              _item('Python', actions: ['install']),
            ],
            if (queued)
              'tasks': {
                'Python': {'state': 'running', 'stage': 'Downloading Python'},
              },
          };
        }
        expect(call.method, 'storeExtensionAction');
        final args = call.arguments as Map;
        actions.add(args);
        if (args['token'] == 'batch-token') {
          queued = true;
          return {'ok': true, 'notice': 'Queued 1 extension'};
        }
        return {
          'confirmation': {
            'token': 'batch-token',
            'title': 'Install missing extensions',
            'message': 'The following extension will be installed: Python',
            'label': 'Start installing',
          },
        };
      });
      await _pump(tester, const ExtensionSettingsPage());
      await tester.tap(_key('store-install-missing'));
      await tester.pumpAndSettle();
      expect(find.textContaining('will be installed: Python'), findsOneWidget);
      await tester.tap(_key('store-cancel'));
      await tester.pumpAndSettle();
      expect(actions, [
        {'id': '', 'action': 'installMissing'},
      ]);

      await tester.tap(_key('store-install-missing'));
      await tester.pumpAndSettle();
      await tester.tap(_key('store-confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(actions, hasLength(3));
      expect(actions.last, {
        'id': '',
        'action': 'installMissing',
        'token': 'batch-token',
      });
      expect(find.text('Queued 1 extension'), findsOneWidget);
      expect(_key('store-progress-Python'), findsOneWidget);
      expect(_key('store-install-Python'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'plugin update preserves the exact version and shows pending work',
    (tester) async {
      final completion = Completer<Object?>();
      final actions = <Map>[];
      _mock((call) async {
        if (call.method == 'storePluginList') {
          return {
            'items': [
              _item(
                '@owner/tool',
                installedVersion: '1.0.0',
                version: '2.1.0',
                actions: ['update', 'remove'],
              ),
            ],
          };
        }
        actions.add(call.arguments as Map);
        return completion.future;
      });
      await _pump(tester, const PluginSettingsPage());
      await tester.tap(_key('store-update-@owner/tool'));
      await tester.pump();
      expect(actions.single, {
        'id': '@owner/tool',
        'action': 'update',
        'version': '2.1.0',
      });
      expect(_key('store-progress-@owner/tool'), findsOneWidget);
      expect(_key('store-remove-@owner/tool'), findsNothing);
      completion.complete({'ok': true});
      await tester.pumpAndSettle();
      expect(_key('store-progress-@owner/tool'), findsNothing);
    },
  );
}
