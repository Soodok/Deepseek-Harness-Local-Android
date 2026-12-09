# R233 第六层：IWindowManager 代理生效，卡点推进到组件状态变更

日期：2026-12-08　设备：真机 PLZ110（arm64 / SDK 36）　非 root　域：`u:r:runas_app:s0`

## 一、本轮进展

```
WM_CALL toString params=0        ← 框架在查这个字段
WM_PROXY installed proxy=null    ← toString 返回 null（无害）
WM_CALL hasNavigationBar params=1   ← ★ 上一轮的 NPE 调用点，现在被接住了
HLA_ERR RuntimeException: Unable to start activity ComponentInfo{…}:
        java.lang.SecurityException: Attempt to change component state;
        pid=20497, uid=10338, component=ComponentInfo{com.android.egg/com.android.egg.landroid.DreamUniverse}
LAUNCH mActivities size=1
```

**`hasNavigationBar` 的 NPE 已解决，卡点又往下推了一层。**

## 二、一个猜错的字段名

我上一轮按印象写了 `sWindowManager`，注入失败：

```
WM_PROXY sWindowManager field not found
```

dump 出真名之后才知道是 **`sWindowManagerService`**：

```
F private static WindowManagerGlobal sDefaultWindowManager
F private static IWindowManager sWindowManagerService    ← 真名
F private static IWindowSession sWindowSession
```

**这是本轮第二次「凭印象写 API 名字导致失败」**（上一次是 `handleLaunchActivity` 的 3 参 vs 4 参）。
两次都是 dump 之后才修对。

## 三、代理是怎么接住的

```java
Class<?> wmgC = Class.forName("android.view.WindowManagerGlobal");
// 找 sWindowManagerService（静态字段）
swm.set(null, proxy);
```

代理对 `hasNavigationBar(int)` 返回 `false`（无害默认值），对 void 返回 null。
实测日志 `WM_CALL hasNavigationBar params=1` 证明调用被路由到代理了。

## 四、新卡点：`Attempt to change component state`

```
SecurityException: Attempt to change component state;
  pid=20497, uid=10338,
  component=ComponentInfo{com.android.egg/com.android.egg.landroid.DreamUniverse}
```

`EasterEgg` 的 `MainActivity` 在启动时会去查询/改动 `DreamUniverse`（它的 DreamService）的组件状态。
这个请求最终要经 `PackageManager` 落到 **真实 system_server 的 PMS**，
而我们只是一个 uid 10338 的普通 App，**没有权限改别的 App 的组件状态**。

**这不是「我们的假 AMS 缺失某个对象」，而是「真实 PMS 拒绝我们」——性质完全不同。**
## 五、六层卡点汇总

| 层 | 卡点 | 性质 | 状态 |
|---|---|---|---|
| 1 | 没有 AMS 的 token | 我们能力不足 | ✅ 自造 Binder 解决 |
| 2 | `obtain` 不存在 / `addCallback` private | API 差异 | ✅ 反射解决 |
| 3 | lifecycle / Looper / 异常 | 三假设 | ✅ 全排除 |
| 4 | BasicDreams 无 `<activity>` | 被测对象选错 | ✅ 换 EasterEgg |
| 4b | ClassLoader 空 `DexPathList[[]]` | 参数错误 | ✅ 换 PathClassLoader |
| 5 | `rec.packageInfo` 为 null | 参数错误 | ✅ 造 LoadedApk |
| 6 | `IWindowManager` 为 null | 缺代理 | ✅ 注入 Proxy |
| **7** | **PMS 拒绝改组件状态** | **权限边界（真实系统拒绝）** | ❌ **不可解** |

## 六、为什么第 7 层不可解

前六层的共同点是「**我们的假 AMS 缺东西 / 参数不对**」，都能靠补对象、改参数解决。

第 7 层不同：

```
MainActivity.onCreate
  → 查询 DreamUniverse 组件状态
    → PackageManager.setComponentEnabledSetting
      → binder → system_server 的 PMS
        → 校验：pid=20497 / uid=10338 是否有权改 com.android.egg 的组件
          → 拒绝（除非有 CHANGE_COMPONENT_ENABLED_STATE 权限）
```

**拒绝者是真实系统的权限检查，不是我们缺对象。**

## 七、这条路的完整边界（现在可以说钉死了）

```
✅ Activity 类可以加载
✅ Activity 可以被实例化
✅ ActivityClientRecord 可以生成（mActivities size=1）
✅ onCreate 可以被进入
✅ IWindowManager 的 NPE 可以绕过（注入 Proxy）
❌ Activity.onCreate 里的真实系统交互（PMS 权限检查）过不去
❌ 窗口上屏（需 WMS + AMS 认得的进程）
```

**「创建」这条路已经走到头：自定义对象能补，真实权限补不了。**
## 八、换一个不碰 PMS 的 Activity 会怎样（下一步选项）

`CaptivePortalLogin` / `Traceur` / `SimAppDialog` 这些 APK 里的 Activity 可能不碰 `DreamUniverse`。
如果换它们能过第 7 层，就说明**卡点是「EasterEgg 这个 Activity 的特定行为」而不是「所有 Activity」**——
那仍然有价值，因为它把「Activity 能不能跑」的边界从「全都不能」收窄到「取决于 Activity 自身做什么」。

**本轮没做这个对照**，记为下一步。

## 九、两条方法学教训（本轮新增）

| # | 教训 |
|---|---|
| 1 | **凭印象写字段名/参数个数会连错两次**：`sWindowManager` 真名是 `sWindowManagerService`；`handleLaunchActivity` 是 4 参不是 3 参。两次都是 dump 之后才修对 |
| 2 | **代理只对「我们缺对象」有效，对「真实系统权限拒绝」无效** —— 第 6 层能解决，第 7 层不能 |

## 十、对照实验：换一个不碰 PMS 的 Activity

**假设**：EasterEgg 的 `MainActivity` 会去改 `DreamUniverse` 的组件状态，所以被 PMS 拒；换成不碰这些的 Activity 应该能过。

**换成了 `CaptivePortalLoginActivity`**：

```
LAUNCH_NEWACT ok com.android.captiveportallogin.CaptivePortalLoginActivity@2920e6d
HLA_ERR RuntimeException: Unable to start activity ComponentInfo{...}:
        java.lang.NullPointerException: Attempt to invoke interface method
        'android.os.Bundle android.content.IContentProvider.call(...)'
        on a null object reference
LAUNCH mActivities size=1
```

**PMS 那层过了**（不再报 `Attempt to change component state`），但撞到下一层：`IContentProvider` 为 null。

### 10.1 这说明了什么

| 卡点 | EasterEgg | CaptivePortalLogin |
|---|---|---|
| Activity 创建 | 成功 | 成功 |
| onCreate 进入 | 成功 | 成功 |
| 具体卡点 | **PMS 权限** | **IContentProvider 为 null** |

**「Activity 能不能跑」不是「全都不能」，而是「取决于它 onCreate 里做什么」。**

每换一个 Activity 就往下一层撞一个新的真实系统依赖：

```
PMS 权限 → ContentProvider → （下一个 Activity 可能又是别的）
```

### 10.2 对照实验中间我自己踩的坑

第一次换 CaptivePortal 时报：

```
ClassNotFoundException: Didn't find class "...CaptivePortalLoginActivity"
on path: DexPathList[[zip file "/system/app/EasterEgg/EasterEgg.apk"]]
```

**判据没写错，是代码里残留的硬编码把对照实验搞坏了。**
`rec.packageInfo` 的 `LoadedApk` 里写死了 `EasterEgg.apk`，`ai2.applicationInfo.sourceDir` 也写死了。

**换被测对象的实验，必须同时检查所有写死的地方。** 这与「`sWindowManager` 真名是 `sWindowManagerService`」同类：
凭印象/残留的常量会让实验结论变成假的。

### 10.3 结论

| 说法 | 判定 |
|---|---|
| 「Activity 全都不能创建」 | 错，两个都创建成功了 |
| 「Activity 能完整跑完 onCreate」 | 错，两个都在 onCreate 里撞到真实系统依赖 |
| 「R233 边界 = 创建可以，真实系统交互不行」 | **准确** |