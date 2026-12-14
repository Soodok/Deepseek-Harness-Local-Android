# 1.6.0-beta.37 · arm64 完整正式包（2026-12-05）

## 产物身份

| 项 | 值 |
|---|---|
| 文件 | `D:/dsh-native-chat-validation/beta37-release/dsh-mobile-1.6.0-beta.37-arm64-full.apk` |
| 大小 | 180,324,912 B |
| SHA-256 | `c86a5696a43093fc3e63bc8ab1a77141761fc108cbb48facf8fd10728d2afb3a` |
| versionCode / versionName | **413 / 1.6.0-beta.37** |
| ABI | `arm64-v8a` |
| 形态 | **full**（内嵌 `assets/runtime.zip`，141,036,242 B，sha256 `37a469b7ea6bb47016c737c1a4fb3511…`） |
| 签名 | `CN=DSH Mobile, OU=DSH, O=Soodok, L=NA, ST=NA, C=CN` |
| 证书 SHA-256 | `d28ca4f5b7467ea19564983f492af25fd21b26b2577fbfa32c46ed59042892c8` |

证书与 `.github/workflows/android-build.yml:780` 记录的期望值、以及历史 release 是同一把 key
（`keystore/dsh-release.keystore`），因此**可以直接覆盖升级，无需卸载**。

## 进入本版的改动

| 提交 | 内容 |
|---|---|
| `c93a91c5` | 端点目录 2127 行数据按主题拆到 `engine/catalog/` 九个文件，主文件 2600 → 510 行 |
| `844a0682` | 设置页扩展补链迁移进程内只跑一次；扩展计数移出主线程 |
| `0519bdf7` | 扩展计数回填加代次守卫（连续进出设置页不再跨轮覆盖） |
| `0f01b6e2` | 发布页只发 arm64；x86_64 与 debug 仍构建用于校验但不进上传 |
| `dd204a5d` | 1.6.0-beta.37 / versionCode 413 |

## 构建命令

```bash
# runtime 用的是 _runtime_bak/rt-arm64-20261112.zip 的临时副本，补过 sharp Android 兜底
cp _runtime_bak/rt-arm64-20261112.zip E:/tmp/rt-arm64-full.zip
python scripts/patch-sharp-android.py E:/tmp/rt-arm64-full.zip

gradle -p . --no-daemon \
  -Pabi=arm64-v8a -Ppackage=full \
  -PrequireReleaseSigning=true \
  -PruntimeZip=E:/tmp/rt-arm64-full.zip \
  :app:assembleRelease -Dkotlin.compiler.execution.strategy=in-process
# BUILD SUCCESSFUL in 7m 35s
```

构建日志关键行：
```
runtime: webview polyfill legacy-webview polyfill v5
runtime: sharp wasm fallback sharp-wasm32-0.35.5.node.wasm
runtime: embedded rt-arm64-full.zip (134 MB)
```

## 验证到的

- `aapt2 dump badging`：`versionCode='413'`、`versionName='1.6.0-beta.37'`、`native-code: 'arm64-v8a'`
- `apksigner verify --print-certs`：证书 SHA-256 与正式 keystore 一致
- 包内 `assets/runtime.zip` 的 sha256 与本地打补丁副本逐字节一致（`37a469b7…`）
- 工作树门禁：`check-i18n.py` exit 0、`check-ui-tokens.py` exit 0、全量静态探针 181 通过 / 0 失败
- JVM 单测 `--rerun-tasks`：150 tests / 0 failures / 0 errors（19 个类）

## 未验证（本次交付的真实缺口）

- **未在真机装**。设备 `192.168.101.21:9000`（PLZ110 / Android 16 / arm64）上现装的是
  `1.6.0-beta.182 / versionCode 557`，比本包 `413` 高出 144 个 versionCode；
  `adb install` 会因 `INSTALL_FAILED_VERSION_DOWNGRADE` 被拒，除非加 `-d` 强制降级。
  强制降级覆盖正在使用的包属于不可逆动作，未获授权不做。
- **未在模拟器跑这个 release 包**。模拟器是 x86_64，本包只有 arm64 so，装不上。
- **noruntime 形态未构建**。本次只出 full；发布页按 `0f01b6e2` 现在只发 arm64，
  若需要 noruntime 变体需另跑一次 `-Ppackage=noruntime`。
- **未打 tag、未推送**。`v1.6.0-beta.37` 标签与 `origin` 推送都未执行。

## 回滚

- 包本身是独立文件，删除即可；不影响仓库与已装应用。
- 构建过程只改了三处仓库文件（`app/build.gradle.kts` 版本号 + `SettingsActivity.kt` 代次守卫 +
  新增验收报告），其余全是临时副本：`E:/tmp/rt-arm64-full.zip`、`E:/tmp/apkdex/`。
- 原 runtime 包 `_runtime_bak/rt-arm64-20261112.zip` **未被修改**。
