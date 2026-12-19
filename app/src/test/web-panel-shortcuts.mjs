import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

function mount() {
  const cleanups = [], selected = [];
  const sidebar = [], main = [];
  const layout = {
    selectPanel: key => selected.push(key),
    panelInfo: { getSnapshot: () => ({ activePanelId: selected.at(-1) }) },
  };
  const ctx = {
    effect(setup) { cleanups.push(setup()); },
    slots: { entriesOfSlot: slot => ({ main, 'sidebar.panellist': sidebar })[slot] ?? [] },
    layout,
  };
  const window = {__ModuleLoader__: {load: module => module.factory().apply(ctx)}};
  const source = new URL('../main/assets/android-plugins/panel-shortcuts/client.js', import.meta.url);
  vm.runInNewContext(readFileSync(source, 'utf8'), {window});
  const api = window.__dshNativePanels;
  const list = () => JSON.parse(JSON.stringify(api.list()));
  function register(id, label, order) {
    sidebar.push({options: {id, label, order}});
    main.push({options: {key: id}});
  }
  return {list, register, selected, sidebar, main, api, window, layout,
    dispose: () => cleanups.reverse().forEach(fn => fn())};
}

test('join live pairs, resolve translated labels and ignore orphaned or invalid entries', () => {
  const h = mount();
  let name = '任务';
  h.register('tools', 'Tools', 20);
  h.register('schedule', () => name, 10);
  h.register('alpha', ' Alpha ', 20);
  h.register('bad', () => {throw Error('gone')}, 1);
  h.register('https://example.org', 'URL', 1);
  h.register('tools', 'Duplicate', 20);
  h.main.push({options:{key:'main-alone'}});
  h.sidebar.push({options:{id:'nav-alone'}});
  assert.deepEqual(h.list(), [
    {id:'schedule', label:'任务', order:10},
    {id:'alpha', label:'Alpha', order:20},
    {id:'tools', label:'Tools', order:20},
  ]);
  name = 'Tasks';
  assert.equal(h.list()[0].label, 'Tasks');
  assert.equal(h.api.open('main-alone'), false);
  assert.equal(h.api.open('nav-alone'), false);
  assert.equal(h.api.open('https://example.org'), false);
  assert.deepEqual(h.selected, []);
});

test('open requires live registration, confirmed selection, local ownership and an active plugin', () => {
  const h = mount();
  h.register('board', 'Board', 0);
  h.register('schedule', 'Tasks', 1);
  assert.equal(h.list().length, 2);
  h.main.pop();
  assert.equal(h.api.open('schedule'), false);
  assert.equal(h.api.open('board'), true);
  assert.deepEqual(h.selected, ['board']);
  assert.equal(h.api.isOpen(), true);
  h.layout.panelInfo.getSnapshot = () => ({activePanelId:null});
  assert.equal(h.api.isOpen(), false);
  assert.equal(h.api.open('board'), false);
  h.window.__DSH_TRANSPORT__ = {ownsHost:true};
  assert.deepEqual(h.list(), []);
  assert.equal(h.api.open('board'), false);
  delete h.window.__DSH_TRANSPORT__;
  h.dispose();
  assert.equal(h.window.__dshNativePanels, undefined);
  assert.equal(h.api.isOpen(), false);
  assert.deepEqual(h.list(), []);
  assert.equal(h.api.open('board'), false);
});
