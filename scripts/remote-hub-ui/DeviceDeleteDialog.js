		function DeviceDeleteDialog(props) {
			const panel = react.default.useRef(null);
			const [closing, setClosing] = react.default.useState(false);
			const leaving = react.default.useRef(false);
			const timer = react.default.useRef(void 0);
			react.default.useEffect(() => {
				const previous = document.activeElement;
				panel.current?.querySelector('[data-testid="device-delete-cancel"]')?.focus();
				return () => {
					window.clearTimeout(timer.current);
					previous?.focus();
				};
			}, []);
			const close = (then) => {
				if (leaving.current) return;
				leaving.current = true;
				const reduce = typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
				if (reduce) {
					then();
					return;
				}
				setClosing(true);
				timer.current = window.setTimeout(then, DIALOG_EXIT_MS);
			};
			return react.default.createElement("div", {
				"data-rh-scope": "",
				className: closing ? "rh-dialog-scrim is-closing" : "rh-dialog-scrim",
				style: {
					position: "fixed",
					inset: 0,
					zIndex: 12e3,
					display: "grid",
					placeItems: "center",
					padding: 20
				}
			}, ThemeStyle(RH_CSS), react.default.createElement("section", {
				ref: panel,
				role: "dialog",
				"aria-modal": true,
				"aria-labelledby": "rh-delete-title",
				"aria-describedby": "rh-delete-description",
				"data-testid": "device-delete-dialog",
				className: "rh-card rh-dialog-panel",
				onKeyDown: (event) => {
					if (leaving.current || event.key === "Escape") {
						event.preventDefault();
						event.stopPropagation();
						if (!leaving.current) close(props.onCancel);
						return;
					}
					if (event.key === "Tab") {
						const buttons = Array.from(event.currentTarget.querySelectorAll("button"));
						const at = buttons.indexOf(document.activeElement);
						event.preventDefault();
						buttons[(at + (event.shiftKey ? -1 : 1) + buttons.length) % buttons.length]?.focus();
					}
				},
				style: {
					width: "min(400px,100%)",
					padding: 24,
					margin: 0,
					borderRadius: 28,
					boxShadow: "var(--rh-shadow-lg)"
				}
			}, react.default.createElement("h2", {
				id: "rh-delete-title",
				className: "rh-dialog-title"
			}, t("deleteDeviceTitle")), react.default.createElement("div", { id: "rh-delete-description" }, react.default.createElement(Notice, { tone: "warning" }, react.default.createElement("span", {
				style: {
					whiteSpace: "pre-wrap",
					overflowWrap: "anywhere"
				}
			}, props.message))), react.default.createElement("footer", {
				className: "rh-row",
				style: {
					justifyContent: "flex-end",
					marginTop: 20
				}
			}, react.default.createElement(Button$1, {
				"data-testid": "device-delete-cancel",
				variant: "ghost",
				onClick: () => close(props.onCancel)
			}, t("deleteDeviceCancel")), react.default.createElement(Button$1, {
				"data-testid": "device-delete-confirm",
				variant: "danger",
				onClick: () => close(props.onConfirm)
			}, t("deleteDeviceConfirm")))));
		}
		const DIALOG_EXIT_MS = 200;
