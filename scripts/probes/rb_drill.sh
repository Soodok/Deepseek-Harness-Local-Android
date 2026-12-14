#!/system/bin/sh
# R251 回滚与恢复演练：备份 → 拆除 → 校验 → 还原 → 复验，全流程计时。
set -u
T0=$(/system/bin/toybox date +%s)
BK=/data/local/tmp/rb_backup.tar
BASE_SVC=$(service list 2>/dev/null | wc -l)
BASE_STO=$(getprop init.svc.storaged)

# 1) 备份本次演练涉及的全部产物
cd /data/local/tmp
# 注意：socket 文件不能进 tar（会 rc=1），它是随 broker 重启自动重建的瞬态对象，
# 所以备份集只含 dex 与 usbinder 目录。
tar -cf "$BK" amshook.dex usbinder 2>/dev/null
BK_RC=$?
BK_SZ=$(/system/bin/toybox ls -l "$BK" | /system/bin/toybox tr -s ' ' | /system/bin/toybox cut -d' ' -f5)

# 2) 拆除：停我们起的进程 + 删产物
pkill -f AmsHook 2>/dev/null
pkill -f usbinder 2>/dev/null
/system/bin/toybox rm -f /data/local/tmp/amshook.dex /data/local/tmp/usbinder.sock
/system/bin/toybox rm -rf /data/local/tmp/usbinder

# 3) 校验「已回到原状态」
GONE_SOCK=0; [ -e /data/local/tmp/usbinder.sock ] || GONE_SOCK=1
GONE_DEX=0;  [ -e /data/local/tmp/amshook.dex ]  || GONE_DEX=1
NOW_SVC=$(service list 2>/dev/null | wc -l)
NOW_STO=$(getprop init.svc.storaged)
NO_PROC=1; pgrep -f AmsHook >/dev/null 2>&1 && NO_PROC=0

# 4) 还原
tar -xf "$BK" -C /data/local/tmp 2>/dev/null
RS_RC=$?
BACK_EXEC=0; [ -x /data/local/tmp/amshook.dex ] || [ -f /data/local/tmp/amshook.dex ] && BACK_EXEC=1

T1=$(/system/bin/toybox date +%s)
echo "BK_RC=$BK_RC BK_SIZE=$BK_SZ"
echo "GONE_SOCK=$GONE_SOCK GONE_DEX=$GONE_DEX NO_PROC=$NO_PROC"
echo "SVC_BASE=$BASE_SVC SVC_NOW=$NOW_SVC STO_BASE=$BASE_STO STO_NOW=$NOW_STO"
echo "RESTORE_RC=$RS_RC DEX_BACK=$BACK_EXEC ELAPSED=$((T1-T0))s"

if [ "$BK_RC" = 0 ] && [ "$GONE_SOCK" = 1 ] && [ "$GONE_DEX" = 1 ] && [ "$NO_PROC" = 1 ] \
   && [ "$RS_RC" = 0 ] && [ "$BACK_EXEC" = 1 ] && [ "$BASE_SVC" = "$NOW_SVC" ] \
   && [ "$BASE_STO" = "$NOW_STO" ] && [ $((T1-T0)) -lt 60 ]; then
    echo "RB_DRILL PASS"
else
    echo "RB_DRILL FAIL"
fi
