# R197 改判：事件已进入 InputDispatcher，卡在「无可接收窗口」

日期：2026-12-10　设备：emulator-5570（Android 16 / SDK 36 / dsh34 AVD）

## ★ 推翻上一轮的 blocked 理由

上一轮我写「Dispatcher 未接管」，依据是 `dumpsys input | grep -c dsh-uinject` 在 Dispatcher 段返回 0。
**那个判断是错的** —— 这是同一个错误的第三次：**「某处 grep 不到」不等于「没发生」**。

## 决定性证据

```
mLastTouchEvents: 18:NotifyMotionArgs(id=966519763, eventTime=2812624858000,
  deviceId=18, source=TOUCHSCREEN, action=DOWN, pointerCount=1
  pointers={0: id=0 x=539.5 y=683.3 pressure=1.0}, flags=0x0...
```

```
RecentQueue: length=10
  DeviceResetEvent(deviceId=18), policyFlags=0x00000000, age=5075ms
  ConfigurationChangedEvent(), policyFlags=0x00000000, age=5075ms
  MotionEvent(deviceId=18, eventTime=2812624858000, source=TOUCHSCREEN,
    displayId=0, action=DOWN, ..., x=539.5 y=683.3)
```

**`mLastTouchEvents` 是 `InputDispatcher` 自己的字段**，`RecentQueue` 也是。
我们的合成事件（deviceId=18）确实被 Dispatcher 接收并记录了。

## 链路现状

```
/dev/uinput 写事件         ✅ R196
    ↓
EventHub 识别设备         ✅ 25/14（两轮不同 id，每次重建设备）
    ↓
InputDispatcher 接收      ✅ 本轮（mLastTouchEvents + RecentQueue）
    ↓
分发给窗口                 ❌ 无证据
```

## 为什么分不到窗口

`dumpsys input` 里唯一的通道是：

```
195: channelName='PointerEventDispatcher0 (server)'
     status=NORMAL, monitor=true, responsive=true
```

**`monitor=true` 表示它只观察、不接收。** 没有 touchable 的应用窗口覆盖坐标 (539.5, 683.3)。

`TouchedWindow` / `focusedWindowHandle` 全部为空。

## 改判后的 blocked 理由

| | 旧理由 | 新理由 |
|---|---|---|
| R197 | Dispatcher 未接管 | **事件已进入 Dispatcher，但目标坐标上没有可接收的窗口** |

新理由**可反证**：如果 (539.5, 683.3) 处存在真实应用窗口，事件会被分发过去。

## 与其它轮次的关系

R197 的最后一环需要窗口，而窗口需要 `SurfaceComposerClient`（platform 私有 API）
或 `ASurfaceControl_createFromWindow`（需要已有 window）—— 正是 R198/R199/R200/R211/R212 已 deferred 的那条路。

所以 **R197 与那 5 条构成同一条链的下游**，一并受同一个域墙阻断。

## 复现

```sh
adb push harness/inputsynth/uinject-x86_64 /data/local/tmp/uinject
adb shell chmod 755 /data/local/tmp/uinject
adb shell su 0 '/data/local/tmp/uinject --hold 14 &'
adb shell su 0 'sleep 5; dumpsys input | grep mLastTouchEvents'
```

## 教训（第三次同类）

判「某环节没发生」时，**不能只在一处 grep**。应该找该环节**自己的状态字段**：

- EventHub 有 `EventHub Devices: [N]`
- InputDispatcher 有 `mLastTouchEvents` / `RecentQueue`
- 窗口分发有 `TouchedWindow` / `focusedWindowHandle`

每一层都有独立可查的状态，查对字段才知道走到哪一层。
