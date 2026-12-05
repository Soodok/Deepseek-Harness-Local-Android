/*
 * 原生端口的唯一持有者。
 *
 * 为什么必须有这个后台页：content script 里**拿不到** browser.runtime.connectNative ——
 * 那是扩展页面的 API，内容脚本调用会直接失败（表现为「扩展装上了、一条消息都没有」）。
 * 所以内容脚本只做 runtime.sendMessage，后台页负责把消息转进原生 Port。
 */
console.log('[DSH-BRIDGE] background loaded');

const port = browser.runtime.connectNative('dsh');
console.log('[DSH-BRIDGE] native port opened: ' + (port ? 'yes' : 'no'));

port.onMessage.addListener(() => { /* 桥是单向的，原生不回消息 */ });
port.onDisconnect.addListener(() => {
  // 原生侧销毁（例如 Activity 退出）后端口会断；这里不做重连，
  // 页面下次重新加载时后台页会随之重启并重新连接。
});

browser.runtime.onMessage.addListener((message, sender, sendResponse) => {
  // 探针：内容脚本发 'ping'，后台回 pong —— 用来判「后台页到底起没起来」，
  // 与原生端口无关，纯 WebExtension 内部通路。
  if (message === 'ping') {
    sendResponse({ pong: true });
    return true;
  }
  console.log('[DSH-BRIDGE] relay ' + (message && message.type));
  try {
    port.postMessage(message);
  } catch (e) {
    // 端口已断：静默丢弃，页面侧不需要因此报错
  }
  return false;
});
