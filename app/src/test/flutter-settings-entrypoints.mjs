import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const read = (file) => readFile(
  path.join(root, 'app/src/main/java/app/dsh/mobile', file),
  'utf8',
);
const contains = (source, expression) => expression.test(source);

test('WebUI settings buttons open the legacy Android settings page', async () => {
  const [main, island] = await Promise.all([
    read('MainActivity.kt'),
    read('IslandSidePanel.kt'),
  ]);
  assert.match(main, /R\.id\.btnMore\)\.setOnClickListener \{\s*startActivity\(Intent\(this, SettingsActivity::class\.java\)\)/);
  assert.match(main, /override fun onSettings\(\) \{\s*startActivity\(Intent\(this@MainActivity, SettingsActivity::class\.java\)\)/);
  assert.match(island, /label = act\.getString\(R\.string\.settings_title\)\) \{\s*act\.startActivity\(Intent\(act, SettingsActivity::class\.java\)\)/);
});

test('native chat entry gives accepted switches a light haptic tick', async () => {
  const main = await read('MainActivity.kt');
  assert.match(
    main,
    /if \(coldEntryCoordinator\.request\(\) == EntryDecision\.Accepted\) \{\s*window\.decorView\.performHapticFeedback\(android\.view\.HapticFeedbackConstants\.CLOCK_TICK\)\s*\}/,
  );
});

test('runtime mode opens the Flutter container page for downloads', async () => {
  const source = await read('RunModeOverlay.kt');
  assert.equal(contains(source, /settingsIntent\(act, "containers"\)/), true);
  assert.equal(contains(source, /LinuxActivity::class\.java/), false);
});

test('engine recovery and update notifications open Flutter settings', async () => {
  const main = await read('MainActivity.kt');
  const update = await read('update/RuntimeUpdateService.kt');
  assert.equal(contains(main, /settingsIntent\(this, "diagnostics"\)/), true);
  assert.equal(contains(main, /MaintenanceActivity::class\.java/), false);
  assert.equal(contains(update, /settingsIntent\(this, "update"\)/), true);
  assert.equal(contains(update, /AboutActivity::class\.java/), false);
});

test('settings notifications keep distinct destinations and upgrade stays in Flutter', async () => {
  const host = await read('NativeChatActivity.kt');
  const lan = await read('engine/LanWebProxy.kt');
  const apk = await read('update/AppUpdateDownloadService.kt');
  assert.match(host, /setAction\("app\.dsh\.mobile\.settings\.\$destination"\)/);
  assert.match(lan, /settingsIntent\(ctx, "connections"\)/);
  assert.match(apk, /settingsIntent\(this, "update"\)/);
  assert.doesNotMatch(apk, /MainActivity::class\.java/);
});

test('settings layout and locale writes report durable preference results', async () => {
  const [host, layout, locale] = await Promise.all([
    read('NativeChatActivity.kt'),
    read('SettingsLayoutMode.kt'),
    read('LocaleHelper.kt'),
  ]);
  assert.match(layout, /fun set\(ctx: Context, mode: SettingsLayoutMode\): Boolean/);
  assert.match(layout, /\.putString\(KEY, mode\.id\)\.commit\(\)/);
  assert.match(layout, /getString\(KEY, null\) == mode\.id/);
  assert.match(locale, /fun set\(ctx: Context, value: String\): Boolean/);
  assert.match(locale, /\.putString\(KEY, value\)\.commit\(\)/);
  assert.match(locale, /getString\(KEY, null\) == value/);
  assert.match(host, /"writeLocale" -> \{[\s\S]*?result\.success\(LocaleHelper\.set\(this, language\)\)/);
  assert.match(host, /result\.success\(SettingsLayoutMode\.set\(this, layout\)\)/);
});
