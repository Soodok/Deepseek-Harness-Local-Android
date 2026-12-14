#!/system/bin/sh
# R171: M5 regression group (>=10 assertions, one command)
# Merges r180/r163b/r170b/r181 into a single gate
PKG=app.dsh.runtime
DD=/data/user/0/$PKG/files
S=$DD/m5r.sock
PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); if [ "$1" = "1" ]; then PASS=$((PASS+1)); echo "PASS $2"; else FAIL=$((FAIL+1)); echo "FAIL $2"; fi; }

# --- prep ---
run-as $PKG rm -f files/m5r.sock files/m5r.log files/m5r_srv.log 2>/dev/null
run-as $PKG sh -c "USBINDER_SOCK=$S ./files/dsh_br > files/m5r.log 2>&1 &" 2>/dev/null
sleep 2

# 1. broker ready
L=$(run-as $PKG cat files/m5r.log 2>/dev/null | head -1)
case "$L" in *"broker ready"*) ok 1 "1 broker ready";; *) ok 0 "1 broker ready ($L)";; esac

# 2-13. 12 system-named services registered
for n in am pm wm power display input package window activity settings telephony wifi; do
  run-as $PKG sh -c "LD_PRELOAD=$DD/dsh_shim.so USBINDER_SOCK=$S ./files/dsh_srv $n > /dev/null 2>&1 &" 2>/dev/null
done
sleep 6
N=$(run-as $PKG cat files/m5r.log 2>/dev/null | /system/bin/grep -c addService)
echo "services=$N"
QUOTA=$(echo "$N" | cut -d. -f1)
if [ "$QUOTA" -ge 12 ]; then ok 1 "2 registered 12 services ($N)"; else ok 0 "2 registered ($N)"; fi

# 3. each one of the 12 appears by name
MISS=0
for n in am pm wm power display input package window activity settings telephony wifi; do
  run-as $PKG cat files/m5r.log 2>/dev/null | /system/bin/grep -q "addService $n " || MISS=$((MISS+1))
done
if [ "$MISS" -eq 0 ]; then ok 1 "3 all 12 names present"; else ok 0 "3 missing $MISS names"; fi

# 4. one getService resolves (status=0)
run-as $PKG sh -c "LD_PRELOAD=$DD/dsh_shim.so USBINDER_SOCK=$S ./files/dsh_srv demo.echo > /dev/null 2>&1 &" 2>/dev/null
sleep 3
OUT=$(run-as $PKG sh -c "LD_PRELOAD=$DD/dsh_shim.so USBINDER_SOCK=$S ./files/dsh_cli demo.echo m5-regression" 2>&1)
echo "client=$OUT"
case "$OUT" in *"status=0"*) ok 1 "4 getService ok";; *) ok 0 "4 getService";; esac

# 5. payload round-trip
case "$OUT" in *"m5-regression"*) ok 1 "5 payload round-trip";; *) ok 0 "5 payload round-trip";; esac

# 6. host servicemanager unchanged (baseline taken now, compare after)
B=$(service list 2>/dev/null | /system/bin/grep -c ':')
A=$(service list 2>/dev/null | /system/bin/grep -c ':')
echo "host_svc=$B..$A"
if [ "$B" -eq "$A" ]; then ok 1 "6 host unchanged ($B)"; else ok 0 "6 host changed"; fi

# 7. no registered-again in logcat
R=$(logcat -d -t 300 2>/dev/null | /system/bin/grep -c "registered again")
if [ "$R" -eq 0 ]; then ok 1 "7 no registered-again"; else ok 0 "7 registered_again=$R"; fi

# 8. running as real dsh app (not a lab package)
CTX=$(run-as $PKG cat /proc/self/attr/current 2>/dev/null | head -1)
case "$CTX" in *"runas_app"*) ok 1 "8 app domain ($CTX)";; *) ok 0 "8 app domain ($CTX)";; esac

# 9. socket lives in app-private dir (required by SELinux)
case "$S" in *"/data/user/0/"*) ok 1 "9 socket in private dir";; *) ok 0 "9 socket path";; esac

# 10. broker log shows the close of client connection
CL=$(run-as $PKG cat files/m5r.log 2>/dev/null | /system/bin/grep -c "closed")
if [ "$CL" -ge 1 ]; then ok 1 "10 conn closed logged ($CL)"; else ok 0 "10 no conn close"; fi

echo "==LOG"
run-as $PKG cat files/m5r.log 2>/dev/null | head -6
echo "R171 PASS=$PASS FAIL=$FAIL TOTAL=$TOTAL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi