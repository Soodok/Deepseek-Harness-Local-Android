# 真机（arm64 / 非 root）跑 M3 与 M7 矩阵：两处夹具问题 + 一处本地化假红

日期：2026-12-10　设备：真机 PLZ110 / arm64-v8a / uid 2000（非 root）

## 结果

```
M3_MATRIX PASS=14 FAIL=0 TOTAL=14   真机首次跑通
M7_MATRIX PASS=10 FAIL=0 TOTAL=10   真机（App 域 run-as）跑通
M7_MATRIX PASS=10 FAIL=0 TOTAL=10   模拟器未退化
```

过程中修了三处，都是「夹具/判据」问题，不是能力问题。

## 一、`adb push` 不保留执行位 → M3 直接 PRECHECK_FAIL

```
PRECHECK_FAIL INIT not executable (try: chmod 755 /data/local/tmp/miniinit)
```

根因：仓库里的 `miniinit` 是 644，`adb push` 保留源权限，落到 `/data/local/tmp` 后不可执行。

改法：`bootstrap_device.sh` 增加一段「设备侧补执行位」：

```sh
step '设备侧补执行位'
A shell "chmod 755 /data/local/tmp/r171.sh /data/local/tmp/r203.sh /data/local/tmp/r8gate.sh /data/local/tmp/miniinit /data/local/tmp/*.sh 2>/dev/null; true"
```

并把 `m2_matrix.sh` / `m3_matrix.sh` / `m7_matrix.sh` 一并纳入下发清单。

## 二、`m7_matrix.sh` 把日志写死在 `/data/local/tmp` → App 域全红

`run-as` 进 App 域后写不了 `/data/local/tmp`，10 项全 FAIL：

```
grep: /data/local/tmp/m7_matrix.log: No such file or directory
M7_MATRIX PASS=0 FAIL=10 TOTAL=10
```

改法：`OUT=${OUT:-/data/local/tmp/m7_matrix.log}`，真机改传 `OUT=files/m7m.log`。

## 三、`app_name` 断言写死英文 → 中文 ROM 上假红（本地化坑）

```
want 'resource app_name'  'value=Basic Daydreams'
```

真机上解析出来是中文（中文 ROM 的 `values-zh-rCN`），于是这一项红、其余 9 项绿：

```
FAIL: resource app_name
M7_MATRIX PASS=9 FAIL=1 TOTAL=10
```

**这是判据的问题，不是资源解析的问题。** 改断言资源 ID（aapt 分配、与语言无关）：

```sh
want 'resource app_name'  'app_name id=0x7f050000'
```

改后双设备均 10/10。

## 教训

1. **同一份判据在两种 ROM 语言下结论可能相反** —— 断言文案就是断言本地化，断言 ID 才是断言资源。
2. 夹具问题（执行位、写权限）会整片压红，看失败形态应先分流：整片红多半是前置，单点红才查逻辑。
3. 这次是**假红**（判据过严），与之前修的**假绿**（判据过宽）方向相反，但同样属于判据缺陷。
