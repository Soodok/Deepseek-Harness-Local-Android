# zygote 协议与 allowlist 实证（R111/R122）

日期：2026-12-07　设备：Android 14 模拟器（x86_64）

## 一、socket 路径白名单（R111 的真正根因）

zygote 启动后校验**监听 socket 的路径**，只接受这几个：

```
/dev/socket/zygote
/dev/socket/zygote_secondary
/dev/socket/webview_zygote
/dev/socket/usap_pool_primary
/dev/socket/usap_pool_secondary
```

（从 `strings /system/lib64/libandroid_runtime.so` 取出；配套报错原文：
`JNI FatalError called: (zygote) Socket name not allowlisted : <path> (fd=3)`）

我们把 socket 建在 `/data/local/tmp/guest/dev/socket/` 下，所以 zygote 报
`Unable to fetch Zygote socket file descriptor` —— 不是环境变量问题，是路径不在白名单。

**解法**：miniinit 加 `--sockdir /dev/socket`，rc 里用白名单内的名字：

```
service zygote2 /system/bin/app_process64 -Xzygote /system/bin --zygote --socket-name=zygote_secondary
    socket zygote_secondary stream 0660 root system
    socket usap_pool_secondary stream 0660 root system
```

实测：两条 `Unable to fetch` 消失，`ZygoteInit took to complete: 603ms` → `Accepting command socket connections`。

## 二、fork 请求协议（R122）

Android 14 用 `ZygoteCommandBuffer`，**换行分帧**：

```
<参数个数>\n
<参数1>\n
<参数2>\n
...
```

- 首行是 ASCII 整数，`atol` 解析；非正数或过大 → `Unreasonable argument count` → abort。
- 首包格式错（例如只发 1 个 NUL 字节）会让 zygote 在 `nativeGetCount` 里直接崩。
- 简单 fork 分支（`isSimpleForkCommand`）要求参数以 `--runtime-args` 开头，并显式带 `--setuid=`/`--setgid=`。

客户端 `zfork` 实发：

```
4\n--runtime-args\n--setuid=0\n--setgid=0\n--target-sdk-version=34\n
```

结果：请求被接受并走到 `Zygote.forkAndSpecialize`，随后 abort：
`JNI FatalError called: (zygote) Unable to get socket name`。

**结论**：还差 fd 传递（SCM_RIGHTS）。真实客户端会在同一批 sendmsg 里附带子进程要用的 fd（报告管道、usap 等），我们只发了纯文本。

## 三、客户端工具

| 工具 | 用途 |
|---|---|
| `zprobe` | 发几种最小 payload，观察 zygote 反应（协议形态探测） |
| `zfork` | 按换行分帧发完整 fork 请求 |
| `sockcheck` | 复刻 `android_get_control_socket` 判据，验证 fd 是否合格 |
| `execwrap` | 打印 socket env/fd 后 exec 目标（排障用） |
