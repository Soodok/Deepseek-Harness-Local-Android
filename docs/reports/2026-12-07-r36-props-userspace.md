# R36：/dev/__properties__ 用户态化 ——达成

日期：2026-12-07　设备：emulator-5570　判据：属性服务走我们的实现

## 结论

容器里的 `setprop` / `getprop` **不再碰宿主属性服务**，走的是 `prop_shim` 的本地存储：

```
PERF 门禁: R36 PASS=8 FAIL=0 TOTAL=8   ×3
```

## 关键发现：注入方式只有一种有效

| 写法 | 结果 |
|---|---|
| `LD_PRELOAD=/data/local/tmp/libprop_shim.so <loader> …` | **无效** —— loader 起 bionic 程序时用 cleaner 代跑，宿主 LD_PRELOAD 不参与 |
| `DSH_BINDER_SHIM=/data/local/tmp/libprop_shim.so <loader> …` | **有效** —— loader 会把它转成 `LD_PRELOAD` 交给 cleaner 的 exec |

这是本轮第一个探针白跑的原因（`setprop: not found` 那个也是路径问题：容器里必须写 `/system/bin/setprop`）。

## 实测

```
==RESET_HOST_PROP
(空)                                  # 先把宿主 dsh.test 清空
==WITH_SHIM
SET_RC=0
99                                    # getprop 读回 99
==PROPFILE
dsh.test=99                           # 落在我们自己的文件里
==HOST_AFTER
(空)                                  # 宿主属性没被改
```

## 门禁 8 项（`scripts/probes/r36_props.sh`）

| # | 断言 | 依据 |
|---|---|---|
| 1 | `setprop` 返回 0 | `RC=0` |
| 2 | `getprop` 读回原值 | 输出 `v1` |
| 3 | 值落到属性文件 | `props.txt` 有 `dsh.k1=v1` |
| 4 | **宿主属性未被污染** | `getprop dsh.k1` 为空 |
| 5 | 未设的属性返回空 | `getprop dsh.notset` 为空 |
| 6 | 同名可覆盖 | 写 v2 后读回 v2 |
| 7 | `ro.*` 被拒绝 | 返回非 0 |
| 8 | `ro.*` 未落盘 | 文件里没有 `ro.dsh=` |

连续 3 次 `R36 PASS=8 FAIL=0 TOTAL=8`。

## 边界（说清楚）

- 这个 shim 是**给测试用**的本地属性存储，不是完整的属性服务：
  它只读 `UB_PROP_FILE`，不实现序列号、不实现 `property_info` 的权限上下文、不支持 `on property:` 的跨进程通知；
- 真实 Android 属性服务在 `init` 里，通过共享内存 + `__system_property_area__` 通信；
  我们**没有**替换那一层，只是让容器里的工具把属性调用重定向到自己的文件；
- 之前实测确认：不注入时容器里的 `setprop` 会直接写进**宿主**属性（`getprop dsh.r36` 在宿主侧读到 1），
  这才是「/dev/__properties__ 未用户态化」的真实表现。
