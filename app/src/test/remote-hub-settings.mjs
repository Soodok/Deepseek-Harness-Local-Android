import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const pluginRoot = new URL('../main/assets/android-plugins/remote-hub-settings/', import.meta.url);
function read(name) {
  const file = new URL(name, pluginRoot);
  assert.ok(existsSync(file), `Missing Android Web settings plugin file ${name}`);
  return readFileSync(file, 'utf8');
}

function mount({ android = true } = {}) {
  const events = [];
  const shell = { actions: {
    openSection: id => events.push(['section', id]),
    close: () => events.push(['close']),
  } };
  const entries = {
    'sidebar.settings': [{ store: { create: () => shell } }],
    'main': [],
    'settings.section': [],
  };
  const cleanups = [];
  let activate, client, section, language = 'zh';
  const react = {
    createElement: (type, props, ...children) => ({ type, props, children }),
    useSyncExternalStore: (_, snapshot) => snapshot(),
    useState: initial => [initial, () => {}],
  };
  const window = {
    location: { hostname: '127.0.0.1', href: 'http://127.0.0.1:3080/' },
    ...(android ? { DshAndroidBack: {} } : {}),
    __ModuleLoader__: { load({ id, factory }) {
      assert.equal(id, 'dsh-android-remote-hub-settings');
      client = factory(name => {
        assert.equal(name, 'react');
        return react;
      });
    } },
  };
  vm.runInNewContext(read('client.js'), { window });
  const ctx = {
    inject(_, callback) { activate = () => callback(ctx); },
    effect(setup) { cleanups.push(setup()); },
    locale: { getSnapshot: () => ({ active: language }) },
    layout: { selectPanel: id => events.push(['panel', id]) },
    slots: {
      inject(_, register) { cleanups.push(register()); },
      register(options, component) {
        if (options.name === 'settings.section') section = { options, component };
        return () => {};
      },
      entriesOfSlot: name => entries[name],
    },
  };
  assert.deepEqual([...client.inject], []);
  client.apply(ctx);
  return {
    window, entries, events, ctx,
    ready() { activate(); },
    enable() {
      entries.main.push({ options: { key: 'remote-hub' } });
      entries['settings.section'].push({ options: { id: 'remote-hub-account' } });
    },
    localize(lang) { language = lang; },
    label: () => section.options.label(),
    render: () => section.component({ close: shell.actions.close }),
    dispose() { for (const fn of cleanups.reverse()) fn?.(); },
  };
}

function nodes(tree) {
  if (Array.isArray(tree)) return tree.flatMap(nodes);
  if (!tree) return [];
  return [tree, ...(tree.children || []).flatMap(nodes)];
}
const text = tree => nodes(tree).filter(value => typeof value === 'string').join(' ');
const controls = tree => nodes(tree).filter(node => ['button', 'a'].includes(node.type));

test('the Cordis package exposes a browser module and an inert host plugin', async () => {
  const pkg = JSON.parse(read('package.json'));
  assert.equal(pkg.name, 'dsh-android-remote-hub-settings');
  assert.equal(pkg.dsh.client.platform, 'web');
  assert.equal(pkg.exports['./client'].default, './client.js');
  const host = await import(new URL(pkg.exports['.'].default, pluginRoot));
  assert.equal(host.default(), undefined);
});

test('the bridge waits for live registrations and only accepts two destinations', () => {
  const host = mount();
  const open = host.window.__dshOpenRemoteHub;
  assert.equal(open('devices'), false);
  host.ready();
  assert.equal(open('account'), false);
  assert.equal(open('devices'), false);
  host.enable();
  for (const invalid of ['', null, {}, 'settings', 'https://example.org']) assert.equal(open(invalid), false);
  assert.deepEqual(host.events, []);
  assert.equal(open('account'), true);
  assert.equal(open('devices'), true);
  assert.deepEqual(host.events, [['section', 'remote-hub-account'], ['panel', 'remote-hub'], ['close']]);
  host.entries.main.length = 0;
  host.entries['sidebar.settings'].length = 0;
  assert.equal(open('devices'), false);
  assert.equal(open('account'), false);
  host.dispose();
  assert.equal(host.window.__dshOpenRemoteHub, undefined);
});

test('rejected navigation keeps the current settings open', () => {
  const host = mount();
  host.ready();
  host.enable();
  host.ctx.layout.selectPanel = () => { throw Error('unmounted'); };
  assert.equal(host.window.__dshOpenRemoteHub('devices'), false);
  assert.deepEqual(host.events, []);
});

test('settings show setup guidance before activation and use the upstream views when loaded', () => {
  const host = mount();
  host.ready();
  assert.equal(host.label(), '远程控制');
  const before = host.render();
  assert.match(text(before), /连接与远程/);
  const [native] = controls(before).filter(node => node.type === 'a');
  assert.equal(native.props.href, 'dsh-app://remote-settings');
  host.enable();
  const page = host.render();
  const buttons = controls(page).filter(node => node.type === 'button' && !node.props.disabled);
  buttons.find(node => text(node).includes('账号')).props.onClick();
  buttons.find(node => text(node).includes('设备')).props.onClick();
  assert.deepEqual(host.events, [['section', 'remote-hub-account'], ['panel', 'remote-hub'], ['close']]);
  host.localize('en');
  assert.equal(host.label(), 'Remote control');
  assert.match(text(host.render()), /devices/i);
});

test('external browsers get the Android path without an unhandled app link', () => {
  const host = mount({ android: false });
  host.ready();
  const page = host.render();
  assert.match(text(page), /连接与远程/);
  assert.equal(controls(page).some(node => node.props.href?.startsWith('dsh-app:')), false);
});

test('hosting instructions explain the guard before enabling and link the loaded views', () => {
  const host = mount({ android: false });
  host.ready();
  const guide = () => nodes(host.render()).find(node => node.type === 'details');
  assert.ok(guide(), 'missing host guide');
  assert.match(text(guide()), /让其他设备连接本机/);
  assert.match(text(guide()), /Cloudflare Tunnel/);
  assert.match(text(guide()), /公网域名/);
  assert.match(text(guide()), /WebUI/);
  assert.match(text(guide()), /重启/);
  assert.match(text(guide()), /cloudflared/);
  assert.equal(controls(guide()).some(node => node.props.href?.startsWith('dsh-app:')), false);
  assert.equal(controls(guide()).some(node => node.type === 'button' && !node.props.disabled), false);
  host.enable();
  const actions = controls(guide()).filter(node => node.type === 'button');
  actions.find(node => text(node).includes('账号')).props.onClick();
  actions.find(node => text(node).includes('配置')).props.onClick();
  assert.deepEqual(host.events, [['section', 'remote-hub-account'], ['panel', 'remote-hub'], ['close']]);
  host.localize('en');
  assert.match(text(guide()), /Public domain/);
  const docs = controls(guide()).find(node => node.type === 'a');
  assert.equal(new URL(docs.props.href).host, 'developers.cloudflare.com');
  assert.match(docs.props.rel, /noopener/);
});
