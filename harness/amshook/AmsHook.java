import java.lang.reflect.*;

/**
 * 进程内假 AMS：把 ActivityManager 里的 IActivityManager 单例换成动态 Proxy，
 * 这样 ActivityThread 的 attachApplication 会直接调到我们自己的 Java 代码，
 * 我们能拿到真正的 IApplicationThread 对象（不用解析 binder 线格式）。
 */
public class AmsHook {
    static Object amSingleton;
    static long T0 = System.nanoTime();

    static long msSinceT0() { return (System.nanoTime() - T0) / 1000000L; }

    static long rssKb() {
        try {
            java.io.BufferedReader br = new java.io.BufferedReader(new java.io.FileReader("/proc/self/statm"));
            String line = br.readLine();
            br.close();
            String[] parts = line.trim().split("\\s+");
            return Long.parseLong(parts[1]) * 4L;   // 页 -> KB（4KB 页）
        } catch (Throwable t) { return -1; }
    }


    public static void main(String[] args) throws Exception {
        installProxy();
        // ★自采样：外部 shell 拿不到 app_process 的 pid（不同 Android 版本进程名/可见性都不同），
        //   所以压测采样放在进程内部：每 60 秒打一行 RSS。
        new Thread(new Runnable() {
            public void run() {
                try {
                    for (int i = 0; i < 40; i++) {
                        Thread.sleep(60000);
                        System.out.println("PERF soak min=" + (i + 1) + " rss=" + rssKb() + "KB t=" + msSinceT0() + "ms");
                    }
                } catch (Throwable t) { }
            }
        }).start();
        System.out.println("MAIN calling ActivityThread.main");
        Class<?> at = Class.forName("android.app.ActivityThread");
        Method m = at.getMethod("main", String[].class);
        m.invoke(null, (Object) new String[0]);
        System.out.println("MAIN returned (unexpected)");
    }

    static void installProxy() throws Exception {
        Class<?> amCls = Class.forName("android.app.ActivityManager");
        for (Field f : amCls.getDeclaredFields()) {
            if (!f.getType().getName().equals("android.util.Singleton")) continue;
            f.setAccessible(true);
            Object v = f.get(null);
            if (v == null) continue;
            amSingleton = v;
            System.out.println("SINGLETON_FIELD=" + f.getName());
            break;
        }
        if (amSingleton == null) { System.out.println("SINGLETON_NOT_FOUND"); return; }

        Class<?> iface = Class.forName("android.app.IActivityManager");
        Object proxy = Proxy.newProxyInstance(AmsHook.class.getClassLoader(), new Class<?>[]{iface}, new Handler());
        Field mi = Class.forName("android.util.Singleton").getDeclaredField("mInstance");
        mi.setAccessible(true);
        mi.set(amSingleton, proxy);
        System.out.println("PROXY_INSTALLED");
    }

    static class Handler implements InvocationHandler {
        @Override
        public Object invoke(Object p, Method m, Object[] a) throws Throwable {
            System.out.println("AMS_CALL " + m.getName() + " nargs=" + (a == null ? 0 : a.length));
            if (m.getName().equals("attachApplication") && a != null && a.length >= 1 && a[0] != null) {
                Object thread = a[0];
                System.out.println("PERF attach t=" + msSinceT0() + "ms rss=" + rssKb() + "KB");
                System.out.println("ATTACH impl=" + thread.getClass().getName());
                dumpCallbacks(thread);
                tryBind(thread);
            }
            Class<?> rt = m.getReturnType();
            if (!rt.isPrimitive()) return null;
            if (rt == boolean.class) return Boolean.FALSE;
            if (rt == int.class) return Integer.valueOf(0);
            if (rt == long.class) return Long.valueOf(0L);
            if (rt == short.class) return Short.valueOf((short) 0);
            if (rt == byte.class) return Byte.valueOf((byte) 0);
            if (rt == char.class) return Character.valueOf(' ');
            if (rt == float.class) return Float.valueOf(0f);
            if (rt == double.class) return Double.valueOf(0d);
            return null;
        }

        static Object defVal(Class<?> c) {
            if (c == boolean.class) return Boolean.FALSE;
            if (c == int.class) return Integer.valueOf(0);
            if (c == long.class) return Long.valueOf(0L);
            if (c == short.class) return Short.valueOf((short) 0);
            if (c == byte.class) return Byte.valueOf((byte) 0);
            if (c == char.class) return Character.valueOf(' ');
            if (c == float.class) return Float.valueOf(0f);
            if (c == double.class) return Double.valueOf(0d);
            return null;
        }

        /** 长期持有，防止 GC 关闭我们借用的 fd（fdsan 会报错） */
        static java.io.FileInputStream sKeepFdStream;

        void tryBind(Object thread) {
            try {
                Method bind = null;
                for (Method mm : thread.getClass().getMethods())
                    if (mm.getName().equals("bindApplication")) { bind = mm; break; }
                if (bind == null) { System.out.println("BIND_MISSING"); return; }
                Class<?>[] pt = bind.getParameterTypes();
                Object[] argv = new Object[pt.length];
                for (int i = 0; i < pt.length; i++) {
                    argv[i] = defVal(pt[i]);
                    String n = pt[i].getName();
                    if (n.equals("java.lang.String")) {
                        argv[i] = (i == 0) ? "harness" : "";
                    } else if (n.equals("android.content.pm.ApplicationInfo")) {
                        Class<?> aiC = Class.forName("android.content.pm.ApplicationInfo");
                        Object ai = aiC.getConstructor().newInstance();
                        String pkg = System.getenv("HAPP_PKG") != null ? System.getenv("HAPP_PKG") : "com.android.dreams.basic";
                        aiC.getField("packageName").set(ai, pkg);
                        aiC.getField("processName").set(ai, pkg);
                        String dir = System.getenv("HAPP_APK") != null ? System.getenv("HAPP_APK") : "/system/app/BasicDreams/BasicDreams.apk";
                        aiC.getField("sourceDir").set(ai, dir);
                        aiC.getField("publicSourceDir").set(ai, dir);
                        aiC.getField("dataDir").set(ai, "/data/local/tmp");
                        aiC.getField("uid").setInt(ai, 2000);
                        aiC.getField("targetSdkVersion").setInt(ai, 30);
                        String cls = System.getenv("HAPP_CLASS") != null ? System.getenv("HAPP_CLASS") : "MyApp";
                        aiC.getField("className").set(ai, cls);
                        for (String fn : new String[]{"disabledCompatChanges", "splitNames", "sharedLibraryFiles"}) {
                            try { aiC.getField(fn).set(ai, fn.equals("splitNames") ? new String[0] : (fn.equals("sharedLibraryFiles") ? new String[0] : new long[0])); }
                            catch (Throwable ig) { }
                        }
                        System.out.println("AI pkg=" + aiC.getField("packageName").get(ai)
                                + " cls=" + aiC.getField("className").get(ai)
                                + " src=" + aiC.getField("sourceDir").get(ai)
                                + " dataDir=" + aiC.getField("dataDir").get(ai));
                        argv[i] = ai;
                    } else if (n.equals("android.content.res.Configuration")) {
                        Class<?> cfg = Class.forName("android.content.res.Configuration");
                        Object sysCfg = android.content.res.Resources.getSystem().getConfiguration();
                        argv[i] = cfg.getConstructor(cfg).newInstance(sysCfg);
                    } else if (n.equals("java.util.Map")) {
                        argv[i] = new java.util.HashMap<String, Object>();
                    } else if (n.equals("android.os.Bundle")) {
                        argv[i] = android.os.Bundle.EMPTY;
                    } else if (n.endsWith("CompatibilityInfo")) {
                        Class<?> cc = Class.forName("android.content.res.CompatibilityInfo");
                        argv[i] = cc.getField("DEFAULT_COMPATIBILITY_INFO").get(null);
                    } else if (n.endsWith("ProviderInfoList")) {
                        Class<?> pl = Class.forName("android.content.pm.ProviderInfoList");
                        Method of = pl.getMethod("fromList", java.util.List.class);
                        argv[i] = of.invoke(null, new java.util.ArrayList<Object>());
                    } else if (pt[i] == long[].class || n.equals("[J")) {
                        argv[i] = new long[0];
                    } else if (pt[i] == java.io.FileDescriptor.class) {
                        // SDK 36 的 bindApplication 尾部多了 1 个 FileDescriptor（ApplicationSharedMemory 的来源）。
                        // 传 null → ApplicationSharedMemory.fromFileDescriptor 直接 NPE。
                        // 关键：不能借用别的 FileInputStream 的 fd —— 那个对象 finalize 时会 close(fd)，
                        // 触发 fdsan（expected to be unowned, actually owned by FileInputStream）。
                        // 正确做法：用 Os.open 拿一个「新开的、无 Java 所有者」的裸 fd。
                        java.io.FileDescriptor fd = null;
                        try {
                            // ApplicationSharedMemory 会对这个 fd 做 mmap，所以它必须是「可 mmap 的共享内存」，
                            // 普通文件//dev/null 会报 "Failed to mmap shared memory: No such device"。
                            // 用 memfd + ftruncate 造一块匿名共享内存给框架用（我们用不到它）。
                            fd = android.system.Os.memfd_create("dsh-asm", 0);
                            // SIGBUS BUS_ADRERR 说明「VMA 已映射但背后无页」——典型是 ftruncate 太小。
                            // OPPO 的 nativeGetOplusState 会读这块共享内存里的 feature 版本数组，
                            // 4KB 不够，给 1MB（虚拟内存，不占物理页直到被写）。
                            long ASM_SIZE = Long.parseLong(System.getenv("HAPP_ASM_SIZE") != null
                                    ? System.getenv("HAPP_ASM_SIZE") : "1048576");
                            android.system.Os.ftruncate(fd, ASM_SIZE);
                            System.out.println("FD_PREPARED memfd=" + fd + " size=" + ASM_SIZE);
                        } catch (Throwable t) {
                            System.out.println("FD_ALLOC_ERR " + t);
                            try { fd = android.system.Os.open("/dev/null", android.system.OsConstants.O_RDONLY, 0); } catch (Throwable t2) { }
                        }
                        argv[i] = fd;
                    }
                }
                injectLoadedApk(argv, pt);
                System.out.println("BIND invoke start (" + pt.length + " args)");
                bind.invoke(thread, argv);
                System.out.println("BIND returned OK t=" + msSinceT0() + "ms rss=" + rssKb() + "KB");
                new Thread(new Runnable() {
                    public void run() {
                        try {
                            long tApp = -1;
                            for (int k = 0; k < 1000; k++) {
                                Class<?> atq = Class.forName("android.app.ActivityThread");
                                Object cq = atq.getMethod("currentActivityThread").invoke(null);
                                java.lang.reflect.Field fq = atq.getDeclaredField("mInitialApplication");
                                fq.setAccessible(true);
                                if (fq.get(cq) != null) { tApp = msSinceT0(); break; }
                                Thread.sleep(5);
                            }
                            System.out.println("PERF app_ready t=" + tApp + "ms rss=" + rssKb() + "KB");
                            Thread.sleep(300);
                            Class<?> at = Class.forName("android.app.ActivityThread");
                            Object cur = at.getMethod("currentActivityThread").invoke(null);
                            Field f = at.getDeclaredField("mInitialApplication");
                            f.setAccessible(true);
                            Object app = f.get(cur);
                            System.out.println("APP_STATE initialApplication=" + app
                                    + (app != null ? " class=" + app.getClass().getName() : ""));
                            try {
                                Field fb = at.getDeclaredField("mBoundApplication");
                                fb.setAccessible(true);
                                Object ba = fb.get(cur);
                                if (ba != null) {
                                    Field fa = ba.getClass().getDeclaredField("appInfo");
                                    fa.setAccessible(true);
                                    Object ai2 = fa.get(ba);
                                    Class<?> aiC = ai2.getClass();
                                    System.out.println("CL " + dlInfo(ba));
                                    System.out.println("BOUND appInfo src=" + aiC.getField("sourceDir").get(ai2)
                                            + " pkg=" + aiC.getField("packageName").get(ai2)
                                            + " cls=" + aiC.getField("className").get(ai2)
                                            + " nativeLib=" + aiC.getField("nativeLibraryDir").get(ai2)
                                            + " publicSrc=" + aiC.getField("publicSourceDir").get(ai2));
                                }
                            } catch (Throwable t2) { System.out.println("BOUND_ERR " + t2); }
                            try {
                                // 用 framework 自己的 LoadedApk.makeApplication 创建我们自己的 Application
                                Class<?> at3 = Class.forName("android.app.ActivityThread");
                                Object cur3 = at3.getMethod("currentActivityThread").invoke(null);
                                Field fb3 = at3.getDeclaredField("mBoundApplication");
                                fb3.setAccessible(true);
                                Object ba3 = fb3.get(cur3);
                                if (ba3 != null) {
                                    Field fa3 = ba3.getClass().getDeclaredField("appInfo");
                                    fa3.setAccessible(true);
                                    android.content.pm.ApplicationInfo ai3 = new android.content.pm.ApplicationInfo((android.content.pm.ApplicationInfo) fa3.get(ba3));
                                    ai3.className = "MyApp";
                                    ai3.nativeLibraryDir = "/system/lib64";
                                    ai3.dataDir = "/data/local/tmp";
                                    ai3.flags |= 0x4; // FLAG_HAS_CODE
                                    Class<?> compatC3 = Class.forName("android.content.res.CompatibilityInfo");
                                    Object compat3 = compatC3.getField("DEFAULT_COMPATIBILITY_INFO").get(null);
                                    Class<?> lapk3 = Class.forName("android.app.LoadedApk");
                                    java.lang.reflect.Constructor<?> c3 = lapk3.getConstructor(at3,
                                            android.content.pm.ApplicationInfo.class, compatC3, ClassLoader.class,
                                            boolean.class, boolean.class, boolean.class);
                                    Object l3 = c3.newInstance(cur3, ai3, compat3, AmsHook.class.getClassLoader(),
                                            Boolean.FALSE, Boolean.TRUE, Boolean.FALSE);
                                    Method mk = lapk3.getMethod("makeApplication", boolean.class, Class.forName("android.app.Instrumentation"));
                                    Object app3 = mk.invoke(l3, Boolean.FALSE, null);
                                    if (app3 != null) {
                                        ((android.app.Application) app3).onCreate();
                                        System.out.println("MYAPP_ONCREATE_CALLED");
                                    }
                                    System.out.println("MYAPP_INSTANCE " + app3 + " class=" + (app3 != null ? app3.getClass().getName() : "null")
                                            + " pkg=" + (app3 != null ? ((android.content.Context) app3).getPackageName() : "-"));
                                }
                            } catch (Throwable t4) {
                                Throwable c4 = (t4 instanceof InvocationTargetException) ? ((InvocationTargetException) t4).getTargetException() : t4;
                                System.out.println("MYAPP_ERR " + c4);
                                StackTraceElement[] st4 = c4.getStackTrace();
                                for (int i = 0; i < st4.length && i < 8; i++) System.out.println("  at " + st4[i]);
                                Throwable cause4 = c4.getCause();
                                if (cause4 != null) {
                                    System.out.println("MYAPP_CAUSE " + cause4);
                                    StackTraceElement[] cs = cause4.getStackTrace();
                                    for (int i = 0; i < cs.length && i < 6; i++) System.out.println("  c at " + cs[i]);
                                }
                            }
                            try {
                                if (app != null) {
                                    Class<?> ac = Class.forName("android.content.ContextWrapper");
                                    android.content.Context ctx = (android.content.Context) app;
                                    System.out.println("APP_CTX pkg=" + ctx.getPackageName()
                                            + " res=" + ctx.getResources());
                                    int id = ctx.getResources().getIdentifier("app_name", "string", "com.android.dreams.basic");
                                    System.out.println("APP_CTX app_name id=0x" + Integer.toHexString(id)
                                            + " value=" + (id != 0 ? ctx.getResources().getString(id) : "n/a"));
                                }
                            } catch (Throwable t3) { System.out.println("APP_CTX_ERR " + t3); }
                        } catch (Throwable t) {
                            System.out.println("APP_STATE_ERR " + t);
                        }
                    }
                }).start();
            } catch (Throwable t) {
                Throwable c = (t instanceof InvocationTargetException) ? ((InvocationTargetException) t).getTargetException() : t;
                System.out.println("BIND ERR " + c);
                StackTraceElement[] st = c.getStackTrace();
                for (int i = 0; i < st.length && i < 12; i++) System.out.println("  at " + st[i]);
                Throwable cause = c.getCause();
                if (cause != null) { System.out.println("BIND CAUSE " + cause); }
            }
        }

        static void injectLoadedApk(Object[] argv, Class<?>[] pt) {
            try {
                android.content.pm.ApplicationInfo ai = null;
                Object compat = null;
                for (int i = 0; i < pt.length; i++) {
                    if (argv[i] instanceof android.content.pm.ApplicationInfo) ai = (android.content.pm.ApplicationInfo) argv[i];
                    if (pt[i].getName().equals("android.content.res.CompatibilityInfo")) compat = argv[i];
                }
                if (ai == null || compat == null) { System.out.println("LOADEDAPK_SKIP"); return; }
                Class<?> at = Class.forName("android.app.ActivityThread");
                Object cur = at.getMethod("currentActivityThread").invoke(null);
                Class<?> lapk = Class.forName("android.app.LoadedApk");
                Class<?> compatC = Class.forName("android.content.res.CompatibilityInfo");
                java.lang.reflect.Constructor<?> ctor = lapk.getConstructor(at,
                        android.content.pm.ApplicationInfo.class, compatC, ClassLoader.class,
                        boolean.class, boolean.class, boolean.class);
                Object loaded = ctor.newInstance(cur, ai, compat, AmsHook.class.getClassLoader(),
                        Boolean.FALSE, Boolean.TRUE, Boolean.FALSE);
                Field mp = at.getDeclaredField("mPackages");
                mp.setAccessible(true);
                Object map = mp.get(cur);
                Method put = map.getClass().getMethod("put", Object.class, Object.class);
                put.invoke(map, ai.packageName, new java.lang.ref.WeakReference<Object>(loaded));
                System.out.println("LOADEDAPK_INJECTED pkg=" + ai.packageName + " includeCode=true baseLoader=ours");
            } catch (Throwable t) {
                System.out.println("LOADEDAPK_ERR " + t);
            }
        }

        static String dlInfo(Object ba) {
            try {
                Field fi = ba.getClass().getDeclaredField("info");
                fi.setAccessible(true);
                Object loadedApk = fi.get(ba);
                if (loadedApk == null) return "info=null";
                java.lang.reflect.Method m = loadedApk.getClass().getMethod("getClassLoader");
                ClassLoader cl = (ClassLoader) m.invoke(loadedApk);
                StringBuilder sb = new StringBuilder("loadedApk.cl=" + cl + " parent=" + (cl != null ? cl.getParent() : null));
                for (String fn : new String[]{"mAppDir", "mResDir", "mDataDir", "mIncludeCode", "mClassLoader", "mApplicationInfo"}) {
                    try {
                        Field f2 = loadedApk.getClass().getDeclaredField(fn);
                        f2.setAccessible(true);
                        Object v = f2.get(loadedApk);
                        if (v instanceof android.content.pm.ApplicationInfo) {
                            android.content.pm.ApplicationInfo a2 = (android.content.pm.ApplicationInfo) v;
                            sb.append(" | ").append(fn).append("=").append(a2.packageName)
                              .append("/src=").append(a2.sourceDir).append("/flags=0x").append(Integer.toHexString(a2.flags));
                        } else {
                            sb.append(" | ").append(fn).append("=").append(v);
                        }
                    } catch (Throwable t) { sb.append(" | ").append(fn).append("=<").append(t.getClass().getSimpleName()).append(">"); }
                }
                return sb.toString();
            } catch (Throwable t) { return "dlInfo err " + t; }
        }

        void dumpCallbacks(Object thread) {
            try {
                for (Method mm : thread.getClass().getMethods()) {
                    String n = mm.getName();
                    if (n.equals("bindApplication") || n.equals("scheduleTransaction") || n.equals("asBinder")) {
                        StringBuilder sb = new StringBuilder("CB_METHOD " + mm.getName() + " params=" + mm.getParameterCount() + " (");
                        for (Class<?> pt : mm.getParameterTypes()) sb.append(pt.getSimpleName()).append(",");
                        sb.append(")");
                        System.out.println(sb);
                    }
                }
                Method asBinder = thread.getClass().getMethod("asBinder");
                Object b = asBinder.invoke(thread);
                System.out.println("CB_ASBINDER " + b);
                // R224：本地 Binder 对象上直接取描述符（同进程，transact 直落 onTransact，不走 IPC）
                try {
                    Method gid = b.getClass().getMethod("getInterfaceDescriptor");
                    Object desc = gid.invoke(b);
                    System.out.println("CB_DESC " + desc);
                } catch (Throwable t2) {
                    System.out.println("CB_DESC_ERR " + t2);
                }
                // R224：再用 Binder.queryLocalInterface 反查，确认本地对象就是 IApplicationThread
                try {
                    Class<?> binderCls = Class.forName("android.os.Binder");
                    Method qli = binderCls.getDeclaredMethod("queryLocalInterface", String.class);
                    qli.setAccessible(true);
                    Object iface = qli.invoke(b, "android.app.IApplicationThread");
                    System.out.println("CB_QLI " + (iface == null ? "null" : iface.getClass().getName()));
                } catch (Throwable t3) {
                    System.out.println("CB_QLI_ERR " + t3);
                }
            } catch (Throwable t) {
                System.out.println("CB_DUMP_ERR " + t);
            }
        }
    }
}
