#!/data/local/tmp/rootfs-x86/bin/busybox sh
# 在容器 guest 内跑：SQLite 冒烟（建表/插入/查询）
/bin/busybox rm -f /tmp/t.db
/usr/bin/sqlite3 /tmp/t.db 'create table t(id integer primary key, name text);'
/usr/bin/sqlite3 /tmp/t.db "insert into t(name) values('alpha'),('beta');"
echo -n "COUNT="
/usr/bin/sqlite3 /tmp/t.db 'select count(*) from t;'
echo -n "NAMES="
/usr/bin/sqlite3 /tmp/t.db 'select name from t order by id;' | /bin/busybox tr '\n' ','
echo
echo -n "FILE="
/bin/busybox ls -l /tmp/t.db
