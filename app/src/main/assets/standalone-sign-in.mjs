// Launched with the installed runtime's lib as cwd, never the user's workspace.
import { Context } from "@deepseek-ai/cordis";
import Credentials from "@deepseek-ai/dsh-credentials-local";
import Authorization from "@deepseek-ai/dsh-authorization";
import Account from "@deepseek-ai/dsh-deepseek-account";
import WebServer from "@deepseek-ai/dsh-host-webserver";
import { credentialKey } from "@deepseek-ai/dsh-credentials";

const ctx = new Context();
const fibers = [];
const lifetime = new AbortController();
process.stdin.once("end", () => lifetime.abort());
process.stdin.resume();

async function mount(plugin, config = {}) {
  const fiber = ctx.plugin(plugin, config);
  fibers.push(fiber);
  await fiber.await();
  lifetime.signal.throwIfAborted();
}

async function signIn() {
  const home = process.env.DSH_HOME;
  if (!home) throw Error();
  await mount(Credentials, { dshHome: home, watch: false });
  // The account module can clear a grant for a different issuer on init.
  // An existing record must be checked by the normally configured engine.
  const stored = await ctx.credentials.describeRecord(credentialKey("deepseek-account-platform", "default"));
  if (stored.configured) return "existing";
  await mount(Authorization);
  await mount(WebServer, { host: "127.0.0.1", port: 0 });
  await mount(Account, { attemptTimeoutMs: 300000 });
  const account = ctx.deepseekAccount;
  const origin = `http://127.0.0.1:${ctx.webServer.port}`;
  const client = {
    locale: process.argv[1], version: process.argv[2],
    timezoneOffsetSeconds: -new Date().getTimezoneOffset() * 60,
  };
  let opened = false;
  const { attempt } = await account.startSignIn(client, origin, "web");
  try {
    for await (const { state } of account.watchState(lifetime.signal)) {
      if (state.attempt?.id !== attempt.id) return "failed";
      switch (state.attempt.phase) {
        case "waiting-browser": {
          if (opened) break;
          const url = new URL(state.attempt.authorizeUrl);
          if (url.origin !== "https://platform.deepseek.com" || url.pathname !== "/dsh/authorize" ||
              url.username || url.password || url.hash ||
              [...url.searchParams.keys()].some(k => k.toLowerCase().includes("token"))) return "failed";
          opened = true;
          process.stdout.write(JSON.stringify({ type: "browser", url: url.href }) + "\n");
          break;
        }
        case "succeeded": return state.status === "credential-stored" ? "stored" : "failed";
        case "expired": return "expired";
        case "cancelled": return "cancelled";
        case "failed": return "failed";
      }
    }
    return "cancelled";
  } finally {
    // A commit already in progress is allowed to settle.
    await account.cancelSignIn(attempt.id);
  }
}

let type;
try {
  type = await signIn();
} catch {
  type = lifetime.signal.aborted ? "cancelled" : "failed";
} finally {
  process.stdin.pause();
  for (const fiber of fibers.reverse()) await fiber.dispose();
}
process.stdout.write(JSON.stringify({ type }) + "\n");
