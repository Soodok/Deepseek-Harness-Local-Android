# 参与 DSH Mobile 开发

[项目首页](README.md) · [用户文档](docs/README.md) · [协作规范](docs/COLLABORATION.md) · [安全问题](SECURITY.md)

遇到问题，请先[搜索已有讨论](https://github.com/Soodok/Deepseek-Harness-Local-Android/issues)。报告故障时，请写明**在哪个工作区执行了什么、预期看到什么、实际发生了什么**。建议功能时，请给出一个现有流程无法完成的具体任务。

## 源码导航

| 改动范围 | 从这里开始 | 验证入口 |
| --- | --- | --- |
| 原生会话列表和搜索 | [抽屉](flutter_ui/lib/src/ui/session_drawer.dart) · [分组和过滤](flutter_ui/lib/src/ui/session_list.dart) | [交互测试](flutter_ui/test/session_drawer_polish_test.dart) |
| 模型和服务商 | [选择器](flutter_ui/lib/src/ui/model_picker.dart) · [设置服务](flutter_ui/lib/src/transport/native_settings_service.dart) | [设置集成测试](flutter_ui/test/settings_integration_test.dart) |
| Android 宿主和引擎 | [宿主](app/src/main/java/app/dsh/mobile/) · [引擎](app/src/main/java/app/dsh/mobile/engine/) | [JVM 测试](app/src/test/java/) |
| 运行时和内置插件 | [运行时构建](scripts/build-runtime.sh) · [插件](app/src/main/assets/android-plugins/) | [回归探针](scripts/probes/) · [流水线](docs/CI_RUNTIME_PIPELINE.md) |

## 本地验证

仅修改 Flutter 界面时，可以在 `flutter_ui` 下直接运行组件测试，不需要 APK 或模型账号。例如：

```sh
cd flutter_ui
flutter pub get
dart analyze lib
flutter test --no-pub test/session_drawer_polish_test.dart test/session_list_test.dart
```

请根据改动选择对应测试。界面改动附上窄屏和常规宽度的前后对照，注明是真机、模拟器还是组件预览。涉及本机和远端切换时，分别核对当前主机、工作区和返回后的草稿。

## 从源码构建

以下命令从仓库根目录开始，在 Linux Bash 下执行。当前 [Android 工作流](.github/workflows/android-build.yml) 使用 Flutter 3.50.0、JDK 17 和 Gradle 9.5.0；[Android 工程](app/build.gradle.kts) 使用 SDK 36、NDK 26.1.10909125 和 CMake 3.22.1。另需 Node.js、npm、Python 3 和已配置的 Android SDK。根目录使用系统 `gradle` 命令。

先准备 Flutter 模块。若本地已有生成的 `.android` 目录，先运行 `flutter pub get`，不要用空模板替换现有模块源码。

```sh
(
  cd flutter_ui
  flutter pub get
  test -f .android/include_flutter.groovy
)
```

若缺少 `include_flutter.groovy`，参照工作流中「生成 Flutter module Android wrapper」步骤，在临时目录生成名为 `dsh_native_chat` 的 module，仅使用生成的 `.android` 目录，然后重新执行 `flutter pub get`。

调试不内置运行时的手机包：

```sh
gradle :app:assembleDebug -Pabi=arm64-v8a -Ppackage=noruntime
```

构建完整包时，需要与当前代码和 ABI 匹配的运行时。已有对应 ZIP 时可跳过收集步骤。收集脚本使用 Linux 的 `apt` 和 `dpkg`，Windows 可在 WSL 或 CI 中准备运行时。

```sh
bash scripts/build-runtime.sh --abi arm64-v8a --out dist/runtime-arm64-v8a.zip
gradle :app:assembleDebug -Pabi=arm64-v8a -Ppackage=full \
  -PruntimeZip="$PWD/dist/runtime-arm64-v8a.zip"
```

产物位于 `app/build/outputs/apk/debug/`。调试包不等同于签名发行包，缺少 SSH 或其他插件产物时请检查构建日志，并按 [Android 工作流](.github/workflows/android-build.yml) 的插件准备步骤补齐。测试模拟器时同步替换 ABI 和运行时文件。

## 提交改动

1. 外部贡献者从自己的 fork 向本仓库 `main` 发起 PR。一次只解决一个问题，涉及运行时格式、协议或权限边界的改动先在 Issue 说明兼容方案。
2. 用 `<type>(<scope>): <中文摘要>` 描述变化，例如 `fix(drawer): 缩小会话搜索框并保留点击范围`。版本号由维护者统一管理。
3. 在 PR 中写清复现步骤、变更前后、验证命令与结果。涉及界面入口的改动请同步三语首页或相应指南。
4. 提交前运行 `git diff --check`，核对文件清单，排除本机配置、签名材料、日志和临时构建产物。

维护者合并及发布前请参照[协作规范](docs/COLLABORATION.md)和[发布说明](docs/RELEASE.md)。
