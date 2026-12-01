import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

const read = (path) => readFile(
  new URL(`../main/java/app/dsh/mobile/${path}`, import.meta.url),
  'utf8',
);

test('boot uses the local Home probe and still repairs confirmed damage', async () => {
  const [engine, privilege] = await Promise.all([
    read('engine/EngineSupervisor.kt'),
    read('engine/Privilege.kt'),
  ]);
  const boot = engine.split('val ownerJob =')[1].split('val guardianJob =')[0];
  assert.match(boot, /Privilege\.dshHomeHasUnreadableStartupEntries\(ctx\)/);
  assert.match(boot, /if \(needFix\)[\s\S]*Privilege\.fixHomeOwnership\(ctx\)/);
  const probe = privilege.split('fun dshHomeHasUnreadableStartupEntries')[1]
    .split('fun engineUid')[0];
  assert.match(probe, /hasUnreadableEntries/);
  assert.doesNotMatch(probe, /runPrivileged|hasForeignOwnedFiles/);
  assert.match(privilege, /File\(home, "storages"\)/);
});

test('automatic foreground checks wait through the startup grace period', async () => {
  const [main, native, update] = await Promise.all([
    read('MainActivity.kt'),
    read('NativeChatActivity.kt'),
    read('update/AppUpdateScheduler.kt'),
  ]);
  assert.doesNotMatch(main, /AppUpdateScheduler\.onEngineReady/);
  assert.match(main, /AppUpdateScheduler\.onStartupUiReady/);
  assert.match(native, /AppUpdateScheduler\.onStartupUiReady/);
  const cold = update.split('fun onStartupUiReady')[1].split('fun onForeground')[0];
  assert.match(cold, /delay\(COLD_START_DELAY_MS\)[\s\S]*startIfNeeded\(app\)/);
  const resume = update.split('fun onForeground')[1].split('fun checkNow')[0];
  assert.match(resume, /if \(!started\) return/);
});
