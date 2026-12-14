# system_server 失败矩阵诊断脚本（`scripts/probes/ss_diag.sh`）

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　验证：非 root / shell 域

## 一、这个脚本解决什么问题

R149–R168 共 18 轮都在撞 system_server，但**失败点逐轮变化**，后人重跑时很难判断
「我卡在哪一层」。这个脚本用 6 个检查点，一条命令给出逐层判定。

## 二、六层检查与判定逻辑

| 层 | 检查 | 失败含义 |
|---|---|---|
| 1 | `app_process` 存在且可执行 | 二进制缺失 |
| 2 | `services.jar` 可读 | 框架 jar 缺失/不可读 |
| 3 | **dalvik-cache 可写** | ART 会在启动时 `chown` 失败 → `Error changing dalvik-cache ownership` → abort |
| 4 | `/dev/binder` 可 open | SELinux `sock_file` 拒绝（R179 那条墙）|
| 5 | servicemanager 可达（服务数）| 连不到或连到了空命名空间 |
| 6 | zygote 在跑 | zygote 没起来，fork 无从谈起 |

## 三、实测输出（两种 case）

### 3.1 默认（`ANDROID_DATA` 未设）

```
===== system_server 启动失败矩阵诊断 =====
device=PLZ110 sdk=36 selinux=Enforcing
uid=2000 domain=u:r:shell:s0
LAYER=1 VERDICT=ok app_process present
LAYER=2 VERDICT=ok services.jar readable (40249171 bytes)
LAYER=3 VERDICT=fail dalvik-cache exists but not writable (/data/dalvik-cache) — set ANDROID_DATA to a writable dir
LAYER=4 VERDICT=ok /dev/binder openable
  service_list_count=557
LAYER=5 VERDICT=ok servicemanager reachable (host namespace, 557 services)
LAYER=6 VERDICT=ok zygote running pid=2787 2863
```

### 3.2 `ANDROID_DATA` 指到 App 私有目录

```
NOTE: ANDROID_DATA=/data/user/0/app.dsh.runtime/files -> dalvik-cache at …/files/dalvik-cache
NOTE: 当前是 shell 域，改用 run-as app.dsh.runtime 检查（否则会假红）
LAYER=3 VERDICT=ok dalvik-cache writable (…, via run-as app.dsh.runtime)
```

**同一个目录，不换域 → fail，换 `run-as` → ok。这正是本项目最深的一条教训。**
## 四、这个脚本自己踩的两个坑（都修了）

### 4.1 坑一：硬编码 `/data/dalvik-cache` 会假红

第一版写死 `/data/dalvik-cache`，于是「`ANDROID_DATA` 指到私有目录」这种**已经能跑通**的情形仍报 fail。
而 R112b 已经实测过：`ANDROID_DATA` 指到 App 私有目录后 ART 能正常跑。

**修法**：判据改成「实际生效的 dalvik-cache」，即 `${ANDROID_DATA:-/data}/dalvik-cache`。

### 4.2 坑二：shell 域测 App 私有目录会假红

`run-as` 之外的进程（uid 2000 / `u:r:shell:s0`）没有 `0700` 私有目录的访问权，
所以「不可写」是**测试身份不对**，不是「真的不可写」。

**修法**：脚本自动识别 `DC` 落在 `/data/user/*` 或 `/data/data/*` 且当前是 shell 域时，
自动改用 `run-as <pkg>` 检查。

## 五、这两条修法对应本项目哪两条教训

| 坑 | 对应教训 |
|---|---|
| 硬编码路径 | 「判据要看实际生效的对象，不要写死」|
| 域不对 | 「用 shell 域测只有 App 域才有的权限」（R180 三轮递进的核心教训）|

**写诊断脚本时，这两条错误会让后人得到相反的结论。**
## 六、判读指南（脚本末尾也打印了）

| 现象 | 卡在哪 |
|---|---|
| `LAYER=3 fail` | ART 启动前（dalvik-cache 属主）—— 设 `ANDROID_DATA` 到可写目录 |
| `LAYER=4 fail` | SELinux `sock_file` —— 需改 sepolicy 或 permissive |
| 全部 ok 但仍崩 | 查 `dmesg` 的 `avc: denied`，再查 `clns-1` 命名空间 |

## 七、可复现

```sh
adb push scripts/probes/ss_diag.sh /data/local/tmp/ss_diag.sh
adb shell 'sh /data/local/tmp/ss_diag.sh'
# 指定 ANDROID_DATA：
adb shell "sh -c 'ANDROID_DATA=/data/user/0/app.dsh.runtime/files sh /data/local/tmp/ss_diag.sh'"
```