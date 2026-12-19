// dsh-alpine —— Android 免 root 跑完整 Linux 用户态的 seccomp 加载器
//
// ============================================================================
// 版权与许可（MIT）
// ============================================================================
//
// Copyright (c) 2026 Soodok
// SPDX-License-Identifier: MIT
//
// 本文件按 MIT License 发布，与 DSH Mobile 仓库根的 LICENSE 一致：
//
//   Permission is hereby granted, free of charge, to any person obtaining a copy
//   of this software and associated documentation files (the "Software"), to deal
//   in the Software without restriction, including without limitation the rights
//   to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//   copies of the Software, and to permit persons to whom the Software is
//   furnished to do so, subject to the following conditions:
//
//   The above copyright notice and this permission notice shall be included in
//   all copies or substantial portions of the Software.
//
//   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//   IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//   FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//   AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//   LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//   OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
//   THE SOFTWARE.
//
// 完整许可文本见仓库根目录 LICENSE。第三方组件许可证见 NOTICE。
//
// 本软件**不是安全沙箱**：单进程设计，目标是性能与兼容性，而非隔离不可信代码。
//
// ----------------------------------------------------------------------------
// 来源说明
// ----------------------------------------------------------------------------
//
// 本文件为从零手写的独立实现，**不含** TAWC / tawcroot / PRoot / QEMU / LXC /
// Termux 补丁的任何代码。仅阅读公开文档和 ABI 规范理解设计约束（例如
// 「静态链接 + 固定基址让 IP 白名单跨 re-exec 生效」这类前提）。
// 后续改动请保留来源说明，不引入与本文件许可不兼容的第三方代码。
//
// ============================================================================
//
// 版本演进（v11 起的关键改动）：
//   - freestanding + 固定基址(0x2000000000) + 内核自我重执行(execveat AT_EMPTY_PATH)
//     => PID 不变、CLONE_VM 子进程安全、不再需要 fork+wait
//   - PT_LOAD 段改文件映射零拷贝（不再 memcpy 整个镜像）
//   - /proc /sys /dev 前缀透传给宿主（等价 proot -b，无需 root）
//   - /proc/self/exe 回 guest 路径；任意目录 bind 映射（-m guest:host，可重复）
//   - 相对符号链接按链接所在目录解析（npm 的 #!/usr/bin/env node 链）
//
// 基准（同设备同脚本，中位数）：exec 1.53ms vs proot 2.33ms；
//   io/stat/dir/write 快 15~40 倍，getpid 持平。
//
// 本文件为从零手写的独立实现，**不含** TAWC/tawcroot/proot 等任何第三方代码。
// 仅阅读 TAWC 的公开文档以理解设计约束（如「静态链接 + 固定基址让 IP 白名单
// 跨 re-exec 生效」这类前提），未复制其源码。改动本文件时请保留这条说明。
//
// 最初版本（v7）说明：fork 出的子进程全程只用 raw syscall（不碰 bionic libc）
//
// 完整机制链（全部经本机实测得出）：
//   1. seccomp 过滤器跨 fork/execve 存活；SIGSYS handler 会被 execve 重置，但会被 fork 继承。
//   2. guest 的 musl ld 启动后接管 TLS（TPIDR_EL0），此后同进程内任何 bionic libc 调用都会崩
//      → 所以 handler 里不能有 libc；fork 出的子进程里也不能有 libc。
//   3. 因此：父进程（bionic TLS 正常）预先读好 interp/guest 镜像到静态缓冲；
//      fork 后子进程只用 raw6 + 手写字节循环完成 mmap/拷贝/建栈/跳转。
#define _GNU_SOURCE
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <ucontext.h>
#include <unistd.h>
#include <limits.h>
#ifndef PATH_MAX
#define PATH_MAX 4096
#endif
static void cache_drop(void);   // R60：符号链接解析缓存失效（定义在文件后部）
static int  rcache_off(void);   // R60：DSH_RCACHE=0 时绕过缓存（A/B 对照）

// ============================================================================
// 架构抽象层（原作者只支持 aarch64；为在 x86_64 模拟器上验证而抽象）
// ============================================================================
// 为什么只抽「不影响 aarch64 产物」的部分：
//   真机 arm64 是唯一交付目标，aarch64 那份 BPF 树必须**逐字节保持不变**。
//   所以这里只引入条件编译，不重排任何 aarch64 代码路径。
//
// 移植时必须同时满足的三件事（缺一即启动即挂、无任何输出）：
//   1) ET_EXEC + 固定基址 + 无 PIE —— IP 白名单靠比对固定高 32 位识别自己的桩
//   2) raw6 的参数寄存器映射正确（x86_64 的第 4 个参数必须进 r10 而非 rcx，
//      因为 rcx 被 syscall 指令本身用作返回地址）
//   3) cBPF 头的「arch 校验 + instruction_pointer 高 32 位白名单」一条都不能漏
//      —— 漏了 IP 白名单会让 handler 内部的裸 svc 被自己的 filter 再 TRAP 一次，
//         形成嵌套 SIGSYS，内核按致命错误处理（详见 docs/pitfalls.md 第 27 条）
#if defined(__aarch64__)
#define DSH_ARCH_AARCH64 1
#define DSH_AUDIT_ARCH AUDIT_ARCH_AARCH64
#define DSH_LOADER_BASE_HI 0x20u
#define DSH_SYSCALL_INSN_LEN 4          /* svc #0 */
#elif defined(__x86_64__)
#define DSH_ARCH_X86_64 1
#define DSH_AUDIT_ARCH AUDIT_ARCH_X86_64
#define DSH_LOADER_BASE_HI 0x20u        /* 同样固定在 0x2000000000 */
#define DSH_SYSCALL_INSN_LEN 2          /* syscall */
#else
#error "dsh_alpine: 只支持 aarch64 与 x86_64"
#endif

// DSH Alpine Loader v11 —— 免 root 跑 Linux（seccomp + 自我重执行）
// 功能对齐 proot，全部 7 项基准均快于 proot 5.1.107
// ================= v10：freestanding 兼容层 =================
// 自我重执行要求 loader 全程不依赖 bionic libc：
//   1) 内核 execve 后 SIGSYS 处置被重置，bionic 的动态链接器/静态启动代码
//      在到达我们的 handler 之前就可能触发被 trap 的 syscall → 直接 SIGSYS 杀进程
//      （实测静态 bionic 版 rc=159 Bad system call）。
//   2) 因此必须 freestanding：自定义 _start、全程裸 svc 桩、无 libc。
//
// 本文件原本的 libc 依赖只有 7 处（printf×6 / memset×1 / sigaction×1 /
// sigemptyset×1 / prctl×1 / open×1 / strerror×2），全部在此替换为裸实现。

static void find_stub(void);
static long loader_probe(const char *gpath);
static long resolve_in_rootfs(const char *in, char *out);
static int guest_abs_path(long dfd, const char *path, char *out);
static int guest_resolve_follow(const char *in, char *out, int follow_last);
// open 的 O_NOFOLLOW 与 struct stat::st_mode 偏移是架构相关的（asm-generic vs x86_64）
#if defined(DSH_ARCH_AARCH64)
#define LDR_O_NOFOLLOW  0x8000      /* 0100000 */
#define LDR_ST_MODE_OFF 16          /* st_dev, st_ino, st_mode */
#else
#define LDR_O_NOFOLLOW  0x20000     /* 0400000 */
#define LDR_ST_MODE_OFF 24          /* st_dev, st_ino, st_nlink(8), st_mode */
#endif

static int is_proc_self_exe(const char *p);
long loader_preload(const char *gpath, char **gargv, char **genvp, int full);

// 裸 syscall 桩（已在下方 raw6 定义，这里先声明供兼容层使用）
__attribute__((naked, noinline)) long raw6(long n, long a, long b, long c, long d, long e, long f);

#if defined(DSH_ARCH_X86_64)
// x86_64 的信号返回桩（sa_restorer）。内核从这里恢复被中断的上下文。
// 必须自己写：aarch64 的通用 ABI 有 VDSO 版 restorer，x86_64 没有，
// 且 `sa_flags` 里给了 SA_RESTORER 就必须给出有效地址，否则 handler 返回即跳 0。
//   __NR_rt_sigreturn = 15
void __dsh_rt_sigreturn(void);
__asm__(
    ".text\n"
    ".p2align 4\n"
    ".globl __dsh_rt_sigreturn\n"
    ".hidden __dsh_rt_sigreturn\n"
    ".type __dsh_rt_sigreturn,@function\n"
    "__dsh_rt_sigreturn:\n"
    "  movq $15, %rax\n"
    "  syscall\n"
    ".size __dsh_rt_sigreturn, .-__dsh_rt_sigreturn\n");
#endif

static void ldr_write(const char *s, int len) {
    raw6(SYS_write /*SYS_write*/, 2, (long)s, len, 0, 0, 0);
}

// 判断是否是 /proc/self/fd/<N> 或 /proc/<pid>/fd/<N>（readlink 目标是打开的 fd）
static int is_proc_self_fd(const char *p) {
    if (!p) return 0;
    static const char pre[] = "/proc/";
    unsigned k = 0;
    while (pre[k]) { if (p[k] != pre[k]) return 0; k++; }
    // 只接受 self / thread-self / 自身 pid（拒绝宿主 /proc/<pid>/fd 绕过隔离）
    const char *q = p + k;
    if (q[0] == 's' && q[1] == 'e' && q[2] == 'l' && q[3] == 'f') q += 4;
    else if (q[0] == 't' && q[1] == 'h' && q[2] == 'r' && q[3] == 'e' && q[4] == 'a' &&
             q[5] == 'd' && q[6] == '-' && q[7] == 's' && q[8] == 'e' && q[9] == 'l' && q[10] == 'f') q += 11;
    else {
        if (*q < '0' || *q > '9') return 0;
        long pid = 0;
        while (*q >= '0' && *q <= '9') { pid = pid * 10 + (*q - '0'); q++; }
        if (pid != raw6(SYS_getpid, 0, 0, 0, 0, 0, 0)) return 0;
    }
    static const char fd[] = "/fd/";
    for (k = 0; fd[k]; k++) if (q[k] != fd[k]) return 0;
    q += k;
    if (*q < '0' || *q > '9') return 0;
    return 1;
}
static int ldr_strlen(const char *s) { int n = 0; while (s[n]) n++; return n; }
static void ldr_puts(const char *s) { ldr_write(s, ldr_strlen(s)); }

// 带一个 long 数字的日志（替代 printf）
static void ldr_log1(const char *tag, long v, int base) {
    char b[128]; int k = 0;
    while (*tag && k < 100) b[k++] = *tag++;
    char d[24]; int c = 0; unsigned long x; int neg = 0;
    if (v < 0) { neg = 1; x = (unsigned long)(-v); } else x = (unsigned long)v;
    if (!x) d[c++] = (char)48;
    else { while (x) { int dig = (int)(x % (unsigned long)base);
                       d[c++] = (char)(dig < 10 ? 48 + dig : 87 + dig); x /= (unsigned long)base; } }
    if (neg) d[c++] = (char)45;
    while (c) b[k++] = d[--c];
    b[k++] = (char)10;
    raw6(SYS_write, 2, (long)b, k, 0, 0, 0);
}
static int g_dbg; /* tentative definition；真正的赋值在 ldr_main 里 */
static void ldr_log2(const char *tag, long v1, const char *mid, long v2) {
    char b[160]; int k = 0;
    while (*tag && k < 60) b[k++] = *tag++;
    char d[24]; int c = 0; unsigned long x = (unsigned long)(v1 < 0 ? -v1 : v1); int neg = v1 < 0;
    if (!x) d[c++] = (char)48; else { while (x) { d[c++] = (char)(48 + x % 10); x /= 10; } }
    if (neg) d[c++] = (char)45;
    while (c) b[k++] = d[--c];
    while (*mid && k < 110) b[k++] = *mid++;
    c = 0; x = (unsigned long)(v2 < 0 ? -v2 : v2); neg = v2 < 0;
    if (!x) d[c++] = (char)48; else { while (x) { d[c++] = (char)(48 + x % 10); x /= 10; } }
    if (neg) d[c++] = (char)45;
    while (c) b[k++] = d[--c];
    b[k++] = (char)10;
    raw6(SYS_write, 2, (long)b, k, 0, 0, 0);
}

// 裸实现的 memset（编译器的 builtin 也会被 -fno-builtin 关掉）
static void *ldr_memset(void *p, int c, unsigned long n) {
    unsigned char *q = (unsigned char *)p;
    while (n--) *q++ = (unsigned char)c;
    return p;
}

// SIGSYS handler 安装（裸 rt_sigaction）
// aarch64 kernel struct sigaction: { handler; flags; restorer; mask[2] }  (mask 实际 128 字节)
static int ldr_sigaction_sigsys(void (*h)(int, void *, void *)) {
    char sa[256];
    ldr_memset(sa, 0, sizeof(sa));
    *(unsigned long *)(sa + 0)  = (unsigned long)h;
    // ★不设 SA_ONSTACK（v1.6.16）。
    //
    //   sigaltstack 是**线程局部**的，而本 loader 只在主线程调过一次
    //   sigaltstack()。带上 SA_ONSTACK 后，clone 出来的工作线程没有自己的
    //   altstack —— 内核会退化到用该线程的普通栈，但更糟的是**所有线程共用
    //   同一份全局 sigstk 缓冲**：两个线程同时触发 SIGSYS 时，两套 handler
    //   栈帧落在同一块内存上互相覆盖，直接 SIGSEGV。
    //
    //   实测（Alpine gcc 编的 ripgrep，容器内跑 --json）：
    //     · 真 chroot：多线程 30/30 全过
    //     · 本 loader（带 SA_ONSTACK）：多线程 30 次挂 19 次
    //     · 本 loader（去掉 SA_ONSTACK）：见下方探针断言
    //   单线程 100% 正常，多线程才挂 —— 典型的共用 altstack 竞态。
    //
    //   handler 自身最深的栈帧只有 PATH_MAX(4KB) 级别，而 musl 线程默认栈
    //   是 MB 级，直接用线程自己的栈完全够用，不需要 altstack。
#if defined(DSH_ARCH_AARCH64)
    *(unsigned long *)(sa + 8)  = 4UL | 0x40000000UL;   // SA_SIGINFO | SA_NODEFER
    *(unsigned long *)(sa + 16) = 0;                     // aarch64 用 VDSO，restorer 留空
#else
    // ★★x86_64 **必须**填 restorer，否则 handler 一返回就是 SIGSEGV。
    //
    //   内核在 x86_64 上从 `sa->sa_restorer` 取返回路径；不给（=NULL）时，
    //   handler 执行完跳过去就落在地址 0 —— 表现为
    //       --- SIGSEGV {si_signo=SIGSEGV, si_code=SI_KERNEL, si_addr=NULL} ---
    //   strace 只显示「SIGSYS 之后紧跟 SIGSEGV」，极易误判成 handler 内部
    //   某处解引用了空指针（我为此绕了很久：改段属性、改 sigaltstack 布局、
    //   改寄存器写回，全无效果）。
    //
    //   aarch64 不用填是因为通用 ABI 有 VDSO 版 restorer；x86_64 没有。
    //   restorer 必须自己写一段裸汇编：mov $SYS_rt_sigreturn,%rax; syscall。
    *(unsigned long *)(sa + 8)  = 4UL | 0x40000000UL | 0x04000000UL; /* |SA_RESTORER */
    *(unsigned long *)(sa + 16) = (unsigned long)__dsh_rt_sigreturn;
#endif
    return (int)raw6(SYS_rt_sigaction /*SYS_rt_sigaction*/, 31 /*SIGSYS*/, (long)sa, 0, 8, 0, 0);
}

// ★忽略 TTY 作业控制类信号（v0.1.23）。
//
// 症状：交互终端里执行任何外部命令后出现 `[1]+ Stopped`，此后输入只回显不执行。
//
// 取证（模拟器 x86_64 最终包）：被停进程 /proc/<pid>/syscall 是
//   16(ioctl) 0x5410(TIOCSPGRP)，/proc/<pid>/wchan 是 do_signal_stop
//   → 作业在把前台进程组交还 shell 时收到 SIGTTOU 而停止。
//   ps 里 shell 是 S<s+、作业是 T<；同一会话 `set +m` 后连续 18 条外部命令
//   0 次 Stopped（但 bash 的 -i 会重新打开 monitor，profile 里设不住）。
//
// 为什么在 loader 里做、而不是只改 PTY 启动处：bash 会为作业重置信号处置，
//   只设一次不足以覆盖后续 fork；这里同时做两件事 ——
//   (1) loader 启动时把这三个信号设成 SIG_IGN（忽略态由 fork/exec 继承）；
//   (2) 拦住 guest 对这三个信号的 rt_sigaction，直接回 0，不让它改回默认。
// 与 SIGSYS 的处理方式同源（见 rt_sigaction 分支里的说明）。
// 代价：Ctrl-Z 不再挂起作业。本 runtime 没有真正的终端前台语义，
//   用户要停就关终端，这个交换是值得的。
// 信号号在 x86_64 与 aarch64 上一致：TSTP=20 TTIN=21 TTOU=22。
static void ldr_reset_signals(void) {
    unsigned long empty = 0;
    raw6(SYS_rt_sigprocmask, 2 /*SIG_SETMASK*/, (long)&empty, 0, 8, 0, 0);
    char sa[256];
    for (long sig = 1; sig <= 64; sig++) {
        if (sig == 9 || sig == 19 || sig == 31) continue;
        ldr_memset(sa, 0, sizeof(sa));
        raw6(SYS_rt_sigaction, sig, (long)sa, 0, 8, 0, 0);
    }
}

static void ldr_ignore_job_signals(void) {
    char sa[256];
    ldr_memset(sa, 0, sizeof(sa));
    *(unsigned long *)(sa + 0) = 1UL;   // SIG_IGN
    raw6(SYS_rt_sigaction, 20 /*SIGTSTP*/, (long)sa, 0, 8, 0, 0);
    raw6(SYS_rt_sigaction, 21 /*SIGTTIN*/, (long)sa, 0, 8, 0, 0);
    raw6(SYS_rt_sigaction, 22 /*SIGTTOU*/, (long)sa, 0, 8, 0, 0);
}

#define PR_SET_NO_NEW_PRIVS 38
#define PR_GET_SECCOMP 21
static int ldr_prctl(int op, unsigned long a2, unsigned long a3, unsigned long a4, unsigned long a5) {
    return (int)raw6(SYS_prctl /*SYS_prctl*/, op, (long)a2, (long)a3, (long)a4, (long)a5, 0);
}


// struct stat 的 st_mode 偏移是架构相关的：
//   aarch64 = 16，x86_64 = 24（st_size 两者都是 48）
#if defined(DSH_ARCH_AARCH64)
#define ST_MODE_OFF 16
#else
#define ST_MODE_OFF 24
#endif

static int g_rootfs_fd = -1;
static void ensure_rootfs_fd(void);  // fwd decl
static volatile long g_hits, g_execs;
// [prof] 按 syscall 号分桶计数（仅用于性能分析，编译后在退出时打印）
static volatile long g_nr_cnt[512];
// R44：落到 default 分支（未写 case，直接透传）的 syscall 计数 —— 这才是「缺口」
static volatile long g_pthru_nr[512];
// 守卫命中统计：重入守卫把某个 syscall 直接判成 -EPERM 的次数。
// 正常情况恒为 0 —— 一旦非 0，说明外层 seccomp 拦了我们重发的某个
// syscall（历史上依次是 poll(7)、select(23)、fork(57)，都已在上面
// 翻译成 ppoll / pselect6 / clone）。进程退出时打到 stderr 的 [GUARD] 行。
static volatile long g_guard_hits;
static volatile long g_guard_nr[512];

#if defined(DSH_ARCH_AARCH64)
__attribute__((naked, noinline)) long raw6(long n, long a, long b, long c, long d, long e, long f) {
    __asm__ volatile(
        "mov x8,x0\n mov x0,x1\n mov x1,x2\n mov x2,x3\n mov x3,x4\n mov x4,x5\n mov x5,x6\n svc #0\n ret\n");
}
#else
// x86_64 SysV 入参：rdi,rsi,rdx,rcx,r8,r9，第 7 个在 8(%rsp)
// 内核 syscall ABI：rax=nr，rdi,rsi,rdx,r10,r8,r9
//   ★d 必须进 r10 而不是 rcx —— syscall 指令用 rcx 存返回地址
//   ★顺序耦合：先把 nr 存进 rax（rdi 一改就丢），先搬 e(r8) 再读 f(r9)
//   ★必须用**文件级**裸汇编：内联汇编里 %rdi 会被当操作数占位符，
//     报 "invalid % escape"
__asm__(
    ".text\n"
    ".p2align 4\n"
    ".globl raw6\n"
    ".hidden raw6\n"
    ".type raw6,@function\n"
    "raw6:\n"
    "  movq %rdi, %rax\n"
    "  movq %rsi, %rdi\n"
    "  movq %rdx, %rsi\n"
    "  movq %rcx, %rdx\n"
    "  movq %r8,  %r10\n"
    "  movq %r9,  %r8\n"
    "  movq 8(%rsp), %r9\n"
    "  syscall\n"
    "  ret\n"
    ".size raw6, .-raw6\n");
__attribute__((noinline, used)) long raw6(long n, long a, long b, long c, long d, long e, long f);
#endif
static unsigned long g_stub_ip;
static void find_stub(void) {
#if defined(DSH_ARCH_AARCH64)
    unsigned int *p = (unsigned int *)((unsigned long)raw6 & ~3UL);
    for (int i = 0; i < 48; i++)
        if (p[i] == 0xD4000001u) { g_stub_ip = (unsigned long)&p[i] + 4; return; }
#else
    // x86_64 的 syscall 是 2 字节 `0F 05`；内核上报的 instruction_pointer 是
    // 该指令**之后**的地址，所以取 i+2（与 aarch64 的 svc+4 语义一致）。
    unsigned char *p = (unsigned char *)((unsigned long)raw6 & ~1UL);
    for (int i = 0; i < 96; i++)
        if (p[i] == 0x0F && p[i + 1] == 0x05) { g_stub_ip = (unsigned long)&p[i] + 2; return; }
#endif
}

// ===== 硬件 GPU 桥：无 filter 的 cleaner 进程 =====
// 为什么必须要它：
//   Android 的硬件 GPU 只能通过 bionic（linker64 + libc.so + libEGL_adreno）拿到，
//   musl 装不了这些库（实测 dlopen libc++.so 报 __register_atfork 符号缺失）。
//   而 bionic 的 linker64 不知道 seccomp 的存在、不会重装 SIGSYS handler，
//   只要进程带着我们的 filter，它第一个被 TRAP 的 syscall 就直接按默认动作
//   把进程杀掉（实测 status=31 Bad system call）。
//   → 唯一出路：让一个**不带 filter** 的进程去 exec bionic 程序。
//   seccomp filter 一旦装上就不可移除，且 fork 会继承，所以这个 cleaner 必须在
//   loader 第一次 install_filter() **之前** fork 出来。
//   实测（spawner 端到端）：父进程 PR_GET_SECCOMP=2（带 filter），cleaner
//   PR_GET_SECCOMP=0（干净），cleaner 跑的 bionic 程序拿到
//   GL_RENDERER = Adreno (TM) 840 —— 硬件 GPU 可用。
//   注：cleaner 代跑意味着 bionic 程序的 PID 与容器进程不同（exec 语义变化），
//   对图形/计算类程序无影响，但对依赖 $ 的脚本有影响，属已知边界。
// ★cleaner 走「AF_UNIX 抽象 socket」而不是继承 fd。
//   为什么不用 pipe+dup3 固定 fd 号：实测 busybox sh 起子进程后，198/199
//   在高位 fd 上直接消失（/proc/self/fd/198 → ENOENT），自我重执行与
//   sh 的子进程管理都会把它们关掉，探活与写入全部失败。
//   抽象命名空间 socket（sun_path[0]==0）不落文件系统、进程退出自动回收、
//   按 uid 隔离，且每次 connect 都是新 fd，不受任何 close_fds 影响。
#define CLEANER_SOCK_PREFIX "dsh-cleaner-"
// ★cleaner 请求里 argv/env 的条数上限。
//   数组大小与判断阈值**必须由同一个宏派生**：我做过一次「只改数组不改阈值」
//   的反向验证，结果是 `ev[128]` 里写到下标 255 —— 指针越过数组末尾，
//   把栈上的 av[] 一起踩坏，出现 `ARGV=90` 且环境变量被当成参数的怪象。
//   生产代码里两者一旦不同步就是栈溢出，所以这里用一个宏统一。
#define ARGV_MAX 63
#define ENV_MAX  255

struct ldr_sockaddr_un { unsigned short sun_family; char sun_path[108]; };
// aarch64 Linux 上这些结构的布局（全部按 8 字节对齐，指针/size_t 都是 8 字节）
struct ldr_iovec { void *base; unsigned long len; };
struct ldr_cmsghdr { unsigned long len; int level; int type; };
struct ldr_msghdr {
    void *name; unsigned int namelen; unsigned int pad0;
    struct ldr_iovec *iov; unsigned long iovlen;
    void *control; unsigned long controllen;
    int flags; unsigned int pad1;
};
static int g_cleaner_on;
static long g_cleaner_pid;
static char g_cleaner_name[112];   // ★必须只算一次：getpid() 在父子进程里不同
static int  g_cleaner_namelen;
static int  g_cleaner_addrlen;        // cleaner 的 pid：它原地 exec 后 PID 不变，父进程直接 wait4 它
static char **g_envp_for_cleaner; // 容器 envp（fork 时已复制进子进程地址空间）

// 生成抽象 socket 名（用 uid 隔离多实例）
static int cleaner_sockname(char *out) {
    // 名字 = <prefix><uid>-<pid>，保证同机多实例、崩溃残留都互不干扰
    long uid = raw6(SYS_getuid /*getuid*/, 0, 0, 0, 0, 0, 0);
    char num[16]; int n = 0;
    if (uid == 0) num[n++] = '0';
    else { char t[16]; int k = 0; long u = uid; while (u) { t[k++] = (char)('0' + (u % 10)); u /= 10; }
           while (k) num[n++] = t[--k]; }
    // out 只装名字字符（不含前导 NUL，前导 NUL 由调用方放到 sun_path[0]）
    int p = 0;
    const char *pre = CLEANER_SOCK_PREFIX;
    for (int i = 0; pre[i]; i++) out[p++] = pre[i];
    for (int i = 0; i < n; i++) out[p++] = num[i];
    out[p++] = '_';
    long pid = raw6(SYS_getpid /*getpid*/, 0, 0, 0, 0, 0, 0);   // ★仅在 fork 前调用
    char pt[16]; int k2 = 0;
    if (!pid) pt[k2++] = '0';
    while (pid) { pt[k2++] = (char)('0' + (pid % 10)); pid /= 10; }
    while (k2) out[p++] = pt[--k2];
    return p;   // 名字字符数
}

// 扫 /proc/net/unix 找任意一个同前缀的 cleaner，成功返回名字长度。
//
// ★两个致命细节（都是实测踩出来的）：
//   ① 缓冲必须够大且**循环读到 EOF**。本机 /proc/net/unix 实测 20248 字节，
//      原先固定 `char txt[8192]` + 单次 read —— 我们的 cleaner 条目排在表尾，
//      **永远落在 8192 之外**，于是「明明 grep 得到、代码就是扫不到」。
//   ② 不能按 uid 段过滤。cleaner 名里的 uid 是**创建那一刻**宿主视角的值，
//      而请求方在容器里 getuid() 得到的是 guest uid，两者可以不同。
static int find_cleaner_by_prefix(char *out) {
    long fd = raw6(SYS_openat, -100, (long)"/proc/net/unix", 0, 0, 0, 0);
    if (fd < 0) return 0;
    static char txt[65536];
    long n = 0;
    while (n < (long)sizeof(txt) - 1) {
        long r = raw6(SYS_read, fd, (long)(txt + n), sizeof(txt) - 1 - n, 0, 0, 0);
        if (r <= 0) break;
        n += r;
    }
    raw6(SYS_close, fd, 0, 0, 0, 0, 0);
    if (n <= 0) return 0;
    txt[n] = 0;
    for (long i = 0; i + 1 < n; i++) {
        if (txt[i] != '@') continue;
        const char *pre = "@" CLEANER_SOCK_PREFIX;
        int pi = 0;
        while (pre[pi] && i + pi < n && txt[i + pi] == pre[pi]) pi++;
        if (pre[pi]) continue;
        long p = 0;
        for (long q = i + 1; q < n && txt[q] && txt[q] != (char)10 && p < 110; q++)
            out[p++] = txt[q];
        return (int)p;
    }
    return 0;
}

// 探活一个 socket 名；活着返回 0 并把三件状态一起恢复。
static int cleaner_probe_and_adopt(const char *pname, int plen) {
    if (plen <= 0 || plen > 110) return -1;
    struct ldr_sockaddr_un psa;
    ((unsigned short *)&psa)[0] = 1;
    ((char *)&psa)[2] = 0;
    for (int i = 0; i < plen; i++) ((char *)&psa)[3 + i] = pname[i];
    int palen = 3 + plen;
    long pfd = raw6(SYS_socket, 1, 1, 0, 0, 0, 0);
    if (pfd < 0) return -1;
    long pr = raw6(SYS_connect, pfd, (long)&psa, palen, 0, 0, 0);
    raw6(SYS_close, pfd, 0, 0, 0, 0, 0);
    if (pr != 0) return -1;
    g_cleaner_on = 1;
    g_cleaner_pid = 1;          // 哨兵：靠 socket 通信，不靠 wait4
    g_cleaner_namelen = plen;
    g_cleaner_addrlen = palen;
    for (int i = 0; i < plen; i++) g_cleaner_name[i] = pname[i];
    return 0;
}

// ★freestanding 环境没有 strncmp/strchr（本文件只自带 memcpy/memset/strlen），
//   这一小段协议代码自己实现，避免为两个函数引入 libc 依赖。
static int cp_ncmp(const char *a, const char *b, int n) {
    for (int i = 0; i < n; i++) {
        if ((unsigned char)a[i] != (unsigned char)b[i]) return 1;
        if (!a[i] || !b[i]) return 0;
    }
    return 0;
}
static const char *cp_chr(const char *s, int c) {
    for (;; s++) {
        if (*s == (char)c) return s;
        if (!*s) return 0;
    }
}

// ================= cleaner 协议：把 fd 送过 cleaner 边界（SCM_RIGHTS） =================
//
// ★为什么必须做（R8 根因，2026-12-08 定案）：
//   bionic 程序由 cleaner 代跑（loader 自己的 seccomp filter 会让 linker64 死在第一个
//   trap）。而 cleaner 是 loader **启动时就 fork 出来的兄弟进程**，调用方在 exec 前
//   打开的 fd（init 注入的 ANDROID_SOCKET_tombstoned / _crash / _intercept 等）
//   **从来没到过 cleaner**。
//
//   实测：桩进程建了 fd 9 并 setenv("ANDROID_SOCKET_tombstoned","9")，桩自己 exec 成
//   toybox 时 /proc/self/fd 里 fd 9 还在；同一变量交给 tombstoned（bionic）后，
//   它认的 fd 9 在 cleaner 里根本不存在 → android_get_control_socket 返回 -1
//   → `failed to get socket from init` → SIGABRT。
//
// ★为什么不能靠「继承」：POSIX 的 fd 只在 fork/exec 的**父子**链上继承。cleaner 与
//   请求方是兄弟，兄弟之间没有任何 fd 关系。要把 fd 给兄弟，只能用 SCM_RIGHTS。
//
// ★为什么不动文本协议：文本段（path/argv/env）保持原样，fd 走 control 数据。
//   cleaner 侧要往哪个号上装 fd，由它自己扫同一个 env 数组得出（与发送侧同一套
//   规则、同一个顺序），因此协议里不需要额外记 FDNUM。

#define CP_MAX_FDS 16

struct cp_iovec { void *base; unsigned long len; };
struct cp_msghdr {
    void *name; unsigned long namelen;
    struct cp_iovec *iov; unsigned long iovlen;
    void *control; unsigned long controllen;
    int flags;
};
struct cp_cmsghdr { unsigned long len; int level; int type; };

// 扫 env 得到「要装到哪些 fd 号」。发送侧与接收侧**必须用同一套规则与顺序**。
//   ANDROID_SOCKET_<name>=<fd>   —— 与 Android init 的约定一致
//   DSH_PASS_FDS=<n>[,<n>...]    —— 显式扩展（非 socket 的 fd）
// validate=1 时额外确认 fd 在本进程里有效（发送侧用；接收侧还没有这些 fd，不能查）。
static int cp_scan_wanted(char **env, int *out, int max) {
    int n = 0;
    if (!env) return 0;
    for (int i = 0; env[i] && n < max; i++) {
        const char *e = env[i];
        const char *v = cp_chr(e, '=');
        if (!v) continue;
        if (cp_ncmp(e, "ANDROID_SOCKET_", 15) && cp_ncmp(e, "DSH_PASS_FDS", 12)) continue;
        v++;
        while (*v) {
            while (*v == ',' || *v == ' ') v++;
            if (*v < '0' || *v > '9') break;
            int num = 0;
            while (*v >= '0' && *v <= '9') { num = num * 10 + (*v - '0'); v++; if (num > 4096) break; }
            if (num > 4096) continue;
            int dup = 0;
            for (int k = 0; k < n; k++) if (out[k] == num) dup = 1;
            // ★内层也必须查边界：for 的 n<max 只在进入时判一次，
            //   一条 ANDROID_SOCKET_x=9,10,11,... 能塞进远多于 max 个号，
            //   越界写会踩坏调用方栈上的数组（实测 CLEANER_SEND_FDS n=30，上限 16）。
            if (!dup && n < max) out[n++] = num;
            if (*v != ',' && *v != ' ') break;
        }
    }
    return n;
}

// 发送侧：只保留确实有效的 fd（已 close 的号不要传，否则 cleaner 侧 dup2 到垃圾）
static int cp_collect_valid(char **env, int *out, int max) {
    int cand[CP_MAX_FDS]; int nc = cp_scan_wanted(env, cand, CP_MAX_FDS);
    int n = 0;
    for (int i = 0; i < nc && n < max; i++) {
        long okfd = raw6(SYS_fcntl /*fcntl*/, cand[i], 1 /*F_GETFD*/, 0, 0, 0, 0);
        if (okfd < 0) continue;
        out[n++] = cand[i];
    }
    return n;
}

// ================= 协议 v2：显式长度头部 =================
//
// 旧协议靠「末尾连续两个 NUL」判断消息完整。这个自描述方式有两个死穴：
//   1) 无法安全追加新段 —— 追加的段落在第二个 NUL 之后，接收侧认为已完整
//      就不再读，剩下的字节留在 socket，下一次 recvmsg 拿到空 -> 卡死。
//   2) 容量边界不可判 —— 消息恰好截断在 NUL 上时无法区分完整与缺后半。
//
// 新协议：固定 8 字节头部 + 确定长度负载。
//   byte 0..1 : magic 0x44 0x41 (D A)
//   byte 2    : version = 2
//   byte 3    : flags (保留 0)
//   byte 4..7 : payload_len 无符号小端
#define CP_HDR_LEN 8
#define CP_TAG_WANT "WANTFD="
#define CP_TAG_WANT_LEN 7

static void cp_hdr_write(char *m, unsigned long payload_len) {
    m[0] = 0x44; m[1] = 0x41; m[2] = 2; m[3] = 0;
    m[4] = (char)(payload_len & 0xff);
    m[5] = (char)((payload_len >> 8) & 0xff);
    m[6] = (char)((payload_len >> 16) & 0xff);
    m[7] = (char)((payload_len >> 24) & 0xff);
}

static long cp_hdr_payload_len(const char *m) {
    if (m[0] != 0x44 || m[1] != 0x41 || m[2] != 2) return -1;
    // ★必须强转 unsigned char 再移位：char 在 x86_64 上是有符号的，
    //   直接 (long)m[4] 会做符号扩展 —— 低字节 0x8E 被当成 -114，
    //   整个长度算出来是负数（实测 payload_len=2190 读成 -122）。
    //   这是本轮「三 fd 场景失败、单 fd 正常」的真因：单 fd 的消息短，
    //   低字节 < 0x80 不触发符号扩展，恰好蒙对。
    unsigned char b4 = (unsigned char)m[4];
    unsigned char b5 = (unsigned char)m[5];
    unsigned char b6 = (unsigned char)m[6];
    unsigned char b7 = (unsigned char)m[7];
    return (long)b4 | ((long)b5 << 8) | ((long)b6 << 16) | ((long)b7 << 24);
}

// 从消息内找 DSHFDWANT 行：期望格式 <path>\0...\0DSHFDWANT=<n>[,<n>]\0...
// 返回解析出的个数；找不到返回 -1（调用方退回扫 env）。
//
// ★为什么要显式带：cleaner 看到的是它**自己**的环境变量，不是请求方的。
//   让两侧各自扫 env 来对齐 fd 号码，前提就错了（实测发送侧 5、接收侧 23）。
static int cp_want_from_msg(char *buf, long n, int *out, int max) {
    const char *tag = CP_TAG_WANT;
    long tl = CP_TAG_WANT_LEN;
    for (long i = 0; i + tl < n; i++) {
        int hit = 1;
        for (long k = 0; k < tl; k++) if (buf[i + k] != tag[k]) { hit = 0; break; }
        if (!hit) continue;
        // 必须是行首（buf 起点或前一个字节是 NUL）
        if (i != 0 && buf[i - 1] != 0) continue;
        const char *v = buf + i + tl;
        int cnt = 0;
        while (v < buf + n) {
            while (*v == ',' || *v == ' ') v++;
            if (*v < '0' || *v > '9') break;
            int num = 0;
            while (*v >= '0' && *v <= '9') { num = num * 10 + (*v - '0'); v++; if (num > 4096) break; }
            if (num > 4096) continue;
            if (cnt < max) out[cnt++] = num;
            if (*v != ',' && *v != ' ') break;
        }
        return cnt;
    }
    return -1;
}

// 接收侧：把收到的 fds 装到 want[] 指定的号上。返回装好的个数。
static int cp_place_fds(int *want, int nwant, int *got, int ngot) {
    int placed = 0;
    for (int i = 0; i < ngot && i < nwant; i++) {
        if (got[i] < 0) continue;
        int target = want[i];
        if (got[i] != target) {
#ifdef SYS_dup2
            long r = raw6(SYS_dup2 /*dup2*/, got[i], target, 0, 0, 0, 0);
#else
            /* aarch64 通用 ABI 没有 dup2（只有 dup3）；此处保证 got[i] != target，
               dup3(old,new,0) 与 dup2 等价（不设 O_CLOEXEC）。 */
            long r = raw6(SYS_dup3, got[i], target, 0, 0, 0, 0);
#endif
            if (r < 0) { raw6(SYS_close, got[i], 0, 0, 0, 0, 0); continue; }
            raw6(SYS_close, got[i], 0, 0, 0, 0, 0);
        }
        // ★SCM_RIGHTS 收到的 fd 一律带 FD_CLOEXEC（Linux 规定），必须显式清掉
        //   否则 execve 那一刻被内核自动关闭，bionic 程序拿到的号是空的 ——
        //   症状就是 fcntl(fd,F_GETFD) 返回 -1（实测 SOCKPROBE_FDVALID rc=-1）。
        //   ★注意：dup2(oldfd, oldfd) 是 no-op，POSIX 明确不改变任何标志，
        //   所以当 got[i] == want[i] 时必须靠 F_SETFD 清，不能指望 dup2。
        raw6(SYS_fcntl /*fcntl*/, target, 2 /*F_SETFD*/, 0, 0, 0, 0);
        placed++;
    }
    for (int i = nwant; i < ngot; i++) if (got[i] >= 0) raw6(SYS_close, got[i], 0, 0, 0, 0, 0);
    return placed;
}

// cleaner 侧：只服务**一次**请求然后退出。
//   ★为什么不做常驻循环：cleaner 若常驻，它必然在整个容器生命周期里持有某些
//   fd（哪怕只是 accept 用的 listen fd 或残留的 stdio 副本），adb shell 的管道
//   就一直不关，命令永不返回（实测 exit 124 且 GL 输出丢失）。
//   改成「一次一进程」后，父进程退出时 cleaner 自然消失，无泄漏、无僵尸。
//   代价仅一次 fork+listen（实测 <0.5ms），且只发生在 bionic 程序启动时。
static void cleaner_loop(long lfd, int socklen) {
    // ★接收端缓冲同样必须是 64KB，且**循环读到协议结束**，不能只 read 一次。
    //
    // 实测（模拟器 dsh34 / x86_64）：发送端已放大到 64KB 后，单变量 30000 字节
    // 仍然只到 **7043**、ENVBYTES 卡在 **8130**（≈8191）—— 因为这里还是
    // 8192 缓冲 + 单次 read。这条链上**两端**都得改，只改一端症状一模一样。
    //
    // 与 #63 的 find_cleaner_by_prefix 是同一个教训：内核的 read/write 在
    // 容量边界上不保证一次到齐，凡「定长缓冲 + 单次 IO」都是隐患。
    static char buf[65536];
    struct ldr_sockaddr_un sa;
    // ★常驻循环，而不是「一次一进程」。
    //
    // 旧实现只 accept 一次就 exit_group，理由是「常驻会持有借来的 stdio，
    // 让 adb shell 永不返回」。那个观察没错，但解法错了：
    //   - adb shell 等的是它 fork 的 sh（我们的 guest），cleaner 是 loader
    //     fork 的兄弟进程，不阻塞任何东西。
    //   - 泄漏由 PR_SET_PDEATHSIG 兜住（父进程死，内核立刻 SIGKILL）。
    //   - stdio 必须保留 —— 孙进程继承 cleaner 的 fd 1/2，那是 bionic 程序
    //     输出回终端的唯一路径，关掉就只剩 RC=0、输出全丢。
    //
    // 一次性模型的致命后果：一条命令里出现**第二个** bionic 程序时，第一个
    // 请求已把 cleaner 消费掉，第二个必然 cleaner_exec FAIL / not found。
    // 实测 sh -c 'export X=1; /eprobe; /framesrv ...' —— eprobe 成功、
    // framesrv 立刻 not found。
    for (;;) {
        unsigned int sl = (unsigned int)socklen;
        long cfd = raw6(SYS_accept4 /*accept4*/, lfd, (long)&sa, (long)&sl, 0x80000 /*SOCK_CLOEXEC*/, 0, 0);
        if (cfd < 0) raw6(SYS_exit_group /*exit_group*/, 0, 0, 0, 0, 0, 0);

        // ★必须校验对端 uid —— 抽象命名空间的 AF_UNIX socket **没有任何权限保护**。
        //
        // 实测（本机 uid=0 起服务端，另两个 uid 连过来）：
        //   CONNECT uid=0    rc=0
        //   CONNECT uid=10811 rc=0      <- 跨 uid 直接连上
        //   CONNECT uid=10810 rc=0
        // 也就是说「谁都能连上来」。而 cleaner_exec 拿到对端的 path/argv/env
        // 后会用 **cleaner 自己的权限** fork+execve —— cleaner 跑在 App 的 uid
        // 下，于是同机任意低权限进程都能借它提权执行任意程序。
        // 这条链只有在「按 uid 段精确匹配 socket 名」时才被名字本身挡住；
        // 而 fork+exec 场景必须放宽成前缀匹配（pid 变了猜不中，只能扫），
        // 名字就不再是护栏了。所以**必须在 accept 后补 SO_PEERCRED 校验**。
        {
            struct peer_ucred { int pid; unsigned int uid; unsigned int gid; } pc;
            unsigned int pclen = (unsigned int)sizeof(pc);
            long gr = raw6(SYS_getsockopt /*getsockopt*/, cfd, 1 /*SOL_SOCKET*/,
                           17 /*SO_PEERCRED*/, (long)&pc, (long)&pclen, 0);
            long myuid = raw6(SYS_getuid, 0, 0, 0, 0, 0, 0);
            if (gr != 0 || (long)pc.uid != myuid) {
                // 不是本 uid 的请求：不回任何数据、直接关掉，回到 accept。
                // 不打印日志 —— cleaner 的 stdio 借自容器进程，写它可能卡住。
                raw6(SYS_close /*close*/, cfd, 0, 0, 0, 0, 0);
                continue;
            }
        }

        // 协议 v2：先读 8 字节头部拿到 payload_len，再读满负载。
        // 旧协议的「末尾连续两个 NUL」判据已废弃（无法安全追加新段，见上面的注释）。
        long n = 0;
        int done = 0;
        // fd 只能通过 control 数据（SCM_RIGHTS）传过来，所以必须用 recvmsg。
        int gotfds[CP_MAX_FDS]; int ngot = 0;
        static unsigned char ctrl[4096];
        int wantfds[CP_MAX_FDS]; int nwant = 0;
        long need_total = -1;
        while (!done && n < (long)sizeof(buf) - 1) {
            struct cp_iovec iov; iov.base = buf + n; iov.len = sizeof(buf) - 1 - n;
            struct cp_msghdr mh; mh.name = 0; mh.namelen = 0; mh.iov = &iov; mh.iovlen = 1;
            mh.control = ctrl; mh.controllen = sizeof(ctrl); mh.flags = 0;
            long r = raw6(SYS_recvmsg /*recvmsg*/, cfd, (long)&mh, 0, 0, 0, 0);
            if (r <= 0) break;
            if (ngot == 0 && mh.controllen > 0) {
                unsigned long off = 0;
                while (off + sizeof(struct cp_cmsghdr) <= mh.controllen) {
                    struct cp_cmsghdr *ch = (struct cp_cmsghdr *)(ctrl + off);
                    if (ch->len < sizeof(struct cp_cmsghdr) || off + ch->len > mh.controllen) break;
                    if (ch->level == 1 && ch->type == 1) {
                        int cnt = (int)((ch->len - sizeof(struct cp_cmsghdr)) / sizeof(int));
                        int *fp = (int *)(ctrl + off + sizeof(struct cp_cmsghdr));
                        for (int q = 0; q < cnt && ngot < CP_MAX_FDS; q++) gotfds[ngot++] = fp[q];
                    }
                    off += (ch->len + sizeof(long) - 1) & ~(unsigned long)(sizeof(long) - 1);
                }
            }
            n += r;
            if (need_total < 0 && n >= CP_HDR_LEN) {
                long pl = cp_hdr_payload_len(buf);
                if (pl < 0) {
                    // 头部非法：当作空请求（探活连接会走到这里，不打印避免刷屏）
                    done = 1; n = 0; break;
                }
                need_total = CP_HDR_LEN + pl;
                if (need_total > (long)sizeof(buf) - 1) { done = 1; n = 0; break; }
            }
            if (need_total >= 0 && n >= need_total) done = 1;
        }
        // 空请求（客户端 connect 后立刻 close 的探活连接）绝不能退出。
        // 旧实现这里 exit_group(0)，一个探活连接就能把常驻 cleaner 杀掉。
        // 前向声明：CLOOP 日志受 DSH_ALPINE_DEBUG 控制（见 ldr_main 里的 g_dbg 赋值）。
        // 默认静默——每跑一次 guest 都往 stderr 打这行，会污染调用方的脚本输出。
        if (g_dbg) ldr_log2("CLOOP_RECV n=", n, " ngot=", ngot);
        if (n <= 0) { raw6(SYS_close /*close*/, cfd, 0, 0, 0, 0, 0); continue; }
        // 去掉头部，把 buf 指向负载，后面按旧分段规则解析
        long plen2 = cp_hdr_payload_len(buf);
        ldr_log1("CLOOP_HDR payload_len=", plen2, 10);
        if (plen2 < 0) { raw6(SYS_close /*close*/, cfd, 0, 0, 0, 0, 0); continue; }
        for (long k = 0; k < plen2; k++) buf[k] = buf[CP_HDR_LEN + k];
        n = plen2;
        buf[n] = 0;        char *path = buf;
        long plen = 0; while (path[plen]) plen++;
        char *p = buf + plen + 1;
        char *av[ARGV_MAX + 1]; int ac = 0;
        int too_many = 0;
        av[ac++] = path;
        while (p < buf + n) {
            if (!*p) break;
            // ★数组满了要**显式失败**，不能静默丢参数。
            //   argv 被砍掉尾巴会让程序跑到一半才发现「少了个文件名」，
            //   比直接报错难查得多。
            if (ac >= ARGV_MAX) { too_many = 1; break; }
            av[ac++] = p;
            while (*p) p++;
            p++;
        }
        av[ac] = 0;
        // ★argv 之后是**请求方当前环境**（见 cleaner_exec 的协议说明）。
        //   以前这里用 g_envp_for_cleaner —— 首次启动那一刻的快照，之后
        //   export 的变量全丢（实测 bionic_child=[] 而 musl_child=[hello]）。
        char *ev[ENV_MAX + 1]; int ec = 0;
        if (p < buf + n) {
            p++;   // 跳过 argv 终止符
            while (p < buf + n) {
                if (!*p) break;
                // ★同样必须显式失败。
                //   实测（模拟器 dsh34 / x86_64）：容器里 200 个环境变量时，
                //   bionic 子进程只拿到 **127** 个（ev[128] 上限），
                //   LASTENV 停在 V116，V117~V200 与 FINALVAR 全部消失，
                //   而程序侧完全看不出问题（读不到就当地没设）。
                if (ec >= ENV_MAX) { too_many = 1; break; }
                ev[ec++] = p;
                while (*p) p++;
                p++;
            }
        }
        ev[ec] = 0;
        if (too_many) {
            // 回一个非 0 退出码并说明原因，让**用户**看到；不执行半截请求。
            ldr_puts("dsh: bionic exec refused: argv or env count exceeds limit ");
            ldr_log1("(argv<=", ARGV_MAX, 10); ldr_log1(" env<=", ENV_MAX, 10); ldr_puts(") got argv="); ldr_log1("", ac, 10);
            ldr_log1(" env=", ec, 10);
            ldr_puts("");
            unsigned char bad = 125;
            raw6(SYS_write /*write*/, cfd, (long)&bad, 1, 0, 0, 0);
            raw6(SYS_close /*close*/, cfd, 0, 0, 0, 0, 0);
            continue;
        }
        // 请求方没带环境（老协议/空环境）就退回启动快照，保持兼容
        char **use_env = (ec > 0) ? ev : g_envp_for_cleaner;
        // ★把 SCM_RIGHTS 收到的 fd 装到请求方指定的号上（ANDROID_SOCKET_* / DSH_PASS_FDS）。
        //   必须在 exec 之前完成：exec 只保留 exec 那一刻已经在目标号上的 fd，
        //   之后 dup2 就没机会了。这里也必须在 fork 之前对**cleaner 自己**先装好，
        //   孙进程 exec 时直接继承。
        // ★目标号由**发送侧显式带过来**，不再靠双方各自扫 env 推断。
        //   为什么必须改：两侧扫描同一条环境，结果竟然不同（实测发送侧要装 fd 5、
        //   接收侧算出 23）——因为 cleaner 看到的是它**自己**的 env（含它自己的
        //   ANDROID_SOCKET_* 条目），不是请求方的。靠「扫同一个 env」来对齐号码
        //   这个前提本身就是错的。
        //   新做法：消息里带一行 DSHFDWANT=<n>[,...]，接收侧直接照它装。
        //   没有这一行（老协议）时退回扫 env，保持向后兼容。
        nwant = cp_want_from_msg(buf, n, wantfds, CP_MAX_FDS);
        ldr_log2("CLEANER_MSG n=", n, " msgwant=", nwant);
        if (nwant < 0) nwant = cp_scan_wanted(use_env, wantfds, CP_MAX_FDS);
        if (ngot > 0) {
            for (int q = 0; q < ngot; q++) ldr_log2("CLEANER_GOT fd=", gotfds[q], " want=", (q < nwant) ? wantfds[q] : -1);
            int placed = cp_place_fds(wantfds, nwant, gotfds, ngot);
            for (int q = 0; q < nwant; q++) ldr_log2("CLEANER_AFTER fd=", wantfds[q], " getfd=", (int)raw6(SYS_fcntl, wantfds[q], 1, 0, 0, 0, 0));
            ldr_log2("CLEANER_FDS got=", ngot, " placed=", placed);
        } else if (nwant > 0) {
            // 请求要 fd 但一个都没收到：这是「协议两端都没升级」或「发送侧 fcntl 失败」。
            ldr_log2("CLEANER_FDS WARN want=", nwant, " got=0", 0);
        }
        // ★不能在 cleaner 自己身上 exec：cleaner 与请求方是兄弟进程（同父 = 最初的
        //   loader，现已变成 sh），请求方无法 wait4 一个兄弟 → ECHILD(-10)。
        //   正确做法：cleaner fork 出孙进程去 exec（孙进程继承 cleaner 的无 filter
        //   环境，所以 bionic 能跑），cleaner wait4 它，再把退出码写回 socket。
        long gp = raw6(SYS_clone /*clone*/, 17 /*SIGCHLD*/, 0, 0, 0, 0, 0);
        if (gp == 0) {
            long er = raw6(SYS_execve /*execve*/, (long)path, (long)av, (long)use_env, 0, 0, 0);
            ldr_log2("CLOOP-child: execve rc=", er, "", 0);
            raw6(SYS_exit_group /*exit_group*/, 127, 0, 0, 0, 0, 0);
        }
        unsigned char st = 126;
        int wst = 0;
        if (gp == 0) {
            raw6(SYS_execve /*execve*/, (long)path, (long)av, (long)use_env, 0, 0, 0);
            raw6(SYS_exit_group /*exit_group*/, 127, 0, 0, 0, 0, 0);
        }
        if (gp > 0) {
            for (;;) {
                long r = raw6(SYS_wait4 /*wait4*/, gp, (long)&wst, 0, 0, 0, 0);
                if (r == gp) break;
                if (r < 0 && r != -4) break;
            }
            st = (wst & 0x7f) ? (unsigned char)(128 + (wst & 0x7f))
                              : (unsigned char)((wst >> 8) & 0xff);
        }
        raw6(SYS_write /*write*/, cfd, (long)&st, 1, 0, 0, 0);
        raw6(SYS_close /*close*/, cfd, 0, 0, 0, 0, 0);
    }
    // 循环永不返回；lfd 在 cleaner_start 里 fork 前创建，
    // PDEATHSIG 保证父进程死亡时内核直接回收本进程。
}

// loader 侧：在 install_filter **之前** fork 出 cleaner 并启动监听
static void cleaner_start(void) {
    if (g_cleaner_on) return;
    // ★名字在这里（fork 之前）算一次存进全局：父进程与 cleaner 子进程的
    //   getpid() 不同，若各自调用 cleaner_sockname() 会得到两个不同名字，
    //   bind 与 connect 永远对不上（实测 connect FAIL fd=60）。
    g_cleaner_namelen = cleaner_sockname(g_cleaner_name);
    char *name = g_cleaner_name;
    int slen = g_cleaner_namelen;
    long lfd = raw6(SYS_socket /*socket*/, 1 /*AF_UNIX*/, 1 /*SOCK_STREAM*/, 0, 0, 0, 0);
    if (lfd < 0) { ldr_log2("CLEANER: socket FAIL=", lfd, "", 0); return; }
    // struct sockaddr_un 布局：u16 sun_family(偏移0) + char sun_path[108](偏移2)
    // 抽象命名空间 = sun_path[0] 为 0；addrlen = 2 + 1 + 名字长度
    struct ldr_sockaddr_un sa;
    ((unsigned short *)&sa)[0] = 1;              // AF_UNIX
    ((char *)&sa)[2] = 0;                        // 抽象命名空间标记
    for (int i = 0; i < slen; i++) ((char *)&sa)[3 + i] = name[i];
    int addrlen = 3 + slen;
    if (raw6(SYS_bind /*bind*/, lfd, (long)&sa, addrlen, 0, 0, 0) < 0) {
        ldr_log2("CLEANER: bind FAIL rc=", 0, " addrlen=", addrlen);
        raw6(SYS_close, lfd, 0, 0, 0, 0, 0); return;
    }
    if (raw6(SYS_listen /*listen*/, lfd, 8, 0, 0, 0, 0) < 0) { ldr_puts("CLEANER: listen FAIL"); raw6(SYS_close, lfd, 0, 0, 0, 0, 0); return; }
    g_cleaner_addrlen = addrlen;
    long pid = raw6(SYS_clone /*clone*/, 17 /*SIGCHLD*/, 0, 0, 0, 0, 0);
    if (pid < 0) { ldr_puts("CLEANER: clone FAIL"); return; }
    if (pid == 0) {
        // 必须设 PDEATHSIG：cleaner 若这次没等到请求，会一直阻塞在 accept()，
        // 父进程退出后被 init 收养继续挂着（实测每次启动漏一个进程，ps -A 里
        // 残留 dsh-final2 处于 __skb_wait_for_more_packets 状态）。
        // PR_SET_PDEATHSIG(1) + SIGKILL(9) 让内核在父进程死亡时直接回收它。
        ldr_prctl(1 /*PR_SET_PDEATHSIG*/, 9 /*SIGKILL*/, 0, 0, 0);
        // 竞态兜底：若父进程在设 PDEATHSIG 之前就已退出，则自行退出
        if (raw6(SYS_getppid /*getppid*/, 0, 0, 0, 0, 0, 0) == 1)
            raw6(SYS_exit_group, 0, 0, 0, 0, 0, 0);
        cleaner_loop(lfd, slen); raw6(SYS_exit_group, 0, 0, 0, 0, 0, 0);
    }
    raw6(SYS_close, lfd, 0, 0, 0, 0, 0);
    g_cleaner_on = 1;
    g_cleaner_pid = pid;
}

// 请 cleaner 代跑一个宿主真实路径的 bionic 程序，返回它的退出码
// ★cleaner 原地 execve，PID 不变，所以这里直接 wait4(g_cleaner_pid) 就是目标程序的
//   真实退出状态 —— 无需回执管道，也不会因为 close_fds / 高位 fd 被回收而失效。
// ===== 用户态 binder 代理的自动注入 =====
// 为什么放在这里：bionic 二进制走 cleaner_exec 直通内核（不经我们的装载），
// 所以 shim 只能靠环境变量 LD_PRELOAD 让 bionic 的 linker64 自己加载。
// 触发条件：容器环境里有 DSH_BINDER_SHIM=<宿主路径>，且用户没有自己设 LD_PRELOAD。
// 失败的代价：shim 加载失败时 bionic 会打一行 warning，其余行为不变。
static void scopy_(char *d, const char *s);   // 定义在文件后部，这里先用

static char  g_shim_env[PATH_MAX + 32];
static char *g_envp_preload[160];

static int starts_with_(const char *s, const char *p) {
    while (*p) { if (*s++ != *p++) return 0; }
    return 1;
}

static char **envp_with_binder_shim(char **genvp) {
    if (!genvp) return genvp;
    const char *shim = 0;
    int n = 0;
    for (; genvp[n]; n++) {
        const char *e = genvp[n];
        if (starts_with_(e, "LD_PRELOAD=")) return genvp;      // 尊重用户显式设置
        if (starts_with_(e, "DSH_BINDER_SHIM=")) shim = e + 17;
        if (n >= 150) return genvp;
    }
    if (!shim || !shim[0]) return genvp;
    int k = 0;
    for (; k < n; k++) g_envp_preload[k] = genvp[k];
    scopy_(g_shim_env, "LD_PRELOAD=");
    char *d = g_shim_env + 11;
    for (const char *s = shim; *s && d < g_shim_env + sizeof(g_shim_env) - 1; ) *d++ = *s++;
    *d = 0;
    g_envp_preload[k++] = g_shim_env;
    g_envp_preload[k] = 0;
    return g_envp_preload;
}

static int cleaner_exec(const char *hostpath, char **gargv, char **genv_cur) {
    // ★状态无效时**现找**，不直接 return -1。
    //
    // 为什么必须在这里兜底：cleaner_start() 受 `mode < 2` 保护，而 fork+exec
    // 出来的子进程已继承父进程的 seccomp filter（PR_GET_SECCOMP 就是 2）——
    // 于是它永远不会启自己的 cleaner，同时 .data 段在 execveat 重执行后已重置。
    // 实测症状：`/bin/sh -c '/bin/sh -c "/eprobe"'` → cleaner_exec FAIL，
    // 而同样的命令不套子 shell 就成功 —— 产线上 python -m pip / npm run /
    // make 这类都会 fork+exec，等于所有 bionic 程序在子进程里全废。
    if (!g_cleaner_on || g_cleaner_pid <= 0 || !g_cleaner_namelen) {
        char pname[112];
        int plen = cleaner_sockname(pname);
        int r1 = cleaner_probe_and_adopt(pname, plen);
        if (r1 != 0) {
            plen = find_cleaner_by_prefix(pname);
            if (cleaner_probe_and_adopt(pname, plen) != 0) {
                // 全失败要显式清状态，否则会带 on=1/pid=0 的不一致态反复失败
                g_cleaner_on = 0;
                g_cleaner_pid = 0;
                return -1;
            }
        }
    }
    if (!g_cleaner_namelen) return -1;
    char *name = g_cleaner_name;
    int slen = g_cleaner_namelen;
    long fd = raw6(SYS_socket /*socket*/, 1 /*AF_UNIX*/, 1 /*SOCK_STREAM*/, 0, 0, 0, 0);
    if (fd < 0) return -1;
    struct ldr_sockaddr_un sa;
    ((unsigned short *)&sa)[0] = 1;
    ((char *)&sa)[2] = 0;
    for (int i = 0; i < slen; i++) ((char *)&sa)[3 + i] = name[i];
    int addrlen = 3 + slen;
    long cr = raw6(SYS_connect /*connect*/, fd, (long)&sa, addrlen, 0, 0, 0);
    if (cr < 0) { raw6(SYS_close, fd, 0, 0, 0, 0, 0); return -1; }
    // ★缓冲必须够大，且**装不下时要显式失败**，绝不能静默截断。
    //
    // 实测（模拟器 dsh34 / x86_64）：单变量 7000 字节 → bionic 子进程收到完整
    // 7000；单变量 30000 字节 → 只收到 **7042**，`ENVBYTES=8129` 卡在 8191 附近。
    // 也就是说用户 `export BIGVAR=<很长>` 后，bionic 程序静默拿到的是被砍掉
    // 尾巴的变量 —— npm/pip/构建脚本读到错误的配置值却没有任何提示。
    // 这与 #63 的「短写」是同一类病：**容量边界处必须报错，不能悄悄截断**。
    static char msg[65536];
    // ★协议 v2：前 8 字节是头部，payload 从 CP_HDR_LEN 开始，最后回填长度。
    long n = CP_HDR_LEN;
    int trunc = 0;
    for (const char *q = hostpath; *q; q++) { if (n >= (long)sizeof(msg) - 2) { trunc = 1; break; } msg[n++] = *q; }
    msg[n++] = 0;
    if (gargv) {
        for (int i = 1; gargv[i]; i++) {
            if (n >= (long)sizeof(msg) - 300) { trunc = 1; break; }
            for (const char *q = gargv[i]; *q; q++) { if (n >= (long)sizeof(msg) - 2) { trunc = 1; break; } msg[n++] = *q; }
            if (trunc) break;
            msg[n++] = 0;
        }
    }
    msg[n++] = 0;
    // ★argv 终止后再追加**当前**环境变量，再以空串收尾。
    //
    // 原实现只用 g_envp_for_cleaner —— 那是 cleaner 在**首次启动时** fork
    // 那一刻固化的 envp（ldr_entry 里 `g_envp_for_cleaner = envp`）。之后用户
    // export 的任何变量都进不去，实测：
    //   musl_child=[hello_from_export]      <= musl 程序看得到
    //   bionic_child=[]                     <= bionic（走 cleaner）看不到
    // 后果：LD_LIBRARY_PATH / HOME / PATH 对 bionic 程序全部失效，表现为
    //   CANNOT LINK EXECUTABLE ...: library "libz.so.1" not found
    // —— 明明 LD_LIBRARY_PATH 里就有那个库。
    //
    // 协议：path\0argv[1..]\0\0 ENV[1..]\0\0（环境段在 argv 终止符之后）
    if (genv_cur) {
        for (int i = 0; genv_cur[i]; i++) {
            if (n >= (long)sizeof(msg) - 300) { trunc = 1; break; }
            for (const char *q = genv_cur[i]; *q; q++) { if (n >= (long)sizeof(msg) - 2) { trunc = 1; break; } msg[n++] = *q; }
            if (trunc) break;
            msg[n++] = 0;
        }
    }
    if (trunc) {
        // 装不下就**明确失败**：与其让 bionic 程序拿到半截环境变量（静默错误，
        // 排查会怀疑到用户脚本头上），不如让这次 exec 直接失败并给出可读原因。
        // ★必须让**用户**看到原因，而不是只让 loader 自己知道。
        //   走 cleaner_exec 返回 -1 之后，调用点会打印通用的
        //   `BIONIC: cleaner_exec FAIL` 并把 errno 设成 ENOENT —— 用户看到的是
        //   `sh: /prog: not found`，与实际原因（环境变量太大）毫无关系，
        //   排查会往「路径写错了」跑。这里直接把真实原因写给用户。
        ldr_puts("dsh: cannot run bionic program: argv+env exceeds 64KB (");
        ldr_log1("", n, 10);
        ldr_puts(" bytes) — refusing to silently truncate environment"); ldr_puts("");
        raw6(SYS_close, fd, 0, 0, 0, 0, 0);
        return -1;
    }
    msg[n++] = 0;
    // ★协议 v2 尾部：把目标 fd 号显式带给 cleaner。
    //   为什么必须显式：cleaner 看到的是它**自己**的环境变量，不是请求方的；
    //   让两侧各自扫 env 来对齐号码，前提就错了（实测发送侧要装 5、接收侧算成 23）。
    int passfds[CP_MAX_FDS];
    int npass = cp_collect_valid(genv_cur, passfds, CP_MAX_FDS);
    if (npass > 0) {
        for (int q = 0; q < CP_TAG_WANT_LEN; q++) msg[n++] = CP_TAG_WANT[q];
        for (int q = 0; q < npass; q++) {
            if (q) msg[n++] = ',';
            char nm[8]; int k = 0; int v2 = passfds[q];
            if (v2 == 0) nm[k++] = '0';
            while (v2) { nm[k++] = (char)('0' + (v2 % 10)); v2 /= 10; }
            while (k) msg[n++] = nm[--k];
        }
        msg[n++] = 0;
        msg[n++] = 0;   // payload 终止
    }
    // 回填头部长度（payload 从 CP_HDR_LEN 到 n）
    cp_hdr_write(msg, (unsigned long)(n - CP_HDR_LEN));
    // cleaner 是**一次性进程**（服务一次就 exit），因此它继承的 stdout/stderr
    // 会随它退出而释放，不需要 SCM_RIGHTS 传递，也不需要主动断开：
    //   - 若 cleaner 常驻且持有 shell 的 stdout，adb shell 永不返回（实测 124 超时）
    //   - 断开 stdio 又会丢掉 bionic 程序的输出（实测只剩 RC=0）
    //   一次性模型两个问题同时消失：输出正常 + 进程退出即释放。
    // ★socket write 会**短写**，必须循环写到完。
    //   原代码 `if (wr != n) return -1` 在消息变大后立刻变成静默失败：
    //   容器里 180 个环境变量拼进 8KB 时必现，症状是莫须有的
    //   `BIONIC: cleaner_exec FAIL`，且返回点在写之后、任何日志都打不出来。
    // ★fd 必须随消息一起发（SCM_RIGHTS）：cleaner 是兄弟进程，继承链上根本没有它们。
    //   实测代价：一次 sendmsg 与 write 同量级（都是单次内核调用），不需要额外往返。
    static unsigned char ctrl[4096];
    unsigned long ctllen = 0;
    if (npass > 0) {
        struct cp_cmsghdr *ch = (struct cp_cmsghdr *)ctrl;
        ch->len = sizeof(struct cp_cmsghdr) + (unsigned long)npass * sizeof(int);
        ch->level = 1 /*SOL_SOCKET*/;
        ch->type = 1 /*SCM_RIGHTS*/;
        int *fp = (int *)(ctrl + sizeof(struct cp_cmsghdr));
        for (int q = 0; q < npass; q++) fp[q] = passfds[q];
        ctllen = (ch->len + sizeof(long) - 1) & ~(unsigned long)(sizeof(long) - 1);
        // ★用 ldr_log1 而不是 ldr_log2：ldr_log2(tag, v1, "", 0) 会把 v2 的 "0" 也拼上，
        //   npass=3 打成 "30"，看起来像「上限 16 却传了 30 个」，误导了一轮排查。
        ldr_log1("CLEANER_SEND_FDS n=", npass, 10);
    } else {
        ctllen = 0;
    }
    ldr_log2("CLEANER_SENDLEN n=", n, " npass=", npass);
    struct cp_iovec iov; iov.base = msg; iov.len = n;
    struct cp_msghdr mh; mh.name = 0; mh.namelen = 0; mh.iov = &iov; mh.iovlen = 1;
    mh.control = (npass > 0) ? ctrl : 0; mh.controllen = ctllen; mh.flags = 0;
    long wr = raw6(SYS_sendmsg /*sendmsg*/, fd, (long)&mh, 0, 0, 0, 0);
    // 短写兜底：剩余字节走普通 write（fd 只在第一段跟着走，不需要重复发）
    while (wr >= 0 && wr < n) {
        long w2 = raw6(SYS_write, fd, (long)(msg + wr), n - wr, 0, 0, 0);
        if (w2 <= 0) break;
        wr += w2;
    }
    // ★这里绝不能 close：还要在本 fd 上读回执。曾在此处 close，导致下面 read
    //   拿 EBADF(-9)，于是误判失败并返回 ENOENT → sh 报 "not found"、RC=127，
    //   而实际上 bionic 程序已经跑完、GPU 输出全都拿到了。
    if (wr != n) {
        ldr_log2("CLEANER_SEND_SHORT wr=", wr, " n=", n);
        raw6(SYS_close, fd, 0, 0, 0, 0, 0);
        return -1;
    }
    // 读回执（阻塞直到 cleaner 的孙进程结束）
    unsigned char st = 126;
    for (;;) {
        long r = raw6(SYS_read /*read*/, fd, (long)&st, 1, 0, 0, 0);
        if (r == 1) break;
        if (r < 0 && r != -4 /*EINTR*/) {
            ldr_log2("CLEANER_ACK_FAIL rc=", r, " npass=", npass);
            raw6(SYS_close, fd, 0, 0, 0, 0, 0);
            return -1;
        }
        if (r == 0) {
            ldr_log1("CLEANER_ACK_EOF npass=", npass, 10);
            raw6(SYS_close, fd, 0, 0, 0, 0, 0);
            return -1;
        }
    }
    raw6(SYS_close /*close*/, fd, 0, 0, 0, 0, 0);
    return (int)st;
}

// ================= 预加载镜像（父进程填，fork 后子进程只读） =================
// ★不能用固定大小静态数组：Alpine 的 cc1 有 34MB、cc1plus 有 36MB，
//   6MB 固定缓冲会让 gcc 调子编译器时静默失败（编译不出结果、无报错）。
//   改为按实际大小 raw mmap（handler 内 libc 不可用，必须 raw syscall）。
static unsigned char *g_interp_buf;
static unsigned long g_interp_len, g_interp_cap;
// interp 零拷贝装载：父进程把 musl ld 直接 mmap 到固定只读区，fork 后子进程
// 继承该映射（页表共享物理页），不再每次 exec 都 memcpy 723KB。
static unsigned char *g_interp_filemap;   // mmap 的文件基址（NULL = 未映射）
static int g_interp_filemap_ok;
static unsigned char *g_guest_buf;
static int g_interp_fd = -1;
static int g_guest_fd  = -1;
static unsigned long g_guest_len, g_guest_cap;
static char g_interp_path[PATH_MAX];
// shebang 脚本：execve 目标是 #! 开头文本时，改写为「解释器 + 可选参数 + 脚本 + 原参数」
static char g_script_interp[PATH_MAX];
static char g_script_path[PATH_MAX];
static char g_script_arg[PATH_MAX];
static int  g_is_script;
// rootfs 的宿主真实路径（用于 getcwd 前缀裁剪：cwd 是宿主路径，guest 要看到 / 开头视图）
static char g_rootfs_host[PATH_MAX];
static int  g_rootfs_host_len;
static char g_guest_path[PATH_MAX];
static char g_argv_store[256][PATH_MAX];
static int  g_argv_count;
static char g_env_store[128][PATH_MAX];
static int  g_env_count;
// 首次启动时即使继承宿主 envp，也必须用容器自己的 PATH。
// 宿主 PATH 是 /system/bin 那一套，直接继承会让 cat/gzip 全部 not found。
static int  g_force_container_path;
// 容器内默认 PATH（v1.7.8 复查）：**必须**把 /eng/bin 排在首位。
// 执行器（LinuxContainerRunner.doExec）虽然把 PATH 设成了含 /eng/bin 的版本，
// 但本 loader 在首次 exec 时会把「宿主那套」或 g_force_container_path 标记的
// PATH 一律替换成这里的默认值 —— 早先这 4 处硬编码都不含 /eng/bin，于是
// `dev linux exec` 的容器里 `echo $PATH` 只有发行版目录、`scr` / `dev` 全部
// not found（真机实测：/eng/bin 里 87 个门脚本都在，就是 PATH 指不到）。
// ★/usr/games 必须在默认 PATH 里（v0.1.24）。
//   Debian/Ubuntu 把 sl、cowsay、fortune、bsdgames 这类命令装进 /usr/games，
//   但**不**把它加进默认 PATH。用户 `pkg install cowsay` 之后敲 cowsay 得到
//   command not found，看起来像没装上 —— 实测就是这个原因。
//   注意：App 侧 GuestRuntime.env 里也加过 /usr/games，但**在这里不生效** ——
//   ldr_main 一开始就把 g_force_container_path 置 1，首次 exec 时无条件用本宏
//   覆盖掉 App 传来的 PATH（见 loader_preload 里 need_def_path 分支）。
#define DSH_DEFAULT_PATH "/eng/linux-bin:/opt/node/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games"

/**
 * 判断一个 PATH 值是不是「Android 宿主那套」。
 *
 * 为什么需要它：自我重执行（execveat AT_EMPTY_PATH）会重新初始化 .data 段，
 * [g_force_container_path] 随之变回 0。于是 re-exec 之后，从宿主继承来的
 * `/product/bin:/apex/com.android.runtime/bin:/system/bin:...` 会被当成
 * 「用户在容器里自己设的 PATH」原样保留 —— 容器内 `cat` / `head` / `gzip`
 * 全部 not found（这些目录在 rootfs 里不存在，而真正的 busybox 在 /bin）。
 *
 * 症状极难定位：shell 内建命令（echo/cd/export）都正常，只有外部命令全挂，
 * 看起来像「rootfs 缺 applet」。
 */
static int path_looks_like_android(const char *v) {
    if (!v) return 0;
    static const char *marks[] = {
        "/system/bin", "/system_ext/", "/product/bin", "/odm/bin",
        "/vendor/bin", "/apex/", "/data/adb/",
    };
    for (unsigned k = 0; k < sizeof(marks) / sizeof(marks[0]); k++) {
        const char *m = marks[k];
        for (const char *p = v; *p; p++) {
            const char *a = p, *b = m;
            while (*b && *a == *b) { a++; b++; }
            if (!*b) return 1;
        }
    }
    return 0;
}

// ---------------- 手写字节工具（无 libc） ----------------
static void bzero_(void *p, unsigned long n) { unsigned char *c = (unsigned char *)p; while (n--) *c++ = 0; }
static void copy_(void *d, const void *s, unsigned long n) {
    unsigned char *dd = (unsigned char *)d; const unsigned char *ss = (const unsigned char *)s;
    while (n--) *dd++ = *ss++;
}
static unsigned long slen_(const char *s) { unsigned long n = 0; while (s[n]) n++; return n; }

// [prof] 无符号长整型转十进制，返回写入字节数（供 trap 统计输出用）
static int utoa_(char *d, unsigned long v) {
    char t[24]; int n = 0;
    if (!v) { d[0] = '0'; return 1; }
    while (v) { t[n++] = (char)('0' + (v % 10)); v /= 10; }
    for (int i = 0; i < n; i++) d[i] = t[n - 1 - i];
    return n;
}

// 宿主环境变量过滤：继承用户自定义变量（http_proxy / 自己的 KEY），
// 但宿主专有的路径类变量必须丢掉——它们指向 Android 宿主目录，容器里不存在。
// 实测后果：宿主 TMPDIR=/data/local/tmp 泄漏进来后，
// make 报 "TMPDIR value /data/local/tmp: No such file or directory"；HOME 被改成 "/"。
// 该不该把宿主继承来的环境变量丢掉？
//
// 判据只有一条：**这个变量的值会不会让 musl 运行时出错、或指向宿主上才有的路径**。
//   - `LD_LIBRARY_PATH` / `LD_PRELOAD`：bionic 库路径，musl 的 dlopen 会走错 → 必须丢
//   - `ANDROID_*` / `BOOTCLASSPATH` / `ASEC_MOUNTPOINT` / `EXTERNAL_STORAGE`：Android 专有 → 丢
//   - `PREFIX`：Termux 约定（/data/data/com.termux/files/usr），容器里会误导脚本 → 丢
//   - `SHELL`：宿主的 /system/bin/sh 在容器里不存在 → 丢（由 env_fill_defaults 补）
//
// 其余**一律保留**。早期版本把 HOME / TMPDIR / PWD / TMP / TEMP / LANG / LC_* /
// USER / LOGNAME 也一并丢掉，后果是 App 显式传进来的 `HOME=/dsh`、
// `TMPDIR=/tmp` 被静默覆盖回 `/root`：登录 shell 读不到 /dsh 下的用户配置，
// 引擎与终端看到的 HOME 与 App 预期不一致（实测 HOME=/root 而非 /dsh）。
// 宿主环境里**不能带进容器**的变量。
//
// 判据是「值在容器里没有意义」，不是「名字敏感」：
//   - PREFIX / ANDROID_* / BOOTCLASSPATH：Android 的路径，容器是 Alpine
//   - SHELL：宿主的 /system/bin/sh 在容器里不存在，容器侧另行补 /bin/sh
//   - TMPDIR / TMP / TEMP：宿主临时目录在容器里不存在（实测泄漏进去会让
//     dsh-spill-local 的 mkdtemp 直接 ENOENT，插件 activate 失败）
//
// ★ LD_LIBRARY_PATH 与 LD_PRELOAD **不能无条件丢**。
//   曾经它们在这个表里，理由是「宿主的库路径在容器里没意义」—— 对宿主自己
//   传进来的值成立，但代码没有区分「主进程启动时继承的宿主值」与
//   「用户在容器内 export 的值」，一律砍掉。
//   后果（实测）：容器里 `export LD_LIBRARY_PATH=...然后再 exec` 的结果是
//   **子进程拿不到这个变量**；而 Alpine 的 openjdk8/11/17/21 的 java 可执行
//   文件 NEEDED libjli.so，靠 `$ORIGIN/../lib/amd64/jli` 的 RUNPATH 定位，
//   我们的 loader 不展开 $ORIGIN（见 47 条同族的 48 条），于是只能靠
//   LD_LIBRARY_PATH 兜底 —— 变量被砍就完全起不来。
//   现在改为：**只丢「值看起来像 Android 宿主路径」的那一份**，
//   容器内 export 的（值以 / 开头且不像宿主前缀）照常传递。
static int looks_like_host_path(const char *v) {
    static const char *pfx[] = {
        "/data/", "/system/", "/system_ext/", "/product/", "/odm/",
        "/vendor/", "/apex/", "/storage/emulated/", "/mnt/",
    };
    for (unsigned i = 0; i < sizeof(pfx) / sizeof(pfx[0]); i++) {
        const char *p = pfx[i];
        unsigned k = 0;
        while (p[k] && v[k] == p[k]) k++;
        if (!p[k]) return 1;
    }
    return 0;
}

static int env_drop_host(const char *e) {
    // LD_LIBRARY_PATH / LD_PRELOAD / PYTHONHOME / PYTHONPATH：**按值判断**。
    //
    // ★PYTHONHOME / PYTHONPATH 加在这里（而不是上面的 bad 名单）是一次实测纠错。
    //
    //   问题（issue #134 的第二根因）：宿主引擎的 `EngineConfig.buildEnv` 为
    //   扩展中心装的 python 扩展设了
    //       PYTHONHOME=<engineRoot>/extensions/python
    //   （Termux 编译的 3.14，编译期 prefix 硬编码成 Termux 路径，必须显式指）。
    //   这个变量随引擎进程环境一路继承；容器里的 `/usr/bin/python3` 是发行版
    //   自己的 3.12/3.13，读到它会去扩展目录找 `encodings`，找不到就：
    //       ModuleNotFoundError: No module named 'encodings'
    //       Fatal Python error: init_fs_encoding: failed to get the Python codec
    //   于是**所有走 import 的标准库全废**（asyncio/json/ctypes/zipfile/shutil/
    //   tarfile/http…），而 `python3 -V` 仍然正常（-V 不加载 encodings —— 这也
    //   是这条最难被常规冒烟测试抓到的原因）。
    //
    //   dpkg 的 postinst（python3-minimal 里的 `python3 -m compileall`）只要一次
    //   import 失败就以非 0 退出 → `dpkg --configure -a` 报 post-installation
    //   script error → 整批包停在 iU，而且**每轮都撞同一堵墙**，所以「多跑几轮
    //   收敛」根本不会发生（实测 4 轮后 python3 系列仍是 iU）。
    //
    //   实测对照（模拟器 x86_64 / 全新 ubuntu rootfs / python3 已装好）：
    //     旧 loader + PYTHONHOME=/eng/extensions/python
    //         → Python path configuration … Fatal Python error … No 'encodings'
    //     新 loader + 同样输入 → `import json` 正常（打印 ABC）
    //
    //   为什么是「按值」而不是「按名字一律砍」：第一版按名字无条件丢，实测把
    //   **容器内自己 `export PYTHONHOME=/tmp/mine`** 也吃掉了（内层 sh 拿到空值），
    //   属于误伤合法用法。而真正要丢的那一份，值必然是宿主的 `/data/user/0/…`
    //   （`activeRoots` 返回的是宿主 File）—— `looks_like_host_path()` 正好命中。
    //   这样既堵住泄漏，又保留「容器内自己设的照常传下去」，与 LD_* 同一套语义。
    {
        // ★ANDROID_* 也走「按值判断」：宿主的 ANDROID_ROOT=/system 这种值在容器里
        //   恰恰是我们要的（我们把 /system 挂进来），一刀切丢掉会让 guest 环境里
        //   完全没有 ANDROID_ROOT/ANDROID_DATA —— R41 实测就是这么发现根因的。
        static const char *ld[] = { "LD_LIBRARY_PATH", "LD_PRELOAD",
                                    "PYTHONHOME", "PYTHONPATH",
                                    "ANDROID_DATA", "ANDROID_ROOT", "ANDROID_STORAGE",
                                    "ANDROID_ART_ROOT", "ANDROID_I18N_ROOT",
                                    "ANDROID_TZDATA_ROOT", "ANDROID_RUNTIME_ROOT",
                                    "ANDROID_ASSETS" };
        for (unsigned i = 0; i < (unsigned)(sizeof(ld) / sizeof(ld[0])); i++) {
            const char *b = ld[i];
            unsigned k = 0;
            while (b[k] && e[k] == b[k]) k++;
            if (b[k] || e[k] != '=') continue;
            return looks_like_host_path(e + k + 1) ? 1 : 0;
        }
    }
    static const char *bad[] = {
        "PREFIX", "SHELL",
        "BOOTCLASSPATH", "ASEC_MOUNTPOINT", "EXTERNAL_STORAGE",
        // TMPDIR / TMP / TEMP：宿主的临时目录在容器里不存在（实测宿主 TMPDIR=
        // /data/local/tmp 泄漏进容器后，@deepseek-ai/dsh-spill-local 的
        // mkdtemp(join(tmpdir(), ...)) 直接 ENOENT，插件 activate 失败、
        // profile 被判 degraded）。容器内必须用自己的 /tmp。
        "TMPDIR", "TMP", "TEMP"
    };
    for (unsigned i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
        const char *b = bad[i];
        unsigned k = 0;
        while (b[k] && e[k] == b[k]) k++;
        if (b[k]) continue;                       // 前缀没走完
        if (e[k] == '=') return 1;                // 完整变量名 + '='
    }
    return 0;
}

// 补默认 HOME / TERM —— 但**只在 guest 没给的时候**。
//
// 踩过的坑：早期无条件追加 "HOME=/root" 与 "TERM=linux"，结果 App 传进来的
// HOME=/dsh、TERM=xterm-256color 被静默覆盖。后果：
//   - HOME 不对 → 登录 shell 读不到 /dsh 下的配置，用户改的 profile 不生效
//   - TERM=linux → 终端里没有颜色、方向键序列错乱（xterm-256color 才对）
// 正确写法是「先看 guest 给没给，给了就用 guest 的，没给才补默认」。
static void scopy_(char *d, const char *s);


// 读取 DSH_DNS_PORT（App 侧 DNS 代理启动后写入的环境变量）。
//
// 返回 0 表示「不改写」—— 未开代理、或用户在别处跑，行为与之前完全一致。
// 缓存到静态变量：connect 是热路径（每次 DNS 查询 1 次），不能每次都扫 envp。
static int g_dns_port_cached;
static int dns_proxy_port(void) {
    // ★只在「真找到端口」时才缓存。
    //
    // 踩过的坑：第一版把 `g_dns_port_cached = 0`（未找到）也缓存了，而 handler
    // 可能在 `loader_preload` 构建 env 之前就被调用（启动早期的 stat/open 就会
    // trap）—— 那一次返回 0 并被永久记住，之后即使 env 里已经有
    // `DSH_DNS_PORT=15353` 也再读不到，改写永远不生效。表现为「明明传了变量却没用」。
    if (g_dns_port_cached > 0) return g_dns_port_cached;
    static const char key[] = "DSH_DNS_PORT=";
    unsigned kl = sizeof(key) - 1;
    for (int i = 0; i < g_env_count; i++) {
        const char *e = g_env_store[i];
        unsigned k = 0;
        while (k < kl && e[k] && e[k] == key[k]) k++;
        if (k != kl) continue;
        int v = 0;
        const char *d = e + kl;
        while (*d >= '0' && *d <= '9') { v = v * 10 + (*d - '0'); d++; }
        if (v > 1023 && v < 65536) g_dns_port_cached = v;
        break;
    }
    return g_dns_port_cached;
}

// 诊断输出开关：环境里带 `DSH_TRAP_PROFILE=1` 时才把 [TRAPCNT] / [GUARD]
// 统计写到 stderr。
//
// 为什么要有这个开关：这些行是**排查工具**，不是用户输出。原先无条件打印，
// 于是扩展中心的装包进度窗里会混进一大片
//     [TRAPCNT] total=...
//     nr=14 c=13
//     nr=264 c=938
// 把真正的 apk/dpkg 报错挤到看不见的地方（实测装 OpenJDK 失败时，
// 用户看到的第一屏全是 nr= 统计，真正的原因
// `ERROR: java-common-1.0-r0.trigger: script exited with error 131`
// 在最后一行才出现）。
//
// 默认关闭；排查「App 进程内某个 syscall 被外层 seccomp 拦掉」时，
// 用 DSH_TRAP_PROFILE=1 起容器即可拿回全部统计。
static int g_trap_profile_cached = -1;
static int trap_profile_on(void) {
    if (g_trap_profile_cached >= 0) return g_trap_profile_cached;
    static const char key[] = "DSH_TRAP_PROFILE=";
    unsigned kl = sizeof(key) - 1;
    g_trap_profile_cached = 0;
    for (int i = 0; i < g_env_count; i++) {
        const char *e = g_env_store[i];
        unsigned k = 0;
        while (k < kl && e[k] && e[k] == key[k]) k++;
        if (k != kl) continue;
        const char *d = e + kl;
        if (d[0] == (char)49) { g_trap_profile_cached = 1; break; }  // '1'
    }
    return g_trap_profile_cached;
}

static int env_has_(const char *name) {
    unsigned nl = 0;
    while (name[nl]) nl++;
    for (int i = 0; i < g_env_count; i++) {
        const char *e = g_env_store[i];
        unsigned k = 0;
        while (k < nl && e[k] == name[k]) k++;
        if (k == nl && e[k] == '=') return 1;
    }
    return 0;
}

// 直接扫内核给的 envp（而不是 g_env_store）。
//
// 为什么必须单独一个函数：g_env_store 只在 loader_preload() 里被填充，而
// ldr_main 里判断 `DSH_ALPINE_DEBUG` 的那一行在**调用之前**求值。用 env_has_
// 就只能得到恒 0 —— 于是带 DSH_ALPINE_DEBUG=1 启动时一行日志都不打，
// 崩溃现场完全没有线索（issue #125 的「no output at all」就是这个）。
// ---- 崩溃现场可观测性（issue #125）----
//
// 现场反馈：#125 在 arm64 真机上「rootfs 部署成功、runner 每次 SIGSEGV(rc=139)、
// 一个字节输出都没有」，连 DSH_ALPINE_DEBUG=1 也静默。两个原因各自都要修：
//   · dbg 用 env_has_() 读到的是尚未填充的 g_env_store → 恒 0（见下方 ldr_main）；
//   · 就算打开了，也缺少「死在哪个阶段」的锚点 —— 崩溃发生在 child_run_raw 里，
//     而那里此前完全没有日志。
//
// 这里加两个只有 g_dbg 打开时才生效的东西：阶段标记 + 致命信号兜底打印。
// 正常路径（g_dbg=0）一行都不打，输出与之前完全一致。
static int g_dbg;
static const char *g_stage = "boot";

static void ldr_stage(const char *s) {
    g_stage = s;
    if (!g_dbg) return;
    ldr_puts("LOADER: stage ");
    ldr_puts(s);
    ldr_puts("\n");
}

// 致命信号兜底：打印「死在哪个阶段」再 exit(139)，**不返回**。
//
// 为什么不返回：返回就要走 sa_restorer（x86_64 必须自己写裸汇编桩），而
// 信号是在同一条指令上重复触发的 —— 返回等于立刻再挂一次，只在日志里刷屏。
// 直接 exit_group 既省掉 restorer 的架构差异，也让 rc 保持 139/135 的语义。
static void ldr_crash(int sig, void *info, void *uc) {
    (void)info; (void)uc;
    ldr_puts("LOADER: crash sig=");
    ldr_log1("", (long)sig, 10);
    ldr_puts("LOADER: crash last stage=");
    ldr_puts(g_stage);
    ldr_puts("\n");
    raw6(SYS_exit_group, 128 + sig, 0, 0, 0, 0, 0);
}

// 安装致命信号处理（仅 g_dbg 时调用）。
//
// ★x86_64 必须带 SA_RESTORER 并给 restorer —— 这一条实测踩过：
//   不带时内核在 do_sigaction 里直接判 -EFAULT，**handler 根本没装上**，
//   进程随后按默认动作死掉，我们一行字都打不出来（看起来像「没装 handler」）。
//   aarch64 走 VDSO 的通用 restorer，留 0 即可（与 ldr_sigaction_sigsys 一致）。
//   handler 本身不返回，所以不需要 SA_SIGINFO。
static void ldr_install_crash_handlers(void) {
    char sa[256];
    ldr_memset(sa, 0, sizeof(sa));
    *(unsigned long *)(sa + 0) = (unsigned long)ldr_crash;
#if defined(DSH_ARCH_AARCH64)
    *(unsigned long *)(sa + 8) = 0x40000000UL;                    // SA_NODEFER
    *(unsigned long *)(sa + 16) = 0;
#else
    *(unsigned long *)(sa + 8) = 0x40000000UL | 0x04000000UL;      // SA_NODEFER | SA_RESTORER
    *(unsigned long *)(sa + 16) = (unsigned long)__dsh_rt_sigreturn;
#endif
    raw6(SYS_rt_sigaction, 11 /*SIGSEGV*/, (long)sa, 0, 8, 0, 0);
    raw6(SYS_rt_sigaction,  7 /*SIGBUS*/,  (long)sa, 0, 8, 0, 0);
    raw6(SYS_rt_sigaction,  4 /*SIGILL*/,  (long)sa, 0, 8, 0, 0);
    raw6(SYS_rt_sigaction,  6 /*SIGABRT*/, (long)sa, 0, 8, 0, 0);
}

static int envp_has_(char **envp, const char *name) {
    if (!envp) return 0;
    unsigned nl = 0;
    while (name[nl]) nl++;
    for (int i = 0; envp[i]; i++) {
        const char *e = envp[i];
        unsigned k = 0;
        while (k < nl && e[k] == name[k]) k++;
        if (k == nl && e[k] == (char)61) return 1;
    }
    return 0;
}

static void env_fill_defaults(void) {
    if (!env_has_("HOME") && g_env_count < 127)
        scopy_(g_env_store[g_env_count++], "HOME=/root");
    if (!env_has_("TERM") && g_env_count < 127)
        scopy_(g_env_store[g_env_count++], "TERM=linux");
    // SHELL 被 env_drop_host 丢掉了（宿主的 /system/bin/sh 在容器里不存在），
    // 这里补容器的。缺了它 `$SHELL -c ...` 类脚本会拿到空值。
    if (!env_has_("SHELL") && g_env_count < 127)
        scopy_(g_env_store[g_env_count++], "SHELL=/bin/sh");
    // TMPDIR 被 env_drop_host 丢掉后必须补容器的 /tmp，否则 os.tmpdir() 会
    // 退回 libc 默认值（musl 是 /tmp，行为正确，但不能依赖它）——补上更确定。
    // 实测：宿主 TMPDIR 泄漏进来时一跑就 ENOENT（见 env_drop_host 的注释）。
    if (!env_has_("TMPDIR") && g_env_count < 127)
        scopy_(g_env_store[g_env_count++], "TMPDIR=/tmp");
    // R41：Android 语义的根目录。传进来的宿主值已在 env_drop_host 里按值判断，
    // 这里兜底填容器自己的默认值（与 -m /system:/system、-m /data:/data 对应）。
    if (!env_has_("ANDROID_ROOT") && g_env_count < 127)
        scopy_(g_env_store[g_env_count++], "ANDROID_ROOT=/system");
    if (!env_has_("ANDROID_DATA") && g_env_count < 127)
        scopy_(g_env_store[g_env_count++], "ANDROID_DATA=/data");
}

static int scmp_(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return (unsigned char)*a - (unsigned char)*b;
}
static void scopy_(char *d, const char *s) { while (*s) *d++ = *s++; *d = 0; }

// guest 绝对路径 -> 相对 rootfs fd 的 "./..."（静态缓冲）
static char *script_rel(const char *abs) {
    static char buf[PATH_MAX];
    buf[0] = (char)46;
    const char *p = abs; char *d = buf + 1; int lim = PATH_MAX - 2;
    while (*p && lim-- > 0) *d++ = *p++;
    *d = 0;
    return buf;
}

// v8：把一段 PT_LOAD 直接以文件映射装到目标地址（零拷贝，替代 memcpy）。
//   与内核 load_elf_binary 同思路：建立文件页映射，按需缺页。
//   调用前调用方已把整段预留成 anon RW（段间空隙=零页），这里用 MAP_FIXED 覆盖文件部分。
static int map_seg_file(long fd, unsigned long target_base, const Elf64_Phdr *ph) {
    const unsigned long PAGE = 0x1000UL;
    unsigned long off    = (unsigned long)ph->p_offset;
    unsigned long vaddr  = (unsigned long)ph->p_vaddr;
    unsigned long filesz = (unsigned long)ph->p_filesz;
    unsigned long memsz  = (unsigned long)ph->p_memsz;
    if (memsz == 0) return 0;
    if (filesz == 0) return 0;   // 纯 BSS 段：anon RW 零页已足够

    unsigned long page_off = off & ~(PAGE - 1);
    unsigned long delta    = off - page_off;
    unsigned long map_addr = target_base + vaddr - delta;
    unsigned long file_len = (filesz + delta + PAGE - 1) & ~(PAGE - 1);

    // ★先看文件是否够长，能为整个映射提供后备（关键修复）。
    //   Ubuntu/glibc 的 ld.so 第二段 offset=0x2e988 filesz=0x2814，文件总长 0x31cc0；
    //   file_len 向上取整到 0x4000 后已越过 EOF。此时若用 MAP_FIXED 映射并在
    //   filesz→page_end 之间清零 BSS，就会写到 EOF 之后 → 内核投递 SIGBUS
    //   （实测 rc=135 = 128+7）。musl 的段布局恰好不触发，所以此前一直没暴露。
    //   取文件长度用 lseek 而不是 fstat：手写 struct stat 的字段偏移在
    //   aarch64/bionic 上极易搞错，实测写错会直接 SIGSEGV（rc=139）。
    long fsz = raw6(SYS_lseek, fd, 0, 2 /*SEEK_END*/, 0, 0, 0);
    if (fsz < 0) fsz = 0;
    unsigned long avail = (fsz > 0 && (unsigned long)fsz > page_off)
                          ? ((unsigned long)fsz - page_off) : 0;

    if (avail >= file_len) {
        // 快路径：整段都有文件后备 → 直接文件映射（零拷贝）
        long m = raw6(SYS_mmap, (long)map_addr, (long)file_len, 7 /*RWX*/,
                      0x12 /*MAP_PRIVATE|MAP_FIXED*/, fd, (long)page_off);
        if (m < 0 && m > -4096) return -1;
        // 文件映射会覆盖 filesz 所在整页，把 filesz 之后到页尾的 BSS 部分清零
        if (memsz > filesz && (filesz % PAGE) != 0) {
            unsigned char *z = (unsigned char *)(target_base + vaddr + filesz);
            unsigned long page_end = ((target_base + vaddr + filesz) & ~(PAGE - 1)) + PAGE;
            while ((unsigned long)z < page_end) *z++ = 0;
        }
    } else {
        // 慢路径：映射会越过 EOF → 只 pread 真实存在的 filesz 字节到
        //   已 anon 清零的保留区，绝不触碰 EOF 之后的页（否则 SIGBUS）。
        long got = raw6(SYS_pread64, fd, (long)(target_base + vaddr),
                        (long)filesz, (long)off, 0, 0);
        if (got != (long)filesz) return -1;
        // ★保留区是 anon **RW**（不可执行）。代码段走到这条慢路径时（段末页越过 EOF：
        //   只有 .text + .bss、没有 .data 的静态程序就是这样），pread 进来的代码不可执行，
        //   跳到 entry 即 SIGSEGV（2026-12-16 ldr_bench 无 .data 变体实测）。
        //   只对可执行段（PF_X）补 RWX：数据段（busybox / ld-musl 的 RW 段都走慢路径）
        //   保持 anon RW 即可，省一次 mprotect，也不把数据页变成可执行。
        if (ph->p_flags & 1 /*PF_X*/) {
            long pr = raw6(SYS_mprotect, (long)map_addr, (long)file_len, 7 /*RWX*/, 0, 0, 0);
            if (pr < 0 && pr > -4096) return -1;
        }
    }
    return 0;
}

// ================= 子进程：纯 raw syscall 加载并跳转 =================
static __attribute__((noinline)) void child_run_raw(long argc_dummy) {
    unsigned long ilen = g_interp_len, glen = g_guest_len;
    if (!ilen || !glen) { ldr_puts("LOADER: no interp/guest\n"); raw6(SYS_exit_group, 126, 0, 0, 0, 0, 0); }

    Elf64_Ehdr *ieh = (Elf64_Ehdr *)g_interp_buf;
    Elf64_Ehdr *geh = (Elf64_Ehdr *)g_guest_buf;
    if (geh->e_ident[0] != 0x7F) { ldr_puts("LOADER: guest not ELF\n"); raw6(SYS_exit_group, 125, 0, 0, 0, 0, 0); }



    const unsigned long IHI = 0x7000000000UL;
    // ★ET_EXEC（如 Alpine 的 gcc / binutils）的绝对地址已烙死在 ELF 里，必须原位加载（base=0）；
    //   只有 ET_DYN（PIE，如 busybox）才能挑基址。此前一律按 0x5000000000 偏移映射，
    //   导致 ET_EXEC 的代码按 0x5000400000 拷贝但内部地址仍是 0x400000 -> 取指即崩。
    const int guest_is_dyn = (geh->e_type == ET_DYN);
    const unsigned long GHI = guest_is_dyn ? 0x5000000000UL : 0UL;

    // ---- 静态二进制支持 ----
    // 没有 PT_INTERP 的程序（`gcc -static` 产物）不需要 ld.so 参与。
    // 原先一律先把 interp 映射好再跳 guest 的 e_entry（interp 的 entry），
    // 静态程序会因此被 ld.so 当成「动态程序但没有 PT_DYNAMIC」而断言失败
    // （实测 glibc 报 rtld_setup_main_map 断言；proroot 报 failed no PT_DYNAMIC）。
    // 这里检出后跳过 interp 装载，entry 直接取 guest 自己的 e_entry。
    int guest_static = 1;
    for (int i = 0; i < geh->e_phnum; i++) {
        if (((Elf64_Phdr *)(g_guest_buf + geh->e_phoff))[i].p_type == PT_INTERP) { guest_static = 0; break; }
    }

    ldr_stage("map-interp");
    // ---- 映射 interp ----
    Elf64_Phdr *iph = (Elf64_Phdr *)(g_interp_buf + ieh->e_phoff);
    unsigned long ilo = ~0UL, ihi = 0;
    for (int i = 0; i < ieh->e_phnum; i++) {
        if (iph[i].p_type != PT_LOAD) continue;
        unsigned long s = iph[i].p_vaddr & ~0xFFFUL;
        unsigned long e = (iph[i].p_vaddr + iph[i].p_memsz + 0xFFF) & ~0xFFFUL;
        if (s < ilo) ilo = s;
        if (e > ihi) ihi = e;
    }
    if (ilo == ~0UL && !guest_static) { ldr_puts("LOADER: interp has no PT_LOAD\n"); raw6(SYS_exit_group, 124, 0, 0, 0, 0, 0); }
    if (guest_static) { ilo = 0; ihi = 0; }
    unsigned long ispan = ihi - ilo;
    (void)ispan;
    if (!guest_static) {
        // 整段预留 anon RW（段间空隙为零页，可读写），随后文件映射覆盖文件部分。
        //
        // ★不能只靠 MAP_FIXED_NOREPLACE(0x100000)：它是 **Linux 4.17** 才有的标志。
        //   老内核（实测 Android 模拟器 emulator-5554 是 **3.18.91**）不认识这个位，
        //   会把它当「不认识的标志」忽略掉 —— 请求变成普通的 hint 型 mmap，
        //   内核可以（也确实）返回**别的地址**，而下面 PT_LOAD 的 MAP_FIXED 与
        //   慢路径的 pread64 全都按 IHI+ilo 这个绝对值来算 → 写进未映射区。
        //   实测症状：mmap 返回 0x7e66ba588000（不是 0x7000000000），随后
        //   `pread64(4, 0x70000a1aa0, 2404, 658080) = -1 EFAULT` → exit_group(131)
        //   → 容器内所有需要 fork+exec 的操作（shell 跑任何外部命令、gcc 拉 cc1/as/ld）
        //   全部静默失败。
        //   修法：**必须校验返回地址 == 请求地址**，不等就用 MAP_FIXED 严格重来。
        long want = (long)(IHI + ilo);
        long rv = raw6(SYS_mmap, want, (long)ispan, 3 /*RW*/,
                       0x22 /*PRIVATE|ANON*/ | 0x100000 /*FIXED_NOREPLACE*/, -1, 0);
        if (rv >= 0 && rv > -4096 && rv != want) {
            // 内核给了别处：先撤掉这段「跑偏」的映射，再用 MAP_FIXED 严格落位
            raw6(SYS_munmap, rv, (long)ispan, 0, 0, 0, 0);
            rv = -1;
        }
        if (rv < 0 && rv > -4096) {
            rv = raw6(SYS_mmap, want, (long)ispan, 3 /*RW*/, 0x32 /*PRIVATE|ANON|FIXED*/, -1, 0);
        }
        if (rv < 0 && rv > -4096) { ldr_puts("LOADER: interp mmap FAIL\n"); raw6(SYS_exit_group, 123, 0, 0, 0, 0, 0); }
        if (rv != want) { ldr_puts("LOADER: interp mmap misplaced\n"); raw6(SYS_exit_group, 123, 0, 0, 0, 0, 0); }
    }
    if (!guest_static) {
        for (int i = 0; i < ieh->e_phnum; i++) {
            if (iph[i].p_type != PT_LOAD) continue;
            if (map_seg_file((long)g_interp_fd, IHI, &iph[i]) != 0) {
                ldr_puts("LOADER: interp seg map FAIL\n");
                raw6(SYS_exit_group, 131, 0, 0, 0, 0, 0);
            }
        }
    }

    ldr_stage("map-guest");
    // ---- 映射 guest ----
    Elf64_Phdr *gph = (Elf64_Phdr *)(g_guest_buf + geh->e_phoff);
    unsigned long glo = ~0UL, ghi = 0;
    for (int i = 0; i < geh->e_phnum; i++) {
        if (gph[i].p_type != PT_LOAD) continue;
        unsigned long s = gph[i].p_vaddr & ~0xFFFUL;
        unsigned long e = (gph[i].p_vaddr + gph[i].p_memsz + 0xFFF) & ~0xFFFUL;
        if (s < glo) glo = s;
        if (e > ghi) ghi = e;
    }
    if (glo == ~0UL) { ldr_puts("LOADER: guest has no PT_LOAD\n"); raw6(SYS_exit_group, 122, 0, 0, 0, 0, 0); }
    unsigned long gspan = ghi - glo;
    {
        // 同上：FIXED_NOREPLACE 在 4.17 之前的内核上会被忽略，必须校验落位地址。
        long gwant = (long)(GHI + glo);
        long rv = raw6(SYS_mmap, gwant, (long)gspan, 3 /*RW*/,
                       0x22 | 0x100000, -1, 0);
        if (rv >= 0 && rv > -4096 && rv != gwant) {
            raw6(SYS_munmap, rv, (long)gspan, 0, 0, 0, 0);
            rv = -1;
        }
        if (rv < 0 && rv > -4096) {
            rv = raw6(SYS_mmap, gwant, (long)gspan, 3, 0x32 /*FIXED*/, -1, 0);
        }
        if (rv < 0 && rv > -4096) { ldr_puts("LOADER: guest mmap FAIL\n"); raw6(SYS_exit_group, 121, 0, 0, 0, 0, 0); }
        if (rv != gwant) { ldr_puts("LOADER: guest mmap misplaced\n"); raw6(SYS_exit_group, 121, 0, 0, 0, 0, 0); }
    }
    for (int i = 0; i < geh->e_phnum; i++) {
        if (gph[i].p_type != PT_LOAD) continue;
        if (map_seg_file((long)g_guest_fd, GHI, &gph[i]) != 0) {
            ldr_puts("LOADER: guest seg map FAIL\n");
            raw6(SYS_exit_group, 132, 0, 0, 0, 0, 0);
        }
    }

    ldr_stage("build-stack");
    // ---- 建栈 ----
    // 栈从 8MB 降到 2MB：实测 guest 程序极少用到 >2MB 栈，
    // 而每次 exec 都 mmap 8MB 匿名区是有代价的（page table + 清零）。
    // 栈：2MB 足够（实测 guest 极少超 1MB）。不带 MAP_POPULATE，按需缺页，
    // 避免每次 exec 预填 512 个页表项（那是固定开销的主要部分之一）。
    unsigned long stksz = 2UL << 20;
    long stk = raw6(SYS_mmap, 0, (long)stksz, 3 /*RW*/, 0x22, -1, 0);
    if (stk < 0 && stk > -4096) { ldr_puts("LOADER: stack mmap FAIL\n"); raw6(SYS_exit_group, 120, 0, 0, 0, 0, 0); }
    unsigned char *sp = (unsigned char *)(stk + stksz);

    // 字符串区（逆序压）
    static char *argv_ptrs[40];
    int ac = g_argv_count;
    for (int i = ac - 1; i >= 0; i--) {
        unsigned long l = slen_(g_argv_store[i]) + 1;
        sp -= l; copy_(sp, g_argv_store[i], l);
    }
    // 重新按正序记录指针（因为上面逆序压，位置需重算）
    // 简单做法：再扫一遍栈不可行，改为正序压并保存指针
    // 重新来：重置 sp 到顶再正序压
    sp = (unsigned char *)(stk + stksz);
    static char *ap[256];
    for (int i = ac - 1; i >= 0; i--) {
        unsigned long l = slen_(g_argv_store[i]) + 1;
        sp -= l; copy_(sp, g_argv_store[i], l); ap[i] = (char *)sp;
    }
    static char *ep[128];
    int ec = g_env_count;
    for (int i = ec - 1; i >= 0; i--) {
        unsigned long l = slen_(g_env_store[i]) + 1;
        sp -= l; copy_(sp, g_env_store[i], l); ep[i] = (char *)sp;
    }
    unsigned long gl2 = slen_(g_guest_path) + 1;
    sp -= gl2; copy_(sp, g_guest_path, gl2); char *execfn = (char *)sp;
    sp -= 16; for (int i = 0; i < 16; i++) sp[i] = (unsigned char)(i * 7 + 13);
    void *at_random = sp;
    sp = (unsigned char *)((unsigned long)sp & ~15UL);

    struct { uint64_t k, v; } aux[16];
    int n = 0;
    // ★AT_PHDR 必须指向「程序头在内存中的真实地址」，不是文件偏移：
    //   ET_EXEC 的 PHDR 在 0x400040（含 0x400000 基），ET_DYN 则是 GHI + e_phoff。
    //   取法：在 PT_LOAD 里找覆盖 e_phoff 的那一段，用 p_vaddr + (e_phoff - p_offset)。
    unsigned long phdr_addr = GHI + geh->e_phoff;
    for (int i = 0; i < geh->e_phnum; i++) {
        if (gph[i].p_type != PT_LOAD) continue;
        if (geh->e_phoff >= gph[i].p_offset &&
            geh->e_phoff < gph[i].p_offset + gph[i].p_filesz) {
            phdr_addr = GHI + gph[i].p_vaddr + (geh->e_phoff - gph[i].p_offset);
            break;
        }
    }
    aux[n].k = AT_PHDR;  aux[n++].v = phdr_addr;
    aux[n].k = AT_PHENT; aux[n++].v = geh->e_phentsize;
    aux[n].k = AT_PHNUM; aux[n++].v = geh->e_phnum;
    aux[n].k = AT_BASE;  aux[n++].v = guest_static ? 0UL : IHI;   // 静态程序没有 interp 基址
    aux[n].k = AT_ENTRY; aux[n++].v = GHI + geh->e_entry;
    aux[n].k = AT_EXECFN;aux[n++].v = (uint64_t)execfn;
    aux[n].k = AT_RANDOM;aux[n++].v = (uint64_t)at_random;
    aux[n].k = AT_PAGESZ;aux[n++].v = 4096;
    aux[n].k = AT_UID;   aux[n++].v = 2000;
    aux[n].k = AT_EUID;  aux[n++].v = 2000;
    aux[n].k = AT_GID;   aux[n++].v = 2000;
    aux[n].k = AT_EGID;  aux[n++].v = 2000;
    aux[n].k = AT_HWCAP; aux[n++].v = 0;
    aux[n].k = AT_SECURE;aux[n++].v = 0;
    aux[n].k = AT_NULL;  aux[n++].v = 0;

    // ★AArch64 ABI 要求进入 ELF 入口时 sp 必须 16 字节对齐。
    //   本函数在 auxv 之后还要压入 8 字节槽：(envp NULL) + ec + (argv NULL) + ac + argc
    //   = 3 + ec + ac 个槽，即偏移 8*(3+ec+ac)。只有 ec+ac 为奇数时它才是 16 的倍数。
    //   漏掉这一步时 sp 会落在 8 mod 16 上，glibc 的 ld.so 入口第一条
    //   `stp x29,x30,[sp,#-16]!` 直接触发 SIGBUS/BUS_ADRALN
    //   （实测 Ubuntu rootfs 必崩，而 musl 不要求对齐所以 Alpine 一直正常）。
    // ★补位必须压在 auxv「之前」（更高地址），绝不能插在 envp NULL 与 auxv 之间 ——
    //   glibc 从 envp 往后走去找 auxv，插在中间会被读成 AT_NULL，导致 auxv 被当成空的
    //   （实测症状：ld.so 误判成「被直接调用」，把 argv[1] 当程序名去 dlopen，
    //    报 `-c: cannot open shared object file`）。
    if ((((unsigned long)ec + (unsigned long)ac) & 1UL) == 0UL) {
        sp -= 8; *(uint64_t *)sp = 0;
    }

    for (int i = n - 1; i >= 0; i--) { sp -= 16; copy_(sp, &aux[i], 16); }

    sp -= 8; *(uint64_t *)sp = 0;
    for (int i = ec - 1; i >= 0; i--) { sp -= 8; *(uint64_t *)sp = (uint64_t)ep[i]; }
    sp -= 8; *(uint64_t *)sp = 0;
    for (int i = ac - 1; i >= 0; i--) { sp -= 8; *(uint64_t *)sp = (uint64_t)ap[i]; }
    sp -= 8; *(uint64_t *)sp = (uint64_t)ac;

    ldr_stage("jump-entry");
    // 静态：直接从 guest 入口进；动态：先进 interp 的入口
    unsigned long entry = guest_static ? (GHI + geh->e_entry) : (IHI + ieh->e_entry);
    // ★跳转前必须解除 SIGSYS 阻塞：本函数可能在 SIGSYS handler 内被调用
    //   （进程内 execve 路径），此时 SIGSYS 在掩码里被阻塞，guest 第一条被拦
    //   syscall 就会被内核直接 kill（Bad system call / exit 159）。
    { unsigned long set = 1UL << (31 - 1);   // SIGSYS=31 -> bit 30
      raw6(SYS_rt_sigprocmask, 1 /*SIG_UNBLOCK*/, (long)&set, 0, 8, 0, 0); }
    // 跳转（不再返回）
#if defined(DSH_ARCH_AARCH64)
    register unsigned long x0 __asm__("x0") = (unsigned long)sp;
    __asm__ volatile("mov sp, %0\n br %1\n" :: "r"(x0), "r"(entry) : "memory");
#else
    // x86_64：guest 入口只接 rsp（SysV 进程入口 rsp 指向 argc，无返回地址）
    __asm__ volatile("movq %0, %%rsp\n\tjmp *%1\n" :: "r"((unsigned long)sp), "r"(entry) : "memory");
#endif
    raw6(SYS_exit_group, 119, 0, 0, 0, 0, 0);
}

// ================= SIGSYS handler（无 libc） =================
// ================= bind 映射表（等价 proot -b / -m）=================
// 用法： dsh-alpine -m <guest路径>:<宿主路径> ... <rootfs> <interp> <guest> [args]
// 语义：guest 内访问 <guest路径> 前缀时，实际落到宿主的 <宿主路径> 下。
//   例：-m /sdcard:/sdcard  →  guest 的 /sdcard/x 读宿主 /sdcard/x
// 16：固定 3 个别名（/eng /ws /dsh）+ 宿主根（/storage/emulated/0、
// /data/user/0/<pkg>/files）+ 工作区与公共目录的软链解析副本，实测 8 已到顶。
// 预编译产物里的这个值是编译期常量，改这里必须重编 libdsh_alpine.so。
#define MAX_BIND 16
static int  g_bind_n;
static int  g_bind_glen[MAX_BIND];
static int  g_bind_hlen[MAX_BIND];
static char g_bind_g[MAX_BIND][PATH_MAX];
static char g_bind_h[MAX_BIND][PATH_MAX];

static void bind_add(const char *spec) {
    if (g_bind_n >= MAX_BIND) return;
    // 拆 "guest:host"（用最后出现的 ":"，避免 Windows 盘符式 host 被切错）
    int sep = -1;
    for (int i = 0; spec[i]; i++) if (spec[i] == (char)58) sep = i;
    if (sep <= 0) return;
    int gi = 0; for (int i = 0; i < sep && gi < PATH_MAX - 1; i++) g_bind_g[g_bind_n][gi++] = spec[i];
    g_bind_g[g_bind_n][gi] = 0;
    while (gi > 1 && g_bind_g[g_bind_n][gi - 1] == (char)47) g_bind_g[g_bind_n][--gi] = 0;
    int hi = 0; for (int i = sep + 1; spec[i] && hi < PATH_MAX - 1; i++) g_bind_h[g_bind_n][hi++] = spec[i];
    g_bind_h[g_bind_n][hi] = 0;
    while (hi > 1 && g_bind_h[g_bind_n][hi - 1] == (char)47) g_bind_h[g_bind_n][--hi] = 0;
    if (gi == 0 || hi == 0) return;
    g_bind_glen[g_bind_n] = gi;
    g_bind_hlen[g_bind_n] = hi;
    g_bind_n++;
}

// path 命中某个 bind 的 guest 前缀则改写为宿主绝对路径，返回 1
static int bind_map(const char *path, char *out) {
    for (int k = 0; k < g_bind_n; k++) {
        int gl = g_bind_glen[k];
        int ok = 1;
        for (int i = 0; i < gl; i++) if (path[i] != g_bind_g[k][i]) { ok = 0; break; }
        if (!ok) continue;
        // 边界：前缀后必须是 0 或 "/"（避免 /sdc 误匹配 /sdcard）
        if (path[gl] != 0 && path[gl] != (char)47) continue;
        int o = 0;
        for (int i = 0; i < g_bind_hlen[k] && o < PATH_MAX - 1; i++) out[o++] = g_bind_h[k][i];
        const char *rest = path + gl;
        if (*rest == 0) { out[o] = 0; return 1; }
        while (*rest && o < PATH_MAX - 1) out[o++] = *rest++;
        out[o] = 0;
        return 1;
    }
    return 0;
}

static void make_rel(char *buf, const char *path) {
    buf[0] = '.'; char *d = buf + 1; const char *s = path;
    int lim = PATH_MAX - 2;
    while (*s && lim-- > 0) *d++ = *s++;
    *d = 0;
}

// ★反向映射：把宿主机绝对路径裁成 guest 视图。返回裁剪后的长度。
//
// 为什么必须有这个：musl 的 realpath() 实现是
//     open(path, O_PATH) → readlink("/proc/self/fd/N")
// 而 /proc 整棵前缀是**透传给宿主**的（见 is_host_passthrough），所以
// readlink 返回的是**宿主机真实路径**。realpath 拿到后还要拿它去 stat，
// 容器里那个路径不存在 → realpath 对**任何** bind 挂载点下的路径都失败。
//
// 实测（模拟器 x86_64）：
//     realpath("/dsh")  → FAIL No such file or directory
//     realpath("/tmp")  → FAIL No such file or directory
// 而 stat("/dsh") / open("/dsh") 全正常 —— 只有 realpath 挂。
//
// 后果不只是「少个工具」：Node 的 fs.realpathSync 会抛，chokidar 拿到
// 非法 base 后去 watch("/")，报 `EACCES: permission denied, watch '/'`，
// 直接把 hmr 插件干挂 → 引擎启动失败（required plugin did not activate）。
//
// 匹配顺序：bind 表优先（更具体的宿主路径先匹配），再退到 rootfs 前缀。
// 都不匹配返回 -1，调用方保持原样。
static int host_to_guest(char *buf, int rv) {
    if (rv <= 0 || buf[0] != (char)47) return -1;
    int best = -1, best_len = 0;
    // 1) bind 表反查：宿主路径 → guest 前缀。取最长匹配。
    for (int k = 0; k < g_bind_n; k++) {
        int hl = g_bind_hlen[k];
        if (hl <= best_len || hl > rv) continue;
        int ok = 1;
        for (int i = 0; i < hl; i++) if (buf[i] != g_bind_h[k][i]) { ok = 0; break; }
        if (!ok) continue;
        if (rv > hl && buf[hl] != (char)47) continue;
        best = k; best_len = hl;
    }
    if (best >= 0) {
        char tmp[PATH_MAX];
        int o = 0;
        for (int i = 0; i < g_bind_glen[best] && o < PATH_MAX - 1; i++) tmp[o++] = g_bind_g[best][i];
        const char *rest = buf + best_len;
        if (*rest == 0) {
            if (o == 0) { tmp[o++] = (char)47; }
        } else {
            while (*rest && o < PATH_MAX - 1) tmp[o++] = *rest++;
        }
        tmp[o] = 0;
        for (int i = 0; i <= o; i++) buf[i] = tmp[i];
        return o;
    }
    // 2) rootfs 前缀：宿主 rootfs 下的一切都是 guest 的 "/"
    if (g_rootfs_host_len > 0 && rv >= g_rootfs_host_len) {
        int match = 1;
        for (int k = 0; k < g_rootfs_host_len; k++) {
            if (buf[k] != g_rootfs_host[k]) { match = 0; break; }
        }
        // 前缀必须落在路径边界上（/x/alpine 不匹配 /x/alpine2）
        if (match && buf[g_rootfs_host_len] != 0 && buf[g_rootfs_host_len] != (char)47) match = 0;
        if (match) {
            const char *rest = buf + g_rootfs_host_len;
            if (*rest == 0) { buf[0] = (char)47; buf[1] = 0; return 1; }
            int n2 = 0;
            while (rest[n2] && n2 < PATH_MAX - 1) { buf[n2] = rest[n2]; n2++; }
            buf[n2] = 0;
            return n2;
        }
    }
    return -1;
}

// ★拼出「宿主机绝对路径」：g_rootfs_host + guest 路径。
//   仅用于不走 *at 接口的老式系统调用（statfs / fstatfs 这类没有 dirfd 参数的）。
//   有 *at 版本的一律用 g_rootfs_fd 相对解析，避免字符串拼接带来的竞态。
// ============================================================================
// 路径规范化与宿主隔离（2026-12-15，模拟器实测补）
// ============================================================================
// 实测漏洞：
//   1) 相对路径 ".." 逃出 rootfs：容器 cwd 是宿主真实目录，8 层 .. 可读宿主
//      /etc/hosts；fchdir(open("/proc")) 后 ../etc/hosts 同样读到宿主文件。
//   2) /proc 整棵透传暴露宿主进程：可读宿主 node 的 environ（含
//      DSH_BRIDGE_TOKEN）、maps、root；还能 ptrace/kill 宿主进程。
//   3) 绝对符号链接（ln -sf /proc/<node>/environ /tmp/x）绕过路径翻译，
//      内核按宿主根解析直接读到宿主文件。
// 修法：所有路径先做 guest 语义规范化（. / .. 永不越过 /），/proc 只允许
// 自身与可确认的 guest 进程（DSH_EXEC_ID 标记/后代），宿主 pid 一律 EACCES；
// 创建符号链接时绝对目标改写成相对目标。
static char g_guest_cwd[PATH_MAX];      // 最近一次成功 chdir 的 guest 绝对路径
static int  g_guest_cwd_ok;
static char g_exec_id[96];              // 自身环境的 DSH_EXEC_ID（进程隔离依据）
static int  g_exec_id_ok;

static int path_is_under(const char *p, const char *pfx) {
    int i = 0;
    while (pfx[i]) { if (p[i] != pfx[i]) return 0; i++; }
    return p[i] == 0 || p[i] == (char)47;
}

static void ldr_init_guest_cwd(void) {
    char cwd[PATH_MAX];
    long n = raw6(SYS_getcwd, (long)cwd, PATH_MAX - 1, 0, 0, 0, 0);
    if (n > 0) {
        cwd[n] = 0;
        int g = host_to_guest(cwd, (int)n);
        if (g >= 0) {
            int i = 0;
            while (cwd[i] && i < PATH_MAX - 1) { g_guest_cwd[i] = cwd[i]; i++; }
            g_guest_cwd[i] = 0;
            g_guest_cwd_ok = 1;
            return;
        }
    }
    g_guest_cwd[0] = (char)47; g_guest_cwd[1] = 0;
    g_guest_cwd_ok = 1;
}

// guest 路径规范化：以 g_guest_cwd 为基准补全相对路径，处理 . 与 ..，永不越过 "/"。
static int guest_norm_path(const char *in, char *out) {
    if (!in) return -1;
    char tmp[PATH_MAX * 2];
    int n = 0;
    if (in[0] != (char)47) {
        const char *base = g_guest_cwd_ok ? g_guest_cwd : "/";
        while (*base && n < (int)sizeof(tmp) - 3) tmp[n++] = *base++;
        if (n == 0 || tmp[n - 1] != (char)47) tmp[n++] = (char)47;
    }
    int i = 0;
    while (in[i] && n < (int)sizeof(tmp) - 2) tmp[n++] = in[i++];
    tmp[n] = 0;

    char work[PATH_MAX];
    int w = 0;
    work[w++] = (char)47;
    const char *s = tmp;
    while (*s) {
        while (*s == (char)47) s++;
        if (!*s) break;
        const char *seg = s;
        while (*s && *s != (char)47) s++;
        int len = (int)(s - seg);
        if (len == 1 && seg[0] == (char)46) continue;
        if (len == 2 && seg[0] == (char)46 && seg[1] == (char)46) {
            if (w > 1) {
                if (work[w - 1] == (char)47) w--;
                while (w > 1 && work[w - 1] != (char)47) w--;
            }
            continue;
        }
        if (w > 1 && work[w - 1] != (char)47) {
            if (w >= PATH_MAX - 1) return -1;
            work[w++] = (char)47;
        }
        if (w + len >= PATH_MAX - 1) return -1;
        for (int k = 0; k < len; k++) work[w++] = seg[k];
    }
    if (w == 0) work[w++] = (char)47;
    work[w] = 0;
    for (int k = 0; k <= w; k++) out[k] = work[k];
    return w;
}

static long ldr_raw_read(const char *path, char *buf, int cap) {
    long fd = raw6(SYS_openat, -100, (long)path, 0, 0, 0, 0);
    if (fd < 0) return fd;
    long n = raw6(SYS_read, fd, (long)buf, cap - 1, 0, 0, 0);
    raw6(SYS_close, fd, 0, 0, 0, 0, 0);
    if (n < 0) return n;
    if (n >= cap) n = cap - 1;
    buf[n] = 0;
    return n;
}

static void ldr_num_str(long v, char *dst, int *pos) {
    char t[24]; int m = 0;
    if (v == 0) t[m++] = (char)48;
    while (v > 0 && m < 23) { t[m++] = (char)(48 + v % 10); v /= 10; }
    while (m > 0) dst[(*pos)++] = t[--m];
}

static void ldr_proc_path(long pid, const char *suffix, char *out) {
    int n = 0;
    const char *pre = "/proc/";
    while (*pre) out[n++] = *pre++;
    ldr_num_str(pid, out, &n);
    const char *s = suffix;
    while (*s) out[n++] = *s++;
    out[n] = 0;
}

static void ldr_load_exec_id(void) {
    if (g_exec_id_ok) return;
    g_exec_id_ok = 1;
    char buf[4096];
    long n = ldr_raw_read("/proc/self/environ", buf, sizeof(buf));
    if (n <= 0) return;
    const char *key = "DSH_EXEC_ID=";
    for (long i = 0; i < n; ) {
        const char *e = buf + i;
        int j = 0;
        while (key[j] && e[j] == key[j]) j++;
        if (!key[j]) {
            const char *v = e + j;
            int k = 0;
            while (v[k] && v[k] != (char)0 && k < (int)sizeof(g_exec_id) - 1) {
                g_exec_id[k] = v[k]; k++;
            }
            g_exec_id[k] = 0;
            return;
        }
        while (i < n && buf[i] != 0) i++;
        i++;
    }
}

// 目标 pid 是否是自身进程的线程（tgid == self）
static int pid_thread_of_self(long pid, long self) {
    char path[64], buf[512];
    ldr_proc_path(pid, "/status", path);
    long n = ldr_raw_read(path, buf, sizeof(buf));
    if (n <= 0) return 0;
    for (long i = 0; i + 5 < n; i++) {
        if (buf[i] == (char)84 && buf[i+1] == (char)103 && buf[i+2] == (char)105 &&
            buf[i+3] == (char)100 && buf[i+4] == (char)58) {
            long v = 0; long k = i + 5;
            while (k < n && (buf[k] == (char)32 || buf[k] == (char)9)) k++;
            while (k < n && buf[k] >= (char)48 && buf[k] <= (char)57) { v = v * 10 + (buf[k] - 48); k++; }
            return v == self;
        }
    }
    return 0;
}

// 目标 pid 是否带 DSH_EXEC_ID（任意容器执行写入的 guest 标记）。
// ★按「有标记」而不是「同一次 exec 同值」：容器内跨终端/跨 /dev/linux/exec 的
//   guest 进程（比如后台守护进程）也应能被 kill；宿主 app/node/其它 App 都没
//   有该标记，仍然拒绝。
static int pid_marker_matches(long pid) {
    char path[64], buf[4096];
    ldr_proc_path(pid, "/environ", path);
    long n = ldr_raw_read(path, buf, sizeof(buf));
    if (n <= 0) return 0;
    const char *key = "DSH_EXEC_ID=";
    int kl = 12;
    for (long i = 0; i < n; ) {
        const char *e = buf + i;
        int j = 0;
        while (j < kl && e[j] == key[j]) j++;
        if (j == kl) return 1;
        while (i < n && buf[i] != 0) i++;
        i++;
    }
    return 0;
}

// 目标 pid 的祖先链里是否有 self（guest 自己 fork 的后代）
static int pid_ancestor_is_self(long pid, long self) {
    long cur = pid;
    for (int d = 0; d < 16 && cur > 1; d++) {
        if (cur == self) return 1;
        char path[64], buf[512];
        ldr_proc_path(cur, "/stat", path);
        long n = ldr_raw_read(path, buf, sizeof(buf));
        if (n <= 0) return 0;
        int last = -1;
        for (long k = 0; k + 1 < n; k++)
            if (buf[k] == (char)41 && buf[k+1] == (char)32) last = (int)k;
        if (last < 0) return 0;
        long k = last + 2;
        while (k < n && buf[k] != (char)32) k++;       // state
        while (k < n && buf[k] == (char)32) k++;
        long pp = 0;
        while (k < n && buf[k] >= (char)48 && buf[k] <= (char)57) { pp = pp * 10 + (buf[k] - 48); k++; }
        cur = pp;
    }
    return 0;
}

static int guest_pid_allowed(long pid) {
    if (pid <= 0) return 0;
    long self = raw6(SYS_getpid, 0, 0, 0, 0, 0, 0);
    if (pid == self) return 1;
    if (pid_thread_of_self(pid, self)) return 1;
    if (pid_marker_matches(pid)) return 1;
    if (pid_ancestor_is_self(pid, self)) return 1;
    return 0;
}

// 从 /proc/self/fdinfo/<fd> 取 pidfd 对应的 pid（取不到返回 -1）
static long pidfd_to_pid(long fd) {
    char path[64], buf[512];
    int n = 0;
    const char *pre = "/proc/self/fdinfo/";
    while (*pre) path[n++] = *pre++;
    ldr_num_str(fd, path, &n);
    path[n] = 0;
    long r = ldr_raw_read(path, buf, sizeof(buf));
    if (r <= 0) return -1;
    for (long i = 0; i + 4 < r; i++) {
        if (buf[i] == (char)80 && buf[i+1] == (char)105 && buf[i+2] == (char)100 &&
            buf[i+3] == (char)58) {
            long k = i + 4, v = 0;
            while (k < r && (buf[k] == (char)9 || buf[k] == (char)32)) k++;
            while (k < r && buf[k] >= (char)48 && buf[k] <= (char)57) { v = v * 10 + (buf[k] - 48); k++; }
            return v;
        }
    }
    return -1;
}

// /proc 路径门卫 + 重写：
//   /proc/self/root/... 或 /proc/<guestpid>/root/...  -> guest 根下的同一路径
//   /proc/self/cwd/...                                  -> g_guest_cwd 下的路径
//   数字 pid 不是 guest 自身/后代/同执行标记 -> 返回 2 拒绝
static int path_prepare_guest(const char *in, char *out) {
    if (guest_norm_path(in, out) < 0) return -1;
    for (int iter = 0; iter < 3; iter++) {
        if (!path_is_under(out, "/proc")) return 0;
        const char *p = out + 5;
        while (*p == (char)47) p++;
        if (!*p) return 0;
        const char *seg = p;
        while (*p && *p != (char)47) p++;
        int slen = (int)(p - seg);
        int is_self = (slen == 4 && seg[0] == (char)115 && seg[1] == (char)101 &&
                       seg[2] == (char)108 && seg[3] == (char)102) ||
                      (slen == 11 && seg[0] == (char)116 && seg[1] == (char)104 &&
                       seg[2] == (char)114 && seg[3] == (char)101 && seg[4] == (char)97 &&
                       seg[5] == (char)100 && seg[6] == (char)45 && seg[7] == (char)115 &&
                       seg[8] == (char)101 && seg[9] == (char)108 && seg[10] == (char)102);
        int is_num = slen > 0;
        long pid = 0;
        for (int k = 0; k < slen; k++) {
            if (seg[k] < (char)48 || seg[k] > (char)57) { is_num = 0; break; }
            pid = pid * 10 + (seg[k] - (char)48);
        }
        if (is_num) {
            if (!guest_pid_allowed(pid)) return 2;
        }
        if (*p == (char)47) {
            const char *q = p + 1;
            const char *c = q;
            while (*q && *q != (char)47) q++;
            int clen = (int)(q - c);
            int is_root = (clen == 4 && c[0] == (char)114 && c[1] == (char)111 &&
                           c[2] == (char)111 && c[3] == (char)116);
            int is_cwd = (clen == 3 && c[0] == (char)99 && c[1] == (char)119 && c[2] == (char)100);
            if (is_root && (is_self || is_num)) {
                char tmp[PATH_MAX]; int w = 0;
                tmp[w++] = (char)47;
                const char *rest = q;
                if (*rest == (char)47) rest++;
                while (*rest && w < PATH_MAX - 1) tmp[w++] = *rest++;
                tmp[w] = 0;
                for (int k = 0; k <= w; k++) out[k] = tmp[k];
                continue;
            }
            if (is_cwd && is_self) {
                char tmp[PATH_MAX]; int w = 0;
                const char *base = g_guest_cwd_ok ? g_guest_cwd : "/";
                while (*base && w < PATH_MAX - 2) tmp[w++] = *base++;
                if (w == 0 || tmp[w - 1] != (char)47) tmp[w++] = (char)47;
                const char *rest = q;
                if (*rest == (char)47) rest++;
                while (*rest && w < PATH_MAX - 1) tmp[w++] = *rest++;
                tmp[w] = 0;
                for (int k = 0; k <= w; k++) out[k] = tmp[k];
                continue;
            }
        }
        return 0;
    }
    return 0;
}

// 在 rootfs 内逐段解析 guest 绝对路径的符号链接（绝对目标按 guest 根、相对按
// 链接所在目录、.. 夹到根），绝不交给内核按宿主根或越出 rootfs 的物理路径解析。
// follow_last=0 时最后一段不跟随（lstat/readlink/unlink 语义）。
// 返回 0 成功，-1 过长，-2 链接层数过多。
static int guest_resolve_follow(const char *in, char *out, int follow_last) {
    char rem[PATH_MAX];
    char res[PATH_MAX];
    if (!in || in[0] != (char)47) return -1;
    {
        int n = 0;
        const char *s = in;
        while (*s == (char)47) s++;
        while (*s && n < PATH_MAX - 1) rem[n++] = *s++;
        rem[n] = 0;
    }
    res[0] = (char)47; res[1] = 0;
    int rl = 1;
    int hops = 0;
    while (rem[0]) {
        char *r = rem;
        while (*r == (char)47) r++;
        if (!*r) break;
        int sl = 0;
        while (r[sl] && r[sl] != (char)47) sl++;
        if (sl >= 256) return -1;
        char seg[256];
        for (int k = 0; k < sl; k++) seg[k] = r[k];
        seg[sl] = 0;
        const char *rest = r + sl;
        if (sl == 1 && seg[0] == (char)46) {
            int n = 0; while (rest[n] && n < PATH_MAX - 1) { rem[n] = rest[n]; n++; }
            rem[n] = 0;
            continue;
        }
        if (sl == 2 && seg[0] == (char)46 && seg[1] == (char)46) {
            while (rl > 1 && res[rl - 1] != (char)47) rl--;
            if (rl > 1) rl--;
            res[rl] = 0;
            int n = 0; while (rest[n] && n < PATH_MAX - 1) { rem[n] = rest[n]; n++; }
            rem[n] = 0;
            continue;
        }
        // candidate = res + "/" + seg
        char cand[PATH_MAX];
        int cl = 0;
        for (int k = 0; k < rl; k++) cand[cl++] = res[k];
        if (cl > 1 && cand[cl - 1] != (char)47) cand[cl++] = (char)47;
        if (cl + sl >= PATH_MAX - 1) return -1;
        for (int k = 0; k < sl; k++) cand[cl++] = seg[k];
        cand[cl] = 0;
        // readlinkat rootfs 上只对 cand 本身（前面各段已自行解析，不含符号链接）
        char relp[PATH_MAX];
        relp[0] = (char)46;
        if (cl >= PATH_MAX - 1) return -1;
        for (int k = 0; k <= cl; k++) relp[k + 1] = cand[k];
        int is_last = 1;
        {
            const char *q = rest;
            while (*q == (char)47) q++;
            if (*q) is_last = 0;
        }
        // 末段不跟随时，它是不是符号链接都原样保留 → 那次 readlinkat 的结果用不上，
        //   直接省掉（lstat / readlink / unlink / mkdir 每次少一个 syscall，
        //   2026-12-16 ldr_bench：每段 readlinkat ≈ 0.35µs）。
        long tn = -22 /*EINVAL：当作「不是符号链接」*/;
        char tgt[PATH_MAX + 2];
        if (!(is_last && !follow_last))
            tn = raw6(SYS_readlinkat, g_rootfs_fd, (long)relp, (long)tgt, PATH_MAX, 0, 0);
        if (tn > 0) {
            tgt[tn] = 0;
            if (++hops > 40) return -2;
            char newrem[PATH_MAX * 2];
            int nn = 0;
            if (tgt[0] == (char)47) {
                res[0] = (char)47; res[1] = 0; rl = 1;
                const char *t = tgt;
                while (*t == (char)47) t++;
                while (*t && nn < PATH_MAX * 2 - 2) newrem[nn++] = *t++;
            } else {
                const char *t = tgt;
                while (*t == (char)47) t++;
                while (*t && nn < PATH_MAX * 2 - 2) newrem[nn++] = *t++;
            }
            // 把剩余部分（rest）拼到新目标后面，确保有分隔
            if (nn > 0 && newrem[nn - 1] != (char)47) {
                const char *qq = rest;
                while (*qq == (char)47) qq++;
                if (*qq) newrem[nn++] = (char)47;
            }
            const char *rr = rest;
            while (*rr == (char)47) rr++;
            while (*rr && nn < PATH_MAX * 2 - 2) newrem[nn++] = *rr++;
            newrem[nn] = 0;
            {
                int k = 0; while (newrem[k] && k < PATH_MAX - 1) { rem[k] = newrem[k]; k++; }
                rem[k] = 0;
            }
            continue;
        }
        // 不是符号链接（或不存在）：保留这一段
        for (int k = 0; k < cl && k < PATH_MAX - 1; k++) res[k] = cand[k];
        rl = cl; res[rl] = 0;
        {
            int n = 0; while (rest[n] && n < PATH_MAX - 1) { rem[n] = rest[n]; n++; }
            rem[n] = 0;
        }
    }
    if (rl >= PATH_MAX) return -1;
    for (int k = 0; k <= rl; k++) out[k] = res[k];
    return 0;
}

// 末段 NOFOLLOW 试探（probe）的配套：
//   open / stat 跟随末段时，先按「末段不跟随」解析并给真正的 syscall 加 NOFOLLOW，
//   末段不是符号链接（绝大多数情况）就一次完成，省掉末段那次 readlinkat；
//   是符号链接时内核会明确告诉我们（openat → -ELOOP；fstatat → S_IFLNK），
//   再调本函数按完整跟随语义重新解析 guest 路径 gpath → rootfs 相对路径 rel 重做。
//   中间段始终逐段解析，安全语义不变。返回 0，或 -ELOOP（链接层数过多）。
static int ldr_probe_reresolve(const char *gpath, char *rel) {
    char t[PATH_MAX];
    int rr = guest_resolve_follow(gpath, t, 1);
    if (rr == -2) return -ELOOP;
    if (rr == 0) make_rel(rel, t); else make_rel(rel, gpath);
    return 0;
}
// openat 试探的「末段可能是符号链接」信号：O_NOFOLLOW 打到符号链接通常是 -ELOOP，
//   但带 O_DIRECTORY 时内核先做目录检查、报 -ENOTDIR（`ls dl/`、opendir 指向目录的
//   链接就是这样，2026-12-16 实测）。两者都重做一次完整解析，非链接的 ENOTDIR 只是
//   多付一次解析，结果不变。
static int ldr_open_probe_hit(long rv) { return rv == -ELOOP || rv == -ENOTDIR; }
// 路径以 / 结尾（且不只是 "/"）：POSIX 规定末段必须解析成目录，符号链接要跟随 ——
//   `ls -ld dl/`、`stat dl/` 看到的是目标目录而不是链接本身。只用于 stat 族；
//   unlink / rmdir / mkdir 不在此列（跟随后会对**目标**动手，Linux 是报错）。
static int ldr_trailing_slash(const char *p) {
    int n = 0; while (p[n]) n++;
    return n > 1 && p[n - 1] == (char)47;
}
static int ldr_stat_is_link(const void *st) {
    return ((*(const unsigned int *)((const char *)st + LDR_ST_MODE_OFF)) & 0170000)
           == 0120000 /*S_IFLNK*/;
}

// 相对路径 + dirfd → guest 绝对规范路径（dirfd 不是 AT_FDCWD 时读取 /proc/self/fd
// 反查宿主路径并映射回 guest；映射失败说明 fd 指向宿主域，直接拒绝）。
static int guest_abs_path(long dfd, const char *path, char *out) {
    if (!path) return -1;
    if (path[0] == (char)47) return path_prepare_guest(path, out);
    char base[PATH_MAX];
    if (dfd == -100) {
        const char *c = g_guest_cwd_ok ? g_guest_cwd : "/";
        int n = 0;
        while (*c && n < PATH_MAX - 1) base[n++] = *c++;
        base[n] = 0;
    } else {
        if (dfd < 0) return -1;
        char lk[64]; int n = 0;
        const char *pre = "/proc/self/fd/";
        while (*pre) lk[n++] = *pre++;
        ldr_num_str(dfd, lk, &n);
        lk[n] = 0;
        long r = raw6(SYS_readlinkat, -100, (long)lk, (long)base, PATH_MAX - 1, 0, 0);
        if (r <= 0) return -1;
        base[r] = 0;
        int g = host_to_guest(base, (int)r);
        if (g < 0) return 2;
    }
    char comb[PATH_MAX]; int w = 0;
    for (int i = 0; base[i] && w < PATH_MAX - 2; i++) comb[w++] = base[i];
    if (w == 0 || comb[w - 1] != (char)47) comb[w++] = (char)47;
    for (int i = 0; path[i] && w < PATH_MAX - 2; i++) comb[w++] = path[i];
    comb[w] = 0;
    return path_prepare_guest(comb, out);
}


static void make_host(char *buf, const char *path) {
    char *d = buf;
    const char *s = g_rootfs_host;
    int lim = PATH_MAX - 2;
    while (*s && lim-- > 0) *d++ = *s++;
    if (d > buf && d[-1] == (char)47) d--;   // 去掉 rootfs 尾斜杠，避免 "//etc"
    s = path;
    while (*s && lim-- > 0) *d++ = *s++;
    *d = 0;
}

// ★统一的「打开 guest 文件」入口（v1.6.16）。
//
// 背景：本文件里有十几处 `openat(g_rootfs_fd, "./<guest 路径>")` —— 全都只查
// rootfs，不看 bind 表。于是任何落在 bind 挂载点下的 guest 路径（`/eng/...`、
// `/ws/...`、`/dsh/...`、宿主 /storage 与 /data/user）在这些地方都会 ENOENT，
// 而同样的路径经 syscall handler 的 openat 分支却正常（那里先调 bind_map）。
//
// 症状极具误导：`ls -l` 能看到文件、`stat` 能拿到 mode/size、`md5sum` 与
// rootfs 内副本一致，只有 **exec 报 No such file or directory**；把同一文件
// cp 到 /tmp 或 /bin 立刻能跑。
//
// 参数：
//   path — guest 绝对路径（以 / 开头）
//   flags — 传给 openat 的标志位
// 返回：fd（>=0）或负 errno；bind 命中时相对 AT_FDCWD 打开宿主路径，
//       否则相对 g_rootfs_fd 打开 "./<path>"。
static long guest_open(const char *path, long flags) {
    if (!path || path[0] != (char)47) return -2;   // 只接受绝对路径
    // ★只用一个 PATH_MAX 缓冲（v1.6.16）。
    //   本函数在 SIGSYS handler 内被调用（map_file / guest_is_bionic / loader_probe
    //   都在 handler 路径上），而 handler 跑在 64KB altstack 上。开两个缓冲会多占
    //   4KB，实测把 rg 的并发崩溃率从 3/15 放大到 10/15 —— 栈越界后表现为无信息的
    //   SIGSEGV，极难归因。bind_map 只在命中时写 out，不命中时缓冲未被触碰，
    //   所以复用同一个缓冲是安全的。
    char buf[PATH_MAX];
    if (bind_map(path, buf)) return raw6(SYS_openat, -100 /*AT_FDCWD*/, (long)buf, flags, 0, 0, 0);
    make_rel(buf, path);
    return raw6(SYS_openat, g_rootfs_fd, (long)buf, flags, 0, 0, 0);
}

// ★link() 的「复制兜底」（v1.7.15，真机 2026-11-13 定位）。
//
// 背景：Android 的 SELinux 对 app 域（untrusted_app_27 / runas_app）**整体不给**
// app_data_file 的 link 权限 —— 策略里 base_typeattr_256 的 file 权限集是
//   ioctl read write create getattr setattr lock append map unlink rename open ...
// 根本没有 link，而且还有 dontaudit 规则，所以连 avc: denied { link } 都不打。
//
// 实测（PLZ110 / Android 16 / 同一 app 域，scontext=u:r:runas_app:s0:c243,...）：
//   ln a b                     → Permission denied
//   ln -s a b                  → 成功
//   cp -p a b / touch b / : > b → 全部成功
// 所以「ls -l 权限全对、cp 能写、只有 link 不行」，极易误判成属主或标签问题。
//
// 后果：dpkg 每次写 status / diversions 之前都要 link() 一份旧文件当备份，于是
// 所有 dpkg -i / dpkg --configure 一律报
//   dpkg: error creating new backup file '/var/lib/dpkg/status-old': Permission denied
// 这正是「Ubuntu 装包必失败」的真实根因，与备份文件是否存在、标签是否漂移都无关
// （清备份、restorecon 都不解决问题 —— 两种都试过，200 多轮才回到这一行）。
// Termux 的解法是 link2symlink；这里直接做复制，语义更准确：备份本就该是快照，
// 之后写新文件不会污染它，而 link2symlink 需要 guest 侧感知「链接不是链接」。
//
// 顺序：**先试真 link，失败才复制**。ksu/su 域允许 link、模拟器也允许，所以那两条
// 路径的行为一字不变；只有被 SELinux 拒掉时才走这里。
//
// 缓冲 4KB：本函数在 SIGSYS handler 内被调用，handler 跑在 64KB altstack 上，
// 再叠 4KB 是实测可接受的上限（旧注释记过：多开两个 PATH_MAX 会把 rg 的并发
// 崩溃率从 3/15 放大到 10/15）。
// ★把绝对软链接目标改写成相对目标（v0.1.22，模拟器 2026-12-05 取证）。
//
// 背景：guest 里 symlink("/var/cache/apt/archives/x.deb", "/tmp/d/0-x.deb") 写进
//   inode 的是**原样字符串**。内核解析软链接时按**宿主根**去找那个绝对路径，
//   而 rootfs 之外根本没有 /var/cache/... —— 于是 ENOENT。
//
//   受害者不是个别程序：apt 把每个待装的 deb **软链**进
//   /tmp/apt-dpkg-install-XXXX/N-name.deb 再让 dpkg --recursive 处理，dpkg 一 stat
//   就报
//     dpkg: error: cannot stat pathname '/tmp/apt-dpkg-install-XXXX/0-...deb':
//       No such file or directory
//   → **Ubuntu 下任何包都装不上**（apt-get install 全部失败）。
//   这也是「乌班图基本用不了」的直接原因之一：没有 curl/python3/gcc，什么也做不了。
//
//   单变量对照（同机、同 app、同目录、同 deb、同 dpkg 命令，只改目标写法）：
//     目标绝对 → head/cat 报 ENOENT，dpkg --unpack 报 cannot stat
//     目标相对 → head 读出 "!<ar"，dpkg --unpack 成功
//
// 做法：建链时若目标是绝对路径，就按「链接所在目录」换成相对路径再写进 inode。
//   guest 用 readlink 会看到相对形式（proot/Termux 同样是这个取舍：容器内的
//   绝对路径不属于宿主命名空间，只能改写）。rootfs 解包时 RootfsStore 早已
//   用同样的相对化策略处理 tar 里的绝对软链接，这里补上运行时的那一半。
//
// 仅在「链接与目标都不落在 bind 挂载点/伪文件系统」时改写：命中之一时相对化
// 会算错基准目录，宁可保持原行为。
static int dev_passthrough(const char *p);   // 定义在后面（伪文件系统透传）

static int ldr_rel_target(const char *linkpath_in, const char *target, char *out) {
    if (!linkpath_in || !target) return 0;
    if (target[0] != (char)47) return 0;
    // ★相对 linkpath 必须先补全成 guest 绝对路径（v0.1.25）。
    //
    // 早先这里直接 `if (linkpath[0] != '/') return 0;` 放弃处理，后果是
    // **用相对链接名建链时绝对目标完全不相对化**，内核按宿主根解析：
    //   cd /tmp && ln -sf /etc/passwd p   ->  readlink p = /etc/passwd
    //   head -c 12 p                      ->  system_ucent（宿主的 /etc/passwd）
    // 而 dpkg / apt / update-alternatives 大量使用「cwd + 相对链接名」的写法，
    // 于是容器里的软链接会静默指向宿主文件系统 —— 比 ENOENT 更隐蔽。
    // 实测（真机 PLZ110）：绝对链接名 /tmp/pabs 得 ../etc/passwd（正确），
    // 相对链接名 p 得 /etc/passwd（错误），两个分支行为不一致即本缺陷。
    //
    // 补全方式：真实 getcwd 是宿主路径（/data/.../rootfs/ubuntu/tmp），裁掉
    // rootfs 父目录前缀即得 guest 视角的绝对路径。不做这一步就无从算 ../。
    char linkbuf[PATH_MAX];
    const char *linkpath = linkpath_in;
    if (linkpath_in[0] != (char)47) {
        char cwdbuf[PATH_MAX];
        long cn = raw6(SYS_getcwd, (long)cwdbuf, PATH_MAX - 1, 0, 0, 0, 0);
        if (cn <= 0) return 0;
        cwdbuf[cn] = 0;
        int o = 0;
        if (g_rootfs_host_len > 0 && cn >= g_rootfs_host_len) {
            int same = 1;
            for (int k = 0; k < g_rootfs_host_len; k++) {
                if (cwdbuf[k] != g_rootfs_host[k]) { same = 0; break; }
            }
            if (same) {
                const char *rest = cwdbuf + g_rootfs_host_len;
                if (*rest == 0) { linkbuf[o++] = (char)47; }
                else { while (*rest && o < PATH_MAX - 2) linkbuf[o++] = *rest++; }
            }
        }
        if (o == 0) return 0;      // 不在 rootfs 内 → 交给调用方保持原样
        if (linkbuf[o - 1] != (char)47) linkbuf[o++] = (char)47;
        const char *rp = linkpath_in;
        while (*rp == (char)46 && rp[1] == (char)47) rp += 2;
        while (*rp && o < PATH_MAX - 2) linkbuf[o++] = *rp++;
        linkbuf[o] = 0;
        linkpath = linkbuf;
        if (linkpath[0] != (char)47) return 0;
    }
    if (bind_map(target, out)) return 0;          // 目标在 bind 挂载点下 → 不改
    if (bind_map(linkpath, out)) return 0;        // 链接在 bind 挂载点下 → 不改
    if (dev_passthrough(target) || dev_passthrough(linkpath)) return 0;

    // 链接父目录范围：最后一个 '/' 之前（根目录时任为 "/"）
    int dir_end = 1;
    for (int i = 1; linkpath[i]; i++) {
        if (linkpath[i] == (char)47) dir_end = i;
    }

    // 逐段消掉公共前缀
    int li = 1, ti = 1;
    while (li < dir_end && target[ti]) {
        int ll = 0, tl = 0;
        while (linkpath[li + ll] && linkpath[li + ll] != (char)47) ll++;
        while (target[ti + tl] && target[ti + tl] != (char)47) tl++;
        if (ll == 0 || ll != tl) break;
        int same = 1;
        for (int k = 0; k < ll; k++) {
            if (linkpath[li + k] != target[ti + k]) { same = 0; break; }
        }
        if (!same) break;
        li += ll;
        ti += tl;
        if (li < dir_end && linkpath[li] == (char)47) li++;
        if (target[ti] == (char)47) ti++;
    }

    // 目录里剩下的每一段换成 ".."（只写 out，不多占 altstack）
    int o = 0;
    while (li < dir_end) {
        int ll = 0;
        while (linkpath[li + ll] && linkpath[li + ll] != (char)47) ll++;
        if (ll <= 0) { li++; continue; }
        if (o + 3 >= PATH_MAX) return 0;
        out[o++] = '.'; out[o++] = '.';
        li += ll;
        if (li < dir_end && linkpath[li] == (char)47) li++;
        if (o + 1 < PATH_MAX) out[o++] = (char)47;
    }
    while (target[ti]) {
        if (o + 1 >= PATH_MAX) return 0;
        out[o++] = target[ti++];
    }
    while (o > 0 && out[o - 1] == (char)47) o--;   // 去掉尾部 '/'
    if (o == 0) return 0;                          // 相对化为空 → 保持原样
    out[o] = 0;
    return 1;
}

static int ldr_link_denied(long rc) {
    // EPERM(1) / EACCES(13) / EOPNOTSUPP(95) / EROFS(30)
    return rc == -1 || rc == -13 || rc == -95 || rc == -30;
}

static long ldr_copy_link(long ofd, const char *op, long nfd, const char *np) {
    long in = raw6(SYS_openat, ofd, (long)op, 0 /*O_RDONLY*/, 0, 0, 0);
    if (in < 0) return in;
    // O_WRONLY(1)|O_CREAT(64)|O_EXCL(128)：目标已存在时与 link() 一样返回 EEXIST
    long out = raw6(SYS_openat, nfd, (long)np, 1 | 64 | 128, 0644, 0, 0);
    if (out < 0) { raw6(SYS_close, in, 0, 0, 0, 0, 0); return out; }
    char cbuf[4096];
    long rc = 0;
    for (;;) {
        long n = raw6(SYS_read, in, (long)cbuf, (long)sizeof(cbuf), 0, 0, 0);
        if (n < 0) { rc = n; break; }
        if (n == 0) break;
        long off = 0;
        while (off < n) {
            long w = raw6(SYS_write, out, (long)(cbuf + off), n - off, 0, 0, 0);
            if (w <= 0) { rc = (w < 0) ? w : -5; break; }
            off += w;
        }
        if (rc < 0) break;
    }
    raw6(SYS_close, in, 0, 0, 0, 0, 0);
    raw6(SYS_close, out, 0, 0, 0, 0, 0);
    return rc;
}

// /dev 节点不能从 rootfs 里找（非 root 无权 mknod），必须透传到宿主真实节点。
// 只放行安全的字符设备，避免 guest 触到宿主敏感设备。
// v7：伪文件系统透传。
//   Android 宿主的 /proc /sys /dev 是非 root 可读的，只要把 guest 里的这些绝对
//   路径原样交给内核（不翻译成 rootfs 内相对路径），程序就能看到真实的
//   /proc/meminfo、/proc/cpuinfo、/sys/class/net 等。
//   这正是 proot -b /proc -b /sys 做的事，效果等价，无需 root。
//
//   注意：透传后看到的是「宿主的」信息（free 显示整机内存、ps 显示全部进程），
//   与 chroot + 独立 procfs 仍不同；但比「空 /proc」强得多，且是零成本。
/*
 * /dev/shm 必须**排除**在 /dev 透传之外。
 *
 * 原因（实测踩到，症状极难归因）：Android 宿主**根本没有 /dev/shm**。
 * /dev 是整棵透传的，于是 guest 里所有走 POSIX 共享内存的程序都失败：
 *   - musl 的 shm_open() 实现就是 open("/dev/shm/<name>") → ENOENT
 *   - wlroots 的 headless 后端因此报
 *       [wlr] [render/swapchain.c:110] Failed to allocate buffer
 *     连续刷屏，sway 的 output 能建出来但**永远分配不到帧缓冲**，
 *     grim 报 `failed to copy output HEADLESS-1`，截图全是空。
 *   - dbus / Chromium / PulseAudio 同样依赖它
 *
 * 修法：把 /dev/shm 指到 rootfs 内自己的目录（make_host 会拼成
 * <rootfs>/dev/shm），这样共享内存落在容器自己的文件系统里，不依赖宿主。
 * 其余 /dev 设备节点仍照旧透传（GPU、binder、ashmem 都靠它）。
 */
static int is_shm_path(const char *p) {
    static const char a[] = "/dev/shm";
    const char *x = p; const char *y = a;
    while (*y && *x == *y) { x++; y++; }
    if (*y) return 0;
    return (*x == 0 || *x == (char)47);
}

static int is_host_passthrough(const char *p) {
    // /dev/shm 例外：落到 rootfs 内，不走宿主（宿主没有这个目录）
    if (is_shm_path(p)) return 0;
    // 前缀匹配表：命中即透传给内核按宿主真实路径解析
    static const char *prefix[] = {
        "/proc/", "/proc",
        "/sys/",  "/sys",
        "/dev/",  "/dev",
    };
    for (int i = 0; i < (int)(sizeof(prefix)/sizeof(prefix[0])); i++) {
        const char *a = prefix[i]; const char *b = p;
        while (*a && *a == *b) { a++; b++; }
        // 必须落在路径边界上（v1.8.x，2026-12-07 实测定位）。
        //   早期只做裸前缀比较，于是 /sys 命中 /system —— guest 里的 /system 被静默
        //   当成宿主 /system 透传：ls /system 能看到宿主目录、touch 返回 EROFS，
        //   看起来"很对"，但 bionic 的 guest_is_bionic() 走 rootfs 解析找不到
        //   /system/bin/* ，exec 一律 127。这个假象骗过一次判据（R38）。
        if (*a == 0 && (*b == 0 || *b == (char)47)) return 1;
    }
    return 0;
}

static int dev_passthrough(const char *p) { return is_host_passthrough(p); }


// ---- bionic 二进制直通（硬件 GPU 桥接的前置能力）----
//   Android 的原生程序（用 NDK 编的、以及所有 vendor 的 EGL/GLES 库）
//   走的是 bionic ABI：PT_INTERP = /system/bin/linker64，依赖 libc.so/libm.so/libdl.so
//   这些 Android 专有库。musl 完全加载不了它们（实测 libc++.so 直接报
//   "Error relocating: __register_atfork: symbol not found"，因为 bionic 的
//   libc 依赖 ld-android.so 且导出符号集与 musl 不兼容）。
//
//   但内核本身能跑 bionic 程序 —— 只要不拦它的 execve，让内核按 PT_INTERP
//   自己调 /system/bin/linker64 即可。所以这里的做法是：识别出目标是 bionic
//   ELF（PT_INTERP 含 "linker64" 或 "linker"），就把路径原样交给内核、
//   完全不翻译、不装载、不重执行。
//
//   实测：这是在本方案里用上 Adreno 硬件 GPU 的唯一可行入口
//   （musl 侧 llvmpipe 软渲染 30.5 ms/帧，bionic 侧 Adreno 840 只要 1.76 ms/帧，17.4 倍）。
static int guest_is_bionic(const char *gpath) {
    char rel[PATH_MAX]; make_rel(rel, gpath);
    long fd = guest_open(gpath, 0);
    if (fd < 0) return 0;
    unsigned char hdr[64];
    long n = raw6(SYS_read, fd, (long)hdr, 64, 0, 0, 0);
    raw6(SYS_close, fd, 0, 0, 0, 0, 0);
    if (n < 64) return 0;
    // ELF64 magic
    if (!(hdr[0]==0x7f && hdr[1]=='E' && hdr[2]=='L' && hdr[3]=='F')) return 0;
    if (hdr[4] != 2) return 0;                       // 只要 64 位
    unsigned int phoff = *(unsigned int *)(hdr + 32);
    unsigned short phentsize = *(unsigned short *)(hdr + 54);
    unsigned short phnum = *(unsigned short *)(hdr + 56);
    if (phoff == 0 || phnum == 0 || phentsize < 56) return 0;
    // 逐个 PT_INTERP 找解释器路径
    for (int i = 0; i < phnum && i < 16; i++) {
        unsigned long off = (unsigned long)phoff + (unsigned long)i * phentsize;
        unsigned char ph[56];
        long f2 = guest_open(gpath, 0);
        if (f2 < 0) return 0;
        raw6(SYS_lseek, f2, (long)off, 0, 0, 0, 0);
        long m = raw6(SYS_read, f2, (long)ph, 56, 0, 0, 0);
        raw6(SYS_close, f2, 0, 0, 0, 0, 0);
        if (m < 56) return 0;
        unsigned int p_type = *(unsigned int *)(ph + 0);
        if (p_type != 3) continue;                   // PT_INTERP = 3
        unsigned long p_offset = *(unsigned long *)(ph + 8);
        unsigned long p_filesz = *(unsigned long *)(ph + 32);
        if (p_filesz == 0 || p_filesz > 256) return 0;
        char interp[260];
        long f3 = guest_open(gpath, 0);
        if (f3 < 0) return 0;
        raw6(SYS_lseek, f3, (long)p_offset, 0, 0, 0, 0);
        long k = raw6(SYS_read, f3, (long)interp, (long)(p_filesz < 255 ? p_filesz : 255), 0, 0, 0);
        raw6(SYS_close, f3, 0, 0, 0, 0, 0);
        if (k <= 0) return 0;
        interp[k] = 0;
        // bionic 的 linker 名字是 linker64 / linker（Android 12+ 在 APEX 里也叫 linker64）
        for (int j = 0; interp[j]; j++) {
            if (interp[j]=='l' && interp[j+1]=='i' && interp[j+2]=='n' && interp[j+3]=='k' &&
                interp[j+4]=='e' && interp[j+5]=='r') return 1;
        }
        return 0;
    }
    return 0;
}


static void sigsys_impl(siginfo_t *info, void *uc, unsigned long long *r);

#if defined(DSH_ARCH_AARCH64)
static void sigsys(int s, siginfo_t *info, void *uc) {
    (void)s;
    ucontext_t *u = (ucontext_t *)uc;
    sigsys_impl(info, uc, (unsigned long long *)u->uc_mcontext.regs);
}
#else
// x86_64 的 ucontext 是 gregs[] 数组，没有 aarch64 那种连续 regs[]。
// 这里把活寄存器摊进局部数组交给共用的 sigsys_impl，返回后再写回 ucontext。
//   gregs[REG_RAX]=syscall 号，入参在 REG_RDI/RSI/RDX/R10/R8/R9
//   ★必须保持 r[8]=nr、r[0..5]=入参的位置约定（sigsys_impl 依赖它）
//   ★REG_R10 才是第 4 个入参（不是 REG_RCX）
static void sigsys(int s, siginfo_t *info, void *uc) {
    (void)s;
    ucontext_t *u = (ucontext_t *)uc;
    greg_t *g = u->uc_mcontext.gregs;
    unsigned long resume_ip = (unsigned long)g[REG_RIP];
    unsigned long long r[9];
    r[0] = (unsigned long long)g[REG_RDI];
    r[1] = (unsigned long long)g[REG_RSI];
    r[2] = (unsigned long long)g[REG_RDX];
    r[3] = (unsigned long long)g[REG_R10];
    r[4] = (unsigned long long)g[REG_R8];
    r[5] = (unsigned long long)g[REG_R9];
    r[8] = (unsigned long long)g[REG_RAX];
    sigsys_impl(info, uc, r);
    // ★★x86_64 的**返回值必须写进 RAX**，不是 RDI。
    //
    //   aarch64 那边 x0 既是第一个参数又是返回值，r[0] 一改就自动生效。
    //   x86_64 完全分开：入参在 rdi，返回在 rax。只写回 RDI 的后果是
    //   guest 拿到的「返回值」其实是它自己的第一个参数，而真正的 rax
    //   仍是 syscall 号。实测症状（容器里 `ls /etc`）：
    //       stat("/etc", {st_mode=001, st_size=0, ...}) = 4
    //   st_mode 是垃圾、返回值 4 根本不是 fd —— 随后寄存器被污染，
    //   handler 内再发 syscall 就 SIGSEGV(SI_KERNEL)。
    //
    // ★★入参寄存器**只在 PC 回退重试时**写回（2026-12-16 ldr_bench 实测补）。
    //
    //   x86_64 syscall ABI：内核只改 rax / rcx / r11，rdi..r9 原样保留。编译器与
    //   musl/glibc 的内联 syscall 都依赖这一点（asm 把 rdi 声明为纯输入），会把
    //   循环里的指针留在 rdi 里跨 syscall 复用。旧实现无条件把 r[0]（此时已是
    //   **返回值**）写回 RDI —— 每个被拦截的 syscall 之后 rdi 都被换成返回值。
    //   实测：getcwd(buf) 循环第 1 次返回 2，第 2 次起 buf=2 → 全部 EFAULT
    //   （50000 次失败 49999 次）。任何「同一指针连续调路径类 syscall」的循环
    //   都可能踩到，且症状随编译器寄存器分配漂移，极难复现。
    //
    //   正常返回：只写 RAX，入参寄存器保持 guest 原值。
    //   回退重试（vfork 降级，sigsys_impl 唯一会改入参的路径）：guest 要用**改过的**
    //   入参重新执行 syscall 指令，所以写回入参，RAX 恢复成 syscall 号。
    if (g[REG_RIP] < (greg_t)resume_ip) {
        g[REG_RDI] = (greg_t)r[0];
        g[REG_RSI] = (greg_t)r[1];
        g[REG_RDX] = (greg_t)r[2];
        g[REG_R10] = (greg_t)r[3];
        g[REG_R8]  = (greg_t)r[4];
        g[REG_R9]  = (greg_t)r[5];
        g[REG_RAX] = (greg_t)r[8];
    } else {
        g[REG_RAX] = (greg_t)r[0];
    }
}
#endif

#if defined(DSH_ARCH_X86_64)
// 把「老式无 dirfd 路径 syscall」翻译成等价 *at 号（dirfd 原样传，路径不翻译）。
//
// ## 为什么必须翻译，不能原样重发
//
// Android 的 zygote 给每个 App 进程额外装了一层 seccomp：它**只按 syscall 号
// 判**，不看调用者 IP。我们自己的过滤器按 IP 白名单放行 loader 段的重发，
// 于是第一次 trap 进来的老式号（stat=4 / lstat=6 / access=21 / open=2 …）
// 在 handler 里 raw6 重发同一个号 —— 指令地址在 loader 段被我们放行，但
// Android 那层照样按号拦 → SIGSYS 再投递 → 重入守卫（sigsys_impl 开头）
// 看到 RIP 在 loader 段，直接给 guest 返回 -EPERM。
//
// 实测（2026-11-24，模拟器 x86_64 / Android 14 / App uid 10192）：
//   os.stat ("/proc")  OK    ← fstatat(262) 是 *at 号，Android 放行
//   os.lstat("/proc") EPERM  ← lstat(6) 被二次拦 → 守卫给 EPERM
//   os.stat ("/etc")  OK
//   os.lstat("/etc")  OK    ← 非透传，翻 rootfs 走 newfstatat
// 同一现象命中 /dev、/sys；连 `ln -s`、`rm /tmp/x` 都 EPERM。
//
// 而 aarch64 的通用 ABI **根本没有**老式号（只有 *at 变体），所以整段
// 只在 x86_64 编译。
//
// 返回 1 = 已调用 *at 版本并把结果写进 out；0 = 该号没有 *at 等价物。
// 参数编号与老式语义严格对应：stat(path,buf)→a1=buf、open(path,fl,md)→a1=fl/a2=md、
// access(path,md)→a1=md、chown(path,u,g)→a1=u/a2=g、readlink(path,buf,n)→a1=buf/a2=n。
// ★unlink/rmdir 的老式形式**没有**第二个参数 —— a1 是无意义寄存器，
//   unlinkat 的 flags 必须写死（实测拿垃圾值当 AT_* 会 EINVAL）。
static int legacy_path_to_at(long nr, long dirfd, const char *p,
                             long a1, long a2, unsigned long long *out,
                             long a3) {
    (void)a3;
    switch (nr) {
    case SYS_stat:
        *out = (unsigned long long)raw6(SYS_newfstatat, dirfd, (long)p, a1, 0, 0, 0);
        return 1;
    case SYS_lstat:
        *out = (unsigned long long)raw6(SYS_newfstatat, dirfd, (long)p, a1,
                                        0x100 /*AT_SYMLINK_NOFOLLOW*/, 0, 0);
        return 1;
    case SYS_access:
        *out = (unsigned long long)raw6(SYS_faccessat, dirfd, (long)p, a1, 0, 0, 0);
        return 1;
    case SYS_open:
        *out = (unsigned long long)raw6(SYS_openat, dirfd, (long)p, a1, a2, 0, 0);
        return 1;
    case SYS_unlink:
        *out = (unsigned long long)raw6(SYS_unlinkat, dirfd, (long)p, 0, 0, 0, 0);
        return 1;
    case SYS_rmdir:
        *out = (unsigned long long)raw6(SYS_unlinkat, dirfd, (long)p,
                                        0x200 /*AT_REMOVEDIR*/, 0, 0, 0);
        return 1;
    case SYS_mkdir:
        *out = (unsigned long long)raw6(SYS_mkdirat, dirfd, (long)p, a1, 0, 0, 0);
        return 1;
    case SYS_chmod:
        *out = (unsigned long long)raw6(SYS_fchmodat, dirfd, (long)p, a1, 0, 0, 0);
        return 1;
    case SYS_chown:
        *out = (unsigned long long)raw6(SYS_fchownat, dirfd, (long)p, a1, a2, 0, 0);
        return 1;
    case SYS_lchown:
        *out = (unsigned long long)raw6(SYS_fchownat, dirfd, (long)p, a1, a2,
                                        0x100 /*AT_SYMLINK_NOFOLLOW*/, 0);
        return 1;
    case SYS_utime:
    case SYS_utimes:
        // utimes 的 timeval→timespec 不换算（见老式分支里的说明：只是亚秒偏差）
        *out = (unsigned long long)raw6(SYS_utimensat, dirfd, (long)p, a1, 0, 0, 0);
        return 1;
    case SYS_readlink:
        *out = (unsigned long long)raw6(SYS_readlinkat, dirfd, (long)p, a1, a2, 0, 0);
        return 1;
    case SYS_mknod:
        *out = (unsigned long long)raw6(SYS_mknodat, dirfd, (long)p, a1, a2, 0, 0);
        return 1;
    default:
        return 0;
    }
}
#endif

// ============================================================================
// dirfd 相对路径快速路径（2026-12-16）
// ============================================================================
// 慢路径（guest_abs_path）对 openat(dfd, "name") 这类调用要：readlink
// /proc/self/fd/<dfd> 反查宿主路径 → 映射回 guest 绝对路径 → 从 guest 根逐段
// readlinkat 解析符号链接 → 再交给内核。实测 fstatat(dirfd) 8.4× 原生，vroot 同项
// 4.6×（docs/benchmark.md §20.8）。find / git / Python scandir 全是这种调用。
//
// 快速路径：满足下列全部条件时，直接对 (dfd, rel) 发真正的 syscall ——
//   1. rel 非空、不以 / 开头、不以 / 结尾、不含 ".." 段；
//   2. dfd 是目录，且（按 st_dev/st_ino 缓存的）校验结果是「安全目录」：
//        - 宿主路径落在 rootfs 内，且不是任何 bind 的宿主侧（bind 走慢路径）；
//        - 对应的 guest 路径 G 不在 /proc /sys /dev 透传树内；
//        - G 之下（含 G 本身）没有任何 bind / 透传挂载点 —— 否则 "dsh/x" 这种
//          rel 会落到 rootfs 里的挂载点空壳上，而慢路径会走 bind；
//   3. rel 的中间各段都不是符号链接（逐段 readlinkat(dfd, 前缀)，只查 rel 自己的段，
//      不再从 guest 根查起）；末段要跟随时同 probe：open/stat 带 NOFOLLOW 试探，
//      其余跟随类操作先 readlinkat 末段。
// 任何一条不满足（或末段是符号链接）都返回 0，调用方照旧走慢路径，语义完全不变。
// 安全边界与慢路径相同：落在 rootfs 内、无 .. 、无符号链接时，(dfd, rel) 与慢路径
// 翻译出的 (g_rootfs_fd, "./G/rel") 指向同一个对象。
//
// 缓存按目录 (dev, ino) 记「安全 / 不安全」，不记路径（路径只在回退时用，回退走慢路径
// 现查），所以目录被改名不影响正确性。多线程 guest 的 SIGSYS 可能并发：条目用
// 「校验字先清零 → 写字段 → 写校验字」，读者两次读校验字一致且与字段吻合才采信。
// 已知边界：目录删除后同一文件系统上 inode 号被宿主侧新目录复用、而 guest 恰好
// 持有指向那个宿主目录的 fd —— 前提本身（guest 拿到宿主目录 fd）就已越界，
// 本 loader 也不是安全沙箱（README「已知限制」）。
#define LDR_DFC_N 64
#define LDR_DFC_MAGIC 0x9e3779b97f4a7c15UL
static struct { unsigned long dev, ino, ok, chk; } g_dfc[LDR_DFC_N];

static unsigned long ldr_dfc_sum(unsigned long dev, unsigned long ino, unsigned long ok) {
    return (dev * 31 + ino) ^ (ok + 1) ^ LDR_DFC_MAGIC;
}
// 1 = 安全，0 = 不安全，-1 = 未缓存
static int ldr_dfc_get(unsigned long dev, unsigned long ino) {
    unsigned idx = (unsigned)((dev * 131 + ino) % LDR_DFC_N);
    unsigned long c1 = __atomic_load_n(&g_dfc[idx].chk, __ATOMIC_ACQUIRE);
    unsigned long d = g_dfc[idx].dev, i = g_dfc[idx].ino, ok = g_dfc[idx].ok;
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
    unsigned long c2 = __atomic_load_n(&g_dfc[idx].chk, __ATOMIC_RELAXED);
    if (c1 == 0 || c1 != c2 || c1 != ldr_dfc_sum(d, i, ok)) return -1;
    if (d != dev || i != ino) return -1;
    return ok ? 1 : 0;
}
static void ldr_dfc_put(unsigned long dev, unsigned long ino, int ok) {
    unsigned idx = (unsigned)((dev * 131 + ino) % LDR_DFC_N);
    __atomic_store_n(&g_dfc[idx].chk, 0UL, __ATOMIC_RELEASE);
    g_dfc[idx].dev = dev; g_dfc[idx].ino = ino; g_dfc[idx].ok = (unsigned long)(ok ? 1 : 0);
    __atomic_store_n(&g_dfc[idx].chk, ldr_dfc_sum(dev, ino, (unsigned long)(ok ? 1 : 0)), __ATOMIC_RELEASE);
}

// 慢速校验一次：dfd 指向的目录能否走快速路径（见上方条件 2）
static int ldr_dirfd_validate(long dfd) {
    char lk[64]; int n = 0;
    const char *pre = "/proc/self/fd/";
    while (*pre) lk[n++] = *pre++;
    ldr_num_str(dfd, lk, &n);
    lk[n] = 0;
    char h[PATH_MAX];
    long r = raw6(SYS_readlinkat, -100, (long)lk, (long)h, PATH_MAX - 1, 0, 0);
    if (r <= 0 || h[0] != (char)47) return 0;
    h[r] = 0;
    // bind 的宿主侧：走慢路径（host_to_guest 会优先按 bind 反查）
    for (int k = 0; k < g_bind_n; k++) {
        int hl = g_bind_hlen[k], ok = 1;
        if (hl > r) continue;
        for (int i = 0; i < hl; i++) if (h[i] != g_bind_h[k][i]) { ok = 0; break; }
        if (ok && (h[hl] == 0 || h[hl] == (char)47)) return 0;
    }
    int rl = g_rootfs_host_len;
    if (rl <= 0 || r < rl) return 0;
    for (int i = 0; i < rl; i++) if (h[i] != g_rootfs_host[i]) return 0;
    if (h[rl] != 0 && h[rl] != (char)47) return 0;
    const char *g = h[rl] ? h + rl : "/";
    // G 不能在透传树里，G 之下（含自身）不能有挂载点
    static const char *const mnt[] = { "/proc", "/sys", "/dev" };
    for (int i = 0; i < 3; i++)
        if (path_is_under(g, mnt[i]) || path_is_under(mnt[i], g)) return 0;
    if (g[0] == (char)47 && g[1] == 0) return 0;   // 根目录下有 /proc 等，上面已覆盖，显式再挡
    for (int k = 0; k < g_bind_n; k++)
        if (path_is_under(g_bind_g[k], g) || path_is_under(g, g_bind_g[k])) return 0;
    return 1;
}

// 返回 1 = 已在快速路径完成（*out 为结果）；0 = 请走慢路径（未产生任何副作用）
static int ldr_dirfd_fast(long nr, long dfd, const char *rel,
                          unsigned long long a2, unsigned long long a3,
                          unsigned long long a4, unsigned long long a5, long *out) {
    // 1. 词法条件
    int len = 0, seps = 0;
    {
        const char *s = rel;
        int seg = 0;   // 当前段长度
        int dots = 0;  // 当前段是否全是 '.'
        for (;; s++, len++) {
            char c = *s;
            if (c == 0 || c == (char)47) {
                if (seg == 2 && dots == 2) return 0;          // ".."
                if (c == 0) break;
                seps++; seg = 0; dots = 0;
                continue;
            }
            seg++;
            if (c == (char)46) dots++; else dots = 100;
            if (len >= PATH_MAX - 2) return 0;
        }
    }
    if (len == 0 || rel[0] == (char)47 || rel[len - 1] == (char)47) return 0;
    // 2. dfd 是安全目录
    unsigned long st[32];   // 256 字节，两种 ABI 的 struct stat 都装得下
    if (raw6(SYS_fstat, dfd, (long)st, 0, 0, 0, 0) != 0) return 0;
    if (((*(const unsigned int *)((const char *)st + LDR_ST_MODE_OFF)) & 0170000) != 0040000) return 0;
    unsigned long dev = st[0], ino = st[1];
    int ok = ldr_dfc_get(dev, ino);
    if (ok < 0) { ok = ldr_dirfd_validate(dfd); ldr_dfc_put(dev, ino, ok); }
    if (!ok) return 0;
    // 3. 中间段不能是符号链接
    if (seps) {
        char pfx[PATH_MAX];
        for (int i = 0; i < len; i++) {
            if (rel[i] != (char)47 || i == 0) { pfx[i] = rel[i]; continue; }
            pfx[i] = 0;
            char t[8];
            if (raw6(SYS_readlinkat, dfd, (long)pfx, (long)t, sizeof t, 0, 0) > 0) return 0;
            pfx[i] = rel[i];
        }
    }
    // 末段：是否跟随（与慢路径 follow_last 判定一致）
    int follow = 1;
    if (nr == SYS_readlinkat || nr == SYS_unlinkat || nr == SYS_mkdirat || nr == SYS_mknodat) follow = 0;
    if (nr == SYS_newfstatat) follow = !((long)a3 & 0x100);
    if (nr == SYS_statx)      follow = !((long)a2 & 0x100);
    if (nr == SYS_fchmodat)   follow = !((long)a3 & 0x100);
    if (nr == SYS_fchownat)   follow = !((long)a4 & 0x100);
    if (nr == SYS_utimensat)  follow = !((long)a3 & 0x100);
    if (nr == SYS_openat)     follow = !((long)a2 & LDR_O_NOFOLLOW);
    if (!follow) {
        *out = raw6(nr, dfd, (long)rel, (long)a2, (long)a3, (long)a4, (long)a5);
        return 1;
    }
    if (nr == SYS_newfstatat) {
        long rv = raw6(nr, dfd, (long)rel, (long)a2, (long)a3 | 0x100, (long)a4, (long)a5);
        if (rv == 0 && ldr_stat_is_link((const void *)a2)) return 0;
        *out = rv; return 1;
    }
    if (nr == SYS_openat && !(a2 & 0x200000 /*O_PATH*/)) {
        long rv = raw6(nr, dfd, (long)rel, (long)a2 | LDR_O_NOFOLLOW, (long)a3, (long)a4, (long)a5);
        if (ldr_open_probe_hit(rv)) return 0;   // 末段可能是链接：无副作用（ELOOP/ENOTDIR 不创建不截断）
        *out = rv; return 1;
    }
    {
        char t[8];
        if (raw6(SYS_readlinkat, dfd, (long)rel, (long)t, sizeof t, 0, 0) > 0) return 0;
    }
    *out = raw6(nr, dfd, (long)rel, (long)a2, (long)a3, (long)a4, (long)a5);
    return 1;
}

static void sigsys_impl(siginfo_t *info, void *uc, unsigned long long *r) {
    (void)info;
    ucontext_t *u = (ucontext_t *)uc;
    long nr = (long)r[8];
    // ★★重入守卫（v1.6.17）：本次 trap 的 syscall 是**我们自己发的**吗？
    //
    //   机制：Android 会给每个 App 进程额外装一层 seccomp（zygote 里装的那层），
    //   它只按 syscall 号判、不看调用者 IP。我们在 handler 里用 raw6 重发被 trap
    //   的 syscall，指令地址落在 loader 段（0x2xxxxxxxx，我们自己的过滤器按 IP
    //   白名单放行），但 Android 那层照样把它 trap —— 于是 SIGSYS 再投递一次，
    //   handler 再进一层，无限递归，直到把 guest 栈压穿。
    //
    //   实测（模拟器 x86_64、App 进程内）：`DIAG recurse used=526504 nr=165`
    //   （165=mount，栈已吃掉 526KB）。2MB 栈表现为 error 6（页不存在）；改成
    //   8MB 后漂到 guest 只读段变成 error 7（页只读）—— 症状随栈大小漂移，
    //   极易被误判成「栈太小」。shell / su / run-as 里 Seccomp 都是 0（没有
    //   Android 那层），所以同一条命令在那里永远不复现，这正是「本地通、App 崩」
    //   的由来。
    //
    //   判定用 **RIP 是否在 loader 段**，不用「同号 syscall 计数」：
    //   全局计数在多线程下会把别的线程的正常 trap 误判成重入（实测 poll 被
    //   误拒成 -EPERM，网络直接瘫痪）。IP 判定是纯粹无状态的、每信号自带，
    //   不存在跨线程串味。
    //
    //   命中说明「这层重发必然再被外层拦」，直接给 guest 返回 -EPERM 而不重发。
    //   mount 本来就该失败，-EPERM 是诚实的答案。
#if defined(DSH_ARCH_AARCH64)
    unsigned long trap_ip = (unsigned long)u->uc_mcontext.pc;
#else
    unsigned long trap_ip = (unsigned long)u->uc_mcontext.gregs[REG_RIP];
#endif
    if ((trap_ip >> 32) == (unsigned long)DSH_LOADER_BASE_HI) {
        g_guard_hits++;
        if (nr > 0 && nr < 512) g_guard_nr[nr]++;
        // ★debug 下把「是哪个号被外层拦了」打出来（issue #125）。
        //
        //   重入守卫只能判定「这次重发必然再被拦」，无法知道是**哪个** syscall：
        //   不同设备的 zygote seccomp 策略不同（同族历史上依次踩过 poll(7)、
        //   select(23)、fork(57)、execveat(322)）。现场报告若能带上这个号，
        //   下次就能直接加翻译规则，不必再靠猜。
        //   每个号只打一次（多线程下反复刷屏没有信息量）。
        if (g_dbg && nr > 0 && nr < 512 && g_guard_nr[nr] == 1) {
            ldr_puts("LOADER: guard-hit nr=");
            ldr_log1("", nr, 10);
        }
        r[0] = (unsigned long long)(long)-EPERM;
        return;
    }
    // Android denies clone3 in the app domain. glibc retries legacy clone only
    // on ENOSYS; reissuing clone3 would instead hit the guard and return EPERM.
    if (nr == SYS_clone3) {
        r[0] = (unsigned long long)(long)-ENOSYS;
        return;
    }
#if defined(DSH_ARCH_X86_64)
    // getpgrp is an old x86 syscall rejected by Android; getpgid(0) is identical.
    // Bash calls it even for noninteractive `bash -c`, before running any command.
    if (nr == SYS_getpgrp) {
        r[0] = (unsigned long long)raw6(SYS_getpgid, 0, 0, 0, 0, 0, 0);
        return;
    }
#endif
    // ★poll → ppoll（v1.6.17，必须放在最前面；仅 x86_64）。
    //
    //   Android 给 App 装的那层 seccomp 策略在 x86_64 上允许 ppoll(271)、
    //   **禁止 poll(7)**。guest 里 musl 的 select()/poll() 在这套 ABI 上走
    //   poll，于是每次都被外层拦；原样重发 → 再 trap → 无限递归（139 的
    //   根因之一）。poll(fds,nfds,timeout_ms) 与 ppoll(fds,nfds,&ts,mask,siz)
    //   等价：timeout<0 传 NULL（无限等），sigmask 传 NULL（不改掩码）。
    //
    //   放在 switch 之前：handler 中部有大量提前 return 的分支，靠后的位置
    //   可能根本到不了（实测放尾部时 poll 仍被原样重发）。
    //
    //   ★只在 x86_64 编译：aarch64 的通用 ABI **没有 poll 这个 syscall**
    //   （只有 ppoll=73），写进去会直接编译失败。
#if defined(DSH_ARCH_X86_64)
    if (nr == SYS_poll) {
        struct { long tv_sec; long tv_nsec; } ts;
        void *tsp = 0;
        long to = (long)r[2];
        if (to >= 0) {
            ts.tv_sec = to / 1000;
            ts.tv_nsec = (to % 1000) * 1000000L;
            tsp = &ts;
        }
        r[0] = (unsigned long long)raw6(SYS_ppoll, (long)r[0], (long)r[1], (long)tsp, 0, 0, 0);
        return;
    }
#endif
    // ★select → pselect6（v1.7.x；仅 x86_64，与 poll 同源问题）。
    //
    //   实证（模拟器 x86_64、App 进程内、装 Python 扩展）：
    //       [GUARD-EPERM] nr=23        ← 23 = select
    //       fetch http://mirrors.aliyun.com/... 等满 30s 后
    //       WARNING: updating and opening ...: IO ERROR
    //   而 `apk update` 在 adb shell / su / run-as 里（Seccomp=0）秒过。
    //
    //   Android 给 App 进程装的那层 seccomp 只按 syscall 号判、不看 IP：
    //   它放行 pselect6(270)，拦 select(23)。我们 handler 里通过 raw6 重发
    //   select，指令地址虽然在 loader 段（自己的过滤器按 IP 白名单放行），
    //   但外层照样 trap → 重入守卫命中 → guest 拿到 -EPERM。
    //   apk 的 socket 等待循环拿不到可读事件，重试到超时，最终报 IO ERROR，
    //   看起来像镜像站/网络问题，实际是 select 被拒。
    //
    //   语义对齐：select(nfds, r, w, e, &timeval) 与
    //   pselect6(nfds, r, w, e, &timespec, NULL) 只差超时结构体
    //   （timeval.tv_usec 微秒 vs timespec.tv_nsec 纳秒）。fd_set 布局完全相同，
    //   nfds 的用途也相同。timeout 为 NULL 时原样传 NULL（无限等待）。
    //
    //   ★回写：select 的语义是「返回时把 timeval 改成剩余时间」，
    //   pselect6 不改 timespec。所以调用后要把 ts 反算回 guest 的 timeval：
    //   pselect6 不写它，于是值等于进来时的值 —— 即「没有消耗时间」。
    //   对「等到了事件」的情形这是对的（剩余=原值不符，但调用方通常只看返回值）；
    //   对超时返回 0 的情形显式写 0（时间确实耗尽），否则调用方会误以为
    //   还有余量，重试时又等满一整轮。
    //
    //   ★只在 x86_64 编译：aarch64 的通用 ABI 没有 select 这个 syscall
    //   （只有 pselect6=72 / ppoll=73），写进去会直接编译失败。
#if defined(DSH_ARCH_X86_64)
    if (nr == SYS_select) {
        // 命名结构体（不能用匿名 struct：两处匿名类型互不兼容，
        // clang 会报 incompatible pointer types）
        struct dsh_timeval { long tv_sec; long tv_usec; };
        struct dsh_timespec { long tv_sec; long tv_nsec; };
        struct dsh_timespec ts;
        struct dsh_timeval *tv = (struct dsh_timeval *)(unsigned long long)r[4];
        void *tsp = 0;
        if (tv) {
            ts.tv_sec = tv->tv_sec;
            ts.tv_nsec = tv->tv_usec * 1000L;
            tsp = &ts;
        }
        long sel_r = raw6(SYS_pselect6, (long)r[0], (long)r[1], (long)r[2],
                          (long)r[3], (long)tsp, 0);
        if (tv && sel_r >= 0) {
            // 超时耗尽 → 归零；有事件 → 保留原值（见上面的说明）
            if (sel_r == 0) { tv->tv_sec = 0; tv->tv_usec = 0; }
            else { tv->tv_sec = ts.tv_sec; tv->tv_usec = ts.tv_nsec / 1000L; }
        }
        r[0] = (unsigned long long)sel_r;
        return;
    }
    // ★time → clock_gettime（v1.7.x；仅 x86_64，与 poll/select/fork 同源问题）。
    //
    //   ★★这是 issue #132「Ubuntu 装包全失败」的**第一性成因**：
    //
    //   现象链（三层证据互相印证，2026-11-25 模拟器 x86_64 / Android 14）：
    //     ① 手工跑 gpgv 校验 InRelease，它自己直说：
    //          gpgv: Signature made Thu Apr 25 15:11:21 2024 UTC
    //          gpgv: Fatal: time() failed
    //     ② apt 报「Release file ... is not valid yet
    //          (invalid for another 19838d 15h 10min 24s)」
    //        而 19838 天**恰好**等于那个 Release 的 Date 字段
    //        （Thu, 25 Apr 2024 15:10:33 UTC）距 epoch 0 的天数
    //        ！ 差一天都不差 —— 说明 apt 拿到的时间是 **0**，不是当前时间。
    //     ③ 容器内裸 syscall（python ctypes，注意 228 的 a0 是 clk_id 不是指针，
    //        第一版把指针传给 a0，得到 errno=22 EINVAL，误判成「228 也被拦」）：
    //          time(201, &t)                        rc=-1 errno=1 EPERM  ← 真被拦
    //          clock_gettime(228, CLOCK_REALTIME)   rc=0  sec 正确        ← 放行
    //          gettimeofday(96)                     rc=0  sec 正确
    //          clock_gettime64(403)                 rc=-1 errno=1 EPERM
    //          date +%s                             正确（走 vDSO，不落 syscall）
    //
    //   机制：Android 给 App 进程装的那层 zygote seccomp **按号拦、不看 IP**，
    //   它挡 time(201)。我们 handler 里没有 case SYS_time → 落到函数末尾
    //   default 原样重发 201 → 外层再拦 → 重入守卫给 guest -EPERM。
    //   gpgv 的判定逻辑是「签名时间 > 当前时间 ⇒ 未来」，拿不到时间时它会
    //   退化成 0，于是**每一个** Release 都被判成「19838 天后才生效」。
    //   用户看到的是「GPG error: At least one invalid signature was
    //   encountered」+「Unable to locate package」，极易误判成镜像源或
    //   签名坏了，实际是**容器里没有可信的当前时间**。
    //
    //   修法：time(201) 翻译成 clock_gettime(228, CLOCK_REALTIME=0)。
    //   选 228 而不是 96 的理由：228 是「精确到纳秒的当前墙上时间」的原生接口，
    //   与 time() 语义一一对应；96 只是兼容入口。两者在 App 域都放行（第 ③ 条实测），
    //   所以 96 留作 228 失败时的兜底。
    //   time(tloc) 的语义：返回值写入 tloc（可为 NULL），同时返回秒数。
    if (nr == SYS_time) {
        struct dsh_ts_time { long tv_sec; long tv_nsec; };
        struct dsh_ts_time ts;
        long tg_r = raw6(SYS_clock_gettime, 0 /*CLOCK_REALTIME*/, (long)&ts, 0, 0, 0, 0);
        if (tg_r < 0) {
            // clock_gettime 也失败时退回 gettimeofday（它不在拦截名单里，
            // 上面第 ③ 条实测 rc=0），保证 time() 不会连「1970」都给不出。
            struct dsh_tv_time { long tv_sec; long tv_usec; };
            struct dsh_tv_time tv;
            if (raw6(SYS_gettimeofday, (long)&tv, 0, 0, 0, 0, 0) == 0) {
                ts.tv_sec = tv.tv_sec;
                tg_r = 0;
            }
        }
        if (tg_r >= 0) {
            if (r[0]) *(long *)(unsigned long long)r[0] = ts.tv_sec;
            r[0] = (unsigned long long)ts.tv_sec;
        } else {
            r[0] = (unsigned long long)(long)-EPERM;
        }
        return;
    }
#endif
    // ★fork → clone（v1.7.x；仅 x86_64，与 poll/select 同源问题）。
    //
    //   实证（模拟器 x86_64、App 进程内、装 Python 扩展）：装包成功，但
    //   `[GUARD-EPERM] nr=57` 命中一次 —— 57 就是 x86_64 的 fork。
    //   这次 apk 自己退回了 clone 所以没坏事，但**容器里任何 guest 调
    //   fork() 都会拿到 EPERM**：musl 在 x86_64 上把 fork() 直接实现成
    //   fork 系统调用（不像 glibc 走 clone），于是 shell 子进程、python
    //   multiprocessing、`cmd &` 这类全都废掉。
    //
    //   Android 外层那层 seccomp 与拦 select 同一逻辑：按号拦、不看 IP。
    //   翻译成 clone(SIGCHLD) 后走的是与现代 libc 完全等价的路径 ——
    //   fork() 在 Linux 上本来就等价于 clone(SIGCHLD, ...)，
    //   alembic 一样、语义一样（子进程不共享 VM、copy-on-write）。
    //
    //   ★只在 x86_64 编译：aarch64 通用 ABI 没有 fork 这个 syscall
    //   （只有 clone=220），写进去会直接编译失败。
#if defined(DSH_ARCH_X86_64)
    if (nr == SYS_fork) {
        r[0] = (unsigned long long)raw6(SYS_clone, 17 /*SIGCHLD*/, 0, 0, 0, 0, 0);
        return;
    }
#endif
    // ★dup2 → dup3（v1.7.x；仅 x86_64，与 poll/select/fork 同源问题）。
    //
    //   实证（模拟器 x86_64、App 进程内、装 nodejs 时 apk 的 post-install）：
    //       dup2(12, 1) = 33                      ← guest 以为成功
    //       --- SIGSYS {si_syscall=__NR_dup2} ---
    //       rt_sigreturn(...) = -1 EPERM
    //       line 3: dup2(12,1): Operation not permitted
    //   随后 shell 在同一行反复重试，CPU 打满、apk 数据库锁一直被占，
    //   界面上就是「一直转圈 / 一直加载中」，且后续 apk update 全报
    //   Unable to lock database（rc=99）。
    //
    //   触发点是 apk 的 post-install 脚本：`cat >&2 <<EOF ... EOF` 里的
    //   `>&2` 让 busybox sh 用 dup2 重定向 stdout。所以**任何带 heredoc
    //   重定向的包脚本都会把整个装包流程卡死**。手写 `echo` 不涉及 dup2，
    //   这也是早期「手工跑 trigger 一切正常」具误导性的原因。
    //
    //   Android 外层 seccomp 放行 dup3(292)、拦 dup2(33)，同样只看号不看 IP。
    //   语义对齐：dup2(old, new) 与 dup3(old, new, 0) 完全等价 ——
    //   dup3 多的第三个参数是 flags，传 0 就没有 O_CLOEXEC，行为与 dup2 一致
    //   （包括 old == new 时 dup2 返回 new 而不关闭，dup3 则返回 EINVAL；
    //   这里按 dup2 语义特判：old == new 且 old 是有效 fd 时直接返回 new）。
    //
    //   ★只在 x86_64 编译：aarch64 通用 ABI 没有 dup2（只有 dup3=24）。
#if defined(DSH_ARCH_X86_64)
    if (nr == SYS_dup2) {
        int d_old = (int)r[0], d_new = (int)r[1];
        // dup2 的特殊语义：oldfd == newfd 时若 oldfd 有效则原样返回，不关闭
        if (d_old == d_new) {
            long f = raw6(SYS_fcntl, d_old, 1 /*F_GETFD*/, 0, 0, 0, 0);
            r[0] = (f < 0) ? (unsigned long long)(-EBADF)
                           : (unsigned long long)d_new;
        } else {
            r[0] = (unsigned long long)raw6(SYS_dup3, d_old, d_new, 0, 0, 0, 0);
        }
        return;
    }
#endif
    // ★pipe → pipe2（2026-11-22；仅 x86_64，与 poll/select/fork/dup2 同源问题）。
    //
    //   实证（模拟器 x86_64 / Android 34、App 域容器内 python3 走 musl libc
    //   做裸 syscall 交替，各 3 次，见 /tmp/o6.log）：
    //       syscall(22)  pipe  -> rc=-1 errno=1 EPERM          3/3（fds 保持 0,0）
    //       syscall(293) pipe2 -> rc=0  fds=(17,18)(19,20)(21,22)  3/3
    //   负对照同时成立：adb shell / su 0 / run-as 三个域里 `echo hi | cat`
    //   全正常 —— 只有「App 域 + 经 loader」这条链路上 pipe 被拒。
    //
    //   用户侧表现：busybox ash 里任何管道都失败
    //       /bin/sh: can not create pipe: Bad file descriptor   (rc=2)
    //   于是 `a | b`、`strace -o`（open_dummy_desc 先要 pipe）、Xvfb（用
    //   pipe/socketpair 起子进程）全部废掉 —— 容器能起、单条命令能跑，
    //   一带管道就坏。这也是「装完 xvfb 却起不来、/tmp/.X11-unix 没 socket」
    //   的真正原因，此前一直误判为 XKB 编译失败。
    //
    //   语义对齐：pipe(fds) 与 pipe2(fds, 0) 完全等价 —— pipe2 多的第二个
    //   参数是 flags，传 0 就没有 O_CLOEXEC / O_NONBLOCK，与 pipe 一致。
    //
    //   ★只在 x86_64 编译：aarch64 的通用 ABI 没有 __NR_pipe（只有
    //   __NR_pipe2=59），musl 的 pipe() 在那里本来就直走 pipe2。真机 arm64
    //   一直正常，只有 x86_64 踩这个坑 —— 它藏得久、直到模拟器上装 Xvfb 才暴露。
#if defined(DSH_ARCH_X86_64)
    if (nr == SYS_pipe) {
        r[0] = (unsigned long long)raw6(SYS_pipe2, (long)r[0], 0, 0, 0, 0, 0);
        return;
    }
#endif
    // ★accept / epoll_create / eventfd / inotify_init / signalfd 的等价翻译
    //   （2026-11-22；仅 x86_64，与 pipe/poll/select/fork/dup2 同源问题）。
    //
    //   同一类坑：Android 那层 seccomp 只按 syscall 号判，x86_64 上的「老式」号
    //   一律 EPERM，而它们的「新式」等价号全部放行。逐条实测（模拟器 x86_64 /
    //   Android 34 / App 域容器内 python3 走 musl libc 裸 syscall，每组都带
    //   真实可用参数，不是空传）：
    //       accept(43)        -> -1 EPERM    accept4(288)        -> fd=16
    //       epoll_create(213) -> -1 EPERM    epoll_create1(291)  -> fd=15/17/18
    //       eventfd(284)      -> -1 EPERM    eventfd2(290)       -> fd=13
    //       inotify_init(253) -> -1 EPERM    inotify_init1(294)  -> fd=14
    //       signalfd(282)     -> -1 EPERM    signalfd4(289)      -> -1 EINVAL(仅参数)
    //   accept 那两行是关键：**先让客户端真连上来**再调，老号仍然 EPERM，
    //   说明不是「没有待处理连接」的 EAGAIN，而是拒之门外。
    //
    //   用户侧表现（Xvfb 端到端实测）：Xvfb 能起、能 bind、客户端 connect 也
    //   成功，但服务端**永远不接受连接** —— x71.log 每秒刷
    //       _XSERVTransSocketUNIXAccept: accept() failed
    //   客户端 connect OK 0.00s 之后一个字节都收不到（recv 超时）。
    //   这解释了「Xvfb 进程活着、/tmp/.X11-unix 有 socket、画面却永远不出现」：
    //   此前一直判成 XKB 编译失败，真因是 Xorg 的 Xtrans 用 accept()，一被拒
    //   就丢弃该连接，重试到死循环。setgid 短路（下面那段）解决的是「子进程起
    //   不来」，这一段解决的是「客户端连不上」，两个坑先后都得修。
    //
    //   语义对齐（逐条都是内核层面等价，不是近似）：
    //     accept(fd, addr, len)          == accept4(fd, addr, len, 0)
    //         —— 第四个参数 flags 传 0 就没有 SOCK_CLOEXEC/SOCK_NONBLOCK。
    //     epoll_create(size)             == epoll_create1(0)
    //         —— size 自 2.6.8 起被忽略，但**内核仍校验 size > 0**，
    //            所以 size <= 0 必须自己返回 -EINVAL（实测 epoll_create(0)
    //            在放行时也是 EINVAL，这里要保持一致）。
    //     eventfd(initval)               == eventfd2(initval, 0)
    //     inotify_init()                 == inotify_init1(0)
    //     signalfd(fd, mask, flags)      == signalfd4(fd, mask, 8, flags)
    //         —— signalfd 的第三个参数是 flags，内核隐含 sigsetsize；
    //            signalfd4 把它显式化，x86_64 内核的 sigset_t 就是 8 字节。
    //
    //   ★只在 x86_64 编译：aarch64 的通用 ABI 没有 epoll_create/eventfd/
    //   inotify_init/signalfd 这些老号（只有 *1/*2 版本），写进去连宏都没有、
    //   直接编译失败。真机 arm64 因此一直是好的。
#if defined(DSH_ARCH_X86_64)
    if (nr == SYS_accept) {
        r[0] = (unsigned long long)raw6(SYS_accept4, (long)r[0], (long)r[1],
                                        (long)r[2], 0, 0, 0);
        return;
    }
    if (nr == SYS_epoll_create) {
        long ep_size = (long)(int)r[0];
        if (ep_size <= 0) { r[0] = (unsigned long long)(long)-EINVAL; return; }
        r[0] = (unsigned long long)raw6(SYS_epoll_create1, 0, 0, 0, 0, 0, 0);
        return;
    }
    if (nr == SYS_eventfd) {
        r[0] = (unsigned long long)raw6(SYS_eventfd2, (long)r[0], 0, 0, 0, 0, 0);
        return;
    }
    if (nr == SYS_inotify_init) {
        r[0] = (unsigned long long)raw6(SYS_inotify_init1, 0, 0, 0, 0, 0, 0);
        return;
    }
    if (nr == SYS_signalfd) {
        // signalfd 的第三个参数是 flags（不是 sigsetsize），内核隐含 8 字节集
        r[0] = (unsigned long long)raw6(SYS_signalfd4, (long)r[0], (long)r[1],
                                        8, (long)r[2], 0, 0);
        return;
    }
#endif
    // ★身份类 syscall 的语义短路（2026-11-22；不区分架构，见下）。
    //
    //   根因（strace 实证，xv3.log 的 9357 子进程）：Xorg 起子进程的
    //   System()/Popen 家族在 fork 后、execve **之前**先做一次
    //       getgid() -> setgid(getgid()) -> setuid(getuid())
    //   这是「降权到自身」的固定动作；任一步失败就 exit(127)，**不 exec**。
    //   完整序列（模拟器 x86_64 / Android 34 / App 域 / 经本 loader）：
    //       9357  getgid()          = 10197
    //       9357  setgid(10197)     = 106
    //       9357  --- SIGSYS {si_syscall=__NR_setgid} ---
    //       9357  rt_sigreturn(...) = -1 EPERM
    //       9357  exit_group(127)   = ?        ← 一次 execve 都没有
    //   外层那层 zygote seccomp 只按号判：setuid(105)/setgid(106)/
    //   setreuid(113)/setregid(114)/setresgid(119)/setfsuid(122)/
    //   setfsgid(123) 全 EPERM，**只有 setresuid(117) 放行**（实测各 3 次）。
    //   setresgid 也被拦，所以「gid 版等价翻译」这条路是死的 —— 只能短路。
    //
    //   用户侧表现：Xvfb 报
    //       XKB: Failed to compile keymap
    //       Keyboard initialization failed. This could be a missing or
    //       incorrect setup of xkeyboard-config.
    //       (EE) Failed to activate virtual core keyboard: 2
    //   /tmp/.X11-unix 里永远没有 socket —— 看起来像 xkeyboard-config 装坏了、
    //   或 xkbcomp 找不到，实际是**子进程压根没起来**。此前长期误判为 XKB
    //   编译失败 / xkbcomp 不 fork（见「wrapper 从未被调用」那段取证）。
    //   实测对照：同一份 rootfs 手工 xkbcomp -w 0 km.xkb out.xkm 直接 rc=0、
    //   产出 12152 B 的 xkm；xkbcomp -version 也正常 —— 二进制与数据都好的。
    //
    //   ★为什么可以短路而不是翻译：本容器里 uid==euid==gid==egid 恒成立
    //   （loader 从不做真实凭据切换）。这些 syscall 在「参数等于当前身份」时，
    //   内核对非特权进程的语义本来就是**返回 0 且不改变任何东西**
    //   （setresgid(-1,-1,-1) 是纯查询、成功）。所以对「同值 / -1」的组合
    //   直接返回 0，与内核行为逐位等价。
    //
    //   ★要求不满足时**必须诚实地给 EPERM**：任何一次真实降权/提权
    //   （例如 setuid(0)）都不能假装成功 —— 那会把「容器里其实还是 App uid」
    //   这个事实藏起来，后续所有权限判断都会错。所以这里只放行
    //   「-1 或等于当前 uid/gid」的参数组合，其余一律 -EPERM。
    //
    //   ★setgroups 故意不处理：非特权进程调它内核**总是** EPERM，
    //   短路成 0 就是伪造成功。让它照旧失败是诚实答案。
    //
    //   ★setfsuid/setfsgid 特殊：它们**从不返回错误**，返回值是「原来的 fsuid」。
    //   本进程 fsuid 恒等于 uid，所以无条件回当前 uid/gid 即精确等价
    //   （参数非法时内核对它也是「不改、返回旧值」）。
    //
    //   ★不加架构 #if：真机 aarch64 很可能同样被拦（同一套 zygote 策略），
    //   而本分支只在「外层真的 trap 了这个号」时才会被调用 —— 没被拦的架构上
    //   这段代码永远不会进，零开销。
    if (nr == SYS_setuid || nr == SYS_setgid || nr == SYS_setreuid ||
        nr == SYS_setregid || nr == SYS_setresuid || nr == SYS_setresgid ||
        nr == SYS_setfsuid || nr == SYS_setfsgid) {
        long cur_uid = raw6(SYS_getuid, 0, 0, 0, 0, 0, 0);
        long cur_gid = raw6(SYS_getgid, 0, 0, 0, 0, 0, 0);
        long i0 = (long)(int)r[0], i1 = (long)(int)r[1], i2 = (long)(int)r[2];
        int ok = 0;
        if (nr == SYS_setfsuid) { r[0] = (unsigned long long)cur_uid; return; }
        if (nr == SYS_setfsgid) { r[0] = (unsigned long long)cur_gid; return; }
        if (nr == SYS_setuid) {
            ok = (i0 == -1 || i0 == cur_uid);
        } else if (nr == SYS_setgid) {
            ok = (i0 == -1 || i0 == cur_gid);
        } else if (nr == SYS_setreuid) {
            ok = ((i0 == -1 || i0 == cur_uid) && (i1 == -1 || i1 == cur_uid));
        } else if (nr == SYS_setregid) {
            ok = ((i0 == -1 || i0 == cur_gid) && (i1 == -1 || i1 == cur_gid));
        } else if (nr == SYS_setresuid) {
            ok = ((i0 == -1 || i0 == cur_uid) && (i1 == -1 || i1 == cur_uid) &&
                  (i2 == -1 || i2 == cur_uid));
        } else {
            ok = ((i0 == -1 || i0 == cur_gid) && (i1 == -1 || i1 == cur_gid) &&
                  (i2 == -1 || i2 == cur_gid));
        }
        r[0] = ok ? 0ULL : (unsigned long long)(long)-EPERM;
        return;
    }
    long a0 = (long)(int)(unsigned int)r[0];
    unsigned long long a1 = r[1], a2 = r[2], a3 = r[3], a4 = r[4], a5 = r[5];
    // ★进程隔离：kill/ptrace/pidfd/process_vm/sigqueue 只允许容器 guest 进程
    //（自身、自身线程/后代、或带 DSH_EXEC_ID 标记的容器 guest）；宿主 pid 一律 -EPERM。
    // 实测旧行为：ptrace(PTRACE_SEIZE, 宿主 node)=0、kill -0/TERM 宿主成功、
    // 可读宿主 /proc/<pid>/environ 拿 DSH_BRIDGE_TOKEN。
    {
        int iso_reject = 0;
        long iso_pid = -1;
        int has_pid = 0;
        if (nr == SYS_process_vm_readv || nr == SYS_process_vm_writev) {
            iso_pid = (long)(int)(unsigned int)a0; has_pid = 1;
        } else if (nr == SYS_kill || nr == SYS_tkill || nr == SYS_tgkill) {
            iso_pid = (long)(int)(unsigned int)a0; has_pid = 1;
        } else if (nr == SYS_pidfd_send_signal) {
            iso_pid = pidfd_to_pid((long)(int)(unsigned int)a0); has_pid = 1;
            if (iso_pid < 0) iso_reject = 1;
        } else if (nr == SYS_pidfd_open) {
            iso_pid = (long)(int)(unsigned int)a0; has_pid = 1;
        } else if (nr == SYS_pidfd_getfd) {
            iso_pid = pidfd_to_pid((long)(int)(unsigned int)a0); has_pid = 1;
            if (iso_pid < 0) iso_reject = 1;
        } else if (nr == SYS_ptrace) {
            iso_pid = (long)(int)(unsigned int)a1; has_pid = 1;
        } else if (nr == SYS_rt_sigqueueinfo || nr == SYS_rt_tgsigqueueinfo) {
            iso_pid = (long)(int)(unsigned int)a0; has_pid = 1;
        }
        if (has_pid) {
            if (iso_pid <= 0) iso_reject = 1;
            else if (!guest_pid_allowed(iso_pid)) iso_reject = 1;
            if (iso_reject) { r[0] = (unsigned long long)(long)-EPERM; return; }
        }
    }
    // ★自愈：guest 可能用 pthread_sigmask 把 SIGSYS 阻塞掉（nginx/postgres 这类
    //   多线程程序常见）。一旦 SIGSYS 被阻塞，seccomp TRAP 会直接改判成 kill 进程
    //   （表现为 Bad system call / exit 159），且此时 handler 已被调用过一次。
    //   这里主动解除阻塞，让后续 trap 能正常回到本 handler。
    // ★这条也只在「SIGSYS 真被阻塞」时才需要。sigreturn 会自动恢复原 mask，
    //   所以只要 handler 里没有改过 mask，下一次进来时它仍是未被阻塞的。
    //   用一个静态标志跳过绝大多数调用：只有当程序自己 pthread_sigmask 屏蔽了
    //   SIGSYS 时才真正发这个 syscall（每个被拦 syscall 少一次 svc 往返）。
    static int g_sigsys_unblocked;
    if (!g_sigsys_unblocked) {
        unsigned long set = 1UL << (31 - 1);
        raw6(SYS_rt_sigprocmask, 1 /*SIG_UNBLOCK*/, (long)&set, 0, 8, 0, 0);
        g_sigsys_unblocked = 1;
    }

    // ★不要再在这里做 ensure_rootfs_fd() 的探活：那是一次额外 readlinkat，
    //   等于给每个被拦的 open/stat 加一次 syscall
    //   （实测 stat 9.45us / openread 13.1us，而 proroot 是 4.01us / 8.91us）。
    //   正确做法是「零开销 + 失败重试」：翻译后的 syscall 若返回 -EBADF，
    //   说明 fd 被别人关了（posix_spawn / subprocess 的 close_fds=True），
    //   此时才重开 rootfs fd 并重试一次。见 translate 分支里的 EBADF 处理。
    if (nr == SYS_execve || nr == SYS_execveat) ensure_rootfs_fd();
    g_hits++;
    if (nr < 512) g_nr_cnt[nr]++;
    // R60：任何会改动目录结构的调用都可能让缓存里的「不是链接」失效
    //   （最典型：先 open 到一个不存在的路径 → 随后 mkdir 建出来 → 再 open）。
    //   宁可整体清空：这些调用本来就比 open/stat 少几个数量级。
    if (nr == SYS_unlinkat || nr == SYS_renameat ||
        nr == SYS_renameat2 || nr == SYS_mkdirat ||
        nr == SYS_linkat || nr == SYS_symlinkat || nr == SYS_mknodat
#if defined(DSH_ARCH_X86_64)
        /* aarch64 通用 ABI 没有这批老式系统调用号（musl 那边走 *at 形态），
           只在 x86_64 上编译，否则 SYS_unlink 等标识符根本不存在。 */
        || nr == SYS_unlink || nr == SYS_rename || nr == SYS_mkdir || nr == SYS_rmdir ||
        nr == SYS_link || nr == SYS_symlink || nr == SYS_mknod
#endif
    ) {
        cache_drop();
    }

    // ★vfork 降级：只对带 CLONE_VFORK 的 clone 生效（BPF 已过滤）。
    //   清掉 CLONE_VM|CLONE_VFORK，把 vfork 变成普通 fork；然后 PC -= 4 让 guest
    //   重新执行那条 svc 指令（此时 flag 已改，BPF 不再 TRAP，直接放行）。
    //   为什么不用 C handler 里的 raw clone：vfork 子进程的 child stack 可能非零/共享，
    //   在 C 栈上发 clone 会炸。
    if (nr == SYS_clone) {
        unsigned long long flags = r[0];
        if (flags & 0x4000ULL) {                  // CLONE_VFORK
            r[0] = flags & ~(0x100ULL | 0x4000ULL); // 清 CLONE_VM(0x100) | CLONE_VFORK(0x4000)
            r[8] = SYS_clone;
#if defined(DSH_ARCH_AARCH64)
            u->uc_mcontext.pc -= DSH_SYSCALL_INSN_LEN;   // 回退到 svc 指令重试
#else
            u->uc_mcontext.gregs[REG_RIP] -= DSH_SYSCALL_INSN_LEN;
#endif
            return;
        }
    }

    if (nr == SYS_execve || nr == SYS_execveat) {
        const char *gpath = (nr == SYS_execve) ? (const char *)r[0] : (const char *)a1;
        char **gargv = (nr == SYS_execve) ? (char **)a1 : (char **)a2;
        char **genvp = (nr == SYS_execve) ? (char **)a2 : (char **)a3;
        g_execs++;

        // ★bionic 二进制直通：Android NDK 编的程序（以及所有要走 Adreno/Vulkan 的
        //   图形程序）链路是 PT_INTERP=/system/bin/linker64 + bionic libc。
        //   musl 装不了它们（实测 __register_atfork 符号缺失、libadreno_utils 找不到），
        //   但内核能跑 —— 只要不在我们这儿劫持，让内核按 PT_INTERP 自己调 linker64。
        //   这里把路径换成宿主真实路径后原样交给内核：不翻译、不装载、不重执行。
        //   实测这是本方案用上硬件 GPU 的唯一入口：
        //   musl/llvmpipe 软渲染 30.54 ms/帧 vs bionic/Adreno 840 的 1.76 ms/帧（17.4×）。
        if (gpath && gpath[0] == (char)47 && guest_is_bionic(gpath)) {
            char hp[PATH_MAX];
            // ★bind 下的 bionic 二进制也要查 bind 表（v1.6.16）：make_host 只拼
            //   rootfs 前缀，会把 `/eng/...` 拼成 `$rootfs/eng/...`（不存在）。
            if (!bind_map(gpath, hp)) make_host(hp, gpath);
            // 不能在本进程 exec：本进程带 filter，bionic 的 linker64 不会重装
            // SIGSYS handler，第一个被 TRAP 的 syscall 会直接杀掉它。
            // 交给 filter-free 的 cleaner 代跑，拿回退出码后本进程以同码退出。

            int rc2 = cleaner_exec(hp, gargv, envp_with_binder_shim(genvp));
            if (rc2 >= 0) raw6(SYS_exit_group /*exit_group*/, rc2, 0, 0, 0, 0, 0);
            ldr_puts("BIONIC: cleaner_exec FAIL");
            r[0] = (unsigned long long)(-ENOENT);
            return;
        }

        // ★这里只做存在性检查，不做完整预读：
        //   完整 preload（解析 interp/guest、建 argv、开 fd）会在重执行后的
        //   REEXEC 分支再做一次，两边都做等于白算一遍（实测多花 1.1~1.8ms）。
        //   但必须保留「失败返回 -ENOENT」的语义，否则 execlp 的 PATH 搜索链会断。
        long ok = loader_preload(gpath, gargv, genvp, 0);
        // ★preload 失败必须把 errno 还给 guest，而不是让进程退出：
        //   execlp() 会按 PATH 逐个试（/usr/local/sbin/gzip → /usr/local/bin/gzip → …），
        //   靠 execve 的 ENOENT 来判断「这个目录没有，试下一个」。
        //   之前失败就 exit_group(127)，等于把整个进程杀了，PATH 搜索链直接断掉
        //   （实测后果：tar -czf 在第一个路径就停，写出 0 字节且无报错）。
        if (ok < 0) {
            r[0] = (unsigned long long)(-ENOENT);
            return;
        }
        // ===== v10：内核自我重执行 =====
        // 不再 fork+wait（那样 fork 376us + wait 1270us = 1.65ms 全是页表复制与调度等待）。
        // 改为 execveat(loader_self, "", loader_argv, envp, AT_EMPTY_PATH)：让内核真正
        // exec 我自己 —— 内核会创建全新的 mm（因此 posix_spawn/vfork 的 CLONE_VM 子进程
        // 也能安全脱离父进程的 mm），PID/PPID/cwd/umask/rlimit/credentials/父进程关系
        // 全部保持，正是 execve 的标准语义。新 loader 的 _start 重装 SIGSYS handler 后
        // 再手动装载 guest。
        {
            // 构造 loader 自己的 argv：
            //   loader --dsh-reexec-v1 --rootfs <R> --interp <I> --guest <G> <guest argv...>
            // 注意：这些字符串必须复制到本进程内（旧 guest 映射在 exec 后消失，
            //   但内核在替换 mm 之前会把 argv/envp 复制到新栈，所以传旧地址本身是安全的）。
            // 容量必须 ≥ 2 + 2*MAX_BIND + 6 + 1 = 41：
            //   "dsh-alpine" + "--dsh-reexec-v1"        2
            //   每条 bind 两个槽位（"-m" + "g:h"）       2*MAX_BIND = 32
            //   --rootfs / --interp / --guest 三组       6
            //   结尾 NULL                                1
            // ★原先写成 32（v1.7.7 复查）：MAX_BIND=16 时 k = 2 + 2*B + 6 = 2B + 8，
            //   B=12 就到 32 —— 正好写到相邻的 gv2[0] 上（符号表实测 na 在 0x232070、
            //   大小 0x100 = 32 个指针，gv2 紧随其后）。当时被下面 1992 行「重新赋值
            //   gv2[0..g_argv_count-1]」意外掩蔽，但那是越界写，不是安全。
            //   85757ba1 把典型 bind 数从 9 抬到 12，等于刚踩上线。
            static char *na[48];
            static char *gv2[256];
            static char rfs[PATH_MAX], itp[PATH_MAX], gst[PATH_MAX];
            // ★bind 表也必须带过去，否则重执行后映射全丢（实测 /sdcard 变回 rootfs 内空目录）
            static char bspec[MAX_BIND][PATH_MAX * 2];
            scopy_(rfs, g_rootfs_host);
            scopy_(itp, g_interp_path);
            scopy_(gst, g_guest_path);
            int k = 0;
            na[k++] = (char *)"dsh-alpine";
            na[k++] = (char *)"--dsh-reexec-v1";
            // 守卫与容量**同源**：每条 bind 要给 2 个槽位，之后固定再放 6 个参数与 1 个 NULL，
            // 故 k 最多到 40（旧守卫写成 k<28，第 14 条起的 bind 会被静默丢弃 ——
            // 容器里那个挂载点直接消失，症状比崩溃更难查）。
            for (int bi = 0; bi < g_bind_n && k < 40; bi++) {
                int o = 0;
                for (int j = 0; j < g_bind_glen[bi]; j++) bspec[bi][o++] = g_bind_g[bi][j];
                bspec[bi][o++] = (char)58;
                for (int j = 0; j < g_bind_hlen[bi]; j++) bspec[bi][o++] = g_bind_h[bi][j];
                bspec[bi][o] = 0;
                na[k++] = (char *)"-m";
                na[k++] = bspec[bi];
            }
            na[k++] = (char *)"--rootfs"; na[k++] = rfs;
            na[k++] = (char *)"--interp"; na[k++] = itp;
            na[k++] = (char *)"--guest";  na[k++] = gst;
            na[k] = 0;
            // guest 的 argv 已由 loader_preload 存进 g_argv_store（含 argv[0]）
            for (int i = 0; i < g_argv_count && i < 250; i++) gv2[i] = g_argv_store[i];
            gv2[g_argv_count < 250 ? g_argv_count : 249] = 0;
            // 拼成完整 argv：loader 参数 + guest 参数
            static char *fullargv[280];
            int fa = 0;
            for (int i = 0; i < k; i++) fullargv[fa++] = na[i];
            // ★必须从 0 开始：guest 的 argv[0] 也要传下去，否则重执行后 argv[0] 错位，
            //   实测表现为 gcc 报 "no input files"（把 argv[1] 当成了程序名）。
            for (int i = 0; i < g_argv_count && fa < 275; i++) fullargv[fa++] = gv2[i];
            fullargv[fa] = 0;

            // 打开自身（O_PATH 足够，execveat + AT_EMPTY_PATH 接受）
            long self = raw6(SYS_openat, -100, (long)"/proc/self/exe", 0x200000 /*O_PATH*/, 0, 0, 0);
            if (self < 0) {
                // 打不开就退回 fork 老路，保证功能不丢
                goto fallback_fork;
            }
            // ★envp 必须一起传下去：重执行后新 loader 的 ldr_entry 只有拿到它
            //   才能把用户环境（PATH 里的 ccache、http_proxy、LANG…）带到下一次 exec。
            //   早期这里传 0（空环境），导致每次 exec 都退回写死的三行 PATH/HOME/TERM
            //   —— 实测容器内 `export PATH=...` 对子进程完全无效，ccache 永远不生效。
            static char **gve;
            gve = genvp;
            // ★R44：把 trap 统计在**重执行点**打出来（自我重执行模式下不会走 fork/wait，
            //   原来挂在等待路径上的输出永远不会触发）。DSH_TRAP_PROFILE=1 才输出。
            if (trap_profile_on()) {
                char tb[128];
                long tot = 0;
                for (int i = 0; i < 512; i++) tot += g_nr_cnt[i];
                int tm = 0;
                const char *tpfx = "[TRAPCNT] total=";
                while (*tpfx) tb[tm++] = *tpfx++;
                tm += utoa_(tb + tm, (unsigned long)tot);
                tb[tm++] = 10;
                raw6(SYS_write, 2, (long)tb, tm, 0, 0, 0);
                for (int i = 0; i < 512; i++) {
                    if (!g_nr_cnt[i]) continue;
                    int nm = 0;
                    nm += utoa_(tb + nm, (unsigned long)i);
                    tb[nm++] = 32;
                    nm += utoa_(tb + nm, (unsigned long)g_nr_cnt[i]);
                    tb[nm++] = 10;
                    raw6(SYS_write, 2, (long)tb, nm, 0, 0, 0);
                }
            }
            if (trap_profile_on()) {
                char pb[128];
                long ptot = 0;
                for (int i = 0; i < 512; i++) ptot += g_pthru_nr[i];
                int pm = 0;
                const char *ppfx = "[PASSTHRU] total=";
                while (*ppfx) pb[pm++] = *ppfx++;
                pm += utoa_(pb + pm, (unsigned long)ptot);
                pb[pm++] = 10;
                raw6(SYS_write, 2, (long)pb, pm, 0, 0, 0);
                for (int i = 0; i < 512; i++) {
                    if (!g_pthru_nr[i]) continue;
                    int nm = 0;
                    nm += utoa_(pb + nm, (unsigned long)i);
                    pb[nm++] = 32;
                    nm += utoa_(pb + nm, (unsigned long)g_pthru_nr[i]);
                    pb[nm++] = 10;
                    raw6(SYS_write, 2, (long)pb, nm, 0, 0, 0);
                }
            }
            long exr = raw6(SYS_execveat, self, (long)"", (long)fullargv, (long)gve, 0x1000, 0);
            // ★execveat 被外层 seccomp 拦时应退回 execve（v1.7.x）。
            //
            //   实测（模拟器 x86_64、App 进程内、`sh -c "/bin/busybox echo HI"`）：
            //       [EXEC] reexec self_fd=6
            //       [EXEC] execveat_rc=38        ← 38 = ENOSYS
            //       RC=131
            //   即容器里**嵌套执行的子进程**在重执行自身时 execveat 直接 ENOSYS。
            //   后果不只是慢：重执行失败后退回 fallback_fork，而那时本进程的
            //   .data 段已按「马上要 exec 掉」的假设清理过，child_run_raw 拿不到
            //   guest 参数 → 子进程静默退出 131（128+3 = SIGQUIT）。
            //
            //   这就是容器里所有 `sh -c "外部命令"`、以及 apk 的 trigger 脚本
            //   （busybox/ca-certificates/java-common 都用 /bin/sh 起）报
            //   `script exited with error 131` 的根因 —— 与宿主/权限/网络无关，
            //   改动前的旧产物同样复现，是长期既有的 bug。
            //
            //   Android 的 zygote 层 seccomp 与本文件里 select(23)、fork(57)
            //   那两次完全同源：放行 execve，拦 execveat(322)。
            //   退回用 execve("/proc/self/exe", ...) 语义完全等价
            //   （execveat + AT_EMPTY_PATH 就是它的 fd 版），且 /proc 一定可读。
            if (exr < 0 && (exr == -38 || exr == -1 || exr == -13)) {
                raw6(SYS_execve, (long)"/proc/self/exe", (long)fullargv, (long)gve, 0, 0, 0);
            }
            // execveat/execve 都失败 → 退回 fork 路径，不能把 guest 进程杀掉
            raw6(SYS_close, self, 0, 0, 0, 0, 0);
        }
    fallback_fork:
        {
            long pid = raw6(SYS_clone, 17 /*SIGCHLD*/, 0, 0, 0, 0, 0);
            if (pid == 0) {
                unsigned long set = 1UL << (31 - 1);
                raw6(SYS_rt_sigprocmask, 1, (long)&set, 0, 8, 0, 0);
                child_run_raw(0);
                raw6(SYS_exit_group, 126, 0, 0, 0, 0, 0);
            }
            int status = 0;
            if (pid > 0) raw6(SYS_wait4, pid, (long)&status, 0, 0, 0, 0);
            // [prof] 打印按 syscall 号排序的 trap 统计（写到 stderr，只在本进程）。
            // ★默认关闭（见 trap_profile_on()）：这些行会污染用户的装包日志。
            if (trap_profile_on()) {
                char lb[256];
                int k = 0;
                const char *pfx = "[TRAPCNT] total=";
                while (*pfx) lb[k++] = *pfx++;
                k += utoa_(lb + k, (unsigned long)g_hits);
                lb[k++] = 10;
                raw6(SYS_write, 2, (long)lb, k, 0, 0, 0);
                for (int i = 0; i < 512; i++) {
                    if (!g_nr_cnt[i]) continue;
                    int m = 0;
                    lb[m++] = 'n'; lb[m++] = 'r'; lb[m++] = '=';
                    m += utoa_(lb + m, (unsigned long)i);
                    lb[m++] = ' '; lb[m++] = 'c'; lb[m++] = '=';
                    m += utoa_(lb + m, (unsigned long)g_nr_cnt[i]);
                    lb[m++] = 10;
                    raw6(SYS_write, 2, (long)lb, m, 0, 0, 0);
                }
            }
            // 守卫命中统计（同样只在 DSH_TRAP_PROFILE=1 时输出）。
            // 非 0 说明外层 seccomp 拦了我们重发的某个 syscall —— 历史上依次是
            // poll(7)、select(23)、fork(57)，都已在 handler 前段翻译成
            // ppoll / pselect6 / clone。
            if (g_guard_hits && trap_profile_on()) {
                char gb[256];
                int gk = 0;
                const char *gpfx = "[GUARD] total=";
                while (*gpfx) gb[gk++] = *gpfx++;
                gk += utoa_(gb + gk, (unsigned long)g_guard_hits);
                gb[gk++] = 10;
                raw6(SYS_write, 2, (long)gb, gk, 0, 0, 0);
                for (int i = 0; i < 512; i++) {
                    if (!g_guard_nr[i]) continue;
                    int gm = 0;
                    gb[gm++] = 'n'; gb[gm++] = 'r'; gb[gm++] = '=';
                    gm += utoa_(gb + gm, (unsigned long)i);
                    gb[gm++] = ' '; gb[gm++] = 'c'; gb[gm++] = '=';
                    gm += utoa_(gb + gm, (unsigned long)g_guard_nr[i]);
                    gb[gm++] = 10;
                    raw6(SYS_write, 2, (long)gb, gm, 0, 0, 0);
                }
            }
            raw6(SYS_exit_group, (long)((status >> 8) & 0xFF), 0, 0, 0, 0, 0);
        }
        return;
    }

#if defined(DSH_ARCH_X86_64)
    // ============ x86_64 独有的「老式」路径 syscall ============
    //
    // 为什么 aarch64 没有这段：aarch64 的通用 ABI **根本没有** open/stat/
    // access/unlink 这些无 dirfd 的老式 syscall，只有 *at 变体，所以原实现
    // 只拦 *at 就够。
    //
    // 而 x86_64 全都保留着，glibc/musl 在 x86_64 上会**直接用老式版本** ——
    // 实测容器里 `ls /etc`，strace 显示：
    //     stat("/etc", {st_mode=S_IFDIR|0755, ...}) = 0
    //     open("/etc", O_RDONLY|O_LARGEFILE|O_CLOEXEC|O_DIRECTORY) = 5
    // 两条都不在过滤器里 → 不 TRAP → 直接落到宿主根。用户侧表现就是
    // 「容器里看到的是 Android 的 /etc」，而容器本身起得来、不报错。
    //
    // 这是移植到 x86_64 的第二个必踩坑（第一个是 IP 白名单，见 pitfalls #27）。
    // 做法：改写成对应的 *at 版本，路径翻译/bind/EBADF 重试全部复用同一套。
    switch (nr) {
    case SYS_open: case SYS_stat: case SYS_lstat: case SYS_access:
    case SYS_unlink: case SYS_rmdir: case SYS_mkdir: case SYS_chmod:
    case SYS_chown: case SYS_truncate: case SYS_utime: case SYS_readlink:
    // ★2026-11-07 补：apt/dpkg 装包必经的三条老式 syscall。
    //   只把它们加进 BPF 树（TRAP）而**不加进这个 case 列表**会更糟：
    //   TRAP 后落到函数末尾 default，那里用 (int)(unsigned int)r[0] 把 64 位
    //   指针截成 32 位 → 内核 EFAULT → dpkg 报 `Bad address`（实测：从
    //   `error creating symbolic link` 变成 `error setting ownership …: Bad address`，
    //   看起来"更糟了"，实际是因为终于被拦到了，只差这一支分派）。
    case SYS_lchown: case SYS_utimes: case SYS_mknod: {
        const char *lp = (const char *)r[0];
        char rbuf[PATH_MAX];   // R230: 绝对符号链接解析结果（跟随类操作）
        char g_legacy_lp[PATH_MAX];
        if (lp) {
            int lg = guest_abs_path(-100, lp, g_legacy_lp);
            if (lg == 2 || lg < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            if (lg == 0) lp = g_legacy_lp;
        }
        if (!lp || lp[0] != '/') {
            // 相对路径（由内核按 cwd 解析）——**不能原样重发老式号**。
            // ★这里同样必须就地转发，不能 `break`：
            //   break 会落到函数末尾 default，而那里用的是
            //   a0 = (long)(int)(unsigned int)r[0]，指针被截断成 32 位。
            //   实测症状：容器内 `cd /tmp && cat rel` 报 Bad address。
            //
            // ★★而「原样重发」在 App 进程里会被 Android 的 zygote seccomp
            //   二次拦截（只按号判），重入守卫给 EPERM —— 实测相对路径也中：
            //     cd /etc && python3 -c 'os.lstat("hostname")'  → EPERM
            //     cd /etc && python3 -c 'os.stat("hostname")'   → OK
            //   所以相对路径走同一张翻译表（dirfd=AT_FDCWD，路径不翻译）。
            //   guest 的 cwd 与宿主 cwd 是同一个（chdir 在本层做过翻译），
            //   因此 AT_FDCWD 对相对路径在语义上与原调用完全等价。
            if (legacy_path_to_at(nr, -100, lp, a1, a2, &r[0], a3)) return;
            r[0] = (unsigned long long)raw6(nr, (long)lp, a1, a2, a3, a4, a5);
            return;
        }
        // ★绝对符号链接兜底（R230，2026-12-07）：rootfs 里的**绝对**链接
        //   （/bin/cat -> /bin/busybox、/usr/bin/dotnet -> /usr/lib/dotnet/dotnet）
        //   除非我们先按 guest 语义解析，否则内核会按**宿主根**去找目标 → ENOENT。
        //   只对「跟随链接」的操作生效；lstat/readlink/lchown 这类必须看链接本身，跳过。
        {
            // ★逐段 rootfs 内解析符号链接（绝对目标按 guest 根、相对按链接目录、
            //   .. 夹到根），防止绝对/相对链接逃出 rootfs。
            int follow_last = 1;
            // ★SYS_lstat 必须在这里（2026-12-16 补）：漏掉时末段符号链接先被解析成
            //   目标，随后的 lstat 看到的是目标 —— lstat 退化成 stat。x86_64 musl 的
            //   lstat 走的正是这条老式号，实测症状：`test -L` 永远假、`ls -l` 不显示
            //   链接、悬空链接 `ls -ld` / `rm` 报 No such file。
            if (nr == SYS_unlink || nr == SYS_rmdir || nr == SYS_mkdir ||
                nr == SYS_mknod || nr == SYS_lchown || nr == SYS_readlink ||
                nr == SYS_lstat)
                follow_last = 0;
            // 末尾 / 要求跟随（规范化会去掉 /，所以看 guest 传进来的原始指针）
            if (nr == SYS_lstat && ldr_trailing_slash((const char *)r[0])) follow_last = 1;
            if (nr == SYS_open && ((long)a1 & LDR_O_NOFOLLOW)) follow_last = 0;   // 同 openat
            int rr = guest_resolve_follow(lp, rbuf, follow_last);
            if (rr == 0) lp = rbuf;
            else if (rr == -2) { r[0] = (unsigned long long)(long)-ELOOP; return; }
        }
        // ★ /proc/self/exe 必须在 dev_passthrough **之前**处理。
        //
        //   为什么：/proc 整棵前缀是透传给宿主内核的（dev_passthrough 命中），
        //   而宿主内核按**宿主进程**解析 /proc/self/exe，返回的必然是加载器
        //   自己的路径（实测 /data/local/tmp/ax）。任何靠它推 $ORIGIN 的程序
        //   都会算错自己的安装位置。
        //
        //   实测后果（Alpine 的 openjdk8/11/17/21 全部起不来）：
        //     readlink("/proc/self/exe") -> /data/local/tmp/ax
        //     -> JRE 根算成 /data/local/tmp
        //     -> Error: could not find libjava.so
        //     -> Could not find Java SE Runtime Environment
        //   而 java 二进制本身是好的（清单正常、ldd 全解析），报错完全指向
        //   「JRE 装坏了」这个错误方向。
        //
        //   readlinkat 分支早就处理了这两种情况，但**老式 readlink 没有**
        //   —— x86_64 保留了这个无 dirfd 的老接口，而 musl 的 readlink() 走的
        //   正是它（strace 实证：si_syscall=__NR_readlink）。
        if (nr == SYS_readlink && is_proc_self_exe(lp)) {
            int n = 0;
            while (g_guest_path[n] && n < (int)a2 - 1) n++;
            for (int i = 0; i < n; i++) ((char *)a1)[i] = g_guest_path[i];
            r[0] = (unsigned long long)n;
            return;
        }
        if (nr == SYS_readlink && is_proc_self_fd(lp)) {
            long rvf = raw6(SYS_readlinkat, -100, (long)lp,
                            (long)a1, (long)a2, 0, 0);
            if (rvf > 0) {
                int n2 = host_to_guest((char *)a1, (int)rvf);
                if (n2 >= 0) rvf = n2;
            }
            r[0] = (unsigned long long)rvf;
            return;
        }
        if (dev_passthrough(lp)) {
            // ★★透传必须**在这里就地转发然后 return**，不能 `break`。
            //
            //   实测症状：容器内 `ls /` 里 /dev、/proc、/sys 三行报
            //       ls: /dev: Bad address
            //   而 strace 显示内核确实返回了结果：
            //       lstat("/dev", {st_mode=000, st_size=1, ...}) = 6
            //   （返回值 6 是 lstat 自己的 syscall 号，st_mode 全是垃圾 —— 说明
            //   guest 拿到的根本不是内核写回的结构体。）
            //
            //   原因：`break` 只是跳出这层 switch，最后落到函数末尾的 default，
            //   而 default 用的是 **a0 = (long)(int)(unsigned int)r[0]** ——
            //   一个被截断成 32 位的指针。r[0] 是 64 位栈/堆地址，截断后变成
            //   野指针，内核自然 EFAULT。任何被 break 漏到 default 的路径 syscall
            //   都会这样（只是恰好只有透传路径才走 break）。
            //
            //   注意要用**原始 r[0]**（64 位），不是 a0。
            //
            // ★★但「原样重发老式号」在 App 进程里**必然被二次拦截**
            //   （2026-11-24 实测，模拟器 x86_64 / Android 14 / App uid）：
            //
            //   Android 的 zygote 给每个 App 进程额外装了一层 seccomp，它只按
            //   syscall **号**判、不看调用者 IP。我们自己的过滤器按 IP 白名单放
            //   行 loader 段（0x2xxxxxxx）的重发，于是第一次 trap 进来的 e.g.
            //   lstat(6) 在 handler 里 raw6 重发 6 —— 指令地址在 loader 段被我们
            //   放行，但 Android 那层照样按号拦 → SIGSYS 再投递 → 重入守卫（见
            //   sigsys_impl 开头）判定 RIP 在 loader 段，直接给 guest 返回 -EPERM。
            //
            //   实测矩阵（python os.* / 直接 syscall 两条路径都验证过）：
            //     os.stat ("/proc")  OK    ← fstatat(262) 是 *at 号，Android 放行
            //     os.lstat("/proc") EPERM  ← lstat(6) 被二次拦 → 守卫给 EPERM
            //     os.stat ("/etc")  OK
            //     os.lstat("/etc")  OK    ← 非 passthrough，翻 rootfs 走 newfstatat
            //   同一现象也命中 /dev、/sys；连 `ln -s`、`rm /tmp/x` 都 EPERM。
            //
            //   后果不是「少个工具」，而是**绝对符号链接全部失效**：
            //   容器里 369 个相对链接（→ ../../bin/busybox）能跟随，只有 1 个
            //   绝对链接 /usr/bin/dotnet → /usr/lib/dotnet/dotnet 跟不动，
            //   于是 `dotnet` 报 "not found" 而 /usr/lib/dotnet/dotnet --version
            //   正常返回 8.0.134 —— 极易被误判成「包没装好」。
            //   mono 的 /usr/bin/mono → mono-sgen 是相对的，所以它没暴露。
            //
            //   正解：透传路径**必须翻译成 *at 号**再发，不能原样重发老式号。
            //   翻译表与下面 switch 里对 rootfs 路径用的完全同一套（语义等价
            //   且已被大量实测覆盖），只是 dirfd 用 AT_FDCWD、路径不翻译。
            {
                // ★透传路径也**必须翻译成 *at 号**：原样重发老式号会被
                //   Android 的 zygote seccomp 二次拦截 → 重入守卫给 EPERM。
                //   完整实测与机制见 legacy_path_to_at 的注释。
                if (legacy_path_to_at(nr, -100, lp, a1, a2, &r[0], a3)) return;
                // 没有 *at 等价物的（如 truncate）保留原样重发；
                // 这类号若是 App 进程不拦的，保留原样语义最安全。
                r[0] = (unsigned long long)raw6(nr, (long)lp, a1, a2, a3, a4, a5);
                return;
            }
        }
        char lbuf[PATH_MAX];
        long lfd = -100;
        if (!bind_map(lp, lbuf)) { make_rel(lbuf, lp); lfd = g_rootfs_fd; }
        switch (nr) {
        case SYS_open:
            r[0] = (unsigned long long)raw6(SYS_openat, lfd, (long)lbuf,
                                            (long)a1, (long)a2, 0, 0);
            return;
        case SYS_stat:
            r[0] = (unsigned long long)raw6(SYS_newfstatat, lfd, (long)lbuf,
                                            (long)a1, 0, 0, 0);
            return;
        case SYS_lstat:
            r[0] = (unsigned long long)raw6(SYS_newfstatat, lfd, (long)lbuf,
                                            (long)a1, 0x100 /*AT_SYMLINK_NOFOLLOW*/, 0, 0);
            return;
        case SYS_access:
            r[0] = (unsigned long long)raw6(SYS_faccessat, lfd, (long)lbuf,
                                            (long)a1, 0, 0, 0);
            return;
        case SYS_unlink:
            r[0] = (unsigned long long)raw6(SYS_unlinkat, lfd, (long)lbuf, 0, 0, 0, 0);
            return;
        case SYS_rmdir:
            r[0] = (unsigned long long)raw6(SYS_unlinkat, lfd, (long)lbuf,
                                            0x200 /*AT_REMOVEDIR*/, 0, 0, 0);
            return;
        case SYS_mkdir:
            r[0] = (unsigned long long)raw6(SYS_mkdirat, lfd, (long)lbuf,
                                            (long)a1, 0, 0, 0);
            return;
        case SYS_chmod:
            r[0] = (unsigned long long)raw6(SYS_fchmodat, lfd, (long)lbuf,
                                            (long)a1, 0, 0, 0);
            return;
        case SYS_chown:
            r[0] = (unsigned long long)raw6(SYS_fchownat, lfd, (long)lbuf,
                                            (long)a1, (long)a2, 0, 0);
            return;
        case SYS_utime:
            r[0] = (unsigned long long)raw6(SYS_utimensat, lfd, (long)lbuf,
                                            (long)a1, 0, 0, 0);
            return;
        case SYS_lchown:
            // lchown(path, uid, gid)：改**链接本身**的属主，必须带
            // AT_SYMLINK_NOFOLLOW，否则会跟着目标走（dpkg 要的正是链接本身）。
            r[0] = (unsigned long long)raw6(SYS_fchownat, lfd, (long)lbuf,
                                            (long)a1, (long)a2,
                                            0x100 /*AT_SYMLINK_NOFOLLOW*/, 0);
            return;
        case SYS_utimes:
            // utimes(path, timeval[2]) → utimensat(dirfd, path, timespec[2], flags)。
            // 两个结构在 64 位下都是「两个 long」，但第二个字段含义不同
            // （timeval.tv_usec 微秒 vs timespec.tv_nsec 纳秒）。
            // 这里**不做换算**：换算要写 guest 内存，而 handler 内碰 guest 内存
            // 是危险操作（guest 的 musl 已接管 TLS，读错就 SEGV 在 handler 里）。
            // 直接透传的后果只是「亚秒部分按纳秒解释」，时间戳偏差 < 1ms 且纯属
            // 元数据，dpkg 只用它保留 mtime，没有任何正确性影响。
            r[0] = (unsigned long long)raw6(SYS_utimensat, lfd, (long)lbuf,
                                            (long)a1, 0, 0, 0);
            return;
        case SYS_mknod:
            r[0] = (unsigned long long)raw6(SYS_mknodat, lfd, (long)lbuf,
                                            (long)a1, (long)a2, 0, 0);
            return;
        case SYS_readlink:
            // /proc/self/exe 与 /proc/<pid>/exe 已在进入本 switch **之前**
            // 就拦掉了（dev_passthrough 会把整个 /proc 透传走，所以那段必须
            // 放在透传判断之前 —— 这里只剩普通路径的情况）。
            r[0] = (unsigned long long)raw6(SYS_readlinkat, lfd, (long)lbuf,
                                            (long)a1, (long)a2, 0, 0);
            return;
        case SYS_truncate: {
            // truncate 没有 *at 变体：先按翻译后的路径 open 再 ftruncate
            long tf = raw6(SYS_openat, lfd, (long)lbuf, 1 /*O_WRONLY*/, 0, 0, 0);
            if (tf < 0) { r[0] = (unsigned long long)tf; return; }
            long tr = raw6(SYS_ftruncate, tf, (long)a1, 0, 0, 0, 0);
            raw6(SYS_close, tf, 0, 0, 0, 0, 0);
            r[0] = (unsigned long long)tr;
            return;
        }
        }
        break;
    }
    case SYS_rename: case SYS_link: {
        const char *op = (const char *)r[0];
        const char *np = (const char *)r[1];
        char g_ren_op[PATH_MAX], g_ren_np[PATH_MAX];
        if (op) { int g = guest_abs_path(-100, op, g_ren_op); if (g != 0) { r[0] = (unsigned long long)(long)-EACCES; return; } op = g_ren_op; }
        if (np) { int g = guest_abs_path(-100, np, g_ren_np); if (g != 0) { r[0] = (unsigned long long)(long)-EACCES; return; } np = g_ren_np; }
        if (!op || op[0] != '/' || !np || np[0] != '/') {
            // 同上面那条：必须就地转发，`break` 会落到 default 用截断的 a0。
            //
            // ★且必须翻成 *at 号：老式 rename(82)/link(86) 在 App 进程里会被
            //   Android 的 zygote seccomp 二次拦（只按号判），重入守卫给 EPERM。
            //   实测 `ln -s` / `rm /tmp/x` 全 EPERM 就是这个原因。
            if (nr == SYS_rename) {
                r[0] = (unsigned long long)raw6(SYS_renameat, -100, (long)op,
                                                -100, (long)np, 0, 0);
            } else {
                r[0] = (unsigned long long)raw6(SYS_linkat, -100, (long)op,
                                                -100, (long)np, 0, 0);
            }
            return;
        }
        char ob[PATH_MAX], nb[PATH_MAX];
        long ofd = -100, nfd = -100;
        // ★伪文件系统透传（v1.7.17，真机 2026-11-20）。详见 SYS_linkat 处的完整说明。
        //   漏掉时 /proc 下的路径会被翻成 rootfs 相对路径 -> ENOENT。
        //
        // ⚠️ 必须用开关变量决定「传给内核的到底是原指针还是翻译后的缓冲」，不能
        //   写成「if (dev_passthrough(p)) { 什么都不做 }」然后照样传缓冲 —— 那样
        //   透传命中的一侧缓冲从未被写过，是未初始化的栈内存，却被当成路径交给
        //   内核（实测 /proc/self/fd/1 变成空串 / 随机内容，透传等于没做）。
        //   gcc -O2 -Wall -Wextra 对此不报 warning（未初始化指针只被传递、未被
        //   解引用，不在「可能未初始化」的检出范围），光看编译输出发现不了。
        //   同样的开关写法见 SYS_linkat（:3170 附近）。
        int o_pass = dev_passthrough(op);
        int n_pass = dev_passthrough(np);
        if (!o_pass && !bind_map(op, ob)) { make_rel(ob, op); ofd = g_rootfs_fd; }
        if (!n_pass && !bind_map(np, nb)) { make_rel(nb, np); nfd = g_rootfs_fd; }
        const char *use_op = o_pass ? op : ob;
        const char *use_np = n_pass ? np : nb;
        if (nr == SYS_rename) {
            r[0] = (unsigned long long)raw6(SYS_renameat, ofd, (long)use_op,
                                            nfd, (long)use_np, 0, 0);
        } else {
            long lr = raw6(SYS_linkat, ofd, (long)use_op, nfd, (long)use_np, 0, 0);
            // app 域被 SELinux 禁掉 link → 复制兜底（见 ldr_copy_link 注释）
            //   同样必须用 use_op/use_np：透传命中的一侧 ob/nb 是未初始化栈缓冲，
            //   传给 ldr_copy_link 会拿垃圾路径去 openat（这条漏了就是同一个坑的
            //   第三处，走上兜底路径时才会触发，更难复现）。
            if (lr < 0 && ldr_link_denied(lr)) lr = ldr_copy_link(ofd, use_op, nfd, use_np);
            r[0] = (unsigned long long)lr;
        }
        return;
    }
    // symlink(target, linkpath) —— **必须单独一支**，不能和 rename/link 合并。
    //
    // 为什么：rename/link 的**两个**参数都是真实路径，要求都以 '/' 开头是合理的；
    // 而 symlink 的第一个参数是**链接内容**（写进 inode 的字符串），既可能是相对
    // 路径也可能是绝对路径，**一律不翻译**。合并写时那条守卫变成
    //     if (!op || op[0] != '/' || !np || np[0] != '/')  -> 原样转发
    // 于是 dpkg 传 `symlink("../libsqlite3-0/changelog.Debian.gz",
    // "/usr/share/doc/sqlite3/changelog.Debian.gz.dpkg-new")` 时，因为 target 是相对
    // 路径就整条原样转发，**绝对路径的 linkpath 落到宿主根**上：
    //     宿主没有 /usr/share/doc/sqlite3/ -> ENOENT
    //     dpkg 报 error creating symbolic link './usr/share/doc/sqlite3/…'
    // 后果：Ubuntu 下**任何含符号链接的 deb 都装不上**（dpkg -i 直接失败）。
    // 实测（模拟器，strace 取证）：2026-11-07 修，见 _test_dsh_alpine_symlink_rel.py。
    case SYS_symlink: {
        const char *tp = (const char *)r[0];
        const char *np = (const char *)r[1];
        char nb[PATH_MAX], tb[PATH_MAX];
        char g_sym_np[PATH_MAX];
        if (np) {
            int g = guest_abs_path(-100, np, g_sym_np);
            if (g == 2 || g < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            if (g == 0) np = g_sym_np;
        }
        // 绝对目标相对化（见 ldr_rel_target），否则落在宿主根上 ENOENT。
        if (ldr_rel_target(np, tp, tb)) tp = tb;
        // linkpath 必须是绝对的才需要翻译；相对 linkpath 由内核按 cwd 解析。
        if (!np || np[0] != '/') {
            // 同上：relative linkpath 也必须走 symlinkat，老式 symlink(88)
            // 会被 Android 的 seccomp 二次拦 → 重入守卫 EPERM。
            r[0] = (unsigned long long)raw6(SYS_symlinkat, (long)tp, -100, (long)np, 0, 0, 0);
            return;
        }
        long nfd = -100;
        if (!bind_map(np, nb)) { make_rel(nb, np); nfd = g_rootfs_fd; }
        // target 已是 guest 相对形式，不再翻译、不 bind
        r[0] = (unsigned long long)raw6(SYS_symlinkat, (long)tp, nfd, (long)nb, 0, 0, 0);
        return;
    }
    default: break;
    }
#endif

    // ---- fchdir（隔离）：拒绝指向 /proc /dev /sys 或 rootfs 外的 fd ----
    if (nr == SYS_fchdir) {
        int fd = (int)(unsigned int)a0;
        char lk[64]; int n = 0;
        const char *pre = "/proc/self/fd/";
        while (*pre) lk[n++] = *pre++;
        ldr_num_str(fd, lk, &n);
        lk[n] = 0;
        char tgt[PATH_MAX];
        long tr = raw6(SYS_readlinkat, -100, (long)lk, (long)tgt, PATH_MAX - 1, 0, 0);
        if (tr > 0) {
            tgt[tr] = 0;
            if (path_is_under(tgt, "/proc") || path_is_under(tgt, "/dev") || path_is_under(tgt, "/sys")) {
                r[0] = (unsigned long long)(long)-EACCES;
                return;
            }
            if (host_to_guest(tgt, (int)tr) < 0) {
                r[0] = (unsigned long long)(long)-EACCES;
                return;
            }
            {
                int i = 0;
                while (tgt[i] && i < PATH_MAX - 1) { g_guest_cwd[i] = tgt[i]; i++; }
                g_guest_cwd[i] = 0; g_guest_cwd_ok = 1;
            }
        }
        r[0] = (unsigned long long)raw6(SYS_fchdir, (long)fd, 0, 0, 0, 0, 0);
        return;
    }

    // ---- 老式（无 dirfd）路径 syscall：path 在 a0 ----
    switch (nr) {
    case SYS_chdir: {
        // chdir 只有 1 个参数（path）。先 openat(O_PATH|O_DIRECTORY) 拿 fd 再 fchdir。
        // ★先 guest 规范化 + /proc 宿主 pid 隔离（实测 cd /proc 后 ../etc/hosts 读到宿主文件）。
        const char *p0 = (const char *)r[0];
        char g_chdir_buf[PATH_MAX];
        if (p0) {
            int cg = guest_abs_path(-100, p0, g_chdir_buf);
            if (cg == 2 || cg < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            if (cg == 0) p0 = g_chdir_buf;
        }
        if (p0 && p0[0] == '/') {
            // ★bind 优先级必须与 openat 一致：否则 `cd /tmp` 会进 rootfs 的 /tmp，
            //   而 `cat /tmp/x` 却去 bind 目标找 —— 同一路径两种视图，程序必错。
            //   （实测症状：-m /tmp:host 之后 `cd /tmp && sh ./cc.sh` 报
            //    `can't open './cc.sh': No such file or directory`，
            //    因为 cwd 落在 rootfs 的 /tmp，而 ls /tmp 走 bind 看到的是宿主目录。）
            char bb[PATH_MAX];
            if (bind_map(p0, bb)) {
                long rvb = raw6(SYS_chdir, (long)bb, 0, 0, 0, 0, 0);
                if (rvb == 0) {
                    int i = 0;
                    while (p0[i] && i < PATH_MAX - 1) { g_guest_cwd[i] = p0[i]; i++; }
                    g_guest_cwd[i] = 0; g_guest_cwd_ok = 1;
                }
                r[0] = (unsigned long long)rvb;
                return;
            }
            char b2[PATH_MAX]; make_rel(b2, p0);
            long dfd = raw6(SYS_openat, g_rootfs_fd, (long)b2,
                            0x200000 /*O_PATH*/ | 0x10000 /*O_DIRECTORY*/, 0, 0, 0);
            if (dfd < 0 && dfd > -4096) { r[0] = (unsigned long long)dfd; return; }
            long rv = raw6(SYS_fchdir, dfd, 0, 0, 0, 0, 0);
            raw6(SYS_close, dfd, 0, 0, 0, 0, 0);
            if (rv == 0) {
                int i = 0;
                while (p0[i] && i < PATH_MAX - 1) { g_guest_cwd[i] = p0[i]; i++; }
                g_guest_cwd[i] = 0; g_guest_cwd_ok = 1;
            }
            r[0] = (unsigned long long)rv;
            return;
        }
        r[0] = (unsigned long long)raw6(SYS_chdir, (long)p0, 0, 0, 0, 0, 0);
        return;
    }
    case SYS_getcwd: {
        // getcwd(buf, size)：内核返回的是宿主真实路径（/data/local/tmp/alpine_rw/tmp/cm），
        // guest 必须看到 /tmp/cm。做法：先真实取回，再把 rootfs 前缀裁掉。
        char *buf = (char *)r[0];
        long size = (long)a1;
        long rv = raw6(SYS_getcwd, (long)buf, size, 0, 0, 0, 0);
        // ★bind 反向映射必须**先于** rootfs 前缀裁剪。
        //
        // 踩过的坑：只做了 rootfs 前缀裁剪，于是 cwd 在 bind 目录里时（比如
        // 引擎的 workspaces，宿主 /storage/emulated/0/Documents/dsh data/workspaces）
        // 前缀对不上，原样返回宿主路径 —— 终端提示符直接显示
        //   localhost:/storage/emulated/0/Documents/dsh data/workspaces$
        // 用户看不到 /ws，且任何用 getcwd 拼相对路径的程序都会拼错。
        if (rv > 0 && g_bind_n > 0) {
            for (int bi = 0; bi < g_bind_n; bi++) {
                int hl = g_bind_hlen[bi];
                if (hl <= 0 || buf[0] != g_bind_h[bi][0]) continue;
                int match = 1;
                for (int k = 0; k < hl; k++) {
                    if (buf[k] != g_bind_h[bi][k]) { match = 0; break; }
                }
                // 前缀必须落在路径边界上：/ws 匹配 /ws 与 /ws/x，不匹配 /wsx
                if (!match) continue;
                if (buf[hl] != 0 && buf[hl] != (char)47) continue;
                const char *rest = buf + hl;
                const char *gl = g_bind_g[bi];
                int n2 = 0;
                while (gl[n2] && n2 < PATH_MAX - 1) { buf[n2] = gl[n2]; n2++; }
                int k2 = 0;
                while (rest[k2] && n2 < PATH_MAX - 1) buf[n2++] = rest[k2++];
                buf[n2] = 0;
                rv = n2 + 1;   // 内核约定：返回长度含结尾 NUL（见下方 rootfs 分支注释）
                break;
            }
            // 已映射成功就不再走 rootfs 裁剪
            if (buf[0] == (char)47 && g_bind_g[0][0] != 0) {
                int already = 0;
                for (int bi = 0; bi < g_bind_n; bi++) {
                    int gl2 = g_bind_glen[bi];
                    int same = 1;
                    for (int k = 0; k < gl2; k++) {
                        if (buf[k] != g_bind_g[bi][k]) { same = 0; break; }
                    }
                    if (same && (buf[gl2] == 0 || buf[gl2] == (char)47)) { already = 1; break; }
                }
                if (already) { r[0] = (unsigned long long)rv; return; }
            }
        }
        if (rv > 0) {
            if (g_rootfs_host_len > 0 &&
                buf[0] == g_rootfs_host[0]) {
                int match = 1;
                for (int k = 0; k < g_rootfs_host_len; k++) {
                    if (buf[k] != g_rootfs_host[k]) { match = 0; break; }
                }
                // ★前缀必须落在路径边界上：rootfs=/x/alpine 不能把 /x/alpine2 裁成 "2"
                if (match && buf[g_rootfs_host_len] != 0 && buf[g_rootfs_host_len] != (char)47) match = 0;
                if (match) {
                    // ★返回值是**含结尾 NUL 的长度**（内核 getcwd 约定，2026-12-16 补）。
                    //   旧实现返回 strlen：musl 只判 >0 不受影响，但 glibc 的
                    //   getcwd(NULL, 0) 会 realloc(path, 返回值) —— 少 1 字节就把 NUL
                    //   截在分配区外，Ubuntu 容器里得到不带结尾的字符串（越界读）。
                    char *rest = buf + g_rootfs_host_len;
                    if (*rest == 0) { buf[0] = (char)47; buf[1] = 0; rv = 2; }
                    else {
                        int n2 = 0;
                        while (rest[n2]) { buf[n2] = rest[n2]; n2++; }
                        buf[n2] = 0;
                        rv = n2 + 1;
                    }
                }
            }
        }
        r[0] = (unsigned long long)rv;
        return;
    }
    // ★statfs(path, buf) / fstatfs(fd, buf)：没有 *at 变体，只能拼宿主机绝对路径。
    //   statvfs() 内部走 statfs，apt / df / du 都依赖它。
    // ---- DNS 端口改写：musl 把 53 写死，我们把它转给代理的非特权端口 ----
    //
    // musl 的 getaddrinfo 把 DNS 端口硬编码成 53（src/network/res_msend.c 的
    // __dns_ports 只解析 nameserver 的 IP，冒号后缀整个忽略 —— 实测写
    // `nameserver 127.0.0.1:15353` 后包仍发往 53）。而 53 是特权端口
    // （ip_unprivileged_port_start=1024），App uid 绑不上（实测 EACCES）。
    //
    // 唯一真正免 root 的出路：在发送 syscall 上改写目标端口。musl 对此毫无察觉。
    //
    // ★sendto 与 sendmsg 两个都要处理：
    //   musl 的解析器走 sendto；但程序自己写的 resolver（node 的 cares、
    //   curl 的 c-ares）可能走 sendmsg。第一版只拦了 connect（实测无效果，
    //   因为 musl 从不 connect），第二版只拦 sendto（仍不生效），所以两个都拦。
    //
    //   sendto(fd, buf, len, flags, addr, addrlen)  → addr 在 a4
    //   sendmsg(fd, msg, flags)                     → msghdr 的 name 在偏移 0，
    //                                                 namelen 在偏移 8
    //
    // 端口来自环境变量 DSH_DNS_PORT；没有它就完全不动，语义与之前一致。
    // 只改回环（外部 DNS 本就被 Android 拦，改了没用还会掩盖问题）。
    // ★connect 也要改写（v1.6.14）：musl 的 resolver 不用 connect（所以早期只在
    // sendto 上改就够了），但 **curl / libcurl 用的是 connect + send** ——
    // 包发往 127.0.0.1:53，那里没人监听，表现为 curl 完全无法解析域名，
    // 而 wget / apk / node 都正常（它们走 musl resolver）。
    //
    // 这里把目标端口改成代理端口。连上之后 socket 的对端就是代理，
    // 后续 send 不需要再改写，回程 recv 也不需要（对端端口本就是代理端口，
    // 但 curl 不校验来源端口，与 musl 的 __res_msend_rc 不同）。
    // ---- bind(fd, addr, addrlen) ----
    //
    // 两件事都要做，顺序不能反：
    //   1) AF_UNIX：sockaddr_un.sun_path 是 guest 路径，必须像其它路径 syscall
    //      一样翻译成宿主路径（bind 命中新文件，所以不能只查 bind_map，还要
    //      退到 rootfs 前缀）。
    //   2) AF_INET/AF_INET6 的 53 端口：一条都不用改（bind 到 53 的是「谁在
    //      监听」，不是外发查询）。DNS 代理本身跑在 App 进程里，不经过这里。
    //
    // ★这条长期缺失导致的最误导症状（实测）：
    //     libwayland: bind() failed with error: No such file or directory
    //     fatal: failed to add socket: No such file or directory
    //   weston/Xvfb 之类的 compositor 全部起不来，而日志把方向引向「socket
    //   路径不存在」或「权限」，实际是内核拿 guest 路径去宿主根下找目录。
    //   之前 e2e 里把 X11 起不来归因成「SELinux 禁 link()」——那是另一个独立
    //   限制（确实存在，avc 可查），但不是这条的主因。
    case SYS_bind: {
        const unsigned char *q = (const unsigned char *)a1;
        long salen = (long)a2;
        if (q && salen >= 3) {
            unsigned int fam = (unsigned int)q[0] | ((unsigned int)q[1] << 8);
            if (fam == 1 /*AF_UNIX*/) {
                // sockaddr_un: { sa_family_t sun_family; char sun_path[108]; }
                // aarch64/x86_64 上 family 都是 2 字节，sun_path 从 offset 2 开始。
                char pb[PATH_MAX];
                int bad = 0;
                for (int i = 0; i < (int)sizeof(pb) - 1; i++) {
                    char c = (char)q[2 + i];
                    pb[i] = c;
                    if (c == 0) break;
                    if (2 + i >= salen - 1) { pb[i + 1] = 0; break; }
                }
                pb[sizeof(pb) - 1] = 0;
                // ★绝对路径过 guest 规范化 + /proc 门卫
                char gb[PATH_MAX];
                if (pb[0] == (char)47) {
                    int bg = guest_abs_path(-100, pb, gb);
                    if (bg == 2 || bg < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
                    if (bg == 0) { int i = 0; while (gb[i] && i < (int)sizeof(pb) - 1) { pb[i] = gb[i]; i++; } pb[i] = 0; }
                }
                if (pb[0] == (char)47) {
                    // ★必须自己拼完整的 sockaddr_un，不能只把「路径字符串」当
                    //   sockaddr 传下去。
                    //
                    //   踩过的坑：直接把 hb（纯路径，没有 family 头）传给内核，
                    //   内核把前两个字节当 sun_family 读，得到 't'|'m'<<8 这种
                    //   垃圾值 → 三个路径全部 EINVAL（实测 Invalid argument）。
                    //
                    //   正确形状：sun_family(2 字节) 紧跟 sun_path，
                    //   addrlen = 2 + strlen(path) + 1。
                    struct sockaddr_un_s {
                        unsigned short sun_family;
                        char sun_path[108];
                    } sa2;
                    char hb[PATH_MAX];
                    const char *use;
                    if (bind_map(pb, hb)) use = hb;
                    else { make_host(hb, pb); use = hb; }
                    int plen = ldr_strlen(use);
                    if (plen > 107) plen = 107;      // sun_path 上限 108（含结尾 0）
                    sa2.sun_family = 1;              // AF_UNIX
                    for (int i = 0; i < plen; i++) sa2.sun_path[i] = use[i];
                    sa2.sun_path[plen] = 0;
                    long alen = (long)(2 + plen + 1);
                    r[0] = (unsigned long long)raw6(SYS_bind, a0, (long)&sa2, alen, 0, 0, 0);
                    return;
                }
                (void)bad;
            }
        }
        r[0] = (unsigned long long)raw6(nr, a0, a1, a2, a3, a4, a5);
        return;
    }

    case SYS_connect: {
        // ★AF_UNIX 必须先处理：sockaddr_un.sun_path 也是 guest 路径。
        //
        //   不做的后果（实测）：bind 侧把 socket 建在 `$rootfs/tmp/wl/test`，
        //   而 connect 侧传的是未翻译的 `/tmp/wl/test`，内核按宿主根找
        //   `/tmp/wl/test` —— 不存在。客户端报
        //       failed to create display          (grim / wayland 客户端)
        //       libwayland: failed to connect to socket
        //   而服务端日志一切正常（socket 文件确实建出来了），最难查的一类。
        //
        //   ★bind 修好但 connect 漏掉，症状会从「服务端起不来」变成
        //   「服务端起来了但客户端连不上」——两轮都踩过。
        {
            const unsigned char *cq = (const unsigned char *)a1;
            long clen = (long)a2;
            if (cq && clen >= 3) {
                unsigned int cfam = (unsigned int)cq[0] | ((unsigned int)cq[1] << 8);
                if (cfam == 1 /*AF_UNIX*/) {
                    struct sockaddr_un_s {
                        unsigned short sun_family;
                        char sun_path[108];
                    } sa2;
                    char pb[PATH_MAX];
                    int i;
                    for (i = 0; i < (int)sizeof(pb) - 1; i++) {
                        char c = (char)cq[2 + i];
                        pb[i] = c;
                        if (c == 0) break;
                        if (2 + i >= clen - 1) { pb[i + 1] = 0; break; }
                    }
                    pb[sizeof(pb) - 1] = 0;
                    // ★绝对路径过 guest 规范化 + /proc 门卫
                    char gc[PATH_MAX];
                    if (pb[0] == (char)47) {
                        int cg = guest_abs_path(-100, pb, gc);
                        if (cg == 2 || cg < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
                        if (cg == 0) { int ci = 0; while (gc[ci] && ci < (int)sizeof(pb) - 1) { pb[ci] = gc[ci]; ci++; } pb[ci] = 0; }
                    }
                    if (pb[0] == (char)47) {
                        char hb[PATH_MAX];
                        const char *use;
                        if (bind_map(pb, hb)) use = hb;
                        else { make_host(hb, pb); use = hb; }
                        int plen = ldr_strlen(use);
                        if (plen > 107) plen = 107;
                        sa2.sun_family = 1;
                        for (int k = 0; k < plen; k++) sa2.sun_path[k] = use[k];
                        sa2.sun_path[plen] = 0;
                        r[0] = (unsigned long long)raw6(SYS_connect, a0, (long)&sa2,
                                                        (long)(2 + plen + 1), 0, 0, 0);
                        return;
                    }
                }
            }
        }

        int port = dns_proxy_port();
        const unsigned char *q = (const unsigned char *)a1;
        long salen = (long)a2;
        if (port > 0 && q && salen >= 8) {
            unsigned int fam = (unsigned int)q[0] | ((unsigned int)q[1] << 8);
            int hit = 0, need = 0;
            unsigned char tmp[32];
            if (fam == 2 /*AF_INET*/ && salen >= 16) {
                unsigned int p_ = ((unsigned int)q[2] << 8) | (unsigned int)q[3];
                if (p_ == 53 && q[4] == 127 && q[5] == 0 && q[6] == 0 && q[7] == 1) {
                    hit = 1; need = 16;
                }
            } else if (fam == 10 /*AF_INET6*/ && salen >= 28) {
                unsigned int p_ = ((unsigned int)q[2] << 8) | (unsigned int)q[3];
                int is_lo = 1;
                for (int k = 0; k < 15; k++) if (q[8 + k] != 0) { is_lo = 0; break; }
                if (!(is_lo && q[23] == 1)) is_lo = 0;
                if (p_ == 53 && is_lo) { hit = 1; need = 28; }
            }
            if (hit) {
                for (int i = 0; i < need; i++) tmp[i] = q[i];
                tmp[2] = (unsigned char)((port >> 8) & 0xFF);
                tmp[3] = (unsigned char)(port & 0xFF);
                r[0] = raw6(SYS_connect, a0, (long)tmp, need, 0, 0, 0);
                return;
            }
        }
        r[0] = raw6(SYS_connect, a0, a1, a2, a3, a4, a5);
        return;
    }

    case SYS_sendto:
    case SYS_sendmsg: {
        const unsigned char *q = 0;
        long salen = 0;
        int is_msg = (nr == SYS_sendmsg);
        if (is_msg) {
            // struct msghdr { void *name; unsigned int namelen; ... } (aarch64)
            const unsigned char *mh = (const unsigned char *)a1;
            if (mh) {
                q = (const unsigned char *)(*(void *const *)mh);
                salen = (long)(*(const unsigned int *)(mh + 8));
            }
        } else {
            q = (const unsigned char *)a4;
            salen = (long)a5;
        }
        int port = dns_proxy_port();
        if (port > 0 && q && salen >= 8) {
            unsigned int fam = (unsigned int)q[0] | ((unsigned int)q[1] << 8);
            int hit = 0;
            unsigned char tmp[32];
            int need = 0;
            if (fam == 2 /*AF_INET*/ && salen >= 16) {
                unsigned int p_ = ((unsigned int)q[2] << 8) | (unsigned int)q[3];
                int loop = (q[4] == 127 && q[5] == 0 && q[6] == 0 && q[7] == 1);
                if (p_ == 53 && loop) { hit = 1; need = 16; }
            } else if (fam == 10 /*AF_INET6*/ && salen >= 28) {
                unsigned int p_ = ((unsigned int)q[2] << 8) | (unsigned int)q[3];
                int is_lo = 1;
                for (int k = 0; k < 15; k++) if (q[8 + k] != 0) { is_lo = 0; break; }
                if (!(is_lo && q[23] == 1)) is_lo = 0;
                if (p_ == 53 && is_lo) { hit = 1; need = 28; }
            }
            if (hit) {
                for (int i = 0; i < need; i++) tmp[i] = q[i];
                tmp[2] = (unsigned char)((port >> 8) & 0xFF);
                tmp[3] = (unsigned char)(port & 0xFF);
                if (is_msg) {
                    // 复制 msghdr，把 name 指向改写后的 tmp
                    unsigned char mh2[64];
                    for (int i = 0; i < 64; i++) mh2[i] = ((const unsigned char *)a1)[i];
                    *(unsigned char **)(mh2) = tmp;
                    r[0] = raw6(SYS_sendmsg, a0, (long)mh2, a2, 0, 0, 0);
                } else {
                    r[0] = raw6(SYS_sendto, a0, a1, a2, a3, (long)tmp, need);
                }
                return;
            }
        }
        break;
    }

    // ---- DNS 回程：把代理回的源端口 15353 改回 53 ----
    //
    // musl 的 __res_msend_rc 会校验应答来源必须等于它发的目标 (127.0.0.1:53)。
    // 我们出程把目标改成代理端口后，回程源端口也变成代理端口 → musl 判为
    // 「不是我要的服务器」直接丢弃，表现为 sendto 成功、代理也确实 replied，
    // 但 getaddrinfo 仍返回 EAI_AGAIN。所以两端都要改。
    case SYS_recvfrom:
    case SYS_recvmsg: {
        int port = dns_proxy_port();
        r[0] = (unsigned long long)raw6(nr, (long)a0, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
        if (port > 0 && (long)r[0] > 0) {
            if (nr == SYS_recvfrom) {
                // recvfrom(fd, buf, len, flags, src_addr, addrlen)
                unsigned char *sa = (unsigned char *)a4;
                if (sa) {
                    unsigned int fam = (unsigned int)sa[0] | ((unsigned int)sa[1] << 8);
                    unsigned int p_ = ((unsigned int)sa[2] << 8) | (unsigned int)sa[3];
                    if (fam == 2 && p_ == (unsigned int)port &&
                        sa[4] == 127 && sa[5] == 0 && sa[6] == 0 && sa[7] == 1) {
                        sa[2] = 0; sa[3] = 53;
                    } else if (fam == 10 && p_ == (unsigned int)port) {
                        int is_lo = 1;
                        for (int k = 0; k < 15; k++) if (sa[8 + k] != 0) { is_lo = 0; break; }
                        if (is_lo && sa[23] == 1) { sa[2] = 0; sa[3] = 53; }
                    }
                }
            } else {
                // recvmsg(fd, msghdr, flags)：msghdr.name / .namelen 由内核填好
                unsigned char *mh = (unsigned char *)a1;
                if (mh) {
                    unsigned char *sa = (unsigned char *)(*(void *const *)mh);
                    if (sa) {
                        unsigned int fam = (unsigned int)sa[0] | ((unsigned int)sa[1] << 8);
                        unsigned int p_ = ((unsigned int)sa[2] << 8) | (unsigned int)sa[3];
                        if (fam == 2 && p_ == (unsigned int)port &&
                            sa[4] == 127 && sa[5] == 0 && sa[6] == 0 && sa[7] == 1) {
                            sa[2] = 0; sa[3] = 53;
                        } else if (fam == 10 && p_ == (unsigned int)port) {
                            int is_lo = 1;
                            for (int k = 0; k < 15; k++) if (sa[8 + k] != 0) { is_lo = 0; break; }
                            if (is_lo && sa[23] == 1) { sa[2] = 0; sa[3] = 53; }
                        }
                    }
                }
            }
        }
        return;
    }

    case SYS_statfs: {
        const char *sp = (const char *)r[0];
        char g_st_sp[PATH_MAX];
        if (sp) {
            int sg = guest_abs_path(-100, sp, g_st_sp);
            if (sg == 2 || sg < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            if (sg == 0) sp = g_st_sp;
        }
        if (sp && sp[0] == (char)47) {
            if (is_host_passthrough(sp)) {
                r[0] = (unsigned long long)raw6(SYS_statfs, (long)sp, (long)a1, 0, 0, 0, 0);
                return;
            }
            char hb[PATH_MAX]; make_host(hb, sp);
            r[0] = (unsigned long long)raw6(SYS_statfs, (long)hb, (long)a1, 0, 0, 0, 0);
            return;
        }
        r[0] = (unsigned long long)raw6(nr, (long)sp, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
        return;
    }
    case SYS_fstatfs:
        // fd 已经在 rootfs 内（由我们翻译过的 open 得到），直接用即可
        r[0] = (unsigned long long)raw6(SYS_fstatfs, (long)r[0], (long)a1, 0, 0, 0, 0);
        return;

    // ---- inotify_add_watch(fd, pathname, mask) ----
    //
    // pathname 在 a1，而且**没有 *at 变体**（内核只给了这一个入口），
    // 所以只能像 statfs 那样用 make_host 拼出宿主绝对路径。
    //
    // ★不拦它的后果极难归因（实测一整天）。链路是：
    //   guest 传 `/dsh/profiles/web` → 内核按**宿主**根解析 → ENOENT →
    //   chokidar 收到 ENOENT 后沿父目录逐级回退找「最近存在的目录」→ 一路退到
    //   `/` → `EACCES: permission denied, watch '/'` → dsh-hmr 插件激活失败 →
    //   引擎 `startup failed: 2 required plugins did not activate`（webserver 与
    //   hmr 一起倒，profile 里 7 个服务全 missing）。
    //   日志里只有 `watch '/'`，看不到任何「路径没翻译」的线索；用 fs.watch 打桩
    //   才能看到真实入参是 guest 路径且全部 ENOENT。
    //
    // 翻译后 inotify 在**宿主路径**上注册，事件仍能正常回传（wd 与 fd 无关）。
    case SYS_inotify_add_watch: {
        const char *ip = (const char *)a1;
        char g_in_sp[PATH_MAX];
        if (ip) {
            int ig = guest_abs_path(-100, ip, g_in_sp);
            if (ig == 2 || ig < 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            if (ig == 0) ip = g_in_sp;
        }
        if (ip && ip[0] == (char)47 && !is_host_passthrough(ip)) {
            char ib[PATH_MAX];
            if (bind_map(ip, ib)) {
                r[0] = (unsigned long long)raw6(SYS_inotify_add_watch, a0, (long)ib, a2, 0, 0, 0);
                return;
            }
            make_host(ib, ip);
            r[0] = (unsigned long long)raw6(SYS_inotify_add_watch, a0, (long)ib, a2, 0, 0, 0);
            return;
        }
        r[0] = (unsigned long long)raw6(nr, a0, (long)ip, a2, 0, 0, 0);
        return;
    }

    case SYS_faccessat2: {
        long dirfd = (long)a0;
        const char *path = (const char *)a1;
        char translated[PATH_MAX];
        if (dirfd == -100 && path && path[0] == '/' && !is_host_passthrough(path)) {
            if (bind_map(path, translated)) {
                path = translated;
            } else {
                make_rel(translated, path);
                dirfd = g_rootfs_fd;
                path = translated;
            }
        }
        long result = raw6(SYS_faccessat2, dirfd, (long)path, (long)a2, (long)a3, 0, 0);
        // On Android the outer filter can reject faccessat2. With matching IDs,
        // AT_EACCESS and ordinary faccessat check the same Android permissions.
        if (result == -1 /* EPERM */ || result == -38 /* ENOSYS */) {
            long flags = (long)a3;
            if (!flags || (flags == 0x200 /* AT_EACCESS */ &&
                raw6(SYS_getuid, 0, 0, 0, 0, 0, 0) == raw6(SYS_geteuid, 0, 0, 0, 0, 0, 0) &&
                raw6(SYS_getgid, 0, 0, 0, 0, 0, 0) == raw6(SYS_getegid, 0, 0, 0, 0, 0, 0))) {
                result = raw6(SYS_faccessat, dirfd, (long)path, (long)a2, 0, 0, 0);
            }
        }
        r[0] = (unsigned long long)result;
        return;
    }
    case SYS_openat2: {
        const char *p2 = (const char *)a1;
        if (a0 == -100 && p2 && p2[0] == '/') {
            char b3[PATH_MAX]; make_rel(b3, p2);
            r[0] = (unsigned long long)raw6(SYS_openat2, g_rootfs_fd, (long)b3, (long)a2, (long)a3, (long)a4, (long)a5);
            return;
        }
        r[0] = (unsigned long long)raw6(SYS_openat2, a0, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
        return;
    }
    // ★关键防护：guest（nginx/postgres 等）会用 sigaction 把 SIGSYS 重置成
    //   SIG_DFL/SIG_IGN，一旦重置，第一个被 TRAP 的 syscall 就直接以默认动作
    //   终止进程（exit 159 Bad system call），我的 handler 再也不会被调用。
    //   同样严禁把 SIGSYS 加入阻塞掩码（TRAP 遇阻塞 SIGSYS 同样是 kill）。
    case SYS_rt_sigaction: {
        // ★TSTP/TTIN/TTOU 一律静默拒绝（见 ldr_ignore_job_signals）。
        //   guest 以为设置成功，实际处置一直是 SIG_IGN —— 否则 bash 作业收尾时
        //   的 tcsetpgrp 会被 SIGTTOU 停住，终端在第一条外部命令之后就废了。
        if (a0 == 20 || a0 == 21 || a0 == 22) { r[0] = 0; return; }
        long signo = (long)(int)(unsigned int)a0;
        if (signo == SIGSYS) {
            // ★ 一律静默拒绝：既不读 guest 内存（node 传的 act 布局不可预期，
            //   读错会 SEGV 在 handler 里），也不真的调用 rt_sigaction。
            //   guest 拿到 0 = 「设置成功」，但实际处置仍是我们自己装的 handler，
            //   seccomp TRAP 才能继续把控制权交回来。
            r[0] = 0;
            return;
        }
        // 非 SIGSYS 的 rt_sigaction：必须把 sa_mask 里的 SIGSYS 位抠掉。
        //
        // 为什么：seccomp 的 SIGSYS 要靠我们的 handler 接住再把控制权交回去。
        // 任何程序只要在**自己的** handler 里屏蔽了 SIGSYS（JVM 就是典型 ——
        // 它给 SIGSEGV/SIGBUS 装的 handler 带 `[ILL TRAP BUS FPE SEGV]` 掩码，
        // 部分路径会把 SIGSYS 也带上），那之后每一次被 TRAP 的 syscall 都会
        // 变成「信号投递不出去 → 内核按默认动作杀掉进程」：
        //     --- SIGSYS {si_syscall=__NR_rt_sigprocmask} ---
        //     +++ killed by SIGSYS +++
        // 表现是 `Bad system call`，且**完全看不出与我们有关**。
        //
        // 修法与 rt_sigprocmask 那条一致：静默剔除这一位，guest 拿到 0
        // 以为设置成功，实际永远屏蔽不住 SIGSYS。
        {
            // x86_64 kernel struct sigaction: handler(0) flags(8) restorer(16) mask(24)
            unsigned long *sa = (unsigned long *)(uintptr_t)a1;
            if (sa) {
                unsigned long m = sa[3];
                if (m & (1UL << (31 - 1))) {
                    unsigned long cp[4];
                    cp[0] = sa[0]; cp[1] = sa[1]; cp[2] = sa[2];
                    cp[3] = m & ~(1UL << (31 - 1));
                    r[0] = (unsigned long long)raw6(nr, a0, (long)cp, a2, a3, a4, a5);
                    return;
                }
            }
        }
        r[0] = (unsigned long long)raw6(nr, a0, a1, a2, a3, a4, a5);
        return;
    }
    case SYS_rt_sigprocmask: {
        // how: 0=BLOCK 1=UNBLOCK 2=SETMASK；set 是 sigset_t*（低 8 字节含 SIGSYS bit30）
        long how = (long)(int)(unsigned int)a0;
        unsigned long *setp = (unsigned long *)(uintptr_t)a1;
        if (setp && how != 1 /*非 UNBLOCK*/) {
            unsigned long v = *setp;
            if (v & (1UL << (31 - 1))) {
                // guest 想阻塞 SIGSYS -> 悄悄去掉这一位后继续
                unsigned long nv = v & ~(1UL << (31 - 1));
                r[0] = (unsigned long long)raw6(nr, a0, (long)&nv, a2, a3, a4, a5);
                return;
            }
        }
        r[0] = (unsigned long long)raw6(nr, a0, a1, a2, a3, a4, a5);
        return;
    }
    default: break;
    }

    // ---- 单路径 *at 类：path 在 a1，dirfd 在 a0 ----
    const char *path = (const char *)a1;
    char g_at_path[PATH_MAX];
    int g_at_res = -1;
    switch (nr) {
    case SYS_openat: case SYS_newfstatat: case SYS_faccessat: case SYS_readlinkat:
    case SYS_statx: case SYS_unlinkat: case SYS_mkdirat: case SYS_fchmodat:
    case SYS_fchownat: case SYS_utimensat: case SYS_mknodat: {
        // ★guest 语义规范化 + /proc 宿主 pid 隔离（同 dsh-android）。
        // ★dirfd 相对路径先试快速路径（条件与安全论证见 ldr_dirfd_fast）
        if (a0 >= 0 && path && path[0] && path[0] != (char)47) {
            long frv;
            if (ldr_dirfd_fast(nr, a0, path, a2, a3, a4, a5, &frv)) {
                r[0] = (unsigned long long)frv;
                return;
            }
        }
        if (path && !(nr == SYS_readlinkat && a0 == -100 &&
                      (is_proc_self_fd(path) || is_proc_self_exe(path))))
            g_at_res = guest_abs_path(a0, path, g_at_path);
        if (g_at_res == 2) { r[0] = (unsigned long long)(long)-EACCES; return; }
        if (g_at_res == 0) { path = g_at_path; a0 = -100; }
        else if (g_at_res < 0 && path &&
                 !(nr == SYS_readlinkat && a0 == -100 &&
                   (is_proc_self_fd(path) || is_proc_self_exe(path)))) {
            r[0] = (unsigned long long)(long)-EACCES;
            return;
        }
        // /dev/urandom 等在 rootfs 里不存在（非 root 无法 mknod），透传到宿主真实节点。
        // ★必须排在 dev_passthrough 之前：/proc 整棵前缀是透传给宿主的，
        //   而 /proc/self/exe 透传后会读到 loader 自己的路径（实测），
        //   所以这一条要在透传判断之前拦下来。
        // ★/proc/self/fd/N 的 readlink：内核返回的是**宿主机真实路径**。
        //
        //   musl 的 realpath() 就是靠这条实现的（open(O_PATH) + readlink），
        //   所以不裁的话 realpath 对任何 bind 挂载点下的路径都失败（见
        //   host_to_guest 的注释，实测 realpath("/dsh") 直接 ENOENT）。
        //
        //   ★必须在 is_proc_self_exe 之前处理吗？不需要 —— 两者路径不同
        //   （后者是 "/proc/self/exe"），互不干扰；但**必须**在 dev_passthrough
        //   之前，否则就被整棵透传走了。
        if (nr == SYS_readlinkat && a0 == -100 && is_proc_self_fd(path)) {
            long rvf = raw6(nr, -100, (long)path, (long)a2, (long)a3, 0, 0);
            if (rvf > 0) {
                int n2 = host_to_guest((char *)a2, (int)rvf);
                if (n2 >= 0) rvf = n2;
            }
            r[0] = (unsigned long long)rvf;
            return;
        }
        if (nr == SYS_readlinkat && a0 == -100 && is_proc_self_exe(path)) {
            int n = 0;
            while (g_guest_path[n] && n < (int)a3 - 1) n++;
            for (int i = 0; i < n; i++) ((char *)a2)[i] = g_guest_path[i];
            r[0] = (unsigned long long)n;
            return;
        }
        if (a0 == -100 && path && path[0] == '/' && dev_passthrough(path)) {
            r[0] = (unsigned long long)raw6(nr, -100 /*AT_FDCWD*/, (long)path,
                                            (long)a2, (long)a3, (long)a4, (long)a5);
            return;
        }
        if (a0 == -100 && path && path[0] == '/') {
            char buf[PATH_MAX];
            // 末段 NOFOLLOW 试探（见下方 probe 注释）；oa2/oa3 存原始 flags 以便重做
            int probe = 0;
            unsigned long long oa2 = a2, oa3 = a3;
            // ★bind 映射优先于 rootfs 翻译（等价 proot -b）
            if (bind_map(path, buf)) {
                long rvb = raw6(nr, -100 /*AT_FDCWD*/, (long)buf,
                                (long)a2, (long)a3, (long)a4, (long)a5);
                r[0] = (unsigned long long)rvb;
                return;
            }
            // ★逐段在 rootfs 内解析符号链接（绝对目标按 guest 根、相对按链接目录、
            //   .. 夹到根），堵住绝对/相对链接逃出 rootfs（实测可读宿主 /proc token）。
            {
                int follow_last = 1;
                if (nr == SYS_readlinkat || nr == SYS_unlinkat || nr == SYS_mkdirat ||
                    nr == SYS_mknodat) follow_last = 0;
                if (nr == SYS_newfstatat) follow_last = !((long)a3 & 0x100) || ldr_trailing_slash((const char *)a1);
                if (nr == SYS_statx)      follow_last = !((long)a2 & 0x100) || ldr_trailing_slash((const char *)a1);
                if (nr == SYS_fchmodat)   follow_last = !((long)a3 & 0x100);
                if (nr == SYS_fchownat)   follow_last = !((long)a4 & 0x100);
                if (nr == SYS_utimensat)  follow_last = !((long)a3 & 0x100);
                // ★O_NOFOLLOW：末段不跟随，交给内核按 Linux 语义报 -ELOOP（2026-12-16 补：
                //   之前一律跟随，open(link, O_NOFOLLOW) 会打开链接目标 —— dirfd_test 差分发现）
                if (nr == SYS_openat && ((long)a2 & LDR_O_NOFOLLOW)) follow_last = 0;
                // ★probe（见 ldr_probe_reresolve）。
                //   不对 O_PATH 试探：O_PATH|O_NOFOLLOW 打开符号链接本身而不报 ELOOP。
                //   O_CREAT|O_EXCL 末段是符号链接时直接 -EEXIST，这本就是 Linux 语义
                //   （旧实现会顺着链接去创建目标，反而不对）。
                if (follow_last && nr == SYS_newfstatat) {
                    probe = 1; a3 = oa3 | 0x100 /*AT_SYMLINK_NOFOLLOW*/;
                } else if (follow_last && nr == SYS_openat && !(oa2 & 0x200000 /*O_PATH*/)) {
                    probe = 1; a2 = oa2 | LDR_O_NOFOLLOW;
                }
                char rbufA[PATH_MAX];
                int rr = guest_resolve_follow(path, rbufA, probe ? 0 : follow_last);
                if (rr == 0) make_rel(buf, rbufA);
                else if (rr == -2) { r[0] = (unsigned long long)(long)-ELOOP; return; }
                else make_rel(buf, path);
            }
            long rv;
            switch (nr) {
            case SYS_openat:     rv = raw6(SYS_openat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_newfstatat: rv = raw6(SYS_newfstatat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_faccessat:  rv = raw6(SYS_faccessat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_readlinkat: rv = raw6(SYS_readlinkat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_statx:      rv = raw6(SYS_statx, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_unlinkat:   rv = raw6(SYS_unlinkat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_mkdirat:    rv = raw6(SYS_mkdirat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_fchmodat:   rv = raw6(SYS_fchmodat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_fchownat:   rv = raw6(SYS_fchownat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_utimensat:  rv = raw6(SYS_utimensat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            case SYS_mknodat:    rv = raw6(SYS_mknodat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
            default:             rv = -ENOSYS; break;
            }
            // ★零开销安全的兜底：若 rootfs fd 被别人关了（posix_spawn /
            //   subprocess 的 close_fds=True 会关掉除 0/1/2 外全部 fd），
            //   这里会看到 -EBADF。此时重开 fd 并重试一次，正常路径完全不付代价。
            if (rv == -EBADF) {
                g_rootfs_fd = -1;
                ensure_rootfs_fd();
                switch (nr) {
                case SYS_openat:     rv = raw6(SYS_openat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_newfstatat: rv = raw6(SYS_newfstatat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_faccessat:  rv = raw6(SYS_faccessat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_readlinkat: rv = raw6(SYS_readlinkat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_statx:      rv = raw6(SYS_statx, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_unlinkat:   rv = raw6(SYS_unlinkat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_mkdirat:    rv = raw6(SYS_mkdirat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_fchmodat:   rv = raw6(SYS_fchmodat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_fchownat:   rv = raw6(SYS_fchownat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_utimensat:  rv = raw6(SYS_utimensat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                case SYS_mknodat:    rv = raw6(SYS_mknodat, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5); break;
                }
            }
            if (probe) {
                a2 = oa2; a3 = oa3;
                int last_is_link = (nr == SYS_openat) ? ldr_open_probe_hit(rv)
                                                      : (rv == 0 && ldr_stat_is_link((const void *)a2));
                if (last_is_link) {
                    rv = ldr_probe_reresolve(path, buf);
                    if (rv == 0)
                        rv = raw6(nr, g_rootfs_fd, (long)buf, (long)a2, (long)a3, (long)a4, (long)a5);
                }
            }
            r[0] = (unsigned long long)rv;
            return;
        }
        r[0] = (unsigned long long)raw6(nr, a0, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
        return;
    }
    // ---- 双路径类：symlinkat / linkat / renameat / renameat2 ----
    // symlinkat(target, newdirfd, linkpath)  —— target 是「链接内容」，不翻译；linkpath 要翻译
    case SYS_symlinkat: {
        const char *newp = (const char *)a2;
        char b[PATH_MAX], hb[PATH_MAX], tb[PATH_MAX];   // 独立缓冲，见下方说明
        const char *tp = (const char *)r[0];
        char g_abs_new[PATH_MAX];
        if (!newp) { r[0] = (unsigned long long)(long)-EFAULT; return; }
        {
            int ng = guest_abs_path((long)(int)(unsigned int)a1, newp, g_abs_new);
            if (ng != 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            newp = g_abs_new; a1 = -100;
        }
        if (ldr_rel_target(newp, tp, tb)) tp = tb;
        if ((long)(int)(unsigned int)a1 == -100 && newp && newp[0] == '/') {
            // 同样必须先查 bind（否则往 /dsh 等映射目录建链会落到 rootfs 里）
            // 伪文件系统（/proc /dev /sys）原样透传，见 SYS_linkat 处说明。
            if (dev_passthrough(newp)) {
                r[0] = (unsigned long long)raw6(SYS_symlinkat, (long)tp, -100, (long)newp, 0, 0, 0);
                return;
            }
            if (bind_map(newp, hb)) {
                r[0] = (unsigned long long)raw6(SYS_symlinkat, (long)tp, -100, (long)hb, 0, 0, 0);
                return;
            }
            make_rel(b, newp);
            r[0] = (unsigned long long)raw6(SYS_symlinkat, (long)tp, g_rootfs_fd, (long)b, 0, 0, 0);
            return;
        }
        // 已规范化：newp 是 guest 绝对路径（a1=-100）；绝不能再传原始 a2。
        r[0] = (unsigned long long)raw6(SYS_symlinkat, (long)tp, (long)a1, (long)newp, (long)a3, (long)a4, (long)a5);
        return;
    }
    // linkat(olddirfd, oldpath, newdirfd, newpath, flags)
    case SYS_linkat: {
        const char *op = (const char *)a1;
        const char *np = (const char *)a3;
        int nf = (long)(int)(unsigned int)a2;
        char g_lk_op[PATH_MAX], g_lk_np[PATH_MAX];
        if (op && op[0]) {
            int g = guest_abs_path(a0, op, g_lk_op);
            if (g != 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            op = g_lk_op; a0 = -100;
        }
        if (np && np[0]) {
            int g = guest_abs_path(nf, np, g_lk_np);
            if (g != 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            np = g_lk_np; nf = -100; a2 = -100;
        }
        // ★两个路径必须用**各自独立**的缓冲：共用一个 hb 时，第二个 bind_map
        //   会把第一个的结果覆盖掉，于是 rename/link 变成「自己改自己」→ ENOENT。
        //   （实测症状：mv /dsh/.t1 /dsh/.t2 报 can't rename: No such file）
        char ob[PATH_MAX], nbuf[PATH_MAX], oh[PATH_MAX], nh[PATH_MAX];
        long ofd = a0, nfd = nf;
        int o_rel = 0, n_rel = 0;
        // ★/proc /dev /sys 必须像 openat 那样**原样透传**（v1.7.17，真机 2026-11-20）。
        //
        //   漏掉这条时，任何「链接目标在伪文件系统里」的 linkat 都会被翻成 rootfs
        //   相对路径，然后 ENOENT —— 父目录存在、权限全对，报错只有一句
        //   No such file or directory，完全没有线索。
        //
        //   实测两个受害者：
        //   1) apk（alpine 包管理器）下载 APKINDEX / 落名时走 io.c 的 O_TMPFILE 路线：
        //      openat(cache_fd,".",O_TMPFILE) 拿到匿名 inode，落名靠
        //      linkat(AT_FDCWD,"/proc/self/fd/<fd>",cache_fd,"APKINDEX.<hash>.tar.gz.tmp.<pid>")
        //      -> 这里把 /proc/self/fd/N 翻成 rootfs 内相对路径 -> ENOENT
        //      -> apk_ostream_to_file_safe 返回 -ENOENT
        //      -> WARNING: ... APKINDEX.tar.gz: No such file or directory + 2 unavailable。
        //      该报错文案里带的是**索引 URL**，极易被误判成网络/镜像问题；
        //      而 apk update --no-cache 完全正常（它绕开 cache 目录，不走这条）。
        //      同一路径也害得 apk 写数据库失败：apk_db_write_layers 用
        //      apk_ostream_to_file 重写 installed / triggers / scripts.tar.gz，
        //      全走 O_TMPFILE + linkat 落名 —— 于是包装进去了、索引写不进，
        //      末尾只剩一句 "System state may be inconsistent: failed to write
        //      database: No such file or directory"，且报错字符串里没有路径。
        //   2) 容器内 ln /proc/self/fd/1 /tmp/x、ln /dev/null /tmp/y 同样 ENOENT。
        // ★/proc/self/fd/N 当**源**时必须换成 fd + AT_EMPTY_PATH（v1.6.0-beta.27）。
        //
        //   实测（PLZ110 / Android 16 / aarch64，同一进程同一 fd）：
        //     open("/proc/self/fd/7")   -> 成功
        //     stat("/proc/self/fd/7")   -> 成功
        //     readlink(同上)            -> "/tmp/ltd6/reg"
        //     linkat(AT_FDCWD, 同上, dfd, "X1", AT_SYMLINK_FOLLOW) -> ENOENT
        //     linkat(fd, "", dfd, "X1", AT_EMPTY_PATH)             -> 成功
        //   即使**完全不翻译**、把 /proc/self/fd/N 原样交给内核（dev_passthrough
        //   走的就是这条）也还是 ENOENT —— 宿主内核在这里不对 /proc 路径做符号
        //   链解析。所以这不是"翻译错了"，而是"这条路在本机内核上不成立"。
        //
        //   受害者不是个别程序：apk 的 io.c 落名（O_TMPFILE + linkat）走它，
        //   dpkg 的备份、任何 mktemp+link 的写法都走它。所以必须在这一层统一
        //   改写，不能指望每个 guest 程序自己换成 fd 版 API。
        //
        //   失败就退回原来的翻译路径（保证不把新拒绝放大到旧行为上）。
        long src_fd = -1;
        if (a0 == -100 && op && op[0] == '/' && is_proc_self_fd(op)) {
            const char *q = op + 6;              /* 跳过 "/proc/" */
            int pid_ok = 1;
            if (q[0] == 's' && q[1] == 'e' && q[2] == 'l' && q[3] == 'f') q += 4;
            else {
                if (*q < '0' || *q > '9') pid_ok = 0;
                while (pid_ok && *q >= '0' && *q <= '9') q++;
            }
            if (pid_ok && q[0] == '/' && q[1] == 'f' && q[2] == 'd' && q[3] == '/') {
                q += 4;
                long v = 0; int got = 0;
                while (*q >= '0' && *q <= '9') { v = v * 10 + (*q - '0'); q++; got = 1; }
                if (got && *q == 0) src_fd = v;
            }
        }
        if (src_fd >= 0) {
            if (nf == -100 && np && np[0] == '/') {
                if (dev_passthrough(np)) { /* 原样交给内核 */ }
                else if (bind_map(np, nh)) { nfd = -100; np = nh; }
                else { make_rel(nbuf, np); nfd = g_rootfs_fd; n_rel = 1; }
            }
            const char *tnp = n_rel ? nbuf : np;
            long lfd_r = raw6(SYS_linkat, src_fd, (long)"", nfd, (long)tnp,
                              0x1000 /*AT_EMPTY_PATH*/, 0);
            if (lfd_r == 0) { r[0] = 0; return; }
            /* 失败则落回下面的常规路径，报出真实的第二个错误 */
        }
        if (a0 == -100 && op && op[0] == '/') {
            if (dev_passthrough(op)) { /* 原样交给内核 */ }
            else if (bind_map(op, oh)) { ofd = -100; op = oh; }
            else { make_rel(ob, op); ofd = g_rootfs_fd; o_rel = 1; }
        }
        if (nf == -100 && np && np[0] == '/') {
            if (dev_passthrough(np)) { /* 原样交给内核 */ }
            else if (bind_map(np, nh)) { nfd = -100; np = nh; }
            else { make_rel(nbuf, np); nfd = g_rootfs_fd; n_rel = 1; }
        }
        const char *use_op = o_rel ? ob : op;
        const char *use_np = n_rel ? nbuf : np;
        long lr = raw6(SYS_linkat, ofd, (long)use_op, nfd, (long)use_np, (long)a4, 0);
        // ★Android app 域没有 link 权限（详见 ldr_copy_link）：dpkg 用它做
        //   status/diversions 备份，被拒后整条 install 判失败。
        if (lr < 0 && ldr_link_denied(lr)) lr = ldr_copy_link(ofd, use_op, nfd, use_np);
        r[0] = (unsigned long long)lr;
        return;
    }
    // renameat(olddirfd, oldpath, newdirfd, newpath) / renameat2(..., flags)
    case SYS_renameat:
    case SYS_renameat2: {
        const char *op = (const char *)a1;
        const char *np = (const char *)a3;
        int nf = (long)(int)(unsigned int)a2;
        char g_rn_op[PATH_MAX], g_rn_np[PATH_MAX];
        if (op && op[0]) {
            int g = guest_abs_path(a0, op, g_rn_op);
            if (g != 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            op = g_rn_op; a0 = -100;
        }
        if (np && np[0]) {
            int g = guest_abs_path(nf, np, g_rn_np);
            if (g != 0) { r[0] = (unsigned long long)(long)-EACCES; return; }
            np = g_rn_np; nf = -100; a2 = -100;
        }
        // ★两个路径必须用各自独立的缓冲（详见 linkat 处注释）：
        //   共用一个缓冲时第二个 bind_map 会覆盖第一个，rename 退化成 self-rename。
        char ob[PATH_MAX], nbuf[PATH_MAX], oh[PATH_MAX], nh[PATH_MAX];
        long ofd = a0, nfd = nf;
        int o_rel = 0, n_rel = 0;
        // ★必须先查 bind 映射，再退回 rootfs 相对路径。
        //
        // 踩过的坑：这个 handler 漏了 bind_map，而 openat 分支有 ——
        // 于是 `/dsh/x`（bind 到宿主目录）写入/读取都正常（openat 走了 bind），
        // 但**改名**被翻译成 rootfs 内的相对路径，一个在宿主一个在 rootfs，
        // rename 直接 ENOENT。实测症状是插件健康探针报：
        //   marker write failed: ENOENT: rename '/dsh/.android-plugin-health.json.tmp-15381'
        //   -> '/dsh/.android-plugin-health.json'
        // （临时文件被 openat 正确写到宿主 dsh-home，rename 却去 rootfs 里找）
        // ★/proc /dev /sys 同样要**原样透传**（与 linkat / symlinkat 对齐）。
        //   漏掉这条时，容器内 rename 一个伪文件系统路径会被翻成 rootfs 相对路径
        //   -> ENOENT（父目录存在、权限全对，报错只有一句 No such file or
        //   directory，没有任何线索）。aarch64 的 BPF 树同样 trap 了 renameat
        //   （见 case SYS_renameat 的分发表），所以这条在 arm64 上也是活的，
        //   不是 x86_64 专属缺口。
        if (a0 == -100 && op && op[0] == '/') {
            if (dev_passthrough(op)) { /* 原样交给内核 */ }
            else if (bind_map(op, oh)) { ofd = -100; op = oh; }
            else { make_rel(ob, op); ofd = g_rootfs_fd; o_rel = 1; }
        }
        if (nf == -100 && np && np[0] == '/') {
            if (dev_passthrough(np)) { /* 原样交给内核 */ }
            else if (bind_map(np, nh)) { nfd = -100; np = nh; }
            else { make_rel(nbuf, np); nfd = g_rootfs_fd; n_rel = 1; }
        }
        long rrr = raw6(nr, ofd,
                        o_rel ? (long)ob : (long)op,
                        nfd,
                        n_rel ? (long)nbuf : (long)np,
                        (long)a4, 0);
        if (rrr < 0 && trap_profile_on()) {
            char db[192]; int dk=0;
            const char *dp="[RENAME] nr="; while(*dp) db[dk++]=*dp++;
            dk += utoa_(db+dk, (unsigned long)(nr==SYS_renameat2?316UL:264UL));
            dp=" rc="; while(*dp) db[dk++]=*dp++;
            dk += utoa_(db+dk, (unsigned long)(long)(-rrr));
            dp=" ofd="; while(*dp) db[dk++]=*dp++;
            dk += utoa_(db+dk, (unsigned long)(long)(ofd<0?999999UL:(unsigned long)ofd));
            dp=" nfd="; while(*dp) db[dk++]=*dp++;
            dk += utoa_(db+dk, (unsigned long)(long)(nfd<0?999999UL:(unsigned long)nfd));
            db[dk++]=10;
            raw6(SYS_write, 2, (long)db, dk, 0, 0, 0);
        }
        r[0] = (unsigned long long)rrr;
        return;
    }
    default:
        // ★绝不返回 -ENOSYS。BPF 树是按 NR 白名单精确匹配的，理论上不该有未知
        //   nr 被 trap 到这里；但一旦出现（新增 trap 而 handler 忘了写 case、
        //   guest 用了变体 syscall），返回 -ENOSYS 会让 guest 看到
        //   "Errno 38 Function not implemented" —— 表现为某个功能整个不可用，
        //   却查不到任何权限或路径问题（curl 曾因此完全无法联网）。
        //
        //   这里透明转发：既然我们不知道该怎么处理，就不要妨碍它。
        //   代价是这类 syscall 不再受路径翻译保护，但比"功能直接报废"好得多。
        if (nr >= 0 && nr < 512) g_pthru_nr[nr]++;
        r[0] = (unsigned long long)raw6(nr, a0, a1, a2, a3, a4, a5);
        return;
    }
}

// ★ rootfs fd 可能被 guest 的 close_fds 关掉（python subprocess / posix_spawn
//   默认 close_fds=True，会关掉除 0/1/2 之外的所有 fd，包括我们持有的 rootfs fd）。
//   一旦被关，后续所有 *at 路径翻译都会 ENOENT，表现为「文件明明存在却报找不到」。
//   每次翻译前调用本函数，失效就按宿主真实路径重新 open。
// /proc/self/exe 与 /proc/<pid>/exe 在非 chroot 下会被内核按宿主进程解析，
// 读出来的必然是 loader 自己的路径（实测 /proc/self/exe -> dsh-alpine）。
// proot 这里给出的是 guest 路径，我们对齐它：拦 readlinkat 直接回 g_guest_path。
static int is_proc_self_exe(const char *p) {
    if (!p || p[0] != (char)47) return 0;
    const char *pre = "/proc/";
    for (int i = 0; pre[i]; i++) if (p[i] != pre[i]) return 0;
    const char *q = p + 6;
    int digits = 0;
    if (q[0] == (char)115 && q[1] == (char)101 && q[2] == (char)108 && q[3] == (char)102) { q += 4; }
    else if (q[0] == (char)116 && q[1] == (char)104 && q[2] == (char)114 && q[3] == (char)101 &&
             q[4] == (char)97 && q[5] == (char)100 && q[6] == (char)45 && q[7] == (char)115 &&
             q[8] == (char)101 && q[9] == (char)108 && q[10] == (char)102) { q += 11; }
    else {
        while (q[digits] >= (char)48 && q[digits] <= (char)57) digits++;
        if (digits == 0) return 0;
        long pid = 0;
        for (int k = 0; k < digits; k++) pid = pid * 10 + (q[k] - (char)48);
        if (pid != raw6(SYS_getpid, 0, 0, 0, 0, 0, 0)) return 0;
        q += digits;
    }
    if (q[0] != (char)47) return 0;
    q++;
    const char *exe = "exe";
    for (int i = 0; exe[i]; i++) if (q[i] != exe[i]) return 0;
    return q[3] == 0;
}
static void ensure_rootfs_fd(void) {
    if (g_rootfs_fd >= 0) {
        // ★校验方式必须是「这个 fd 现在还指向一个目录吗」，不能只看 EBADF。
        //
        // 踩过的坑（Android App 内实测，宿主 PTY 启动）：App 用 Pty.nativeForkPty
        // 起容器时，fd 3 已被 PTY slave 占用并被落到 0/1/2 之后第一个空闲位。
        // 于是 g_rootfs_fd 里存的「3」在 guest 看来是个**字符设备**：readlinkat 返回
        // -EINVAL（不是 EBADF），旧判据 `rv != -EBADF` 判定为「fd 有效」直接 return，
        // 之后所有 openat(3, "./usr/lib/libicuuc.so.76") 都打到 pty 上 ->
        // `Error loading shared library ...: Permission denied`，node 一个符号都
        // 解析不出来。而在 adb shell 里手动跑时 fd 3 恰好是打开的 rootfs，所以
        // 同一份 rootfs 手动能过、App 内必挂 —— 这个差异骗了很久。
        //
        // 用 fstat 取 st_mode 判断 S_IFDIR(0040000) 才能真正确认。
        // aarch64 的 struct stat：st_mode 在偏移 16 处（u32）。
        unsigned char stbuf[256];
        long rv = raw6(SYS_newfstatat, g_rootfs_fd, (long)"", (long)stbuf, 0x1000 /*AT_EMPTY_PATH*/, 0, 0);
        if (rv == 0) {
            unsigned int mode = *(unsigned int *)(stbuf + ST_MODE_OFF);
            if ((mode & 0170000u) == 0040000u) return;   // 确实是目录 → 有效
        }
    }
    if (g_rootfs_host_len <= 0) return;
    long nfd = raw6(SYS_openat, -100 /*AT_FDCWD*/, (long)g_rootfs_host, 0x200000 /*O_PATH*/ | 0x10000 /*O_DIRECTORY*/, 0, 0, 0);
    if (nfd >= 0) {
        // 挪到高位固定号：低位（3 起）会被 guest 程序自己的 open 抢走。
        // 用 F_DUPFD(1024) 复制后关掉临时 fd，之后即使在 App 的 PTY 环境里
        // 也不会被 0/1/2 之后的第一个空位覆盖。
        long hi = raw6(SYS_fcntl, nfd, 0 /*F_DUPFD*/, 1024, 0, 0, 0);
        if (hi >= 1024) {
            raw6(SYS_close, nfd, 0, 0, 0, 0, 0);
            nfd = hi;
        }
        g_rootfs_fd = (int)nfd;
    }
}

static void install_filter(void) {
    // ★必须是编译期常量才能进 static const 数组初始化器
    //   （用变量 lo/hi 会报 initializer element is not a compile-time constant）
// ★stub 白名单：只要 instruction_pointer 的高 32 位等于 loader 基址高 32 位，
    //   就认为这是 loader 自己的裸 svc 桩（loader 映像整体在 0x2000000000 起的一段内）。
    //   用「高 32 位」而不是精确 IP，是因为精确 IP 无法作为编译期常量，
    //   而 static const 数组的初始化器必须是常量表达式。
/* IP 高 32 位白名单：放行 loader 自己的裸 syscall 桩。
 * 架构无关 —— 两者都固定加载在 0x2000000000。
 * ★★移植时删掉这条会形成嵌套 SIGSYS（详见 docs/pitfalls.md 第 27 条）：
 *    handler 内部的 raw6(rt_sigprocmask) 会被自己的 filter 再 TRAP 一次，
 *    SIGSYS 在 handler 期间被内核阻塞、无处投递 → 按致命错误处理。 */
#define LOADER_BASE_HI DSH_LOADER_BASE_HI
    ldr_sigaction_sigsys((void (*)(int, void *, void *))sigsys);

    unsigned long lo = g_stub_ip & 0xFFFFFFFFUL, hi = (g_stub_ip >> 32) & 0xFFFFFFFFUL;
#define TRAP_PAIR(num) BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, (num), 0, 1), BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_TRAP)
    // ★BPF 改成「按 syscall 号排序的二叉搜索树」。
    //   旧写法是对 25 条 TRAP + 12 条 dirfd 检查做线性扫描，合计约 108 条指令，
    //   每条 syscall（哪怕最终放行）都要从头扫一遍 —— 实测未拦截的 getpid 被拖到
    //   0.7~1.4us，而原生只要 0.002us。
    //   新写法 balds tree：命中/未命中最多 13 条指令，与表大小无关。
    //   注意 cBPF 只允许向前跳，所以 CLONE_CHK / ALLOW / TRAP 都放在树之后。
    // ★必须 static const：127 条指令的局部数组初始化会让编译器生成一个
    //   .rodata -> 栈 的 memcpy，而我们是 freestanding（没有 libc 的 memcpy），
    //   链接会直接失败（实测 `undefined symbol: memcpy`）。static 让它留在 rodata。
    // ★BPF 换成「按 syscall 号排序的二叉搜索树」。
    //   旧写法：25 条 TRAP + 12 条 dirfd 检查线性扫描 ≈108 条指令，
    //   每条 syscall（即使最终放行）都要全扫一遍 —— 实测未拦截的 getpid
    //   被拖到 0.7~1.4us（原生 0.002us），是当时最大的固定开销。
    //   新写法：命中/未命中最多 13 条指令，与表大小无关。
    //   cBPF 只允许向前跳，所以 CLONE_CHK / ALLOW / TRAP 都排在树之后。
    //   语义自检脚本见 scripts/verify_bpf.py（26 个分支 + 未登记 syscall 全过）。
    static const struct sock_filter f[] = {
        // ★★★ 以下 cBPF 树由 tools/gen_bpf_tree.py 生成，勿手改。
        //  验证：python tools/verify_bpf_semantics.py <tree> <arch>
        //  ★2026-12-16：序言不再读 instruction_pointer，loader 桩的 IP 豁免挪到 TRAP 出口
        //  （见 gen_bpf_tree.py 注释）。判决逐条不变（bpf_equiv_check.py 穷举 8192 组合 0 差异），
        //  但未登记号从此可进内核 seccomp 位图缓存，不再每次执行 BPF。
        //  aarch64 那份与原实现逐字节一致（153 条；生成器报 161 = 153 +
        //  PRO 序言 8 条，本注释里的数字都是「树体」条数，两者差 8 属正常）。
        //  x86_64 是 249 条：拦截的 syscall 从 33 个增到 57 个，多出 24 个
        //  「老式」syscall。其中 18 个带路径（open/stat/access/unlink/mknod/utimes…）
        //  —— aarch64 的通用 ABI 没有它们，而 musl 在 x86_64 上会直接用，漏了
        //  就是「容器里看到宿主 /etc」。实测口径：`gen_bpf_tree.py` 两 arch
        //  输出里出现的不同 SYS_* 名字数（x86_64 独有 24 个，aarch64 独有 0 个）。
        //  ★2026-11-22：另外 6 个是**非路径**类 —— 它们被加进来不是为翻译路径，
        //  而是因为 Android 给 App 装的那层 seccomp 只按号判、拦老号放新号：
        //      pipe(22)→pipe2(293)、accept(43)→accept4(288)、
        //      epoll_create(213)→epoll_create1(291)、eventfd(284)→eventfd2(290)、
        //      inotify_init(253)→inotify_init1(294)、signalfd(282)→signalfd4(289)。
        //  这些号的「等价翻译」逐条写在 handler 里，每条都附实测证据。
#if defined(DSH_ARCH_AARCH64)
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, AUDIT_ARCH_AARCH64, 1, 0),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_KILL_PROCESS),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_tgkill, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_tgkill, 0, 94),
        BPF_STMT(BPF_JMP|BPF_JA, 189),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_tgsigqueueinfo, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_tgsigqueueinfo, 0, 46),
        BPF_STMT(BPF_JMP|BPF_JA, 186),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pidfd_send_signal, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pidfd_send_signal, 0, 22),
        BPF_STMT(BPF_JMP|BPF_JA, 183),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_openat2, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_openat2, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 180),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pidfd_getfd, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pidfd_getfd, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 177),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_faccessat2, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_faccessat2, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 174),
        BPF_STMT(BPF_JMP|BPF_JA, 176),
        BPF_STMT(BPF_JMP|BPF_JA, 175),
        BPF_STMT(BPF_JMP|BPF_JA, 174),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pidfd_open, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pidfd_open, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 168),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_clone3, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_clone3, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 165),
        BPF_STMT(BPF_JMP|BPF_JA, 167),
        BPF_STMT(BPF_JMP|BPF_JA, 166),
        BPF_STMT(BPF_JMP|BPF_JA, 165),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_renameat2, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_renameat2, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 159),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_execveat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_execveat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 156),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_statx, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_statx, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 153),
        BPF_STMT(BPF_JMP|BPF_JA, 155),
        BPF_STMT(BPF_JMP|BPF_JA, 154),
        BPF_STMT(BPF_JMP|BPF_JA, 153),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_process_vm_readv, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_process_vm_readv, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 147),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_process_vm_writev, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_process_vm_writev, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 144),
        BPF_STMT(BPF_JMP|BPF_JA, 146),
        BPF_STMT(BPF_JMP|BPF_JA, 145),
        BPF_STMT(BPF_JMP|BPF_JA, 144),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_sendto, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_sendto, 0, 22),
        BPF_STMT(BPF_JMP|BPF_JA, 138),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_recvmsg, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_recvmsg, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 135),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_clone, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_clone, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 125),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_execve, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_execve, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 129),
        BPF_STMT(BPF_JMP|BPF_JA, 131),
        BPF_STMT(BPF_JMP|BPF_JA, 130),
        BPF_STMT(BPF_JMP|BPF_JA, 129),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_recvfrom, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_recvfrom, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 123),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_sendmsg, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_sendmsg, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 120),
        BPF_STMT(BPF_JMP|BPF_JA, 122),
        BPF_STMT(BPF_JMP|BPF_JA, 121),
        BPF_STMT(BPF_JMP|BPF_JA, 120),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_sigqueueinfo, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_sigqueueinfo, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 114),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_bind, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_bind, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 111),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_connect, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_connect, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 108),
        BPF_STMT(BPF_JMP|BPF_JA, 110),
        BPF_STMT(BPF_JMP|BPF_JA, 109),
        BPF_STMT(BPF_JMP|BPF_JA, 108),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_sigaction, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_sigaction, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 102),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_sigprocmask, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_sigprocmask, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 99),
        BPF_STMT(BPF_JMP|BPF_JA, 101),
        BPF_STMT(BPF_JMP|BPF_JA, 100),
        BPF_STMT(BPF_JMP|BPF_JA, 99),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_faccessat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_faccessat, 0, 46),
        BPF_STMT(BPF_JMP|BPF_JA, 93),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_readlinkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_readlinkat, 0, 22),
        BPF_STMT(BPF_JMP|BPF_JA, 90),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_ptrace, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_ptrace, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 87),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_kill, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_kill, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 84),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_tkill, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_tkill, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 81),
        BPF_STMT(BPF_JMP|BPF_JA, 83),
        BPF_STMT(BPF_JMP|BPF_JA, 82),
        BPF_STMT(BPF_JMP|BPF_JA, 81),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_newfstatat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_newfstatat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 75),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_utimensat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_utimensat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 72),
        BPF_STMT(BPF_JMP|BPF_JA, 74),
        BPF_STMT(BPF_JMP|BPF_JA, 73),
        BPF_STMT(BPF_JMP|BPF_JA, 72),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fchmodat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fchmodat, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 66),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fchownat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fchownat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 63),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_openat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_openat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 60),
        BPF_STMT(BPF_JMP|BPF_JA, 62),
        BPF_STMT(BPF_JMP|BPF_JA, 61),
        BPF_STMT(BPF_JMP|BPF_JA, 60),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_chdir, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_chdir, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 54),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fchdir, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fchdir, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 51),
        BPF_STMT(BPF_JMP|BPF_JA, 53),
        BPF_STMT(BPF_JMP|BPF_JA, 52),
        BPF_STMT(BPF_JMP|BPF_JA, 51),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_unlinkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_unlinkat, 0, 22),
        BPF_STMT(BPF_JMP|BPF_JA, 45),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_renameat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_renameat, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 42),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_statfs, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_statfs, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 39),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fstatfs, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fstatfs, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 36),
        BPF_STMT(BPF_JMP|BPF_JA, 38),
        BPF_STMT(BPF_JMP|BPF_JA, 37),
        BPF_STMT(BPF_JMP|BPF_JA, 36),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_symlinkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_symlinkat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 30),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_linkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_linkat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 27),
        BPF_STMT(BPF_JMP|BPF_JA, 29),
        BPF_STMT(BPF_JMP|BPF_JA, 28),
        BPF_STMT(BPF_JMP|BPF_JA, 27),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_inotify_add_watch, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_inotify_add_watch, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 21),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_mknodat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_mknodat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 18),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_mkdirat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_mkdirat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 15),
        BPF_STMT(BPF_JMP|BPF_JA, 17),
        BPF_STMT(BPF_JMP|BPF_JA, 16),
        BPF_STMT(BPF_JMP|BPF_JA, 15),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_getcwd, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_getcwd, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 9),
        BPF_STMT(BPF_JMP|BPF_JA, 11),
        BPF_STMT(BPF_JMP|BPF_JA, 10),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, args) + 8),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, 0, 0, 8),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, args) + 12),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, 0, 0, 6),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, args) + 0),
        BPF_STMT(BPF_ALU|BPF_AND|BPF_K, 0x4000),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, 0, 3, 0),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, instruction_pointer) + 4),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, LOADER_BASE_HI, 1, 0),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_TRAP),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_ALLOW),
#else
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, AUDIT_ARCH_X86_64, 1, 0),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_KILL_PROCESS),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_mknod, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_mknod, 0, 146),
        BPF_STMT(BPF_JMP|BPF_JA, 293),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_symlinkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_symlinkat, 0, 74),
        BPF_STMT(BPF_JMP|BPF_JA, 290),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_process_vm_writev, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_process_vm_writev, 0, 38),
        BPF_STMT(BPF_JMP|BPF_JA, 287),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pidfd_open, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pidfd_open, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 284),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_openat2, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_openat2, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 281),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pidfd_getfd, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pidfd_getfd, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 278),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_faccessat2, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_faccessat2, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 275),
        BPF_STMT(BPF_JMP|BPF_JA, 277),
        BPF_STMT(BPF_JMP|BPF_JA, 276),
        BPF_STMT(BPF_JMP|BPF_JA, 275),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_clone3, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_clone3, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 269),
        BPF_STMT(BPF_JMP|BPF_JA, 271),
        BPF_STMT(BPF_JMP|BPF_JA, 270),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_execveat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_execveat, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 264),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_statx, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_statx, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 261),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pidfd_send_signal, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pidfd_send_signal, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 258),
        BPF_STMT(BPF_JMP|BPF_JA, 260),
        BPF_STMT(BPF_JMP|BPF_JA, 259),
        BPF_STMT(BPF_JMP|BPF_JA, 258),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_renameat2, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_renameat2, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 252),
        BPF_STMT(BPF_JMP|BPF_JA, 254),
        BPF_STMT(BPF_JMP|BPF_JA, 253),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_utimensat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_utimensat, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 247),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_eventfd, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_eventfd, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 244),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_tgsigqueueinfo, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_tgsigqueueinfo, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 241),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_process_vm_readv, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_process_vm_readv, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 238),
        BPF_STMT(BPF_JMP|BPF_JA, 240),
        BPF_STMT(BPF_JMP|BPF_JA, 239),
        BPF_STMT(BPF_JMP|BPF_JA, 238),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_signalfd, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_signalfd, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 232),
        BPF_STMT(BPF_JMP|BPF_JA, 234),
        BPF_STMT(BPF_JMP|BPF_JA, 233),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fchmodat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fchmodat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 227),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_faccessat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_faccessat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 224),
        BPF_STMT(BPF_JMP|BPF_JA, 226),
        BPF_STMT(BPF_JMP|BPF_JA, 225),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_readlinkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_readlinkat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 219),
        BPF_STMT(BPF_JMP|BPF_JA, 221),
        BPF_STMT(BPF_JMP|BPF_JA, 220),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_inotify_add_watch, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_inotify_add_watch, 0, 34),
        BPF_STMT(BPF_JMP|BPF_JA, 214),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fchownat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fchownat, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 211),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_unlinkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_unlinkat, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 208),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_renameat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_renameat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 205),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_linkat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_linkat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 202),
        BPF_STMT(BPF_JMP|BPF_JA, 204),
        BPF_STMT(BPF_JMP|BPF_JA, 203),
        BPF_STMT(BPF_JMP|BPF_JA, 202),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_newfstatat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_newfstatat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 196),
        BPF_STMT(BPF_JMP|BPF_JA, 198),
        BPF_STMT(BPF_JMP|BPF_JA, 197),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_mkdirat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_mkdirat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 191),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_mknodat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_mknodat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 188),
        BPF_STMT(BPF_JMP|BPF_JA, 190),
        BPF_STMT(BPF_JMP|BPF_JA, 189),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_openat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_openat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 183),
        BPF_STMT(BPF_JMP|BPF_JA, 185),
        BPF_STMT(BPF_JMP|BPF_JA, 184),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_time, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_time, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 178),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_tgkill, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_tgkill, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 175),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_utimes, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_utimes, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 172),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_inotify_init, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_inotify_init, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 169),
        BPF_STMT(BPF_JMP|BPF_JA, 171),
        BPF_STMT(BPF_JMP|BPF_JA, 170),
        BPF_STMT(BPF_JMP|BPF_JA, 169),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_epoll_create, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_epoll_create, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 163),
        BPF_STMT(BPF_JMP|BPF_JA, 165),
        BPF_STMT(BPF_JMP|BPF_JA, 164),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fstatfs, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fstatfs, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 158),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_tkill, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_tkill, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 155),
        BPF_STMT(BPF_JMP|BPF_JA, 157),
        BPF_STMT(BPF_JMP|BPF_JA, 156),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_statfs, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_statfs, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 150),
        BPF_STMT(BPF_JMP|BPF_JA, 152),
        BPF_STMT(BPF_JMP|BPF_JA, 151),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_truncate, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_truncate, 0, 70),
        BPF_STMT(BPF_JMP|BPF_JA, 145),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_symlink, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_symlink, 0, 34),
        BPF_STMT(BPF_JMP|BPF_JA, 142),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_lchown, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_lchown, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 139),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_getpgrp, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_getpgrp, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 136),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_sigqueueinfo, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_sigqueueinfo, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 133),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_utime, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_utime, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 130),
        BPF_STMT(BPF_JMP|BPF_JA, 132),
        BPF_STMT(BPF_JMP|BPF_JA, 131),
        BPF_STMT(BPF_JMP|BPF_JA, 130),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_ptrace, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_ptrace, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 124),
        BPF_STMT(BPF_JMP|BPF_JA, 126),
        BPF_STMT(BPF_JMP|BPF_JA, 125),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_chmod, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_chmod, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 119),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_chown, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_chown, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 116),
        BPF_STMT(BPF_JMP|BPF_JA, 118),
        BPF_STMT(BPF_JMP|BPF_JA, 117),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_readlink, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_readlink, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 111),
        BPF_STMT(BPF_JMP|BPF_JA, 113),
        BPF_STMT(BPF_JMP|BPF_JA, 112),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rename, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rename, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 106),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rmdir, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rmdir, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 103),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_link, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_link, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 100),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_unlink, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_unlink, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 97),
        BPF_STMT(BPF_JMP|BPF_JA, 99),
        BPF_STMT(BPF_JMP|BPF_JA, 98),
        BPF_STMT(BPF_JMP|BPF_JA, 97),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_mkdir, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_mkdir, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 91),
        BPF_STMT(BPF_JMP|BPF_JA, 93),
        BPF_STMT(BPF_JMP|BPF_JA, 92),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_chdir, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_chdir, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 86),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_fchdir, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_fchdir, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 83),
        BPF_STMT(BPF_JMP|BPF_JA, 85),
        BPF_STMT(BPF_JMP|BPF_JA, 84),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_getcwd, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_getcwd, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 78),
        BPF_STMT(BPF_JMP|BPF_JA, 80),
        BPF_STMT(BPF_JMP|BPF_JA, 79),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_accept, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_accept, 0, 34),
        BPF_STMT(BPF_JMP|BPF_JA, 73),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_recvmsg, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_recvmsg, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 70),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_clone, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_clone, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 60),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_execve, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_execve, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 64),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_kill, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_kill, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 61),
        BPF_STMT(BPF_JMP|BPF_JA, 63),
        BPF_STMT(BPF_JMP|BPF_JA, 62),
        BPF_STMT(BPF_JMP|BPF_JA, 61),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_bind, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_bind, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 55),
        BPF_STMT(BPF_JMP|BPF_JA, 57),
        BPF_STMT(BPF_JMP|BPF_JA, 56),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_recvfrom, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_recvfrom, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 50),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_sendmsg, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_sendmsg, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 47),
        BPF_STMT(BPF_JMP|BPF_JA, 49),
        BPF_STMT(BPF_JMP|BPF_JA, 48),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_sendto, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_sendto, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 42),
        BPF_STMT(BPF_JMP|BPF_JA, 44),
        BPF_STMT(BPF_JMP|BPF_JA, 43),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_sigaction, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_sigaction, 0, 18),
        BPF_STMT(BPF_JMP|BPF_JA, 37),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_access, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_access, 0, 10),
        BPF_STMT(BPF_JMP|BPF_JA, 34),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_pipe, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_pipe, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 31),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_connect, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_connect, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 28),
        BPF_STMT(BPF_JMP|BPF_JA, 30),
        BPF_STMT(BPF_JMP|BPF_JA, 29),
        BPF_STMT(BPF_JMP|BPF_JA, 28),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_rt_sigprocmask, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_rt_sigprocmask, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 22),
        BPF_STMT(BPF_JMP|BPF_JA, 24),
        BPF_STMT(BPF_JMP|BPF_JA, 23),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_stat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_stat, 0, 6),
        BPF_STMT(BPF_JMP|BPF_JA, 17),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_lstat, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_lstat, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 14),
        BPF_STMT(BPF_JMP|BPF_JA, 16),
        BPF_STMT(BPF_JMP|BPF_JA, 15),
        BPF_JUMP(BPF_JMP|BPF_JGT|BPF_K, SYS_open, 2, 0),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, SYS_open, 0, 2),
        BPF_STMT(BPF_JMP|BPF_JA, 9),
        BPF_STMT(BPF_JMP|BPF_JA, 11),
        BPF_STMT(BPF_JMP|BPF_JA, 10),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, args) + 8),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, 0, 0, 8),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, args) + 12),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, 0, 0, 6),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, args) + 0),
        BPF_STMT(BPF_ALU|BPF_AND|BPF_K, 0x4000),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, 0, 3, 0),
        BPF_STMT(BPF_LD|BPF_W|BPF_ABS, (unsigned)offsetof(struct seccomp_data, instruction_pointer) + 4),
        BPF_JUMP(BPF_JMP|BPF_JEQ|BPF_K, LOADER_BASE_HI, 1, 0),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_TRAP),
        BPF_STMT(BPF_RET|BPF_K, SECCOMP_RET_ALLOW),
#endif
    };



#undef TRAP_PAIR
    struct sock_fprog pr = { .len = sizeof(f)/sizeof(f[0]), .filter = (struct sock_filter *)f };
    long _sc = raw6(SYS_seccomp /*SYS_seccomp*/, 1 /*SECCOMP_SET_MODE_FILTER*/, 0, (long)&pr, 0, 0, 0);
    if (_sc != 0) {
        ldr_log1("LOADER: seccomp FAIL rc=", _sc, 10);
        raw6(SYS_exit_group /*SYS_exit_group*/, 70, 0, 0, 0, 0, 0);
    }
}

// ---------- 完全 raw 的读文件 ----------
// 关键：loader_preload 会被 SIGSYS handler 在「guest 已接管 TLS」之后调用，
// 那时任何 bionic libc 调用（open/read/fstat/close/malloc）都会崩，
// 所以这里一律走 raw6，且路径相对 g_rootfs_fd 解析。
// 读文件到「按需 mmap 的缓冲」：*bufp 为空或容量不足时先 raw mmap 一块足够大的区。
// 注意全程 raw syscall —— 这个函数会被 SIGSYS handler 调用，此时 libc 不可用。
// 直接把 rootfs 内的 ELF 文件 mmap 到内存（零拷贝），返回映射地址与长度。
// 相比 read_into（先 open+read 到缓冲、再逐段 memcpy 到目标基址），省掉一次完整拷贝。
static unsigned char *map_file(const char *path, unsigned long *out_len) {
    if (!path || path[0] != (char)47) return 0;
    long fd = guest_open(path, 0);
    if (fd < 0) return 0;
    unsigned char st[256];
    if (raw6(SYS_fstat, fd, (long)st, 0, 0, 0, 0) < 0) { raw6(SYS_close, fd, 0,0,0,0,0); return 0; }
    unsigned long sz = *(unsigned long *)(st + 48);
    if (sz == 0) { raw6(SYS_close, fd, 0,0,0,0,0); return 0; }
    // PROT_READ + MAP_PRIVATE：文件内容可直接读，不做写时拷贝
    long m = raw6(SYS_mmap, 0, (long)sz, 1 /*PROT_READ*/, 2 /*MAP_PRIVATE*/, fd, 0);
    raw6(SYS_close, fd, 0,0,0,0,0);
    if (m < 0 && m > -4096) return 0;
    *out_len = sz;
    return (unsigned char *)m;
}

static int read_into(const char *path, unsigned char **bufp, unsigned long *capp,
                     unsigned long *out) {
    long fd = guest_open(path, 0);
    if (fd < 0) return -1;
    unsigned char stbuf[256];
    if (raw6(SYS_fstat, fd, (long)stbuf, 0, 0, 0, 0) < 0) { raw6(SYS_close, fd, 0, 0, 0, 0, 0); return -1; }
    // aarch64 struct stat: st_size 位于偏移 48
    unsigned long sz = *(unsigned long *)(stbuf + 48);
    if (sz == 0) { raw6(SYS_close, fd, 0, 0, 0, 0, 0); return -1; }
    if (*bufp == 0 || *capp < sz) {
        if (*bufp) raw6(SYS_munmap, (long)*bufp, (long)*capp, 0, 0, 0, 0);
        unsigned long want = (sz + 0xFFFUL) & ~0xFFFUL;
        long m = raw6(SYS_mmap, 0, (long)want, 3 /*RW*/, 0x22, -1, 0);
        if (m < 0 && m > -4096) { raw6(SYS_close, fd, 0, 0, 0, 0, 0); return -1; }
        *bufp = (unsigned char *)m;
        *capp = want;
    }
    unsigned long off = 0;
    while (off < sz) {
        long n = raw6(SYS_read, fd, (long)(*bufp + off), (long)(sz - off), 0, 0, 0);
        if (n <= 0) break;
        off += (unsigned long)n;
    }
    raw6(SYS_close, fd, 0, 0, 0, 0, 0);
    if (off != sz) return -1;
    *out = off;
    return 0;
}

long loader_preload(const char *gpath, char **gargv, char **genvp, int full);

// 预读：interp + guest 镜像 + argv/env
// 在 rootfs 内解析符号链接链（绝对目标按 rootfs 根解析），全程 raw syscall。
// 这是 execve 的关键：/bin/cat -> /bin/busybox 若交给内核解析，内核会按宿主真实根去找。
// 返回 0 = 路径存在（普通文件或已解析完链接），-2 = 不存在。
// 这样 full=0 的存在性检查就不用再单独 openat 一次（省一次 syscall 往返）。
static long resolve_in_rootfs_slow(const char *in, char *out);

// ★R60：符号链接解析结果缓存（方向：只缓存「不是链接」的常见情形）。
//
// 为什么要：resolve_in_rootfs 对**每一次**跟随类系统调用都要发一次 readlinkat，
// 普通文件立刻返回 -EINVAL，等于每个 open/stat 白多一次 syscall。
// 实测（模拟器 x86_64，5000 次 open）：
//   宿主 native     1.86us/次
//   容器同路径      4.23us/次
//   容器每次新路径  6.53us/次      ← 差出的 2.3us 就是每路径一次 readlinkat
//
// 缓存只用于「首跳 readlinkat 返回 <=0（不是链接）」的结果，链接链不进缓存 ——
// 链接是会变的，普通文件不会在同一进程生命周期里突然变成链接。
// 任何创建/删除/改名/建链接的调用都会整体清空缓存（见 cache_drop）。
#define RCACHE_N 64
#define RCACHE_KEY 512
static char g_rc_key[RCACHE_N][RCACHE_KEY];
static char g_rc_out[RCACHE_N][PATH_MAX];
static long g_rc_rc[RCACHE_N];
static unsigned char g_rc_used[RCACHE_N];

static void cache_drop(void) {
    for (int i = 0; i < RCACHE_N; i++) g_rc_used[i] = 0;
}

static unsigned rcache_hash(const char *p) {
    unsigned long h = 0;
    for (int i = 0; p[i] && i < RCACHE_KEY; i++) h = h * 131u + (unsigned char)p[i];
    return (unsigned)(h % RCACHE_N);
}

static long resolve_in_rootfs(const char *in, char *out) {
    // 缓存命中：输入完全相同且曾判定「不是链接」
    if (rcache_off()) return resolve_in_rootfs_slow(in, out);
    unsigned k = rcache_hash(in);
    if (g_rc_used[k]) {
        const char *a = g_rc_key[k]; const char *b = in;
        while (*a && *a == *b) { a++; b++; }
        if (!*a && !*b && g_rc_rc[k] == 0) {
            const char *src = g_rc_out[k]; char *d = out; int lim = PATH_MAX - 1;
            while (*src && lim-- > 0) *d++ = *src++; *d = 0;
            return 0;
        }
    }
    long rc = resolve_in_rootfs_slow(in, out);
    // 只为「不是链接」的输入建缓存（链接链短命且易变，不缓存）
    if (rc == 0) {
        int il = 0; while (in[il] && il < RCACHE_KEY - 1) il++;
        if (!in[il]) {
            int j = 0;
            for (; j < il; j++) g_rc_key[k][j] = in[j];
            g_rc_key[k][j] = 0;
            int ol = 0; while (out[ol] && ol < PATH_MAX - 1) { g_rc_out[k][ol] = out[ol]; ol++; }
            g_rc_out[k][ol] = 0;
            g_rc_rc[k] = 0;
            g_rc_used[k] = 1;
        }
    }
    return rc;
}

// R60 的 A/B 开关：DSH_RCACHE=0 时完全绕过缓存（用于同一二进制内对照测量）。
static int rcache_off(void) {
    static int off = -1;
    if (off >= 0) return off;
    off = 0;
    // 用 loader 自己的环境存储（freestanding 没有 environ 符号）
    for (int i = 0; i < g_env_count; i++) {
        const char *e = g_env_store[i];
        const char *k = "DSH_RCACHE=0";
        int j = 0;
        while (k[j] && e[j] == k[j]) j++;
        if (!k[j]) { off = 1; break; }
    }
    return off;
}

static long resolve_in_rootfs_slow(const char *in, char *out) {
    char cur[PATH_MAX];
    { const char *p = in; char *d = cur; int lim = PATH_MAX - 1;
      while (*p && lim-- > 0) *d++ = *p++; *d = 0; }
    for (int hop = 0; hop < 12; hop++) {
        char rel[PATH_MAX];
        rel[0] = '.'; { const char *p = cur; char *d = rel + 1; int lim = PATH_MAX - 2;
                        while (*p && lim-- > 0) *d++ = *p++; *d = 0; }
        char tgt[PATH_MAX];
        long n = raw6(SYS_readlinkat, g_rootfs_fd, (long)rel, (long)tgt, (long)(PATH_MAX - 1), 0, 0);
        if (n == -2 /*ENOENT*/) { goto copyout_missing; }   // 路径不存在
        if (n <= 0) break;                 // -EINVAL 等 -> 是普通文件，结束
        tgt[n] = 0;
        if (tgt[0] == '/') {
            // 绝对目标：作为新的 guest 绝对路径继续解析
            const char *p = tgt; char *d = cur; int lim = PATH_MAX - 1;
            while (*p && lim-- > 0) *d++ = *p++; *d = 0;
        } else {
            // ★相对目标必须按「符号链接所在目录」解析成绝对路径再继续。
            //   早期版本直接 break，导致 /usr/bin/env -> ../../bin/busybox
            //   这类相对链接解析失败（实测 npm 走 #!/usr/bin/env node 时报
            //   REEXEC: preload FAIL，而 v10 正常）。
            char base[PATH_MAX];
            const char *p = cur; char *d = base; int lim = PATH_MAX - 1;
            while (*p && lim-- > 0) *d++ = *p++; *d = 0;
            int bl = 0; while (base[bl]) bl++;
            while (bl > 0 && base[bl - 1] != '/') bl--;
            if (bl > 0) bl--;
            base[bl] = 0;
            char joined[PATH_MAX]; int ji = 0;
            for (int k = 0; k < bl && ji < PATH_MAX - 1; k++) joined[ji++] = base[k];
            if (ji == 0) joined[ji++] = '/';
            joined[ji] = 0;
            const char *q = tgt;
            if (*q != '/' && ji > 0 && joined[ji - 1] != '/') joined[ji++] = '/';
            while (*q && ji < PATH_MAX - 2) joined[ji++] = *q++;
            joined[ji] = 0;
            // 归一化 . 与 ..
            char norm[PATH_MAX]; int ni = 0; norm[ni++] = '/';
            int ci = 0;
            while (joined[ci]) {
                while (joined[ci] == '/') ci++;
                if (!joined[ci]) break;
                int st = ci;
                while (joined[ci] && joined[ci] != '/') ci++;
                int seg = ci - st;
                if (seg == 1 && joined[st] == '.') continue;
                if (seg == 2 && joined[st] == '.' && joined[st + 1] == '.') {
                    while (ni > 1 && norm[ni - 1] != '/') ni--;
                    if (ni > 1) ni--;
                    continue;
                }
                if (ni > 1 && norm[ni - 1] != '/') norm[ni++] = '/';
                for (int k = 0; k < seg && ni < PATH_MAX - 1; k++) norm[ni++] = joined[st + k];
            }
            if (ni == 0) norm[ni++] = '/';
            norm[ni] = 0;
            const char *p2 = norm; char *d2 = cur; int lim2 = PATH_MAX - 1;
            while (*p2 && lim2-- > 0) *d2++ = *p2++; *d2 = 0;
        }
    }
    goto copyout_ok;
copyout_missing:
    { const char *p = cur; char *d = out; int lim = PATH_MAX - 1;
      while (*p && lim-- > 0) *d++ = *p++; *d = 0; }
    return -2;
copyout_ok:
    { const char *p = cur; char *d = out; int lim = PATH_MAX - 1;
      while (*p && lim-- > 0) *d++ = *p++; *d = 0; }
    return 0;
}

// 相对路径补全成 guest 视角绝对路径，并在 rootfs 内解析符号链接链。
// 抽出来是因为 handler 的轻量存在性检查与完整 preload 都要用。
static int g_resolve_missing;

static long resolve_guest_path(const char *gpath, char *out) {
    char full[PATH_MAX];
    if (gpath[0] == (char)47) {
        scopy_(full, gpath);
    } else {
        char cwdbuf[PATH_MAX];
        long cn = raw6(SYS_getcwd, (long)cwdbuf, PATH_MAX - 1, 0, 0, 0, 0);
        int base_len = 0;
        if (cn > 0) {
            cwdbuf[cn] = 0;
            if (g_rootfs_host_len > 0 && cn >= g_rootfs_host_len) {
                int same = 1;
                for (int k = 0; k < g_rootfs_host_len; k++) {
                    if (cwdbuf[k] != g_rootfs_host[k]) { same = 0; break; }
                }
                if (same) {
                    const char *rest = cwdbuf + g_rootfs_host_len;
                    if (*rest == 0) { full[base_len++] = (char)47; }
                    else { while (*rest && base_len < PATH_MAX - 2) full[base_len++] = *rest++; }
                }
            }
        }
        if (base_len == 0) { full[base_len++] = (char)47; }
        if (base_len > 1 && full[base_len - 1] != (char)47) full[base_len++] = (char)47;
        const char *rp = gpath;
        while (*rp == (char)46 && rp[1] == (char)47) rp += 2;
        while (*rp && base_len < PATH_MAX - 2) full[base_len++] = *rp++;
        full[base_len] = 0;
    }
    // ★bind 挂载点下的路径不参与 rootfs 符号链接解析（v1.6.16）。
    //
    //   resolve_in_rootfs 全程用 g_rootfs_fd 相对解析，从不看 bind 表 —— 于是
    //   `-m /eng:<宿主 engine 目录>` 之后，guest 里的 `/eng/xxx` 被当成
    //   `$rootfs/eng/xxx`（不存在），execve 直接 ENOENT。
    //
    //   这不是理论问题：引擎的 `@vscode/ripgrep` 按 `process.platform-arch` 解析
    //   平台包，容器里 platform=linux，只能把静态 rg 放进 engine 目录下的
    //   `@vscode/ripgrep-linux-arm64/bin/rg`，由引擎用**绝对路径 spawn** ——
    //   走的就是 /eng/... 。实测：文件 stat 得 mode=755 size=4771240、md5 与
    //   /bin/rg 完全一致，但 exec 报 `No such file or directory`；同一文件 cp 到
    //   /tmp 或 /bin 立刻能跑。典型的「bind 路径没翻译」症状。
    //
    //   这里**只跳过解析、保留 guest 路径**（不返回宿主路径）：后续装载统一走
    //   guest_open()，由它查 bind 表拿到宿主 fd。若这里返回宿主路径，下游
    //   make_rel() 会把它当 guest 路径再拼一次，变成 "$rootfs/<宿主路径>"。
    {
        char hp[PATH_MAX];
        if (bind_map(full, hp)) {
            // ★bind 目录里的条目也必须真探测一次（v1.7.16，真机 2026-11-13）。
            //
            //   旧实现命中 bind 前缀后直接 return 0 并把 g_resolve_missing 清 0，
            //   等于向调用方**断言这个路径一定存在**。但 bind_map 是纯前缀匹配、
            //   从不 stat 宿主文件。
            //
            //   后果（决定性）：DSH_DEFAULT_PATH 首位就是 /eng/bin，而 /eng/bin 是
            //   bind 挂载点（-m /eng:<宿主 engine 目录>）。裸名 exec 的 PATH 搜索
            //   第一个候选是 /eng/bin/tar —— 该文件并不存在，却因 bind 命中被判
            //   「存在」：轻量 preload 返回 0（而非 -ENOENT），execve 的 PATH 搜索链
            //   就此断掉，进程直接进 reexec 分支，再于完整 preload 里失败：
            //       REEXEC: preload FAIL      + exit_group(11)
            //   dpkg 内部 fork 的 dpkg-split / tar 全挂在这一条上，表现为
            //   subprocess dpkg-split returned error exit status 11。
            //   而 PATH=/usr/bin:/bin tar（不含 /eng/bin）正常 —— 正是本缺陷的判据。
            //
            //   O_PATH 而不是 O_RDONLY：只需目录的可搜索权限，连 chmod 111 的
            //   可执行文件也能探到，而 O_RDONLY 会 EACCES 造成假缺失。
            long pfd = raw6(SYS_openat, -100 /*AT_FDCWD*/, (long)hp, 0x200000 /*O_PATH*/, 0, 0, 0);
            if (pfd >= 0) raw6(SYS_close, pfd, 0, 0, 0, 0, 0);
            scopy_(out, full);
            if (pfd >= 0) { g_resolve_missing = 0; return 0; }
            g_resolve_missing = 1;
            return -2;
        }
    }
    long _r = resolve_in_rootfs(full, out);
    g_resolve_missing = (_r == -2);
    return _r;
}
// 轻量存在性检查：只为 execve 失败时把 errno 还给 guest（保住 execlp 的 PATH 搜索链）。
// 不做 interp/guest 完整预读 —— 那部分由重执行后的 loader_preload 完成，
// 两边都做等于把同一件事干两遍（实测各约 1.1~1.8ms，是 exec 剩余开销的主项）。
static long loader_probe(const char *gpath) {
    char resolved[PATH_MAX];
    resolve_guest_path(gpath, resolved);
    // ★必须写回 g_guest_path：exec 分支要用它拼 --guest 参数，
    //   否则重执行拿到空路径（实测表现为空转/重开失败）。
    scopy_(g_guest_path, resolved);
    // (1) 先按原路径直接开（普通 ELF / 脚本）
    long fd = guest_open(resolved, 0 /*O_RDONLY*/);
    if (fd >= 0) { raw6(SYS_close, fd, 0,0,0,0,0); return 0; }
    // (2) 脚本的 shebang 解释器可能存在但脚本本体路径不同 —— 这里只关心本体
    return -1;
}
long loader_preload(const char *gpath, char **gargv, char **genvp, int full) {
    g_is_script = 0;
    // ---- mode 2：argv 已是「完整」形态 ----------------
    // 重执行时 exec handler 已经把 [interp, arg, script, args...] 拼好并作为
    // --guest 之后的 argv 传过来，gpath 也已是解析完符号链接的最终 ELF。
    // 此时若再走下面的「gpath 作 argv[0]」逻辑，会把 shebang 的首元素覆盖掉
    // （实测 npm 报 `-1: applet not found`：busybox 拿到 argv[0]=/bin/busybox、
    //   argv[1]=node，于是把 node 当 applet 名去找）。
    if (full == 2) {
        // ★仍要解析符号链接：/usr/local/sbin/node 这类链接的目标是绝对路径，
        //   内核会按宿主真实根解析 -> 打不开（实测 env->node 链报 preload FAIL）。
        // ★gpath 已是「解析完符号链接、且确认存在」的最终 ELF 路径：
        //   full=0 阶段返回 0 就代表路径存在，故这里直接信任，不再重复
        //   readlinkat/openat（每层 exec 省 1~2 次 syscall 往返）。
        scopy_(g_guest_path, gpath);
        g_argv_count = 0;
        if (gargv) {
            for (int i = 0; i < 250 && gargv[i] && g_argv_count < 250; i++)
                scopy_(g_argv_store[g_argv_count++], gargv[i]);
        }
        if (g_argv_count == 0) scopy_(g_argv_store[g_argv_count++], gpath);
        // cleaner 跨自我重执行的状态标记：塞进即将传给新 loader 的 envp
        if (g_cleaner_on && g_env_count < 127)
            scopy_(g_env_store[g_env_count++], "DSH_CLEANER=1");
    // ★环境变量必须继承 guest 传进来的 envp。
    //   早期版本无条件写死 PATH/HOME/TERM 三行、完全丢弃 envp —— 后果：
    //   容器里 `export PATH=/usr/lib/ccache/bin:$PATH` 在下一次 exec 就被抹掉，
    //   ccache / http_proxy / LANG / NODE_ENV 等一切自定义环境变量全部失效
    //   （实测 make 全量重建时 ccache 永远 miss，因为 shim 根本不在 PATH 里）。
        g_env_count = 0;
        int need_def_path = 0;
        if (genvp && genvp[0]) {
            for (int gi = 0; gi < 120 && genvp[gi]; gi++) {
                const char *ev = genvp[gi];
                // PATH 特殊处理：容器内进程设置的 PATH 必须原样保留（否则 ccache 等
                // 注入的目录会在下一次 exec 丢失）；只有首次启动从宿主继承的那份
                // 才需要替换成容器默认值。
                if (ev[0]=='P' && ev[1]=='A' && ev[2]=='T' && ev[3]=='H' && ev[4]=='=') {
                    // 宿主 PATH 也要替换：re-exec 后 g_force_container_path 会被
                    // .data 重初始化清零，光看这个标志会把宿主的 /system/bin 那套
                    // 当成用户设置保留下来（见 path_looks_like_android 的说明）。
                    if (g_force_container_path || path_looks_like_android(ev + 5)) {
                        // ★用过一次就必须清掉。早期只在 main 里置 1、从不清零，
                        //   后果是**每一次 exec** 都把容器内的 PATH 覆盖回默认值：
                        //   容器里 `export PATH=/usr/lib/ccache/bin:$PATH` 之后，
                        //   下一个 gcc 又被换回默认 PATH，ccache 永远 miss
                        //   （实测 command -v gcc 始终返回 /usr/bin/gcc）。
                        g_force_container_path = 0;
                        need_def_path = 1;
                        continue;
                    }
                    scopy_(g_env_store[g_env_count++], ev);
                    need_def_path = 0;
                    continue;
                }
                if (env_drop_host(ev)) continue;
                scopy_(g_env_store[g_env_count++], ev);
            }
            if (need_def_path)
                scopy_(g_env_store[g_env_count++], "PATH=" DSH_DEFAULT_PATH);
            env_fill_defaults();
        }
        if (g_env_count == 0) {
            scopy_(g_env_store[g_env_count++], "PATH=" DSH_DEFAULT_PATH);
            env_fill_defaults();
        }
        goto load_images;
    }
    {
        // ★相对路径必须补全成 guest 视角的绝对路径：
        //   `./capp`、`sh -c ./x` 这类调用传进来的是相对路径，
        //   直接拼 "./" 前缀会变成 "././capp"，在 rootfs 下虽然能开，
        //   但 execve 的语义是相对「当前工作目录」，必须先用真实 getcwd 定位 cwd。
        resolve_guest_path(gpath, g_guest_path);
    }
    // ★shebang 支持：npm / pip 等是 #! 脚本不是 ELF，内核会自动改写 argv，我们必须复刻
    { long fd = guest_open(g_guest_path, 0);
      if (fd >= 0) {
        char hdr[256]; long n = raw6(SYS_read, fd, (long)hdr, 255, 0, 0, 0);
        raw6(SYS_close, fd, 0, 0, 0, 0, 0);
        if (n > 3 && hdr[0] == (char)35 && hdr[1] == (char)33) {
          hdr[n] = 0;
          char *q2 = hdr + 2;
          while (*q2 == (char)32 || *q2 == (char)9) q2++;
          char *e2 = q2;
          while (*e2 && *e2 != (char)10 && *e2 != (char)13 && *e2 != (char)32 && *e2 != (char)9) e2++;
          int i2 = 0; while (q2 + i2 < e2 && i2 < PATH_MAX - 1) { g_script_interp[i2] = q2[i2]; i2++; }
          g_script_interp[i2] = 0;
          // 可选参数：`#!/usr/bin/env node` 的 "node" 要作为 argv[1] 传下去
          g_script_arg[0] = 0;
          { char *a2 = e2;
            while (*a2 == (char)32 || *a2 == (char)9) a2++;
            char *b2 = a2;
            while (*b2 && *b2 != (char)10 && *b2 != (char)13) b2++;
            while (b2 > a2 && (b2[-1] == (char)32 || b2[-1] == (char)9)) b2--;
            int j2 = 0; while (a2 + j2 < b2 && j2 < PATH_MAX - 1) { g_script_arg[j2] = a2[j2]; j2++; }
            g_script_arg[j2] = 0; }
          if (g_script_interp[0]) {
            g_is_script = 1;
            scopy_(g_script_path, g_guest_path);
            scopy_(g_guest_path, g_script_interp);
            resolve_in_rootfs(g_guest_path, g_guest_path);
          }
        }
      }
    }
    g_argv_count = 0;
    if (g_is_script) {
        scopy_(g_argv_store[g_argv_count++], g_script_interp);
        if (g_script_arg[0]) scopy_(g_argv_store[g_argv_count++], g_script_arg);
        scopy_(g_argv_store[g_argv_count++], g_script_path);
        if (gargv) {
            for (int i = 1; i < 250 && gargv[i] && g_argv_count < 250; i++)
                scopy_(g_argv_store[g_argv_count++], gargv[i]);
        }
    } else {
        scopy_(g_argv_store[g_argv_count++], gpath);
        if (gargv) {
            for (int i = 1; i < 250 && gargv[i] && g_argv_count < 250; i++)
                scopy_(g_argv_store[g_argv_count++], gargv[i]);
        }
    }
    // ★环境变量必须继承 guest 传进来的 envp。
    //   早期版本无条件写死 PATH/HOME/TERM 三行、完全丢弃 envp —— 后果：
    //   容器里 `export PATH=/usr/lib/ccache/bin:$PATH` 在下一次 exec 就被抹掉，
    //   ccache / http_proxy / LANG / NODE_ENV 等一切自定义环境变量全部失效
    //   （实测 make 全量重建时 ccache 永远 miss，因为 shim 根本不在 PATH 里）。
    g_env_count = 0;
    int need_def_path = 0;
    if (genvp && genvp[0]) {
        for (int gi = 0; gi < 120 && genvp[gi]; gi++) {
            const char *ev = genvp[gi];
            // PATH 特殊处理：容器内进程设置的 PATH 必须原样保留（否则 ccache 等
            // 注入的目录会在下一次 exec 丢失）；只有首次启动从宿主继承的那份
            // 才需要替换成容器默认值。
            if (ev[0]=='P' && ev[1]=='A' && ev[2]=='T' && ev[3]=='H' && ev[4]=='=') {
                // 同上：宿主 PATH 也要替换（见 path_looks_like_android）
                if (g_force_container_path || path_looks_like_android(ev + 5)) {
                            // ★用过一次就必须清掉。早期只在 main 里置 1、从不清零，
                            //   后果是**每一次 exec** 都把容器内的 PATH 覆盖回默认值：
                            //   容器里 `export PATH=/usr/lib/ccache/bin:$PATH` 之后，
                            //   下一个 gcc 又被换回默认 PATH，ccache 永远 miss
                            //   （实测 command -v gcc 始终返回 /usr/bin/gcc）。
                    g_force_container_path = 0;
                    need_def_path = 1;
                    continue;
                }
                scopy_(g_env_store[g_env_count++], ev);
                need_def_path = 0;
                continue;
            }
            if (env_drop_host(ev)) continue;
            scopy_(g_env_store[g_env_count++], ev);
        }
        if (need_def_path)
            scopy_(g_env_store[g_env_count++], "PATH=" DSH_DEFAULT_PATH);
        env_fill_defaults();
    }
    if (g_env_count == 0) {
        scopy_(g_env_store[g_env_count++], "PATH=" DSH_DEFAULT_PATH);
        env_fill_defaults();
    }

load_images:
    // ★轻量模式（full==0）：只做路径解析 + argv/env 填充 + shebang 探测，
    //   不装载 interp/guest 镜像 —— 那部分由重执行后的完整 preload 完成。
    //   这样 handler 侧不再白算一遍（实测省 1.1~1.8ms）。
    // full==0：只做路径解析 + argv/env 填充 + shebang 探测。
    //   路径存在性由 resolve_guest_path 直接回传（省掉一次 openat 往返）。
    //   不存在时返回 -ENOENT，保住 execlp()/env 的 PATH 搜索链。
    if (!full) return (g_resolve_missing ? -2 : 0);

    // ★interp 缓存：musl ld 内容在同一 rootfs 下不变，首次读入后不再重读。
    //   每次 exec 重读 723KB 是本方案最大的固定开销来源（实测单次 exec 11.9ms vs 原生 0.73ms）。
    // ★interp 零拷贝：首次把 musl ld 直接 mmap 进固定区（只读、PRIVATE），
    //   fork 出的子进程继承该映射，省掉每次 exec 的 723KB memcpy（实测占单次
    //   exec 固定开销的 70%，1.1ms/9.8ms）。
    ldr_stage("preload-interp-map");
    if (!g_interp_filemap_ok) {
        int ifd = (int)raw6(SYS_openat, -100, (long)g_interp_path, 0 /*O_RDONLY*/, 0, 0, 0);
        if (ifd < 0) {
            if (read_into(g_interp_path, &g_interp_buf, &g_interp_cap, &g_interp_len) != 0) return -1;
        } else {
            struct { long st_dev, st_ino, st_mode, st_nlink, st_uid, st_gid;
                     long _pad0; long st_rdev, st_size; } stx;
            if (raw6(SYS_fstat, ifd, (long)&stx, 0,0,0,0) != 0) {
                raw6(SYS_close, ifd, 0,0,0,0,0);
                if (read_into(g_interp_path, &g_interp_buf, &g_interp_cap, &g_interp_len) != 0) return -1;
            } else {
                unsigned long flen = (unsigned long)stx.st_size;
                long mp = raw6(SYS_mmap, 0, (long)flen, 1 /*PROT_READ*/,
                               2 /*MAP_PRIVATE*/, ifd, 0);
                raw6(SYS_close, ifd, 0,0,0,0,0);
                if (mp < 0 && mp > -4096) {
                    if (read_into(g_interp_path, &g_interp_buf, &g_interp_cap, &g_interp_len) != 0) return -1;
                } else {
                    g_interp_filemap = (unsigned char *)mp;
                    g_interp_filemap_ok = 1;
                    g_interp_len = flen;
                }
            }
        }
    }
    // guest ELF 用 mmap 零拷贝映射；失败再退回 read_into（兼容极少数不能 mmap 的场景）
    // v8：打开 rootfs 内 interp / guest 的 fd，供子进程文件映射装载
    if (g_interp_fd < 0) {
        long f = guest_open(g_interp_path, 0);
        if (f >= 0) g_interp_fd = (int)f;
    }
    if (g_dbg) ldr_log2("preload: interp_fd=", (long)g_interp_fd, " guest_fd=", (long)g_guest_fd);
    {
        if (g_guest_fd >= 0) { raw6(SYS_close, g_guest_fd, 0,0,0,0,0); g_guest_fd = -1; }
        long f = guest_open(g_guest_path, 0);
        if (f >= 0) g_guest_fd = (int)f;
    }

    if (g_guest_buf) { raw6(SYS_munmap, (long)g_guest_buf, (long)g_guest_cap, 0,0,0,0); g_guest_buf = 0; g_guest_cap = 0; }
    ldr_stage("preload-guest-map");
    {
        unsigned long glen2 = 0;
        unsigned char *gm = map_file(g_guest_path, &glen2);
        if (gm) { g_guest_buf = gm; g_guest_len = glen2; g_guest_cap = glen2; }
        else if (read_into(g_guest_path, &g_guest_buf, &g_guest_cap, &g_guest_len) != 0) {
            if (g_dbg) {
                ldr_puts("preload: guest path=");
                ldr_puts(g_guest_path);
                ldr_puts("\n");
                long f = guest_open(g_guest_path, 0);
                ldr_log2("preload: guest_open=", f, " rootfs_fd=", (long)g_rootfs_fd);
                if (f >= 0) {
                    unsigned char stbuf[256];
                    ldr_log2("preload: fstat=", (long)raw6(SYS_fstat, f, (long)stbuf, 0,0,0,0),
                             " size=", (long)*(unsigned long *)(stbuf + 48));
                    raw6(SYS_close, f, 0, 0, 0, 0, 0);
                }
            }
            return -1;
        }
    }
    ldr_stage("preload-done");
    return 0;
}

int ldr_main(int argc, char **argv, char **envp);
int ldr_main(int argc, char **argv, char **envp) {
    // 前置选项： -m <guest>:<宿主>  可重复（等价 proot -b）
    int base = 1;
    while (base + 1 < argc && argv[base][0] == (char)45 && argv[base][1] == (char)109 && argv[base][2] == 0) {
        bind_add(argv[base + 1]);
        base += 2;
    }
    if (argc < base + 3) {
        ldr_puts("usage: dsh-alpine [-m g:h]... <rootfs> <interp> <guest> [args...]");
        return 2;
    }
    // ★诊断开关与崩溃兜底**必须在最开头**就装好（issue #125）。
    //
    //   放在 rootfs 打开之后（原实现）的代价：最早期那几类失败
    //   （rootfs 不存在 / stub 找不到 / interp 读不出来）发生时 g_dbg 还是 0，
    //   于是 DSH_ALPINE_DEBUG=1 也一句话不打 —— 用户以为「DEBUG 没生效」，
    //   实际是开关装得太晚。这里只依赖 envp，此时环境指针已经可用。
    //
    //   ⚠️ 必须直接扫 envp，**不能**用 env_has_()：env_has_ 读的是 g_env_store，
    //   它要到 loader_preload() 才被填充，在这里求值恒 0 —— 这正是 #125 里
    //   「开了 DEBUG 一个字节都没有」的直接原因。
    g_dbg = envp_has_(envp, "DSH_ALPINE_DEBUG");
    if (g_dbg) ldr_install_crash_handlers();
    ldr_ignore_job_signals();
    g_force_container_path = 1;
    const char *rootfs = argv[base];
    scopy_(g_interp_path, argv[base + 1]);

    g_rootfs_fd = (int)raw6(SYS_openat /*SYS_openat*/, -100 /*AT_FDCWD*/, (long)rootfs,
                            0x200000 /*O_PATH*/ | 0x10000 /*O_DIRECTORY*/, 0, 0, 0);
    if (g_rootfs_fd < 0) { ldr_log1("LOADER: rootfs open FAIL rc=", (long)g_rootfs_fd, 10); return 3; }
    // ★立刻挪到高位固定号（1024 起）。原因见 ensure_rootfs_fd 的详细注释：
    //   App 用 PTY 启动容器时 fd 3 是 pty slave，guest 一 open 东西就会抢占低位 fd，
    //   留在低位的 rootfs fd 会被顶掉且 fstat 才发现，表现为「库文件 Permission denied」。
    { long hi = raw6(SYS_fcntl, g_rootfs_fd, 0 /*F_DUPFD*/, 1024, 0, 0, 0);
      if (hi >= 1024) { raw6(SYS_close, g_rootfs_fd, 0, 0, 0, 0, 0); g_rootfs_fd = (int)hi; } }
    ldr_stage("find-stub");
    find_stub();
    if (!g_stub_ip) { ldr_puts("LOADER: find_stub FAIL\n"); return 4; }
    // 记录 rootfs 的宿主真实路径（getcwd 前缀裁剪用）
    g_rootfs_host_len = 0;
    { const char *rp = rootfs; char *dp = g_rootfs_host;
      while (*rp && g_rootfs_host_len < PATH_MAX - 1) { *dp++ = *rp++; g_rootfs_host_len++; }
      *dp = 0;
      while (g_rootfs_host_len > 1 && g_rootfs_host[g_rootfs_host_len - 1] == (char)47) g_rootfs_host_len--;
      g_rootfs_host[g_rootfs_host_len] = 0; }
    // ★用已打开的 rootfs fd 反查内核视角的规范路径（2026-12-16 补）。
    //   前缀裁剪拿 g_rootfs_host 去比对内核 getcwd / /proc/self/fd 的输出，二者都是
    //   规范绝对路径；而参数可能是相对路径（`rootfs`）或别名（/data/user/0 ↔
    //   /data/data、/sdcard ↔ /storage/emulated/0）。实测传相对路径时 getcwd 漏出
    //   宿主路径、cd 之后的 exec 报「REEXEC: rootfs 重开失败」（ensure_rootfs_fd 也用它重开）。
    //   读不到时保留参数原文（与旧行为一致）。
    { char lp[48]; int n = 0;
      const char *pre = "/proc/self/fd/";
      while (*pre) lp[n++] = *pre++;
      ldr_num_str((long)g_rootfs_fd, lp, &n);
      lp[n] = 0;
      char real[PATH_MAX];
      long rl = raw6(SYS_readlinkat, -100 /*AT_FDCWD*/, (long)lp, (long)real, PATH_MAX - 1, 0, 0);
      if (rl > 0 && rl < PATH_MAX - 1 && real[0] == (char)47) {
          while (rl > 1 && real[rl - 1] == (char)47) rl--;
          for (long k = 0; k < rl; k++) g_rootfs_host[k] = real[k];
          g_rootfs_host[rl] = 0;
          g_rootfs_host_len = (int)rl;
      } }
    ldr_init_guest_cwd();
    // 启动诊断输出默认静默。
    //
    // 早期无条件打印这两行，后果是**每一个**从 GUI 拉起的终端/引擎第一屏都
    // 被 "LOADER: rootfs_fd=1024 stub=0x..." 占掉两行 —— 用户打开终端看到的是
    // 调试噪声而不是提示符。只有排查问题（App 侧把 DSH_ALPINE_DEBUG 传进 envp）
    // 时才该出现。
    //
    // ⚠️ 开关与 crash handler 已在 ldr_main 最开头装好（见那里的注释）：若等到
    //   这里才设 g_dbg，那么「rootfs 打不开」「stub 找不到」这类**最早期**的失败
    //   期间一句话都不会打，而现场报告里最需要的就是这一段。
    const int dbg = g_dbg;
    if (dbg) {
        ldr_log2("LOADER: rootfs_fd=", (long)g_rootfs_fd, " stub=0x", (long)g_stub_ip);
        ldr_puts("LOADER: argv interp=");
        ldr_puts(argv[base + 1]);
        ldr_puts("\n");
        ldr_puts("LOADER: argv rootfs=");
        ldr_puts(rootfs);
        ldr_puts("\n");
    }
    ldr_stage("rootfs-open");

    // 父进程先预读（此时 TLS 是 bionic，libc 安全）
    {
        char *gv[32]; int n = 0;
        gv[n++] = (char *)argv[base + 2];
        for (int i = base + 3; i < argc && n < 31; i++) gv[n++] = argv[i];
        gv[n] = 0;
        ldr_stage("preload");
        if (loader_preload(argv[base + 2], gv, envp, 1) != 0) { ldr_puts("LOADER: preload FAIL\n"); return 5; }
        if (dbg) ldr_log2("LOADER: preloaded interp=", (long)g_interp_len, " guest=", (long)g_guest_len);
    }

    // ★cleaner 必须在 install_filter **之前** fork：
    //   filter 装了就无法移除，且 fork 会继承；只有此刻 fork 的子进程是干净的。
    //   bionic 的 linker64 不认识 seccomp、不会重装 SIGSYS handler，
    //   带 filter 的进程跑它必 Bad system call（实测 status=31）。
    //   实测：父 PR_GET_SECCOMP=2 / cleaner=0 / Adreno 840 硬件 GPU 可用。
    ldr_prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
    ldr_stage("install-filter");
    install_filter();
    ldr_stage("jump-guest");
    child_run_raw(0);   // 直接在本进程加载（首次不计 execve）
    return 10;
}

// ================= v10：自我重执行入口 =================
// 内核 execveat 之后，SIGSYS 处置被重置为默认，bionic 的启动代码在被 trap 的
// syscall 上会直接被杀（实测静态 bionic 版 rc=159）。所以必须：
//   1) 自定义 _start，全程裸 svc；
//   2) _start 第一件事就是重装 SIGSYS handler；
//   3) 再用 prctl(PR_GET_SECCOMP) 判断 filter 是否已存在（跨 exec 存活），
//      已存在就不再重复安装（避免 filter 叠加）。

#define LDR_MAGIC "--dsh-reexec-v1"

static int ldr_streq(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return *a == 0 && *b == 0;
}

// 由 _start 调用：argc / argv / envp 都来自内核给的初始栈
static int ldr_streq(const char *a, const char *b);
void ldr_entry(long argc, char **argv, char **envp) {
    extern void ldr_child_jump_never_used(void);
    (void)ldr_child_jump_never_used;

    // ---- 第一件事：解析 DSH_DNS_PORT ----
    //
    // ★必须在这里（最早的入口）读，不能等到 handler 里扫 g_env_store。
    //
    // 踩过的坑：第一版在 handler 里扫 g_env_store，但那是 loader_preload 里才
    // 填充的；而 handler 可能在填充之前就被调用（启动早期的 stat/open 就 trap），
    // 那一次返回 0。即便后来改成「只在找到时缓存」，`getaddrinfo` 的 sendto
    // 也可能发生在 g_env_store 还没就绪的时刻 —— 实测诊断打印出的 sockaddr
    // 完全正确（f=02 p=0035 a=7f.00），但端口改写就是不生效。
    //
    // 直接扫内核给的 envp，与任何内部状态无关。
    if (envp) {
        static const char K[] = "DSH_DNS_PORT=";
        for (int i = 0; envp[i]; i++) {
            const char *e = envp[i];
            unsigned k = 0;
            while (k < sizeof(K) - 1 && e[k] && e[k] == K[k]) k++;
            if (k != sizeof(K) - 1) continue;
            int v = 0;
            const char *d = e + sizeof(K) - 1;
            while (*d >= '0' && *d <= '9') { v = v * 10 + (*d - '0'); d++; }
            if (v > 1023 && v < 65536) g_dns_port_cached = v;
            break;
        }
    }

    // ---- 捕获 DSH_EXEC_ID（进程隔离依据；从初始 envp 拿，guest 清 env 也不丢）----
    if (envp) {
        static const char EX[] = "DSH_EXEC_ID=";
        for (int i = 0; envp[i]; i++) {
            const char *e = envp[i];
            unsigned k = 0;
            while (k < sizeof(EX) - 1 && e[k] && e[k] == EX[k]) k++;
            if (k != sizeof(EX) - 1) continue;
            int v = 0;
            const char *d = e + sizeof(EX) - 1;
            while (d[v] && v < (int)sizeof(g_exec_id) - 1) { g_exec_id[v] = d[v]; v++; }
            g_exec_id[v] = 0;
            g_exec_id_ok = 1;
            break;
        }
    }

    // ---- 首次启动复位宿主传来的信号掩码/忽略处置；重执行保留 guest 自己设的 ----
    if (!(argc > 1 && ldr_streq(argv[1], LDR_MAGIC))) {
        raw6(SYS_setpgid, 0, 0, 0, 0, 0, 0);
        ldr_reset_signals();
        ldr_ignore_job_signals();
    }
    // ---- 第二件事：重装 SIGSYS handler（内核 exec 后已被重置）----
    ldr_sigaction_sigsys((void (*)(int, void *, void *))sigsys);

    // ---- altstack（handler 内可能 unmap guest 旧栈）----
    {
        static unsigned char sigstk[256 * 1024] __attribute__((aligned(16)));
        // struct stack_t { void *ss_sp; int ss_flags; size_t ss_size; }  (aarch64 布局)
        struct { void *sp; int flags; unsigned long size; } ss;
        ss.sp = sigstk; ss.flags = 0; ss.size = sizeof(sigstk);
        raw6(SYS_sigaltstack /*SYS_sigaltstack*/, (long)&ss, 0, 0, 0, 0, 0);
    }

    // ---- filter 是否已存在（跨 execve 存活）----
    // ★必须先求 stub 地址，再装 filter：install_filter 里的 cBPF 用 g_stub_ip 做
    //   IP 白名单（放行我们自己的裸 svc 桩）。若为 0，连 loader 自己的 raw6 都会
    //   被 TRAP，handler 返回后重试 → 无限循环（实测表现为超时无输出）。
    find_stub();

    int mode = ldr_prctl(PR_GET_SECCOMP, 0, 0, 0, 0);
    // ★cleaner 必须在这里启动：此刻进程还没装 filter（mode<2 分支马上要装），
    //   fork 出来的子进程才是干净的。装在 filter 之后 fork 会继承 filter，
    //   实测子进程 PR_GET_SECCOMP=2，bionic 程序立刻 Bad system call。
    if (mode < 2) {
        // ★cleaner 必须在这里 fork —— 这是全程序第一次装 filter 的位置，此刻进程
        //   还是干净的。错过这个点就再无机会：filter 装上不可移除、fork 必然继承。
        //   实测教训：曾把它放进 ldr_main（那里也有一处 install_filter，但首次启动
        //   根本走不到），结果 cleaner 的 PR_GET_SECCOMP 已是 2，bionic 程序立刻
        //   Bad system call 159。
        g_envp_for_cleaner = envp;
        cleaner_start();
        // 首次启动：必须先 PR_SET_NO_NEW_PRIVS，否则 seccomp(SET_MODE_FILTER) 返回 EACCES(-13)
        ldr_prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
        install_filter();
    }

    // ---- 解析 argv 判断是否重执行 -------
    //   重执行时 argv 形如: loader --dsh-reexec-v1 --rootfs <p> --interp <p> --guest <g> [guest argv...]
    if (argc > 1 && ldr_streq(argv[1], LDR_MAGIC)) {
        char *rootfs = 0, *interp = 0, *guest = 0;
        int gstart = 0;
        for (int i = 2; i < argc; i++) {
            if (ldr_streq(argv[i], "--rootfs") && i + 1 < argc) { rootfs = argv[++i]; }
            else if (ldr_streq(argv[i], "--interp") && i + 1 < argc) { interp = argv[++i]; }
            else if (ldr_streq(argv[i], "-m") && i + 1 < argc) { bind_add(argv[++i]); }
            else if (ldr_streq(argv[i], "--guest") && i + 1 < argc) { guest = argv[++i]; gstart = i + 1; break; }
        }
        if (!rootfs || !interp || !guest) {
            ldr_puts("REEXEC: 参数不完整");
            raw6(SYS_exit_group, 9, 0, 0, 0, 0, 0);
        }
        // 重开 rootfs fd（exec 后 fd 可能被 CLOEXEC 关掉）
        g_rootfs_fd = (int)raw6(SYS_openat, -100, (long)rootfs, 0x200000 | 0x10000, 0, 0, 0);
        if (g_rootfs_fd < 0) { ldr_puts("REEXEC: rootfs 重开失败"); raw6(SYS_exit_group, 10, 0, 0, 0, 0, 0); }
        // 记录宿主真实路径（getcwd 前缀裁剪用）
        g_rootfs_host_len = 0;
        { const char *rp = rootfs; char *dp = g_rootfs_host;
          while (*rp && g_rootfs_host_len < PATH_MAX - 1) { *dp++ = *rp++; g_rootfs_host_len++; }
          *dp = 0;
          while (g_rootfs_host_len > 1 && g_rootfs_host[g_rootfs_host_len - 1] == (char)47) g_rootfs_host_len--;
          g_rootfs_host[g_rootfs_host_len] = 0; }
        ldr_init_guest_cwd();
        scopy_(g_interp_path, interp);
        // ★自我重执行后 .data 段重新初始化，g_cleaner_on 会变回 0。
        //   但 cleaner 进程还在（exec 前 fork 的，父进程 exec 不影响它），
        //   两个管道 fd 用 dup3 固定成 198/199、不带 CLOEXEC，跨 exec 保留。
        //   用环境标记 DSH_CLEANER=1 传递状态（envp 已全链路透传），
        //   比 fstat 探活更可靠：fd 号可能被 guest 程序占用。
        // ★不再依赖 DSH_CLEANER 环境变量恢复状态 —— 改为**探测 socket**。
        //
        // 原设计用 envp 里的 DSH_CLEANER=1 传递，但有三个理由让它不可靠：
        //   ① 标记要写进 g_env_store，而重执行那行 execveat 传的是 genvp，
        //      两块内存不同 —— 我改了两版都仍传不下去。
        //   ② guest 程序可能自己清空环境（env -i）。
        //   ③ 多一层依赖就多一个静默失败点。
        //
        // socket 名 = <prefix><uid>_<pid>，这两个值**跨 exec 都不变**（uid 不变，
        // PID 原地 exec 也不变），所以重执行后重新算一遍名字、connect 一次探活
        // 就能确定 cleaner 在不在。探活成功就把三件状态一起恢复。
        //
        // 实测症状（修好前，2026-11-07）：
        //   BIONIC: cleaner_exec FAIL
        //   sh: /framesrv: not found          (rc=127)
        // 而直接 dsh_alpine <rootfs> <interp> /prog（首次装载，不跨重执行）
        // 却能跑通 —— 那条 bug 掩盖了自己，所以 30 多轮没被发现。
        g_cleaner_on = 0;
        g_cleaner_namelen = 0;
        {
            char pname[112];
            int plen = cleaner_sockname(pname);
            struct ldr_sockaddr_un psa;
            ((unsigned short *)&psa)[0] = 1;
            ((char *)&psa)[2] = 0;
            for (int i = 0; i < plen; i++) ((char *)&psa)[3 + i] = pname[i];
            int palen = 3 + plen;
            long pfd = raw6(SYS_socket, 1, 1, 0, 0, 0, 0);
            if (pfd >= 0) {
                long pr = raw6(SYS_connect, pfd, (long)&psa, palen, 0, 0, 0);
                raw6(SYS_close, pfd, 0, 0, 0, 0, 0);
                if (pr == 0) {
                    g_cleaner_on = 1;
                    // ★g_cleaner_pid 必须一起恢复成哨兵值。cleaner_exec() 开头
                    //   是 `if (!g_cleaner_on || g_cleaner_pid <= 0) return -1;`
                    //   —— 重执行后它是 0，光把 g_cleaner_on 置 1 仍然返回 -1。
                    //   我第一版漏了这句，症状和没修一模一样（改了四轮才看出来）。
                    //   重执行后父进程不再是 cleaner 的父级，wait4 已经不适用，
                    //   用 1 作哨兵表示「靠 socket 通信，不靠 wait4」。
                    g_cleaner_pid = 1;
                    g_cleaner_namelen = plen;
                    g_cleaner_addrlen = palen;
                    for (int i = 0; i < plen; i++) g_cleaner_name[i] = pname[i];
                }
            }
            // envp 里的旧标记仅作兜底（探活失败时才看），不单独作为判据
            if (!g_cleaner_on && envp) {
                for (int i = 0; envp[i]; i++) {
                    const char *e = envp[i];
                    if (e[0]=='D'&&e[1]=='S'&&e[2]=='H'&&e[3]=='_'&&e[4]=='C'&&e[5]=='L'&&e[6]=='E'&&e[7]=='A'&&e[8]=='N') {
                        g_cleaner_namelen = cleaner_sockname(g_cleaner_name);
                        g_cleaner_addrlen = 3 + g_cleaner_namelen;
                        g_cleaner_on = 1;
                        break;
                    }
                }
            }
        }
        find_stub();
        // ★loader_preload 内部会 g_argv_count = 0 并放 gpath 作 argv[0]，
        //   再从传入的 gargv[1..] 追加。所以这里**不能**预填 g_argv_store（会被清掉），
        //   而应把重执行后 argv 的 guest 段直接交给它 —— 语义正好对齐。
        //   （早期版本预填导致 gcc 报 "no input files"：argv 全丢只剩程序名。）
        char **gargv_ptr = (gstart < argc) ? &argv[gstart] : 0;
        if (loader_preload(guest, gargv_ptr, envp, 2) != 0) { ldr_puts("REEXEC: preload FAIL"); raw6(SYS_exit_group, 11, 0, 0, 0, 0, 0); }
        if (g_argv_count == 0) { g_argv_count = 1; scopy_(g_argv_store[0], guest); }
        // 直接装载并跳转（不再返回）
        child_run_raw(0);
        raw6(SYS_exit_group, 12, 0, 0, 0, 0, 0);
    }

    // ---- 首次启动：正常 main 流程 ----
    int rc = ldr_main((int)argc, argv, envp);
    raw6(SYS_exit_group /*SYS_exit_group*/, rc, 0, 0, 0, 0, 0);
}

// 自定义 _start：从内核给的初始栈取 argc/argv/envp
#if defined(DSH_ARCH_AARCH64)
__attribute__((naked)) void _start(void) {
    __asm__ volatile("mov x19, sp");
    __asm__ volatile("ldr x0, [x19]");
    __asm__ volatile("add x1, x19, #8");
    __asm__ volatile("add x2, x1, x0, lsl #3");
    __asm__ volatile("add x2, x2, #8");
    __asm__ volatile("bl ldr_entry");
    __asm__ volatile("mov x8, #94");
    __asm__ volatile("svc #0");
}
#else
// x86_64 SysV 进程入口：rsp 直接指向 argc（没有返回地址，**绝不能 ret**）
//   rdi=argc, rsi=argv=&[rsp+8], rdx=envp=&argv[argc+1]
// 调用前按 ABI 把 rsp 对齐到 16 字节，结束后用 exit_group 收尾。
__attribute__((naked)) void _start(void) {
    __asm__ volatile(
        "movq (%rsp), %rdi\n"
        "leaq 8(%rsp), %rsi\n"
        "leaq 8(%rsi,%rdi,8), %rdx\n"
        "andq $-16, %rsp\n"
        "call ldr_entry\n"
        "movl %eax, %edi\n"
        "movl $231, %eax\n"
        "syscall\n");
}
#endif
