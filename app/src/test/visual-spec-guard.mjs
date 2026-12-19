// 视觉规范守卫（VISUAL_SPEC.md，仓库根目录）：Android 设置类布局与 Kotlin、Web 弹窗。
//
// 运行：node --test app/src/test/visual-spec-guard.mjs
//
// 这里失败，说明改动加了规范禁止的东西：按报错提示换成令牌或统一组件。
// 「旧代码基线」只允许变少：改掉一处就把下面的数字调小；不要为了通过测试把它调大，
// 也不要把新文件加进基线或排除名单（VISUAL_SPEC.md §11–12）。
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

const main = fileURLToPath(new URL('../main/', import.meta.url));
const read = path => readFileSync(path, 'utf8');

function walk(dir, ext, out = []) {
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) walk(path, ext, out);
    else if (name.endsWith(ext)) out.push(path);
  }
  return out;
}

const lineOf = (text, index) => text.slice(0, index).split('\n').length;
const stripXmlComments = text => text.replace(/<!--[\s\S]*?-->/g, m => m.replace(/[^\n]/g, ' '));
const stripKtComments = text => text
  .replace(/\/\*[\s\S]*?\*\//g, m => m.replace(/[^\n]/g, ' '))
  .replace(/\/\/[^\n]*/g, '');

// ---------------------------------------------------------------- 布局

/**
 * 还没纳入统一规范的非设置页（主界面、终端、编辑器、悬浮窗、启动页、语音面板、日志查看器、
 * 反馈页）。不要往这里加新文件：新布局一律按规范写。
 */
const LEGACY_LAYOUTS = new Set([
  'activity_main.xml',
  'activity_terminal.xml',
  'activity_file_editor.xml',
  'activity_report.xml',
  'activity_log_viewer.xml',
  'item_spinner_dark.xml',
  'menu_ext_actions.xml',
  'overlay_status.xml',
  'view_boot_splash.xml',
  'voice_input_panel.xml',
]);

const layouts = readdirSync(join(main, 'res/layout'))
  .filter(name => name.endsWith('.xml') && !LEGACY_LAYOUTS.has(name))
  .map(name => ({ name, text: stripXmlComments(read(join(main, 'res/layout', name))) }));

function layoutHits(pattern, keep = () => true) {
  const hits = [];
  for (const { name, text } of layouts) {
    for (const m of text.matchAll(pattern)) {
      if (keep(m)) hits.push(`${name}:${lineOf(text, m.index)}  ${m[0]}`);
    }
  }
  return hits;
}

test('布局能找到（守卫在看对的地方）', () => {
  assert.ok(layouts.length >= 25, `只找到 ${layouts.length} 个设置类布局`);
});

test('设置类布局不写死字号：用 ?attr/textAppearance*', () => {
  assert.deepEqual(layoutHits(/android:textSize="[\d.]+(sp|dp|px)"/g), []);
});

test('设置类布局不写死颜色：用 ?attr/color* 或 ?attr/dsh*', () => {
  assert.deepEqual(
    layoutHits(/(android|app):(textColor|background|tint|backgroundTint|strokeColor|cardBackgroundColor|iconTint)="#[0-9A-Fa-f]+"/g),
    [],
  );
});

test('设置类布局的间距在 4/8 网格上（标题与副标题之间允许 1–2dp）', () => {
  const offGrid = layoutHits(
    /android:(padding|layout_margin)\w*="([\d.]+)dp"/g,
    m => {
      const v = Number(m[2]);
      return v > 2 && v % 4 !== 0;
    },
  );
  assert.deepEqual(offGrid, []);
});

test('卡片圆角走令牌，不写数字', () => {
  assert.deepEqual(layoutHits(/cardCornerRadius="[\d.]+dp"/g), []);
});

// ---------------------------------------------------------------- Kotlin

const kotlin = walk(join(main, 'java'), '.kt').map(path => ({
  name: path.slice(join(main, 'java').length + 1).replaceAll('\\', '/'),
  text: stripKtComments(read(path)),
}));

/** 旧代码基线：每个文件最多还剩多少处。只减不增；不在表里的文件必须是 0。 */
const BASELINE = {
  // Material 默认弹窗：新弹窗一律用 ui/DshDialog
  materialDialog: {
    'app/dsh/mobile/update/UpdateDialogs.kt': 4,
    'app/dsh/mobile/ExtensionStoreActivity.kt': 2,
    'app/dsh/mobile/FailureDialog.kt': 2,
    'app/dsh/mobile/MaintenanceActivity.kt': 2,
    'app/dsh/mobile/PermissionCenterActivity.kt': 1,
    'app/dsh/mobile/PkgProgressDialog.kt': 1,
    'app/dsh/mobile/PluginStoreActivity.kt': 1,
    'app/dsh/mobile/RemoteAccessSheet.kt': 1,
    'app/dsh/mobile/ReportActivity.kt': 3,
    'app/dsh/mobile/ReportDialog.kt': 1,
    'app/dsh/mobile/SshPasswordDialog.kt': 1,
    'app/dsh/mobile/ThemedActivity.kt': 4,
    'app/dsh/mobile/VoiceServiceActivity.kt': 1,
    'app/dsh/mobile/pet/PetSettingsActivity.kt': 3,
  },
  // Toast：页面内提示用 ThemedActivity.notice()（Snackbar），页面马上关闭时才用 Toast
  toast: {
    'app/dsh/mobile/engine/WebViewDownloader.kt': 1,
    'app/dsh/mobile/update/UpdateDialogs.kt': 1,
    'app/dsh/mobile/update/UpdateStatusCard.kt': 4,
    'app/dsh/mobile/pet/PetPackDownloadService.kt': 0,
    'app/dsh/mobile/AppearanceActivity.kt': 1,
    'app/dsh/mobile/AsrAppActivity.kt': 2,
    'app/dsh/mobile/BackupActivity.kt': 1,
    'app/dsh/mobile/CodeToast.kt': 2,
    'app/dsh/mobile/DeveloperOptionsActivity.kt': 1,
    'app/dsh/mobile/ExtensionStoreActivity.kt': 3,
    'app/dsh/mobile/FileEditorActivity.kt': 3,
    'app/dsh/mobile/LanAccessDialog.kt': 2,
    'app/dsh/mobile/LogViewerActivity.kt': 2,
    'app/dsh/mobile/MainActivity.kt': 26,
    'app/dsh/mobile/MaintenanceActivity.kt': 2,
    'app/dsh/mobile/NativeChatActivity.kt': 1,
    'app/dsh/mobile/OnboardingActivity.kt': 1,
    'app/dsh/mobile/PeerSyncActivity.kt': 2,
    'app/dsh/mobile/PermissionCenterActivity.kt': 5,
    'app/dsh/mobile/PkgProgressDialog.kt': 2,
    'app/dsh/mobile/PluginStoreActivity.kt': 8,
    'app/dsh/mobile/ReportActivity.kt': 1,
    'app/dsh/mobile/ReportDialog.kt': 1,
    'app/dsh/mobile/ShareInboxActivity.kt': 1,
    'app/dsh/mobile/TerminalActivity.kt': 7,
    'app/dsh/mobile/ThemedActivity.kt': 1,
    'app/dsh/mobile/UpdateSettingsActivity.kt': 2,
    'app/dsh/mobile/UserPromptActivity.kt': 1,
    'app/dsh/mobile/WipeChatsActivity.kt': 1,
  },
  // 系统「确定/取消」：按钮写动作（保存、应用、删除……），取消用应用自己的 action_cancel
  systemOkCancel: {
    'app/dsh/mobile/pet/PetPackDownloadService.kt': 1,
    'app/dsh/mobile/TerminalActivity.kt': 2,
    'app/dsh/mobile/pet/PetSettingsActivity.kt': 4,
  },
  // Kotlin 里写死字号：用 setTextAppearance(?attr/textAppearance*)
  textSizeLiteral: {
    'app/dsh/mobile/AboutActivity.kt': 1,
    'app/dsh/mobile/CodeToast.kt': 4,
    'app/dsh/mobile/FailureDialog.kt': 4,
    'app/dsh/mobile/InlinePanels.kt': 2,
    'app/dsh/mobile/IslandSidePanel.kt': 8,
    'app/dsh/mobile/LanAccessDialog.kt': 4,
    'app/dsh/mobile/LinuxActivity.kt': 29,
    'app/dsh/mobile/LogViewerActivity.kt': 1,
    'app/dsh/mobile/PermissionCenterActivity.kt': 7,
    'app/dsh/mobile/PkgProgressDialog.kt': 2,
    'app/dsh/mobile/PluginStoreActivity.kt': 9,
    'app/dsh/mobile/RemoteAccessSheet.kt': 6,
    'app/dsh/mobile/ReportConsentGate.kt': 6,
    'app/dsh/mobile/ReportDialog.kt': 4,
    'app/dsh/mobile/RunModeOverlay.kt': 6,
    'app/dsh/mobile/SettingsActivity.kt': 1,
    'app/dsh/mobile/SshPasswordDialog.kt': 2,
    'app/dsh/mobile/StatusOverlay.kt': 7,
    'app/dsh/mobile/TerminalActivity.kt': 2,
    'app/dsh/mobile/WipeChatsActivity.kt': 2,
    'app/dsh/mobile/pet/PetActionMenu.kt': 2,
    'app/dsh/mobile/pet/PetLinesActivity.kt': 8,
    'app/dsh/mobile/pet/PetSettingsActivity.kt': 19,
  },
};

const PATTERNS = {
  materialDialog: /MaterialAlertDialogBuilder\(|md3Dialog\(\)|AlertDialog\.Builder\(/g,
  toast: /Toast\.makeText\(/g,
  systemOkCancel: /android\.R\.string\.(ok|cancel|yes|no)\b/g,
  textSizeLiteral: /(setTextSize\(\s*(TypedValue\.COMPLEX_UNIT_SP\s*,\s*)?[\d.]+f?\s*\)|\btextSize\s*=\s*[\d.]+f?\b)/g,
};

for (const [rule, pattern] of Object.entries(PATTERNS)) {
  test(`Kotlin 旧写法只减不增：${rule}`, () => {
    const over = [];
    for (const { name, text } of kotlin) {
      const count = [...text.matchAll(pattern)].length;
      const allowed = BASELINE[rule][name] ?? 0;
      if (count > allowed) over.push(`${name}: ${count} 处（基线 ${allowed}）`);
    }
    assert.deepEqual(over, [], `见 VISUAL_SPEC.md 第 1、7 节`);
  });
}

// ---------------------------------------------------------------- 弹窗动效

test('弹窗进场轻弹、退场只淡出（不缩小、不回弹）', () => {
  const theme = read(join(main, 'res/values/md3_dialog_theme.xml'));
  assert.match(theme, /<style name="Animation\.Dsh\.Dialog"/);
  assert.match(
    theme,
    /ThemeOverlay\.Dsh\.MaterialAlertDialog[\s\S]*?android:windowAnimationStyle">@style\/Animation\.Dsh\.Dialog/,
  );
  const exit = stripXmlComments(read(join(main, 'res/anim/dsh_dialog_exit.xml')));
  assert.doesNotMatch(exit, /<scale|<translate|overshoot|bounce/i, '退场只能是 alpha');
  const dialog = read(join(main, 'java/app/dsh/mobile/ui/DshDialog.kt'));
  assert.match(dialog, /setWindowAnimations\(R\.style\.Animation_Dsh_Dialog\)/);
});

test('Web 弹窗退场只淡出', () => {
  const patches = new URL('../../../scripts/remote-hub-ui/', import.meta.url);
  const vendor = new URL('../../../vendor/remote-hub/', import.meta.url);
  const { tgz } = JSON.parse(read(new URL('bundle.json', vendor)));
  const client = execFileSync('tar', ['-xOzf', tgz, 'package/lib/client.js'], {
    cwd: vendor, encoding: 'utf8', maxBuffer: 8 * 1024 * 1024,
  });
  const bundled = name => {
    const source = read(new URL(name, patches)).replaceAll('\r\n', '\n').trimEnd();
    assert.ok(client.includes(source), `${tgz} 未同步 ${name}，请重新打包 Remote Hub`);
    return source;
  };
  const css = bundled('tokens.css');
  const out = css.match(/@keyframes rh-dialog-out\s*\{[\s\S]*?\n\}/);
  assert.ok(out, '缺少 rh-dialog-out');
  assert.match(out[0], /opacity:\s*0\s*[;}]/);
  assert.doesNotMatch(out[0], /transform|scale|translate|rotate/i);
  assert.match(css, /\.rh-dialog-scrim\.is-closing\s+\.rh-dialog-panel\s*\{[^}]*animation:\s*rh-dialog-out\b/);
  assert.match(bundled('DeviceDeleteDialog.js'), /rh-dialog-scrim is-closing/);
});
