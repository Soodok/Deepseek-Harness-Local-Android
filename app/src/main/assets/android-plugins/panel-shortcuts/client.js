window.__ModuleLoader__.load({
  id: "dsh-android-panel-shortcuts",
  factory: () => {
    function apply(ctx) {
      let active = true;
      let opened = null;
      const local = () => active && window.__DSH_TRANSPORT__?.ownsHost !== true;
      function list() {
        if (!local()) return [];
        const main = new Set(ctx.slots.entriesOfSlot("main").map(row => row.options.key));
        const rows = [];
        for (const { options } of ctx.slots.entriesOfSlot("sidebar.panellist")) {
          const { id, order } = options;
          if (typeof id !== "string" || !/^[\w@][\w.@:-]{0,127}$/.test(id) || !main.has(id)) continue;
          try {
            const raw = typeof options.label === "function" ? options.label() : options.label;
            const label = (typeof raw === "string" ? raw.trim() : "") || id;
            if (/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/.test(label)) continue;
            rows.push({id, label: Array.from(label).slice(0, 120).join(""),
              order: Number.isSafeInteger(order) && Math.abs(order) <= 2147483647 ? order : 0});
            main.delete(id);
          } catch {
            // A broken contribution must not hide unrelated launchers.
          }
        }
        return rows.sort((a, b) => a.order - b.order || (a.id < b.id ? -1 : 1)).slice(0, 128);
      }
      function open(id) {
        try {
          if (!list().some(row => row.id === id) || !local()) return false;
          ctx.layout.selectPanel(id);
          if (ctx.layout.panelInfo.getSnapshot().activePanelId !== id) return false;
          ctx.slots.entriesOfSlot("sidebar.settings")[0]?.store?.create().actions.close();
          opened = id;
          return true;
        } catch {
          return false;
        }
      }
      const isOpen = () => local() && opened !== null &&
        ctx.layout.panelInfo.getSnapshot().activePanelId === opened;
      const api = { list, open, isOpen };
      ctx.effect(() => {
        const unsubscribe = ctx.layout.panelInfo.subscribe?.(() => {
          if (!isOpen()) opened = null;
        });
        window.__dshNativePanels = api;
        return () => {
          active = false;
          unsubscribe?.();
          if (window.__dshNativePanels === api) delete window.__dshNativePanels;
        };
      }, "android: panel shortcuts");
    }
    return {name: "dsh-android-panel-shortcuts", inject: ["slots", "layout"], apply};
  },
});
