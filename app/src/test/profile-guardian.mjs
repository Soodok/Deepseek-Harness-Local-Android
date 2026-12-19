// node app/src/test/profile-guardian.mjs [Kotlin scripting lib directory]
// Run the production class as a standalone Kotlin script with a private filesDir.
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join, resolve } from "node:path";

const subject = readFileSync(new URL(
  "../main/java/app/dsh/mobile/engine/ProfileGuardian.kt", import.meta.url,
), "utf8");
const script = `
import java.io.File
import java.io.IOException

object Fixture {
  class Context(val filesDir: File)
  object Log {
    fun i(vararg args: Any?) {}
    fun w(vararg args: Any?) {}
    fun e(vararg args: Any?) {}
  }
  object EngineConfig {
    fun dshHome(ctx: Context) = File(ctx.filesDir, "dsh-home").apply { mkdirs() }
    fun engineRoot(ctx: Context) = File(ctx.filesDir, "engine")
  }
  object PluginKillSwitch { const val LOG_NAME = ".plugin-killswitch.json" }
  object PluginRecovery {
    fun markerFile(ctx: Context) = File(EngineConfig.dshHome(ctx), ".android-plugin-health.json")
  }
  ${subject.slice(subject.indexOf("private const val FAILURES_PER_STAGE"))}

  fun run() {
    val failures = mutableListOf<String>()
    fun verify(label: String, check: (Context, ProfileGuardian) -> Unit) {
      val ctx = Context(File(label).apply { mkdir() })
      val guardian = ProfileGuardian(ctx)
      guardian.profilesRoot().resolve("web").mkdirs()
      guardian.profilesRoot().resolve("web/package.json").writeText("{}")
      runCatching { check(ctx, guardian) }
        .onSuccess { println("PASS " + label) }
        .onFailure { failures.add(label + ": " + it) }
    }

    verify("different-signatures") { ctx, guardian ->
      repeat(5) { guardian.onFailure("A") }
      repeat(5) { check(ProfileGuardian(ctx).onFailure("B") == ProfileGuardian.Action.NONE) }
      check(!guardian.inSafeMode() && guardian.profilesRoot().resolve("web/package.json").isFile)
    }
    verify("continuous-signature") { ctx, guardian ->
      repeat(9) { check(ProfileGuardian(ctx).onFailure("A") == ProfileGuardian.Action.NONE) }
      check(guardian.onFailure("A") == ProfileGuardian.Action.SAFE_MODE)
      check(guardian.inSafeMode())
    }
    verify("snapshot-excludes-boot-state") { ctx, guardian ->
      val home = EngineConfig.dshHome(ctx)
      PluginRecovery.markerFile(ctx).writeText("boot-a")
      home.resolve(PluginKillSwitch.LOG_NAME).writeText("intent")
      home.resolve("settings.yaml").writeText("test: true")
      guardian.snapshotLastGood()
      check(home.resolve("profiles.last-good/__home__").list()!!.toList() == listOf("settings.yaml"))
    }
    verify("legacy-rollback") { ctx, guardian ->
      val home = EngineConfig.dshHome(ctx)
      guardian.snapshotLastGood()
      val saved = home.resolve("profiles.last-good/__home__").apply { mkdirs() }
      saved.resolve(".android-plugin-health.json").writeText("stale")
      saved.resolve(PluginKillSwitch.LOG_NAME).writeText("stale")
      saved.resolve("settings.yaml").writeText("test: true")
      PluginRecovery.markerFile(ctx).writeText("current")
      home.resolve(PluginKillSwitch.LOG_NAME).writeText("current")
      check(guardian.rollbackManually())
      check(PluginRecovery.markerFile(ctx).readText() == "current")
      check(home.resolve(PluginKillSwitch.LOG_NAME).readText() == "current")
      check(home.resolve("settings.yaml").readText() == "test: true")
      check(!guardian.profilesRoot().resolve("__home__").exists())
    }
    verify("rollback-failure") { ctx, guardian ->
      guardian.snapshotLastGood()
      val root = guardian.profilesRoot()
      check(root.renameTo(File(ctx.filesDir, "saved")))
      root.writeText("blocked")
      check(!guardian.rollbackManually())
      check(root.readText() == "blocked")
    }
    check(failures.isEmpty()) { failures.joinToString("\\n") }
  }
}
Fixture.run()
`;

const dir = mkdtempSync(join(tmpdir(), "dsh-guardian-"));
try {
  writeFileSync(join(dir, "probe.kts"), script);
  const lib = process.argv[2] && resolve(process.argv[2]);
  const cp = lib && readdirSync(lib).filter(f => /^(kotlin[-x]|trove4j-|annotations-).*\.jar$/.test(f))
    .map(f => join(lib, f)).join(delimiter);
  const result = spawnSync(cp ? "java" : "kotlin", cp
    ? ["-cp", cp, "org.jetbrains.kotlin.cli.jvm.K2JVMCompiler", "-no-stdlib", "-no-reflect",
       "-classpath", cp, "-script", "probe.kts"]
    : ["probe.kts"], { cwd: dir, stdio: "inherit" });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
} finally {
  rmSync(dir, { recursive: true, force: true });
}
