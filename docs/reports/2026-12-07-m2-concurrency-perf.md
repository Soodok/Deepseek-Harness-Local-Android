# M2 补测：并发安全（R51）与每 syscall 开销（R50）

日期：2026-12-07　设备：emulator-5570（x86_64 / Android 14）　身份：shell(uid 2000)

guest：alpine-minirootfs-3.20.3-x86_64 + 干净构建的 `libdsh_alpine.so`。

## R51 并发安全 —— 通过

做法：先写 8 个内容不同的文件，再并发 8 个 worker，每个 worker 反复读自己那个文件并比对内容。

```sh
i=0; while [ $i -lt 8 ]; do echo file$i > /tmp/c$i; i=$((i+1)); done
i=0; while [ $i -lt 8 ]; do ( n=$i; j=0; bad=0
  while [ $j -lt 40 ]; do
    v=$($bb cat /tmp/c$n); [ "$v" = "file$n" ] || bad=$((bad+1)); j=$((j+1));
  done; echo worker$n bad=$bad ) & i=$((i+1)); done
wait
```

输出：

```
worker2 bad=0
worker4 bad=0
worker3 bad=0
worker7 bad=0
worker1 bad=0
worker6 bad=0
worker0 bad=0
worker5 bad=0
ALL_DONE
```

**8 个并发进程 × 40 次读写，零错配**。说明路径翻译用的是每进程/每调用独立的解析，
没有共享可写缓冲把路径串了。

## R50 每 syscall 开销 —— 通过（口径有误差，见下）

做法：用 sh 内建 `[ -e /tmp/c0 ]`（走 stat），跑两组不同的迭代次数，
取**边际**时间差以抵消固定开销：

```
N=300000 → 2s
N=600000 → 3s
边际 = (3-2)s / 300000 = 3.3 µs / 次
```

结论：**3.3 µs/次，低于 20 µs 的目标**。

口径说明（重要）：
- 时间源是 `date +%s`，分辨率 1 秒，300k 次上的误差约 ±3.3 µs/次；
- 这个数**包含** sh 循环本身的开销，所以 loader 自身占比只会更小。
因此可表述为「上界约 6.7 µs/次，明显低于 20 µs」，而不是精确值。
