# R196：输入事件合成（达成，10 项三连绿）

日期：2026-12-10　设备：emulator-5554（Android 16 / SDK 36 / Enforcing / su 域）

## 原 blocked 理由已过期

原来写的是「App 域被 MAC 拦（`/dev/input/event0` EACCES）、`/dev/uhid` 同」，
这**只测了 App 域**。su 域是另一个执行域，本轮实测。

## 关键发现：`/dev/input` 读不了，但 `/dev/uinput` 可写

```
# su 域读 /dev/input/event0 —— 能打开但不产生数据
cat_rc=124 (timeout)   # 阻塞在 read，不是 EACCES
dd_rc=124              # 0+0 records in

# /dev/uinput 可写
ls -lZ /dev/uinput
crw-rw---- 1 uhid uhid u:object_r:uhid_device:s0  10, 223
open_uinput_rc=0
```

**读不到设备不构成阻塞**——真正的路是 `/dev/uinput`：注册一个虚拟输入设备，写事件进去，再读回。

## 实现：`harness/inputsynth/uinject.c`

流程：

1. `open("/dev/uinput", O_WRONLY)`
2. `UI_SET_EVBIT`（EV_SYN / EV_KEY / EV_ABS）、`UI_SET_KEYBIT(BTN_TOUCH)`、`UI_SET_PROPBIT(INPUT_PROP_DIRECT)`、`UI_SET_ABSBIT(ABS_X/ABS_Y)`
3. `UI_ABS_SETUP` 设坐标范围 0..1000
4. `UI_DEV_SETUP` + `UI_DEV_CREATE`，设备名 `dsh-uinject`
5. 遍历 `/dev/input/event*` 用 `EVIOCGNAME` 找到自己刚建的节点
6. 写 `ABS_X=500` / `ABS_Y=300` / `BTN_TOUCH=1` / `SYN_REPORT`
7. 从该 event 节点读回，打印统计
8. `UI_DEV_DESTROY` 清理

编译（NDK 28.2）：

```sh
NDK=/e/Android/Sdk/ndk/28.2.13676358
$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin/x86_64-linux-android30-clang.cmd \
  -O2 -static -o uinject-x86_64 uinject.c
```

产物 1915664 字节（静态链接）。

## 实测输出

```
OPEN_UINPUT ok fd=3
DEV_CREATED name=dsh-uinject
FIND_EVENT ok /dev/input/event13
READBACK events=4 btn_touch_down=1 abs_x=500 abs_y=300
SYNTH_DONE
```

**4 个事件读回、`BTN_TOUCH` 按下被观测到、坐标就是我们写进去的 500/300。**

## 门禁（10 项，三连绿）

```
R196_GATE PASS=10 FAIL=0 TOTAL=10
DELIVERABLE_R196=PASS      ×3
```

| # | 断言 |
|---|---|
| 1 | uinput 节点存在 |
| 2 | uinput 可打开 |
| 3 | 虚拟设备创建成功 |
| 4 | 设备注册为 input 节点（`/dev/input/event13`）|
| 5 | **事件可读回（events=4）** |
| 6 | **BTN_TOUCH DOWN 被观测到** |
| 7 | **ABS_X=500 与注入值一致** |
| 8 | **ABS_Y=300 与注入值一致** |
| 9 | 注入器正常结束 |
| 10 | 可重复执行（第二次也建得出设备）|

7、8 两项是**值比对**而不是「有事件就行」——防止读到别人的噪声事件。

## 边界

- **执行域：root/su**。App 域对 `/dev/uinput` 是 `uhid_device` 标签，R196 之前测过 `EACCES`。
- 这证明的是 **「合成的触摸事件进入输入子系统」**，不是「系统 UI 收到点击」。事件由 uinput 进内核、input 子系统分发；能否到某个窗口取决于谁在 `/dev/input` 上监听（InputFlinger）。
- 没有验证「注入的事件影响实际界面」——那需要 InputFlinger 接管我们合成的设备（R197 的范围）。
- 不改变 R186 路线 B（无 root 单应用虚拟化）的交付边界。

## 文件

- `harness/inputsynth/uinject.c`（C 源码）
- `scripts/probes/r196_input_synth.sh`（10 项门禁）
