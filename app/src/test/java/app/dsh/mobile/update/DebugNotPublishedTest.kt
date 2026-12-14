package app.dsh.mobile.update

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * 「debug 包不再发布」必须与「这次发布缺了包」区分（2026-12-04 用户决策）。
 *
 * 背景：发布渠道停止外发 debug 签名包后，所有从 v1.4.76 及更早的 debug 包
 * 升上来的用户都会走到选包器的 `NoAsset` 分支。若沿用原来那句
 * 「没有匹配本机的安装包」，他们会以为这是新出现的故障而反复报 bug；
 * 实际要传达的是「debug 包这一类不再发了，请装正式版」。
 *
 * 判据刻意要求两个条件同时成立：
 *  · 本机是 debuggable 构建；
 *  · 索引里**确实有**本 ABI 的正式包。
 * 只有这样才能确认「不是缺货，而是本变体不发」——否则真正缺货时会被误导
 * 去装一个同样不存在的正式包。
 */
class DebugNotPublishedTest {

    private fun asset(name: String, abi: String, variant: String, noruntime: Boolean = false) =
        IndexAsset(
            abi = abi,
            packageMode = if (noruntime) IndexAsset.NORUNTIME else IndexAsset.FULL,
            variant = variant,
            name = name,
            size = 1L,
            sha256 = "00",
            runtimeVersion = null,
            runtimeBuiltAt = 0L,
            runtimeSha256 = null,
        )

    private fun index(vararg assets: IndexAsset) = UpdateIndex(
        schema = 1,
        channel = "stable",
        versionCode = 600,
        versionName = "1.6.0",
        tag = "v1.6.0",
        minAppVersionCode = 0,
        notesUrl = "",
        notes = "",
        assets = assets.toList(),
    )

    private fun env(debuggable: Boolean, abi: String = "arm64-v8a") = RuntimeEnv(
        abi = abi,
        packageMode = IndexAsset.FULL,
        debuggable = debuggable,
        versionCode = 500,
        versionName = "1.6.0-beta.1",
        installedRuntimeVersion = null,
        installedRuntimeBuiltAt = 0L,
        installedRuntimeSha256 = null,
    )

    @Test
    fun debugBuildWithReleaseAssetIsNotPublished() {
        // 索引只有正式包（正是新决策下的形态），本机是 debug 构建
        val idx = index(asset("r-arm64-release.apk", "arm64-v8a", IndexAsset.VARIANT_RELEASE))
        val e = env(debuggable = true)
        assertEquals(UpdateFailure.DebugNotPublished, classifyNoAsset(idx, e))
    }

    @Test
    fun debugBuildWithoutAnyMatchingAssetIsRealShortage() {
        // 本 ABI 连正式包都没有 → 是真空缺，不该说成「不再发布」
        val idx = index(asset("r-x86-release.apk", "x86_64", IndexAsset.VARIANT_RELEASE))
        assertEquals(UpdateFailure.NoAsset, classifyNoAsset(idx, env(debuggable = true)))
    }

    @Test
    fun releaseBuildWithReleaseAssetIsNotDebugNotPublished() {
        // 反向对照：release 构建本来就不该走到这里；即便走到，也绝不报「debug 不再发布」
        val idx = index(asset("r-arm64-release.apk", "arm64-v8a", IndexAsset.VARIANT_RELEASE))
        assertEquals(UpdateFailure.NoAsset, classifyNoAsset(idx, env(debuggable = false)))
    }
}