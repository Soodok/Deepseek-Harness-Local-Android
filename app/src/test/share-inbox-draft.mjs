import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import test from 'node:test';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const mobile = join(root, 'app/src/main/java/app/dsh/mobile');
const src = join(mobile, 'SharedDraftFiles.java');
test('real private files survive reopening, duplicate receipts and session switches', () => {
  assert.ok(existsSync(src), 'shared draft file store is missing');
  const out = mkdtempSync(join(tmpdir(), 'dsh-share-test-'));
  const probe = join(root, 'app/src/test/share/SharedDraftFilesProbe.java');
  for (const [tool, args] of [
    ['javac', ['-encoding', 'UTF-8', '-d', out, src, join(mobile, 'SharedDraftLaunch.java'), probe]],
    ['java', ['-ea', '-cp', out, 'app.dsh.mobile.SharedDraftFilesProbe', out]],
  ]) {
    const result = spawnSync(tool, args, {encoding: 'utf8'});
    assert.equal(result.status, 0, result.stderr || String(result.error));
  }
});

test('SEND follows the active chat, saved receiver state survives rotation, and VIEW keeps its web inbox', () => {
  const read = name => readFileSync(join(mobile, name), 'utf8');
  assert.match(read('ShareInboxActivity.kt'), /SharedDraftFiles\.stage/);
  assert.match(read('ShareInboxActivity.kt'), /savedInstanceState\?\.getString\(STATE_BATCH\)/);
  assert.match(read('ShareInboxActivity.kt'), /prefersNativeShare/);
  assert.match(read('ShareInboxActivity.kt'), /NativeChatActivity\.openSharedDraft/);
  assert.match(read('MainActivity.kt'), /NativeChatActivity\.ACTION_SHARED_DRAFT/);
  assert.match(read('MainActivity.kt'), /deliverInboxFiles\(view\)/);
  assert.match(read('NativeChatActivity.kt'), /SharedDraftFiles\.confirm/);
});

test('default session selection uses the existing initialSession request', () => {
  const engine = readFileSync(join(root, 'flutter_ui/lib/src/bridge/engine_sessions_native.dart'), 'utf8');
  const bootstrap = engine.slice(engine.indexOf('Future<void> _bootstrap()'), engine.indexOf('void _scheduleCatalogRetry'));
  assert.match(bootstrap, /HostBridge\.readInitialSessionId\(\)/);
  assert.doesNotMatch(bootstrap, /await\s+sharedDraft|sharedDraftChannel/);
  const composer = readFileSync(join(root, 'flutter_ui/lib/src/ui/composer_share_inbox.dart'), 'utf8');
  const init = composer.slice(composer.indexOf('void initState()'), composer.indexOf('Set<String> _sharedIds'));
  assert.doesNotMatch(init, /addPostFrameCallback\(\(_\) => _refresh\(\)\)/);
});
