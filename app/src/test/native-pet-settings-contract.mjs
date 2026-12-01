import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

const root = new URL('../../../', import.meta.url);
const source = readFileSync(
  new URL('app/src/main/java/app/dsh/mobile/NativePetSettings.kt', root),
  'utf8',
);

test('NativePetSettings exposes the shared channel handler contract', () => {
  assert.match(source, /class NativePetSettings\(private val activity: NativeChatActivity\)/);
  assert.match(
    source,
    /fun handle\(call: MethodCall, result: MethodChannel\.Result\): Boolean/,
  );
  assert.match(source, /else -> return false/);
});

test('pet settings keep business operations behind pet method names', () => {
  for (const method of [
    'petSettingsSnapshot',
    'petSetEnabled',
    'petSetSize',
    'petSetSound',
    'petListPacks',
    'petSelectPack',
    'petDeletePack',
    'petFetchPacks',
    'petDownloadPack',
    'petCancelDownload',
    'petImportPack',
    'petImportLines',
    'petExportLines',
    'petListLines',
    'petReadLines',
    'petSaveLines',
    'petResetLines',
    'petResetAllLines',
  ]) {
    assert.match(source, new RegExp(`"${method}"`), `missing ${method}`);
  }
  assert.doesNotMatch(source, /startActivity\(Intent\(activity,\s*PetSettingsActivity/);
  assert.doesNotMatch(source, /startActivity\(Intent\(activity,\s*PetLinesActivity/);
  assert.doesNotMatch(source, /PluginStoreActivity|petOpenPluginStore/);
});

test('the bridge delegates enabling to the shared hard gate', () => {
  assert.match(source, /PetPluginDetector\.canEnable\(/);
  assert.match(source, /PetPrefs\.setEnabled\(activity, true\)/);
  assert.match(source, /PetOverlayService\.start\(activity\)/);
});

test('system picker results have a dedicated forwarding hook', () => {
  assert.match(
    source,
    /fun onActivityResult\(requestCode: Int, resultCode: Int, data: Intent\?\): Boolean/,
  );
  assert.match(source, /ACTION_OPEN_DOCUMENT/);
  assert.match(source, /ACTION_CREATE_DOCUMENT/);
});
