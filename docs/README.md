# DSH Mobile 文档

[项目首页](../README.md) · [English](../README_EN.md) · [Deutsch](../README.de.md)

从 [第一次运行](GETTING_STARTED.md) 开始。先在普通模式下确认工作区和模型可用，再根据任务安装工具或开启设备权限。

## 本地工程

| 我想做什么 | 参考 |
| --- | --- |
| 编译 C、Java 和 Android 项目；选择原生、Alpine 或 Ubuntu | [本机运行时和工具链](LOCAL_ENGINEERING.md) |
| 区分启动首帧、引擎就绪和页面可用 | [启动实测](STARTUP_MEASUREMENT.md) |
| 更新运行时，了解更新失败如何恢复 | [运行时换装](RUNTIME_SWAP.md) |
| 对照不同 Android 运行方式 | [方案与取舍](android-agent-routes.zh.md) |

## 手机与其他设备

| 我想做什么 | 参考 |
| --- | --- |
| 找到某个设备能力需要的权限或开关 | [能力地图](CAPABILITY_MAP.md) · [设备接口清单](DEVICE_REFERENCE.md) |
| 了解读屏和操作结果如何确认 | [无障碍服务](ACCESSIBILITY.md) · [本地执行与验证](LOCAL_CLOSED_LOOP.md) |
| 恢复历史对话、切换设备或配对电脑 | [会话与设备](GETTING_STARTED.md#导入官方对话) |
| 编辑服务器上的项目，或用电脑浏览器打开手机端 | [SSH 工作区](SSH.md) · [局域网 Web UI](LAN_WEBUI.md) |
| 配置语音输入、通知和桌宠 | [语音](VOICE_INPUT.md) · [通知](NOTIFICATIONS.md) · [桌宠](pet/README.md) |

## 开发和维护

[贡献与构建](../CONTRIBUTING.md) · [运行时流水线](CI_RUNTIME_PIPELINE.md) · [发布与签名](RELEASE.md) · [协作规范](COLLABORATION.md) · [优化记录](CODE_OPTIMIZATION.md) · [来源与致谢](ATTRIBUTION.md) · [安全反馈](../SECURITY.md)

## Other languages

- English: [Local development](engineering.en.md) · [Device integration](device.en.md) · [SSH and Android alternatives](android-agent-routes.md)
- Deutsch: [Lokale Entwicklung](engineering.de.md) · [Gerätefunktionen](device.de.md)
