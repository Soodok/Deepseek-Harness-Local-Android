# USBinder Lab —— 用户态 binder 端到端测试应用

一个**独立安装**的最小 App，不依赖 root / adb / 容器，用来验证
`dsh-linux-runtime/src/usbinder` 这套用户态 binder 在普通 App 进程里能不能跑通。

## 装什么

APK 内置四个 arm64 二进制（assets/arm64-v8a，构建自 `dsh-linux-runtime/src/usbinder`）：

| 文件 | 作用 |
|---|---|
| `broker` | 服务注册表 + 事务路由器（扮演 servicemanager） |
| `server` | 注册 `demo.echo`，收到事务回 `echo:<payload>` |
| `client2` | GET_SERVICE → 发事务 → 打印回包 |
| `libbinder_shim.so` | 把 `/dev/binder` 的 open/ioctl/mmap 接到 broker |

## 怎么跑

启动即自动执行（MainActivity.runAll）：

1. assets 拷到 `filesDir/ubin` 并 chmod；
2. `USBINDER_SOCK=<filesDir>/ubin/usbinder.sock` 起 broker；
3. 带 `LD_PRELOAD=libbinder_shim.so` 起 server；
4. 同样带 shim 跑 client2，把输出打到屏幕与 logcat（tag `USBinderLab`）。

## 实测（2026-12-05，OnePlus PLZ110 / Android 16 / arm64，`u0_a467` 普通应用 UID）

```
bin dir = /data/user/0/app.dsh.lab.usbinder/files/ubin
libbinder_shim.so exists=true
sock = /data/user/0/app.dsh.lab.usbinder/files/ubin/usbinder.sock
broker started, socket exists=true
server started
---- client output ----
service=demo.echo handle=1 reply=echo:hello-from-app
[rc=0]
```

## 两个必须知道的坑

1. **套接字路径不能写死 `/data/local/tmp`**：App 进程对那里没有写权限，broker 会 bind 失败；
   现在走 `USBINDER_SOCK` 环境变量。
2. **`targetSdk` 必须是 28**：Android 10+ 的 W^X 禁止从 app 数据目录 exec；本仓库主 App 也是 28。
   App 必须是 debug 版（`android:debuggable`）bionic 才会认 `LD_PRELOAD`。

## 局限

- 只验证了"我们自己的进程用我们自己的 shim"；还没让真实 AOSP 服务（如 `service list`）接进来；
- servicemanager 的 AIDL parcel 布局与 `LIST_SERVICES` 等命令尚未实现。
