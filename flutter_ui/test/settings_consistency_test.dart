// Every settings page speaks one visual language: rows sit in rounded
// groups (`SettingsGroup`) under one kind of section title
// (`SettingsSectionTitle`), the same as the models and connections pages.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:dsh_native_chat/src/state/settings_controller.dart';
import 'package:dsh_native_chat/src/theme/dsh_theme.dart';
import 'package:dsh_native_chat/src/theme/dsh_tokens.dart';
import 'package:dsh_native_chat/src/transport/fixture_settings_service.dart';
import 'package:dsh_native_chat/src/ui/settings/diagnostics_overview_page.dart';
import 'package:dsh_native_chat/src/ui/settings/maintenance_settings_pages.dart';
import 'package:dsh_native_chat/src/ui/settings/personal_workflow_pages.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_detail_pages.dart';
import 'package:dsh_native_chat/src/ui/settings/settings_scope.dart';
import 'package:dsh_native_chat/src/ui/settings/update_settings_page.dart';

const _channel = MethodChannel('app.dsh.mobile/native_chat');

Object? _host(MethodCall call) => switch (call.method) {
  'updateSnapshot' => {
    'app': {'phase': 'idle', 'versionName': '1.5.0', 'versionCode': 150},
    'runtime': {'phase': 'idle', 'installedVersion': 'engine-1'},
    'preferences': {
      'autoCheck': true,
      'wifiOnly': true,
      'proxyFallback': true,
      'packageStrategy': 'auto',
      'ignoredVersionCode': 0,
    },
    'busy': false,
    'requiresMeteredConsent': false,
  },
  'backupInfo' => {
    'workspacePath': '/data/workspace',
    'configurations': <String>[],
    'chatImportAvailable': false,
  },
  'aboutInfo' => {
    'version': '1.6.0',
    'reportDisabled': false,
    'repository': 'Soodok/Deepseek-Harness-Local-Android',
    'contributors': ['Soodok'],
    'projects': [
      {'name': 'cloudflared', 'category': 'optional'},
    ],
  },
  _ => null,
};

Future<void> _pump(WidgetTester tester, Widget page) async {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async => _host(call));
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final settings = SettingsController(FixtureSettingsService());
  addTearDown(settings.dispose);
  await tester.pumpWidget(
    SettingsScope(
      controller: settings,
      child: MaterialApp(theme: DshTheme.light(), home: page),
    ),
  );
  await tester.pumpAndSettle();
}

/// Rows that stand outside any group, by their title text.
List<String> _loose(WidgetTester tester) => [
  for (final element in find
      .byWidgetPredicate((w) => w is ListTile || w is SwitchListTile)
      .evaluate())
    if (find
        .ancestor(
          of: find.byElementPredicate((e) => identical(e, element)),
          matching: find.byType(SettingsGroup),
        )
        .evaluate()
        .isEmpty)
      switch (element.widget) {
        ListTile(:final title) || SwitchListTile(:final title) =>
          (title is Text ? title.data : null) ?? '?',
        _ => '?',
      },
];

void _expectHeadings(WidgetTester tester, List<String> headings) {
  for (final heading in headings) {
    expect(
      find.ancestor(
        of: find.text(heading),
        matching: find.byType(SettingsSectionTitle),
      ),
      findsOneWidget,
      reason: '「$heading」 is a shared section title',
    );
  }
}

void main() {
  testWidgets('the shared group and title are drawn from the tokens', (
    tester,
  ) async {
    await _pump(
      tester,
      const SettingsDetailPage(
        title: 't',
        children: [
          SettingsSectionTitle('分组'),
          SettingsGroup(children: [ListTile(title: Text('行'))]),
        ],
      ),
    );
    final context = tester.element(find.byType(SettingsGroup));
    final tokens = DshTokens.of(context);
    final shape =
        tester
                .widget<Material>(
                  find
                      .descendant(
                        of: find.byType(SettingsGroup),
                        matching: find.byType(Material),
                      )
                      .first,
                )
                .shape!
            as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(tokens.radius.md));
    final title = tester.widget<Text>(find.text('分组'));
    expect(title.style!.fontSize, tokens.text.label);
  });

  testWidgets('诊断与日志 groups its rows', (tester) async {
    await _pump(tester, const DiagnosticsOverviewPage());
    expect(_loose(tester), isEmpty);
    expect(find.byType(SettingsGroup), findsNWidgets(2));
  });

  testWidgets('备份与恢复 groups its rows under shared titles', (tester) async {
    await _pump(tester, const BackupSettingsPage());
    expect(_loose(tester), isEmpty);
    _expectHeadings(tester, ['应用数据', '配置与兼容']);
  });

  testWidgets('升级 groups its rows under shared titles', (tester) async {
    await _pump(tester, const UpdateSettingsPage());
    expect(_loose(tester), isEmpty);
    _expectHeadings(tester, ['应用更新', '运行时更新', '偏好']);
  });

  testWidgets('关于 groups its rows under shared titles', (tester) async {
    await _pump(tester, const AboutSettingsPage());
    expect(_loose(tester), isEmpty);
    _expectHeadings(tester, ['隐私', '开源与社区']);
  });

  testWidgets('反馈问题 groups its switches', (tester) async {
    await _pump(tester, const FeedbackSettingsPage());
    expect(_loose(tester), isEmpty);
  });
}
