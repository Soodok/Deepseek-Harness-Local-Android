window.__ModuleLoader__.load({
  id: "dsh-android-remote-hub-settings",
  factory: (require) => {
    const React = require("react");
    const h = React.createElement;
    const panel = "remote-hub";
    const account = "remote-hub-account";
    const guideUrl = "https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/get-started/create-remote-tunnel/";
    const zh = {
      title: "远程控制",
      devices: "设备管理",
      devicesHint: "连接远程工作区，查看和管理已配对的设备。",
      account: "账号与信任",
      accountHint: "管理登录方式、双重验证和受信任的设备。",
      mobile: "电脑控制手机",
      mobileHint: "在手机设置中配对电脑或取消配对。",
      enable: "请在手机应用的「设置 → 连接与远程」中开启 Remote Hub。",
      host: "让其他设备连接本机",
      config: "设备管理 · 本机配置",
      status: "查看本机实际监听地址和网络模式。",
      start: "默认仅本机可访问。首次使用时，在手机「连接与远程 → 设置指南」查看初始密码，用 admin 登录「账号与信任」，修改密码并绑定双重验证。",
      lan: "局域网直连",
      lanSteps: "两台设备连入同一个可信网络。在「设备管理 → 本机配置」将「网络模式」改为「局域网」，保存修改。在手机「让其他设备连接本机」中重启本机引擎。复制「本机 · 被控端」的局域网地址，在另一台 DSH 用本机账号和动态码登录。",
      tunnel: [
        "Android 版未内置 cloudflared，不会自动发布到公网。将域名接入 Cloudflare，在控制台 Networking → Tunnels 选择 Create a tunnel。在同一局域网的常开电脑上按提示安装并运行 cloudflared。",
        "在「本机配置」启用局域网，将自己的子域名填入「公网域名」，如 hub.example.com。多个域名用英文逗号分隔，不填协议、路径或通配符。保存修改并重启引擎。",
        "在 Routes → Add route → Published application 选择同一子域名，路径留空。服务选 HTTP，填手机的局域网 IP 和实际守卫端口，不能指向 WebUI。只有连接器与守卫在同一台设备上时，才可保持「仅本机」并使用 127.0.0.1。",
        "在另一台设备用自己的地址（如 https://hub.example.com）登录。出现 403 时核对公网域名和重启状态；502 时检查连接器能否访问手机守卫地址。",
      ],
      docs: "Cloudflare 官方教程",
      path: "在手机应用的「设置 → 连接与远程」中管理配对。",
      retry: "页面尚未就绪，请稍后重试。",
    };
    const en = {
      title: "Remote control",
      devices: "Manage devices",
      devicesHint: "Connect to a remote workspace and manage paired devices.",
      account: "Account and trust",
      accountHint: "Manage sign-in, two-factor authentication and trusted devices.",
      mobile: "Control this phone from a computer",
      mobileHint: "Pair or unpair a computer in the app settings.",
      enable: "On your phone, enable Remote Hub in Settings → Connections & remote.",
      host: "Let other devices connect to this phone",
      config: "Manage devices · Host settings",
      status: "Check the current listener address and network mode.",
      start: "Only this phone can connect by default. On your phone, open Connections & remote → Setup guide for the initial password. Sign in as admin under Account and trust, change the password and set up two-factor authentication.",
      lan: "Local network",
      lanSteps: "Join the same trusted network. In Manage devices → Host settings, set Network mode to LAN and save. Restart the engine from the host guide on this phone. Copy the LAN address from the host panel. Enter it on the other DSH device and sign in with this phone’s account and authentication code.",
      tunnel: [
        "The Android app does not bundle cloudflared or publish a tunnel automatically. Add your domain to Cloudflare. In Networking → Tunnels, choose Create a tunnel. Follow the instructions to run cloudflared on an always-on computer on the same LAN.",
        "In Host settings, enable LAN and enter your own subdomain, such as hub.example.com, under Public domains. Separate names with commas. Omit schemes, paths and wildcards. Save and restart the engine.",
        "Under Routes → Add route → Published application, choose that subdomain with no path. For HTTP, use the phone’s LAN IP and actual guard port, never the WebUI port. Only use loopback and 127.0.0.1 if cloudflared runs on the same device as the guard.",
        "Sign in from another device using your address, such as https://hub.example.com. For a 403, check the domain and restart status. For a 502, check that the connector can reach the phone’s guard.",
      ],
      docs: "Cloudflare setup guide",
      path: "On your phone, manage pairing in Settings → Connections & remote.",
      retry: "This page is not ready yet. Try again in a moment.",
    };

    const card = {
      border: "0.5px solid var(--dsw-alias-settings-card-stroke)",
      background: "var(--dsw-alias-settings-card-fill)",
      borderRadius: "var(--dsw-radius-xl)", padding: "0 16px",
    };
    const hint = {
      display: "block", fontSize: 13, lineHeight: "20px", margin: 0,
      color: "var(--dsw-alias-label-secondary)", overflowWrap: "anywhere",
    };

    function row(title, detail, action, divider = false) {
      const style = {
        display: "flex", alignItems: "center", justifyContent: "space-between", gap: 12,
        background: "transparent", color: "inherit", textDecoration: "none", cursor: "pointer",
        textAlign: "start", boxSizing: "border-box", width: "100%", padding: "14px 0",
        border: 0, borderTop: divider ? "0.5px solid var(--dsw-alias-border-l2)" : 0,
        fontFamily: "inherit", fontSize: 14, lineHeight: "22px", opacity: action.disabled ? 0.52 : 1,
      };
      return h(action.href ? "a" : "button", { style, ...action },
        h("span", null, h("span", { style: { fontWeight: 500 } }, title),
          h("span", { style: hint }, detail)),
        h("svg", { width: 16, height: 16, viewBox: "0 0 16 16", fill: "none",
          "aria-hidden": true, style: { flexShrink: 0, color: "var(--dsw-alias-label-tertiary)" } },
          h("path", { d: "M6 3.5 10.5 8 6 12.5", stroke: "currentColor", strokeWidth: 1.5,
            strokeLinecap: "round", strokeLinejoin: "round" })));
    }

    function hostGuide(t, devicesReady, accountReady, go) {
      const heading = { fontSize: 14, fontWeight: 500, lineHeight: "22px", margin: "14px 0 6px" };
      return h("details", { style: card },
        h("summary", { style: { ...heading, margin: 0, cursor: "pointer", padding: "14px 0" } }, t.host),
        h("p", { style: hint }, t.start),
        accountReady && row(t.account, t.accountHint, { type: "button", onClick: go("account") }),
        h("h3", { style: heading }, t.lan),
        h("p", { style: hint }, t.lanSteps),
        devicesReady && row(t.config, t.status, { type: "button", onClick: go("devices") }),
        h("h3", { style: heading }, "Cloudflare Tunnel"),
        h("ol", { style: { ...hint, paddingInlineStart: 20, listStyle: "decimal" } },
          t.tunnel.map((step, index) => h("li", { key: index, style: { marginTop: 8 } }, step))),
        row(t.docs, "developers.cloudflare.com", { href: guideUrl, target: "_blank", rel: "noopener noreferrer" }));
    }

    function mount(ctx, navigate) {
      const { slots, locale } = ctx;
      const copy = () => locale.getSnapshot().active.startsWith("zh") ? zh : en;
      function subscribe(update) {
        const off = ["main", "settings.section", "sidebar.settings"].map(key => slots.subscribe(key, update));
        off.push(locale.subscribe(update));
        return () => off.forEach(dispose => dispose());
      }

      function RemoteSettings({ close }) {
        const t = React.useSyncExternalStore(subscribe, copy);
        const devicesReady = React.useSyncExternalStore(subscribe, () => available(slots, "devices"));
        const accountReady = React.useSyncExternalStore(subscribe, () => available(slots, "account"));
        const [failed, setFailed] = React.useState(false);
        const enabled = devicesReady || accountReady;
        const android = window.DshAndroidBack && ["127.0.0.1", "localhost"].includes(window.location.hostname);
        const go = page => () => {
          if (!navigate(page, close)) setFailed(true);
        };
        return h("section", { style: {
          display: "flex", flexDirection: "column", gap: 16, minWidth: 0, padding: "8px 0",
          color: "var(--dsw-alias-label-primary)",
        } },
        h("h2", { style: { margin: "0 0 8px", fontSize: 18, lineHeight: "28px", fontWeight: 500 } }, t.title),
        enabled ? h("div", { style: card },
          row(t.devices, t.devicesHint, { type: "button", disabled: !devicesReady, onClick: go("devices") }),
          row(t.account, t.accountHint, { type: "button", disabled: !accountReady, onClick: go("account") }, true))
          : h("p", { style: hint }, t.enable),
        failed && h("p", { role: "status", style: hint }, t.retry),
        android ? h("div", { style: card }, row(t.mobile, t.mobileHint, { href: "dsh-app://remote-settings" }))
          : enabled && h("p", { style: hint }, t.path),
        hostGuide(t, devicesReady, accountReady, go));
      }
      slots.inject("settings.section", () => slots.register({
        name: "settings.section", id: "android-remote-hub", order: 24, label: () => copy().title,
      }, RemoteSettings));
    }

    function available(slots, page) {
      if (page === "devices") return slots.entriesOfSlot("main").some(entry => entry.options.key === panel);
      return page === "account" && slots.entriesOfSlot("settings.section").some(entry => entry.options.id === account)
        && !!slots.entriesOfSlot("sidebar.settings")[0]?.store?.create;
    }

    function apply(ctx) {
      let current;
      function navigate(page, close) {
        try {
          if (!current || !available(current.slots, page)) return false;
          // DSH 0.3 settings-general registers a shared shell instance behind create().
          const store = current.slots.entriesOfSlot("sidebar.settings")[0]?.store;
          if (page === "account") {
            store.create().actions.openSection(account);
          } else {
            current.layout.selectPanel(panel);
            if (close) close();
            else store?.create().actions.close();
          }
          return true;
        } catch {
          // A contribution may disappear between a tap and the layout action.
          return false;
        }
      }
      const open = page => navigate(page);
      ctx.effect(() => {
        window.__dshOpenRemoteHub = open;
        return () => {
          if (window.__dshOpenRemoteHub === open) delete window.__dshOpenRemoteHub;
        };
      }, "remote-hub-settings: navigation");
      ctx.inject(["slots", "layout", "locale"], scoped => {
        current = scoped;
        scoped.effect(() => () => { current = undefined; }, "remote-hub-settings: services");
        mount(scoped, navigate);
      });
    }

    return { name: "dsh-android-remote-hub-settings", inject: [], apply };
  },
});
