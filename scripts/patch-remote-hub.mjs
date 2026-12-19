// Keep the upstream device view intact and let Android handle phone pairing locally.
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

function replaceOnce(source, needle, replacement) {
  if (source.split(needle).length !== 2) throw Error(`Review Remote Hub before patching ${needle}`);
  return source.replace(needle, () => replacement);
}

// The admin service registers before the listener starts. Read its live endpoint
// on demand, including the network mode omitted by upstream admin.devices.
const hostPath = join(process.argv[2], 'lib/index.js');
let host = readFileSync(hostPath, 'utf8');
const snapshot = 'guard: deps.guard()';
const endpoint = 'origin: this.deps.guard.origin\n';
if (host.split(snapshot).length !== 2 || host.split(endpoint).length !== 2) {
  throw Error('Review Remote Hub admin service registration and device status');
}
host = host.replace(snapshot, 'get guard() { return deps.guard(); }')
  .replace(endpoint, 'network: this.deps.guard.network, loopbackOrigin: this.deps.guard.loopbackOrigin, ' + endpoint);

// The config store compares each override with current[key] after a restart.
const applied = 'publicAuthoritiesApplied: [...config.publicAuthorities]';
host = replaceOnce(host, applied, `publicAuthorities: [...config.publicAuthorities], ${applied}`);
// Upstream stores the network choice but leaves server.listen on the default loopback address.
const network = 'if (cold.network === "lan" || cold.network === "loopback") config.network = cold.network;';
host = replaceOnce(host, network, `if (cold.network === "lan") {
    config.network = "lan";
    if (config.guardHost === "127.0.0.1") config.guardHost = "0.0.0.0";
  } else if (cold.network === "loopback") {
    config.network = "loopback";
    config.guardHost = "127.0.0.1";
  }`);

const path = join(process.argv[2], 'lib/client.js');
let client = readFileSync(path, 'utf8');
for (const field of ['listenAddress', 'lanCandidates']) {
  const test = `state.${field} !== void 0`;
  if (client.split(test).length !== 2) throw Error(`Review the upstream ${field} condition`);
  client = client.replace(test, `state.guard?.network === "lan" && ${test}`);
}
const anchor = 'pageHead, hostCard, connectCard, devicesCard, statsCard, configCard';
const origin = 'state.guard?.origin ?? "—"';
if (client.split(origin).length !== 2) throw Error('Review Remote Hub listener address');
client = client.replace(origin, '(state.guard?.loopbackOrigin || state.guard?.origin || "—")');
// Keep the user's exact text while typing; only send a normalized array on save.
function androidDomains(text) {
  if (!text.trim()) return [];
  const domains = new Set();
  for (const part of text.split(',')) {
    const domain = part.trim().toLowerCase();
    const [name, port, ...rest] = domain.split(':');
    const labels = name.split('.');
    if (rest.length || name.length > 253 || labels.length < 2 || /^\d+$/.test(labels.at(-1))
        || labels.some(label => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))
        || (port !== undefined && (!/^[1-9]\d{0,4}$/.test(port) || Number(port) > 65535))) return null;
    domains.add(domain);
  }
  return [...domains];
}
const render = 'function renderConfigBody(state, actions) {';
client = replaceOnce(client, 'disabled: state.configSaving,', 'disabled: state.configSaving || invalid,');
client = replaceOnce(client, render, `${androidDomains}
  ${render}
    const savedDomains = (state.config?.publicAuthorities ?? []).join(", ");
    const domains = state.configDraft?.androidDomainsText ?? savedDomains;
    const invalid = androidDomains(domains) === null;
    const domainRow = el("div", "rh-cfg-row", void 0,
      el("div", "rh-cfg-label", void 0,
        el("label", "rh-cfg-title", { htmlFor: "rh-public-domains" }, "公网域名"),
        el("div", "rh-cfg-desc", { id: "rh-domains-desc" }, "多个域名用英文逗号分隔。留空清除，保存后重启引擎生效。"),
        el("div", "rh-cfg-desc", { style: { overflowWrap: "anywhere" } }, "已保存：" + (savedDomains || "无"))),
      el("div", "rh-cfg-control", { style: { width: "100%", minWidth: 0 } },
        el("input", "rh-input", {
          type: "text", id: "rh-public-domains", "data-testid": "cfg-public-authorities",
          autoCapitalize: "none", autoCorrect: "off", spellCheck: false, placeholder: "hub.example.com",
          style: { width: "100%", minWidth: 0, boxSizing: "border-box" },
          "aria-describedby": "rh-domains-desc", "aria-invalid": invalid, disabled: state.configSaving,
          value: domains, onChange: event => actions.onConfigChange("androidDomainsText", event.currentTarget.value)
        }),
        invalid ? el("div", "rh-error", { role: "alert" }, "请填写域名或域名:端口，不含协议、路径或通配符。") : null));
`);
const ttl = 'el("div", "rh-kv", { style: { marginTop: 12 } }, el("div", void 0, el("div", "rh-k", void 0, STRINGS.cfgTtl)';
client = replaceOnce(client, `})))), ${ttl}`, `}))), domainRow), ${ttl}`);
const save = 'if (Object.hasOwn(configDraft, key)) patch[key] = configDraft[key];';
client = replaceOnce(client, save, `${save}
  if (Object.hasOwn(configDraft, "androidDomainsText")) {
    const domains = androidDomains(configDraft.androidDomainsText);
    if (domains === null) return;
    patch.publicAuthorities = domains;
  }`);
if (client.split(anchor).length !== 2) throw Error('Review the Remote Hub device panel before upgrading');
const phoneSettings = `window.DshAndroidBack && ["localhost", "127.0.0.1"].includes(location.hostname)
    ? react.default.createElement("a", {
        href: "dsh-app://remote-settings",
        style: { display: "block", padding: "12px 16px", marginBottom: 12, borderRadius: 12,
          color: "var(--dsw-alias-label-primary)", background: "var(--dsw-alias-settings-card-fill)",
          border: "1px solid var(--dsw-alias-settings-card-stroke)", textDecoration: "none" }
      }, STRINGS.title === "云端设备"
        ? "电脑控制手机 · 管理配对 ›" : "Control this phone · Manage pairing ›")
    : null`;
client = client.replace(anchor, `pageHead, ${phoneSettings}, hostCard, connectCard, devicesCard, statsCard, configCard`);

// The npm client is a single closure. Keep edits inside the two compiled UI modules.
function uiFile(name) {
  return readFileSync(new URL(`./remote-hub-ui/${name}`, import.meta.url), 'utf8').replaceAll('\r\n', '\n').trimEnd();
}
function clientModule(name) {
  const marker = `// .build/client/client/src/${name}.js\n`;
  const parts = client.split(marker);
  if (parts.length !== 2) throw Error(`Review Remote Hub module ${name}`);
  const end = parts[1].indexOf('\n\t\t// .build/');
  if (end < 0) throw Error(`Missing end of Remote Hub module ${name}`);
  return parts[1].slice(0, end);
}
const dialog = clientModule('panel/DeviceDeleteDialog');
// Replacing this component is safe only for the reviewed 0.5.5 implementation.
if (createHash('sha256').update(dialog.trim()).digest('hex') !== '91c84fd52aa96cf11c5b4f0943f4bceddfff998d36e142eca73c28249496eb78') {
  throw Error('Review the upstream DeviceDeleteDialog before applying the Android UI');
}
client = replaceOnce(client, dialog, uiFile('DeviceDeleteDialog.js'));

const styles = uiFile('tokens.css');
if (styles.includes('`') || styles.includes('${')) throw Error('Remote Hub CSS patch cannot contain template delimiters');
const tokens = clientModule('rhui/tokens');
let tokenModule = tokens;
for (const [original, replacement] of [
  ['  --rh-blue: #2563EB; /* 主按钮底色：白字对比 5.17:1（#3B82F6 只有 3.68:1） */', '  --rh-blue: #3E5F90;'],
  ['  --rh-blue-bg: rgba(59,130,246,.1);', '  --rh-blue-bg: rgba(62,95,144,.1);'],
  ['  --rh-blue-ring: rgba(59,130,246,.2);', '  --rh-blue-ring: rgba(62,95,144,.24);'],
  ['  --rh-blue-text: #2563EB;', '  --rh-blue-text: #3E5F90;'],
  ['  --rh-blue-bg: rgba(59,130,246,.15);', '  --rh-blue-bg: rgba(167,200,255,.15);'],
  ['  --rh-blue-text: #60a5fa;', '  --rh-blue-text: #A7C8FF;'],
  ['  --rh-fs-h1: 24px;', '  --rh-fs-h1: 20px;'],
  ['  --rh-fs-h2: 17px;', '  --rh-fs-h2: 16px;'],
  ['  --rh-fs-body: 13px;', '  --rh-fs-body: 14px;'],
  ['  --rh-radius: 14px;', '  --rh-radius: 16px;'],
  ['  --rh-radius-sm: 10px;', '  --rh-radius-sm: 12px;'],
  ['  height: 34px; padding: 7px 14px; box-sizing: border-box;', '  height: 40px; padding: 8px 16px; box-sizing: border-box;'],
]) {
  tokenModule = replaceOnce(tokenModule, original, replacement);
}
const styleAnchor = '@media (hover: none) {\n  .rh-btn { touch-action: manipulation; }\n}';
tokenModule = replaceOnce(tokenModule, styleAnchor, `${styles}\n\n${styleAnchor}`);
client = replaceOnce(client, tokens, tokenModule);

writeFileSync(hostPath, host);
writeFileSync(path, client);
