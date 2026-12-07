# system_server 直启尝试与 linker namespace 结论（R145 预演）

日期：2026-12-07　设备：Android 14 x86_64 模拟器

## 一、发现：system_server 能进入主流程

```
ANDROID_ROOT=/system ANDROID_DATA=/data \
  /system/bin/app_process -Djava.class.path=/system/framework/services.jar \
  /system/bin com.android.server.SystemServer
```

logcat：

```
D AndroidRuntime: Calling main entry com.android.server.SystemServer
D SystemServerTiming: InitBeforeStartServices
I SystemServer: Entered the Android system server!
V SystemServerTiming: InitBeforeStartServices took to complete: 56ms
```

**即 system_server 的 Java 入口、SystemServerTiming、早期初始化都跑通了**，然后死在 JNI 库加载。

## 二、失败链（三次递进，同一个根因的不同表现）

| 尝试 | 报错 | 说明 |
|---|---|---|
| 裸启动 | `library "libadb_pairing_server.so" not found: needed by libandroid_servers.so in namespace clns-1` | 该 so 在 `/apex/com.android.adbd/lib64/` |
| `-Djava.library.path=/apex/com.android.adbd/lib64` | `library "libandroid_servers.so" not found` | 这个参数**替换**而非追加默认库路径 |
| `-Djava.library.path=/system/lib64:/apex/...（43 项）` | `library "libdl_android.so" ... is not accessible for the namespace "clns-1"` | 库都在，但**类加载器命名空间不认这些路径** |

另有一次误用 `LD_LIBRARY_PATH`，直接把默认命名空间的搜索路径顶掉，连 `toybox` 都起不来：
`CANNOT LINK EXECUTABLE "timeout": library "libcrypto.so" ... not accessible`。

## 三、结论

1. `clns-1` 是 ART 为 `System.loadLibrary` 创建的**类加载器命名空间**，其允许路径来自 `/linkerconfig/ld.config.txt` 与进程的类加载器配置，**不是** `java.library.path` 能完全覆盖的。
2. 直接 `app_process` 启动的进程，命名空间是「默认 + 我们给的路径」，与 zygote fork 出来的子进程不同 —— 后者继承 zygote 的完整配置。
3. 所以 **system_server 的正路仍是 zygote fork**，绕开 zygote 直接起会卡在命名空间上；这条支线到此为止，作为备选记录。

## 四、下一步

- 主攻：让 `zfork` 通过 zygote 的 `forkAndSpecialize`（当前卡在 `Unable to get socket name`）。
- 备选：给 system_server 单独写 ld.config 片段（需改 /linkerconfig，风险高，暂不做）。
