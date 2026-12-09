# 设备自举脚本 `bootstrap_device.sh` + r203 判据收窄修正

日期：2026-12-08　设备：模拟器 emulator-5570（x86_64 / SDK 34 / uid 2000）
（真机 PLZ110 本轮中途断网，改在模拟器验证流程）

## 一、解决的问题

门禁跑不起来时最大的时间浪费是**「设备上那个二进制是从哪来的？」**
之前每个门禁产物都是手工 `adb push` 的，源码改了没重建、被别的实验覆盖，都会表现为「能力退化」。

新脚本把 **仓库源码 → 交叉编译 → 推送 → sha256 校验** 串成一条命令：

```sh
ABI=x86_64 SERIAL=emulator-5570 sh scripts/bootstrap_device.sh
```

五步：①重建 usbinder（broker/server/client/shim/miniinit）②交叉编译渲染探针 ③javac+d8 重建 amshook.dex
④生成 crash.sh / r165.rc ⑤推送 13 个产物 + 4 个门禁脚本并逐个校验 sha256。

## 二、实测输出

```
== 1/5 重建 usbinder（broker / server / client / shim）
== 2/5 交叉编译渲染探针（静态链接 shmf/rl/swr，动态 egl/gpur）
== 3/5 重建 amshook.dex（javac + d8）
== 4/5 生成 init 配置（crash.sh / r165.rc）
== 5/5 推送 + 校验
  OK   dsh_br / dsh_srv / dsh_cli / dsh_shim.so / egl / gpur / shmf / rl / swr
  OK   miniinit / crash.sh / r165.rc / amshook.dex
== 门禁脚本
  OK   r171_m5_matrix.sh / r203_m6_matrix.sh / deliverable_gate.sh / ss_diag.sh
BOOTSTRAP_RESULT=PASS
```

随后三连跑交付门禁：

```
PRECHECK_OK
R171 PASS=10 FAIL=0 TOTAL=10
R203 PASS=9 FAIL=0 TOTAL=9
restarts=7 max_gap_ms=1306 / 1416 / 1384
DELIVERABLE_GATE=PASS   （3/3）
```

## 三、写这个脚本时踩的五个坑（全部是「Windows + adb」特有）

| # | 坑 | 现象 | 修法 |
|---|---|---|---|
| 1 | **MSYS 路径喂给 Windows 程序** | `clang: no such file or directory: '/e/Deepeek…'` | 用 `cygpath -m` 转 `E:/…` |
| 2 | **`adb push` 也认 MSYS 路径** | `adb: cannot stat '/e/…'` 但 `ls` 明明有 | 同样 `cygpath -m` |
| 3 | **重定向写在宿主侧** | 宿主 bash 打不开 `/data/local/tmp/…` | 重定向放进 `adb shell` 的双引号内，由**设备** shell 读 |
| 4 | **重定向读宿主文件时被截断** | 29512 字节只过去 928 字节 | 同 #3：让设备侧做 `<`，别让 adb 搬 stdin |
| 5 | **`adb` 吃掉 `while read` 的 stdin** | 13 个文件只有第 1 个被处理 | 每处 adb 调用加 `< /dev/null` |

第 5 条最隐蔽：脚本「看起来跑了 13 次」，实际只跑了 1 次，其余全被静默跳过。
**这是典型的「判据在看结果，但过程根本没发生」。**
## 四、顺带修掉的判据收窄（r203）

第一次在模拟器跑门禁时 `R203 PASS=7 FAIL=2`，两条失败：

```
FAIL GPU renderer (GL_RENDERER=Android Emulator OpenGL ES Translator (AMD Radeon RX 5700 XT))
FAIL surfaceless
```

### 4.1 第一条：判据写死了厂商字符串

原判据是 `GL_RENDERER=Adreno` —— 那是**真机 PLZ110 的厂商字符串**。
模拟器给的是 `Android Emulator OpenGL ES Translator (AMD Radeon …)`，条件必假。

**判据应该断「拿到的是 GPU 加速渲染器」，而不是「厂商名等于 Adreno」。**

改法：取到 `GL_RENDERER` 后只排除软件实现（swiftshader / llvmpipe / softpipe / software）：

```sh
case "$GRE" in
  *[Ss]wift*|*llvmpipe*|*[Ss]oftpipe*|*[Ss]oftware*) ok 0 "software fallback" ;;
  *) ok 1 "GPU renderer present" ;;
esac
```

### 4.2 第二条：判据引用了探针从不打印的键

我改成「surfaceless 缺失时 pbuffer/context 也算等价路径」，但判断键写的是 `pbuffer_ok=1` / `context_ok=1` ——
**这两个键探针根本不打印**（我凭印象编的）。去看实际输出才发现真键是：

```
pbuffer_surface=0x768c45ecbe20
context=0x768c45ecb1c0
eglMakeCurrent=1     ← 这个才是「pbuffer 路径真的可用」的证据
```

改成判 `eglMakeCurrent=1` 后三连：

```
R203 PASS=9 FAIL=0 TOTAL=9   ×3
```

## 五、这两条修正对应哪条既有教训

| 修正 | 既有教训 |
|---|---|
| 厂商字符串 | **「判据比被测对象窄」** —— 断言一条实现细节，换设备必假 |
| 编造键名 | **「凭印象写 API 名字」** —— 这是本项目第 N 次（`sWindowManager`、`handleLaunchActivity` 3 参）|

第 2 条的判别法：**判据里引用的每个键，必须能在被测程序的实际输出里 grep 到。**
## 六、可复现

```sh
# 全量重建 + 推送 + 校验（arm64 真机）
sh scripts/bootstrap_device.sh

# 模拟器（x86_64）
ABI=x86_64 SERIAL=emulator-5570 sh scripts/bootstrap_device.sh

# 只校验设备上文件（不重建）
sh scripts/bootstrap_device.sh --verify

# 然后跑门禁
adb shell 'sh /data/local/tmp/deliverable_gate.sh'
```

## 七、边界

- 脚本假设 `dsh-android` 与 `dsh-linux-runtime` 同级（`RT=../dsh-linux-runtime`，可用 `RT=` 覆盖）；
- 需要 Android SDK（platforms/android-36、build-tools/36.0.0）与 NDK 28.2；
- 只推 13 个门禁产物 + 4 个脚本，不推 rootfs（rootfs 单独用 `fetch-runtime.sh` 下载）。
## 十、2026-12-09 补充：loader 纳入自举（1b/5）

原先清单只有 13 项，**不含 loader** —— 于是门禁一直跑设备上的旧 `libld.so`（协议 v1），
表现为「fd 装错号」，被误判成能力退化。

改了三处：

| 位置 | 改动 |
|---|---|
| 新增 `1b/5` 步 | 从 `dsh-linux-runtime/build/libdsh_alpine-$ABI.so` 复制到 `$OUT/libld5.so` |
| `declare_manifest()` | 加 `add libld5.so "$1/libld5.so"` |
| 门禁脚本清单 | 加 `r8_fdpass_gate.sh`，push 为 `/data/local/tmp/r8gate.sh` |

### 一个险些漏掉的坑

第一次把 `add` 写在了 `declare_manifest` **外面**，参数顺序也反了，清单里没有 `libld5.so`：

```
$ grep libld5 manifest.sha256
（空）
```

而脚本仍打印 `OK libld5.so` —— 那是**复制步**的输出，不是**推送校验步**的输出。
**两个不同的「OK」被我当成了同一件事。**

### 负对照

把设备上的 `libld5.so` 换成旧 `libld.so`（协议 v1）：

```
PRECHECK_OK                          ← 存在性检查通过（文件在，只是旧）
R8_GATE PASS=2 FAIL=8 TOTAL=10       ← ★ D 组抓到
D=FAIL
DELIVERABLE_GATE=FAIL
```

关键：**PRECHECK 只查文件存不存在，查不了内容新鲜度**。
过期二进制必须靠 D 组那条 `loader speaks protocol v2` 才拦得住。

详见 `2026-12-09-bootstrap-loader.md`。
