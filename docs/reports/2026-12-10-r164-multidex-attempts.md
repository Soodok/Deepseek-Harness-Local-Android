# R164 深挖：multidex classpath 的三次尝试（仍未解决）

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36）

## 背景

`services.jar` 有 **3 个 dex**（合计 22.8 MB）。`app_process -Djava.class.path=` 默认只读 `classes.dex`，
所以 `com.android.server.PackageWatchdog`（定义在 `classes2.dex`）找不到：

```
java.lang.NoClassDefFoundError: Failed resolution of: Lcom/android/server/PackageWatchdog;
```

## 三次尝试

| # | 做法 | 结果 |
|---|---|---|
| 1 | `services.jar!classes2.dex` 语法 | `ClassNotFoundException: com.android.server.SystemServer`（连主类都找不到）|
| 2 | `unzip -p` 抽出 `svc2.dex`(9.4MB) 加进 classpath | timing 回到 36，仍找不到 `PackageWatchdog` |
| 3 | **复制整个 jar** 到 `/data/local/tmp/services_all.jar`（自带 3 个 dex）| **timing 掉到 5，`rc=0` 秒退** |

## 关键日志：ClassLoaderContext mismatch

三次尝试都伴随这条警告，且 `expected` 侧很稳定：

```
expected=5, found=2  (PCL[
  /system/framework/com.android.location.provider.jar
  /system/framework/services.jar
  /apex/com.android.adservices/javalib/service-adservices.jar
  /apex/com.android.adservices/javalib/service-sdksandbox.jar
  /apex/com.android.appsearch/javalib/service-appsearch.jar
] | PCL[/system/framework/services.jar, /data/local/tmp/svc2.dex])
```

**`expected` 是 5 个 jar**，这才是 system_server 期望的完整 classpath：

1. `com.android.location.provider.jar`
2. `services.jar`
3. `service-adservices.jar`（adservices apex）
4. `service-sdksandbox.jar`（adservices apex）
5. `service-appsearch.jar`（appsearch apex）

## 推断（未验证）

`ClassLoaderContext` mismatch 本身只是**警告**（`W app_process`），不会直接导致失败。
但第 3 次尝试 `timing` 从 36 掉到 5 说明 classpath 变化**影响了 dex 解析**——
把 22 MB 的 jar 拷到 `/data/local/tmp` 后，ART 可能要先做 dex2oat 或校验，导致加载路径不同。

## 尚未尝试的（下一步候选）

1. **按 `expected` 的 5 个 jar 补齐 classpath**，保持一致顺序
2. 检查 `PackageWatchdog` 是否真的能从 `svc2.dex` 里被 `dalvik.system.DexClassLoader` 单独加载（写个小探针）
3. 看 ART 是否要求 `services.jar` 必须留在**原路径**（`/system/framework/`）才能解析 secondary dex

## 结论

R164 保持 **未达成**。这轮的价值是把「multidex 加载」这个问题从「不知道卡在哪」推进到「知道 classpath expected 是 5 个 jar，且换路径会影响 dex 解析」。

## 教训

`expected=5, found=1/2` 这种 mismatch 日志，我前几轮都当成噪声跳过了。
**它一直在告诉我们正确答案**——system_server 期望的 classpath 有 5 个 jar，我只给了 1–2 个。
