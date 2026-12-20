import 'dart:convert';

import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/ui/settings/maintenance_settings_pages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('app.dsh.mobile/native_chat');
  final calls = <MethodCall>[];
  late Map<String, Object> backupResult;
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  const aboutInfo = {
    'version': '1.6.0',
    'reportDisabled': false,
    'repository': 'Soodok/Deepseek-Harness-Local-Android',
    'qq': '1128769016',
    'telegram': 'https://t.me/dsh',
    'contributors': ['Soodok'],
    'projects': [
      {'name': 'DeepSeek Harness', 'url': 'https://github.com/deepseek-ai/dsh'},
      {'name': 'cloudflared', 'category': 'optional'},
      {'name': 'edge-tts', 'category': 'reference'},
    ],
  };

  setUp(() {
    calls.clear();
    backupResult = {'status': 'cancelled'};
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'diagnosticsLog' => {
          'text': 'selected log ${call.arguments['id']}',
          'path': '/app/${call.arguments['id']}.log',
        },
        'backupInfo' => {
          'configurations': ['workspace'],
          'chatImportAvailable': true,
          'workspacePath': '/app/workspaces',
        },
        'backupPick' => backupResult,
        'aboutInfo' => aboutInfo,
        'updateSnapshot' => <String, Object>{},
        'aboutSetReportDisabled' => true,
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('log selection reads the selected bounded log', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: DiagnosticsSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('selected log engine'), findsOneWidget);
    await tester.tap(find.text('启动'));
    await tester.pumpAndSettle();
    expect(find.text('selected log boot'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('incompatible session logs give recovery guidance', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'backupPick') {
        throw PlatformException(
          code: 'settings_operation_failed',
          message: 'incompatible_session_format',
        );
      }
      return call.method == 'backupInfo' ? <String, Object>{} : null;
    });
    await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入备份'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未导入任何数据'), findsOneWidget);
    expect(find.textContaining('.jsonl.zstd'), findsOneWidget);
    expect(find.text('重启引擎'), findsNothing);
  });

  for (final error in const {
    'backup_memory': '备份索引所需内存不足',
    'backup_space': '可用存储空间不足',
  }.entries) {
    testWidgets('backup reports ${error.key}', (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'backupPick') {
          throw PlatformException(
            code: 'settings_operation_failed',
            message: error.key,
          );
        }
        return call.method == 'backupInfo' ? <String, Object>{} : null;
      });
      await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
      await tester.pumpAndSettle();
      final isImport = error.key == 'backup_space';
      await tester.tap(find.text(isImport ? '导入备份' : '导出备份'));
      await tester.pumpAndSettle();
      expect(find.textContaining(error.value), findsOneWidget);
      expect(find.text('重启引擎'), findsNothing);
    });
  }

  testWidgets('backup cancellation does not report an import', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入备份'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'action': 'import'});
    expect(find.text('已取消选择'), findsOneWidget);
    expect(find.text('重启引擎'), findsNothing);
  });

  testWidgets('registry-only import reports changes and refreshes settings', (
    tester,
  ) async {
    backupResult = {
      'status': 'done',
      'sessions': 0,
      'workspaces': 0,
      'kept': 3,
      'registryChanged': true,
      'skipped': 2,
    };
    await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入备份'));
    await tester.pumpAndSettle();
    expect(find.textContaining('保留 3 个现有文件'), findsOneWidget);
    expect(find.textContaining('已更新工作区分组'), findsOneWidget);
    expect(find.textContaining('已跳过 2 个不支持的条目'), findsOneWidget);
    expect(find.textContaining('附件存储文件'), findsNothing);
    expect(find.textContaining('会话标题索引文件'), findsNothing);
    expect(calls.where((call) => call.method == 'backupInfo'), hasLength(2));
  });

  testWidgets('backup export separates attachment storage and title indexes', (
    tester,
  ) async {
    backupResult = {
      'status': 'done',
      'sessions': 2,
      'workspaces': 1,
      'attachmentFiles': 3,
      'titleFiles': 2,
    };
    await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.textContaining('自选项目'), findsOneWidget);
    expect(find.textContaining('隐私'), findsOneWidget);
    await tester.tap(find.text('导出备份'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'action': 'export'});
    expect(
      find.text('已导出 2 个会话文件、1 个工作区文件、3 个附件存储文件、2 个会话标题索引文件'),
      findsOneWidget,
    );
  });

  testWidgets('import reports new attachment files and titles on their own', (
    tester,
  ) async {
    backupResult = {
      'status': 'done',
      'sessions': 0,
      'workspaces': 0,
      'attachmentFiles': 2,
      'titleFiles': 1,
      'kept': 4,
    };
    await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入备份'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('0 个工作区文件、2 个附件存储文件、1 个会话标题索引文件'),
      findsOneWidget,
    );
    expect(find.textContaining('保留 4 个现有文件'), findsOneWidget);
    expect(calls.where((call) => call.method == 'backupInfo'), hasLength(2));
  });

  testWidgets('about page saves privacy switch to the host', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('1.6.0'), findsOneWidget);
    await tester.tap(find.text('关闭问题反馈'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'disabled': true});
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isTrue,
    );
  });

  testWidgets('about shows app identity and routes to Flutter updates', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.byType(DshMark), findsOneWidget);
    final name = find.text('DSH Mobile');
    final version = find.text('1.6.0');
    final update = find.text('应用更新');
    expect(tester.getCenter(name).dy, lessThan(tester.getCenter(version).dy));
    expect(tester.getCenter(version).dy, lessThan(tester.getCenter(update).dy));
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '升级'), findsOneWidget);
    expect(calls.any((call) => call.method == 'updateSnapshot'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('about renders the Android launcher icon and community logos', (
    tester,
  ) async {
    final launcherIcon = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
      '/x8AAwMCAO+a+e0AAAAASUVORK5CYII=',
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'aboutInfo') {
        return {...aboutInfo, 'launcherIcon': launcherIcon};
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    await tester.pumpAndSettle();
    final images = tester.widgetList<Image>(find.byType(Image));
    expect(images.where((image) => image.image is MemoryImage), hasLength(1));
    expect(
      images
          .map((image) => image.image)
          .whereType<AssetImage>()
          .map((image) => image.assetName),
      unorderedEquals([
        'assets/about/github.png',
        'assets/about/qq.png',
        'assets/about/telegram.png',
      ]),
    );
    expect(find.byType(DshMark), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('about copies the version and QQ number when needed', (
    tester,
  ) async {
    final copied = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('复制版本号'));
    await tester.pumpAndSettle();
    tester
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
        .hideCurrentSnackBar();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('QQ 交流群'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('QQ 交流群'));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'aboutOpenQq');
    expect(copied, ['1.6.0', '1128769016']);
  });

  for (final brightness in Brightness.values) {
    testWidgets('about and credits fit 320dp at 2x in $brightness', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'aboutInfo') {
          return {...aboutInfo, 'version': '1.6.0-beta.163', 'fork': true};
        }
        return null;
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: const AboutSettingsPage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1.6.0-beta.163'), findsOneWidget);
      expect(find.text('社区分支'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('开源致谢'), 240);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('开源致谢'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '开源致谢'), findsOneWidget);
      expect(find.text('Soodok'), findsOneWidget);
      expect(find.text('应用与运行时组件'), findsOneWidget);
      expect(find.text('DeepSeek Harness'), findsOneWidget);
      final licenses = find.text('Flutter 与 Dart 许可证');
      expect(licenses, findsOneWidget);
      await tester.ensureVisible(licenses);
      await tester.tap(licenses);
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('cloudflared'), 160);
      expect(find.text('可选组件与集成'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('edge-tts'), 160);
      expect(find.text('代码与协议来源'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '关于'), findsOneWidget);
    });
  }

  testWidgets('about distinguishes loading from a recoverable read error', (
    tester,
  ) async {
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'aboutInfo') return null;
      if (++reads == 1) throw PlatformException(code: 'unavailable');
      return aboutInfo;
    });
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    expect(find.text('未知'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('应用详情暂不可读'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('1.6.0'), findsOneWidget);
    expect(find.text('关闭问题反馈'), findsOneWidget);
  });

  testWidgets('developer entry appears after host unlock', (tester) async {
    var unlocked = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'aboutTapVersion') return unlocked = true;
      if (call.method == 'aboutInfo') {
        return {'version': '1.6.0', 'developerEnabled': unlocked};
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('开发者选项'), findsNothing);
    await tester.tap(find.text('1.6.0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开发者选项'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '开发者选项'), findsOneWidget);
  });

  testWidgets('backup and log pages expose the host path for copying', (
    tester,
  ) async {
    final copied = <String>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(const MaterialApp(home: BackupSettingsPage()));
    await tester.pumpAndSettle();
    expect(find.text('/app/workspaces'), findsOneWidget);
    await tester.tap(find.byTooltip('复制工作区目录'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const MaterialApp(home: DiagnosticsSettingsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('复制日志路径'));
    await tester.pumpAndSettle();
    expect(copied, ['/app/workspaces', '/app/engine.log']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
