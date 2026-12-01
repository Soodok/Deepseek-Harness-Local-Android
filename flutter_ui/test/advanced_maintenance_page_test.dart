import 'package:dsh_native_chat/src/ui/settings/advanced_maintenance_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const chats = [
    {'id': 'alpha', 'title': 'First chat', 'cwd': '', 'archived': false},
    {'id': 'beta', 'title': 'Other chat', 'cwd': '', 'archived': true},
  ];
  final calls = <MethodCall>[];
  var remaining = chats;
  Future<Object?> Function(MethodCall)? clean;
  var pluginsDisabled = false;

  setUp(() {
    calls.clear();
    remaining = chats;
    clean = null;
    pluginsDisabled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'advancedMaintenanceListChats':
          return remaining;
        case 'advancedMaintenanceDeleteChats':
          final ids = (call.arguments as Map)['ids'] as List;
          remaining = remaining
              .where((chat) => !ids.contains(chat['id']))
              .toList();
          return {'removed': ids.length, 'remaining': remaining};
        case 'advancedMaintenanceClean':
          return clean?.call(call) ?? {'status': 'cancelled'};
        case 'advancedMaintenancePluginStatus':
          return {
            'active': pluginsDisabled,
            'restoring': false,
            'packages': ['sample.plugin'],
          };
        case 'advancedMaintenanceSetPlugins':
          expect((call.arguments as Map)['packages'], ['sample.plugin']);
          pluginsDisabled = (call.arguments as Map)['disable'] as bool;
          return {'restartRequested': true};
        default:
          throw MissingPluginException(call.method);
      }
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester, String task) async {
    await tester.pumpWidget(const MaterialApp(home: AdvancedMaintenancePage()));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text(task));
    await tester.pumpAndSettle();
  }

  List<MethodCall> sent(String method) =>
      calls.where((call) => call.method == method).toList();

  testWidgets(
    'only deletes confirmed selected chat IDs and shows remaining rows',
    (tester) async {
      await open(tester, '删除对话');
      await tester.tap(find.text('First chat'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('maintenance-delete-selected')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(sent('advancedMaintenanceDeleteChats'), isEmpty);

      await tester.tap(find.byKey(const Key('maintenance-delete-selected')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();
      expect(sent('advancedMaintenanceDeleteChats').single.arguments, {
        'ids': ['alpha'],
        'confirm': true,
      });
      expect(find.text('First chat'), findsNothing);
      expect(find.text('Other chat'), findsOneWidget);
    },
  );

  testWidgets(
    'requires exact RESET before opening the picker; cancellation is visible',
    (tester) async {
      await open(tester, '彻底重置');
      final pick = find.byKey(const Key('maintenance-pick-backup'));
      expect(tester.widget<FilledButton>(pick).onPressed, isNull);
      await tester.enterText(find.byType(TextField), 'reset');
      await tester.pump();
      expect(tester.widget<FilledButton>(pick).onPressed, isNull);
      expect(calls, isEmpty);

      await tester.enterText(find.byType(TextField), 'RESET');
      await tester.pump();
      await tester.tap(pick);
      await tester.pumpAndSettle();
      expect(calls.single.arguments, {
        'mode': 'reset',
        'confirm': true,
        'confirmation': 'RESET',
      });
      expect(find.text('已取消，未执行维护'), findsOneWidget);
      expect(find.text('已完成'), findsNothing);
      expect(tester.widget<FilledButton>(pick).onPressed, isNull);
    },
  );

  testWidgets('backup failure is actionable and does not show completion', (
    tester,
  ) async {
    clean = (_) async =>
        throw PlatformException(code: 'advanced_backup_failed');
    await open(tester, '深度清理');
    final pick = find.byKey(const Key('maintenance-pick-backup'));
    await tester.tap(pick);
    await tester.pumpAndSettle();
    expect(calls.single.arguments, {'mode': 'deep', 'confirm': true});
    expect(find.text('备份未通过校验，未执行清理'), findsOneWidget);
    expect(tester.widget<FilledButton>(pick).onPressed, isNotNull);
    expect(find.text('已完成'), findsNothing);
  });

  testWidgets(
    'only shows completed after the host returns a completed operation',
    (tester) async {
      clean = (_) async => {
        'status': 'done',
        'removedEntries': 2,
        'removedBytes': 64,
        'failures': <String>[],
      };
      await open(tester, '深度清理');
      await tester.tap(find.byKey(const Key('maintenance-pick-backup')));
      await tester.pumpAndSettle();
      expect(find.text('已完成'), findsOneWidget);
      expect(find.textContaining('2 项'), findsOneWidget);
    },
  );

  testWidgets('reports partial cleanup and the failed entries', (tester) async {
    clean = (_) async => {
      'status': 'partial',
      'removedEntries': 1,
      'removedBytes': 64,
      'failures': ['engine.log'],
    };
    await open(tester, '深度清理');
    await tester.tap(find.byKey(const Key('maintenance-pick-backup')));
    await tester.pumpAndSettle();
    expect(find.text('清理未全部完成'), findsOneWidget);
    expect(find.textContaining('engine.log'), findsOneWidget);
    expect(find.text('已完成'), findsNothing);
  });

  testWidgets(
    'plugin state changes only after confirmation and can be restored',
    (tester) async {
      await open(tester, '插件应急开关');
      expect(find.text('sample.plugin'), findsOneWidget);
      await tester.tap(find.text('停用第三方插件'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(sent('advancedMaintenanceSetPlugins'), isEmpty);

      Future<void> apply(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认并重启'));
        await tester.pumpAndSettle();
      }

      await apply('停用第三方插件');
      await apply('恢复第三方插件');
      final mutations = sent('advancedMaintenanceSetPlugins');
      expect(mutations.map((call) => (call.arguments as Map)['disable']), [
        true,
        false,
      ]);
    },
  );
}
