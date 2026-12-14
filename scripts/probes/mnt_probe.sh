#!/system/bin/sh
L=/data/local/tmp/libdsh_alpine.so
R=/data/local/tmp/rootfs-x86
echo '==F1 vendor'
$L -m /vendor:/vendor $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /vendor 2>&1 | head -2'
echo '==F2 product'
$L -m /product:/product $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /product 2>&1 | head -2'
echo '==F3 data'
$L -m /data:/data $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /data 2>&1 | head -2'
echo '==F4 system_ext'
$L -m /system_ext:/system_ext $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /system_ext 2>&1 | head -2'
echo '==F5 no mount apex'
$L $R /lib/ld-musl-x86_64.so.1 /bin/sh -c 'ls /apex 2>&1 | head -2'
