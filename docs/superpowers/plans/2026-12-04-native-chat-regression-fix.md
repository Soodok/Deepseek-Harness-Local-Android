# 原生对话回归与设置体验修复计划

> **面向 AI 代理的工作者：** 必需子技能：使用 `superpowers:subagent-driven-development` 或 `superpowers:executing-plans` 逐任务实现此计划。步骤使用复选框跟踪进度。

**目标：** 恢复 Web UI 的旧设置入口，修复 Flutter 设置页首帧和密度问题，稳定原生欢迎页键盘布局，补充加号操作面板与归档会话入口。

**架构：** Web UI 的三个设置入口继续由 Android `SettingsActivity` 承担。Flutter 设置页保留宿主已读取的账号快照，在异步刷新期间显示稳定内容。原生聊天欢迎页将顶部品牌、介绍语和靠近输入框的选择控件分成稳定布局区，键盘只改变可滚动区域，不切换欢迎页顶部间距。

**技术栈：** Kotlin Android、Flutter/Dart、Flutter widget tests、Node `node:test`、Dart analyzer。

---

### 任务 1：恢复 Web UI 旧设置入口

**文件：**
- 修改：`app/src/main/java/app/dsh/mobile/MainActivity.kt`
- 修改：`app/src/main/java/app/dsh/mobile/IslandSidePanel.kt`
- 修改：`app/src/test/flutter-settings-entrypoints.mjs`

- [ ] **步骤 1：编写失败测试**

将入口契约改为检查 `btnMore`、Web 底部工具栏和灵动岛设置项都启动 `SettingsActivity`。

- [ ] **步骤 2：运行测试确认失败**

运行：

```powershell
node --test app/src/test/flutter-settings-entrypoints.mjs
```

预期：入口测试失败，现状仍匹配 `NativeChatActivity.settingsIntent(..., "home")`。

- [ ] **步骤 3：实现最小修复**

把三个入口统一改为：

```kotlin
startActivity(Intent(this, SettingsActivity::class.java))
```

灵动岛入口使用对应的 `act` 上下文创建相同 Intent。

- [ ] **步骤 4：运行测试确认通过**

运行同一条 Node 测试命令，预期入口契约通过。

### 任务 2：压缩 Flutter 设置页并稳定账号首帧

**文件：**
- 修改：`flutter_ui/lib/src/state/settings_controller.dart`
- 修改：`flutter_ui/lib/main.dart`
- 修改：`flutter_ui/lib/src/ui/settings/settings_page.dart`
- 修改：`flutter_ui/test/settings_page_test.dart`
- 修改：`flutter_ui/test/settings_readability_test.dart`

- [ ] **步骤 1：编写失败测试**

增加三项回归断言。

```dart
testWidgets('token history uses compact source copy', (tester) async {
  await _pump(
    tester,
    usage: _history(const <TokenUsageDay>[]).copyWith(
      sourceLabel: '主会话最近12周、本地时区、缓存输入、非账单账户',
    ),
  );
  expect(find.text('最近 12 周 · 本地会话'), findsOneWidget);
  expect(find.textContaining('缓存输入'), findsNothing);
});

testWidgets('profile snapshot remains visible while refresh is pending', (tester) async {
  final pending = Completer<void>();
  // 使用已有测试服务注入入口，刷新期间保持首帧账号资料。
  // 断言 profile 不因 refresh 开始而被清空。
  expect(pending.isCompleted, isFalse);
});

testWidgets('logout stays in the account row at compact width', (tester) async {
  await _pump(tester, profile: _profile, usage: _history([]));
  final logout = tester.getRect(find.byKey(const ValueKey('settings-logout')));
  final name = tester.getRect(find.text(_profile.displayName));
  expect(logout.center.dy, closeTo(name.center.dy, 24));
});
```

测试实现按当前测试夹具实际接口调整，保持行为断言而不绑定实现细节。

- [ ] **步骤 2：运行测试确认失败**

运行：

```powershell
E:/tools/flutter/bin/flutter.bat test --no-pub --concurrency=1 test/settings_page_test.dart test/settings_readability_test.dart
```

预期：新增首帧与紧凑文案断言失败，现有窄屏测试暴露 `stackLogout` 掉行。

- [ ] **步骤 3：实现最小修复**

保留控制器已有 `profile` 快照。刷新失败时不清空已有 profile 或 usage，只有明确的登录状态变化才更新为空。宿主信息刷新不重复重建同一服务实例。设置页移除 `stackLogout` 的强制掉行逻辑，使用可压缩的账号文本和固定触控目标。Token 来源统一显示简短标签，说明改为一行短文案，减小卡片内边距与标题字号。

- [ ] **步骤 4：运行定向测试确认通过**

运行任务 2 的 Flutter 测试命令，预期全部通过且无 overflow。

### 任务 3：稳定欢迎页与键盘布局

**文件：**
- 修改：`flutter_ui/lib/src/ui/message_list.dart`
- 修改：`flutter_ui/lib/src/ui/chat_shell.dart`
- 修改：`flutter_ui/lib/src/ui/conversation_flow.dart`
- 修改：`flutter_ui/lib/src/ui/floating_conversation_layout.dart`
- 修改：`flutter_ui/test/welcome_layout_test.dart`

- [ ] **步骤 1：编写失败测试**

增加键盘前后介绍语位置稳定、选择器靠近 composer、欢迎页没有顶部淡化的断言。

```dart
testWidgets('keyboard keeps welcome greeting position stable', (tester) async {
  // 先以 360x640 渲染，再加入 280dp bottom inset。
  // 介绍语 top 的变化只允许来自滚动，不允许由 compact top gap 切换造成跳动。
  expect(tester.takeException(), isNull);
});

testWidgets('welcome selectors sit above the composer', (tester) async {
  // mode/workspace bottom 与 composer top 之间保持可读间距。
  expect(
    tester.getRect(find.byKey(const ValueKey('welcome-agent-capsule'))).bottom,
    lessThan(tester.getRect(find.byKey(const ValueKey('floating-composer-extent'))).top),
  );
});
```

- [ ] **步骤 2：运行测试确认失败**

运行：

```powershell
E:/tools/flutter/bin/flutter.bat test --no-pub --concurrency=1 test/welcome_layout_test.dart
```

预期：键盘场景在顶部 gap 切换和整体 bottom padding 变化处失败。

- [ ] **步骤 3：实现最小修复**

欢迎页不再使用 `availableHeight < 380` 切换 `_welcomeCompactTopGap`。品牌和介绍语保持稳定锚点，模式与工作区选择通过剩余空间布局到 composer 上方。`ChatShell` 的键盘 inset 只作用于浮动 composer 和 transcript 可视区域，避免整体欢迎内容重新计算。欢迎页的 `ConversationEdgeBlur` 关闭顶部 blur，仅保留下方 fade。压缩 composer 的输入区域与顶部浮栏高度，移除不必要的多层 backdrop 重绘。

- [ ] **步骤 4：运行测试确认通过**

运行 `test/welcome_layout_test.dart` 与已有 `test/chat_screen_test.dart`，预期全部通过。

### 任务 4：加号操作面板与触感

**文件：**
- 修改：`flutter_ui/lib/src/ui/composer.dart`
- 修改：`flutter_ui/lib/src/ui/composer_sheets.dart`
- 修改：`flutter_ui/test/composer_controls_test.dart`
- 修改：`flutter_ui/test/composer_options_test.dart`

- [ ] **步骤 1：编写失败测试**

点击 `composer-attach` 时先显示 `composer-attachment-sheet`，面板中提供“选择文件”操作，直接点击加号不调用 `openFiles`。

- [ ] **步骤 2：运行测试确认失败**

运行：

```powershell
E:/tools/flutter/bin/flutter.bat test --no-pub --concurrency=1 test/composer_controls_test.dart test/composer_options_test.dart
```

预期：现状直接进入文件选择，找不到操作面板。

- [ ] **步骤 3：实现最小修复**

复用现有 `showModalBottomSheet`、`GlassPanel` 和 `FloatingSheetInsets`，新增附件操作面板。面板只暴露当前已接入的文件选择能力，选择文件后继续调用 `AttachmentPicker.pick`。打开面板和完成选择调用已有触感封装，不新增平台通道。

- [ ] **步骤 4：运行测试确认通过**

运行任务 4 的 Flutter 测试命令，预期面板、取消、文件选择和错误提示均通过。

### 任务 5：增加已归档会话入口

**文件：**
- 修改：`flutter_ui/lib/src/ui/session_drawer.dart`
- 修改：`flutter_ui/test/session_drawer_test.dart`

- [ ] **步骤 1：编写失败测试**

默认继续隐藏归档会话，点击 `sessions-archived-toggle` 后显示归档会话并保留工作区分组。

- [ ] **步骤 2：运行测试确认失败**

运行：

```powershell
E:/tools/flutter/bin/flutter.bat test --no-pub --concurrency=1 test/session_drawer_test.dart
```

预期：找不到归档切换入口。

- [ ] **步骤 3：实现最小修复**

在会话标题行增加归档切换按钮。`_SessionListState` 保存 `_showArchived`，构建条目时根据状态过滤归档集合。归档视图继续使用 `EngineWorkspaceCatalog` 的工作区归属和现有会话行组件。

- [ ] **步骤 4：运行测试确认通过**

运行任务 5 的 Flutter 测试命令，预期默认隐藏、切换显示、工作区归属和空列表状态均通过。

### 任务 6：整体定向验证与交接记录

**文件：**
- 修改：`AI_CONTEXT.md`

- [ ] **步骤 1：运行 Node 契约测试**

```powershell
node --test app/src/test/flutter-settings-entrypoints.mjs app/src/test/startup-critical-path.mjs
```

- [ ] **步骤 2：运行 Flutter 定向测试**

```powershell
E:/tools/flutter/bin/flutter.bat test --no-pub --concurrency=1 test/settings_page_test.dart test/settings_readability_test.dart test/welcome_layout_test.dart test/chat_screen_test.dart test/composer_controls_test.dart test/composer_options_test.dart test/session_drawer_test.dart
```

- [ ] **步骤 3：运行 Dart 分析与差异检查**

```powershell
E:/tools/flutter/bin/dart.bat analyze lib/src/ui/settings/settings_page.dart lib/src/state/settings_controller.dart lib/src/ui/message_list.dart lib/src/ui/chat_shell.dart lib/src/ui/composer.dart lib/src/ui/session_drawer.dart test/settings_page_test.dart test/welcome_layout_test.dart test/composer_controls_test.dart test/session_drawer_test.dart
git diff --check
```

- [ ] **步骤 4：更新交接事实**

记录实际修改文件、测试命令和完整输出。明确写出未编译、未安装、未做真机验证，避免把代码测试误写成设备验收。
