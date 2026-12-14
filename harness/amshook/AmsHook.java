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
        // R233：主线程里执行 ClientTransaction 时若抛异常，默认会打死进程；
        // 装一个兜底处理器把异常打出来，否则我们只能看到「mActivities 空」却不知道为什么。
        Thread.setDefaultUncaughtExceptionHandler(new Thread.UncaughtExceptionHandler() {
            public void uncaughtException(Thread th, Throwable t) {
                System.out.println("MAIN_THREAD_UNCAUGHT in " + th.getName() + ": " + t);
                StackTraceElement[] st = t.getStackTrace();
                for (int i = 0; i < st.length && i < 12; i++) System.out.println("  mu at " + st[i]);
                Throwable c = t.getCause();
                if (c != null) System.out.println("  mu cause " + c);
            }
        });
        // IWindowManager_PATCHED: Activity.onCreate 会调用 IWindowManager.hasNavigationBar(int)，
        // 假 AMS 进程里它为 null 会 NPE。用动态 Proxy 给一个「无害默认值」。
        try {
            Class<?> wmgC = Class.forName("android.view.WindowManagerGlobal");
            java.lang.reflect.Field swm = null;
            for (java.lang.reflect.Field f : wmgC.getDeclaredFields()) {
                if (f.getName().equals("sWindowManagerService")) { swm = f; break; }
            }
            if (swm != null) {
                swm.setAccessible(true);
                Class<?> iwmC = Class.forName("android.view.IWindowManager");
                Object proxy = java.lang.reflect.Proxy.newProxyInstance(
                        AmsHook.class.getClassLoader(), new Class<?>[]{ iwmC },
                        new java.lang.reflect.InvocationHandler() {
                            public Object invoke(Object p0, java.lang.reflect.Method m, Object[] a) {
                                Class<?> rt = m.getReturnType();
                                System.out.println("WM_CALL " + m.getName() + " params=" + m.getParameterCount());
                                if (rt == boolean.class) return Boolean.FALSE;
                                if (rt == int.class) return Integer.valueOf(0);
                                if (rt == long.class) return Long.valueOf(0L);
                                if (rt == float.class) return Float.valueOf(0f);
                                if (rt == void.class) return null;
                                return null;
                            }
                        });
                swm.set(null, proxy);
                System.out.println("WM_PROXY installed proxy=" + proxy);
            } else {
                System.out.println("WM_PROXY sWindowManager field not found");
            }
        } catch (Throwable twm) {
            System.out.println("WM_PROXY ERR " + twm);
        }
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
            // ★ getContentProvider 不能返回 null：Activity onCreate 里 ContentResolver
            //   会直接调 IContentProvider.call(...)，null 就是
            //   "Attempt to invoke interface method … on a null object reference"（R233 卡点）。
            //   这里给一个「什么都不做」的桩，让 onCreate 能继续往下走。
            if (m.getName().startsWith("getContentProvider")) {
                Object holder = stubProviderHolder(a);
                if (holder != null) {
                    System.out.println("AMS_CPH stub for " + m.getName());
                    return holder;
                }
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

        /** 构造一个 ContentProviderHolder，其 provider 是无副作用的 IContentProvider 桩。 */
        static Object stubProviderHolder(Object[] a) {
            try {
                String auth = "dsh.stub";
                for (Object o : a) if (o instanceof String) { auth = (String) o; break; }

                Class<?> pi = Class.forName("android.content.pm.ProviderInfo");
                Object info = pi.getConstructor().newInstance();
                java.lang.reflect.Field fp = pi.getField("packageName");
                fp.set(info, "dsh.stub");
                java.lang.reflect.Field fn = pi.getField("name");
                fn.set(info, "dsh.stub.Provider");
                java.lang.reflect.Field fa = pi.getField("authority");
                fa.set(info, auth);
                Class<?> aic = Class.forName("android.content.pm.ApplicationInfo");
                Object ai = aic.getConstructor().newInstance();
                aic.getField("packageName").set(ai, "dsh.stub");
                pi.getField("applicationInfo").set(info, ai);

                Class<?> cph = Class.forName("android.app.ContentProviderHolder");
                Object holder = cph.getConstructor(pi).newInstance(info);

                Class<?> icp = Class.forName("android.content.IContentProvider");
                Object prov = java.lang.reflect.Proxy.newProxyInstance(
                        AmsHook.class.getClassLoader(), new Class<?>[]{icp},
                        new java.lang.reflect.InvocationHandler() {
                            @Override public Object invoke(Object pp, Method mm, Object[] aa) {
                                System.out.println("CP_CALL " + mm.getName());
                                return defVal(mm.getReturnType());
                            }
                        });
                cph.getField("provider").set(holder, prov);
                cph.getField("noReleaseNeeded").setBoolean(holder, true);
                return holder;
            } catch (Throwable t) {
                System.out.println("AMS_CPH_ERR " + t);
                return null;
            }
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


        /** 构造 LaunchActivityItem（SDK36 有两个构造器：22 参 与 24 参；先用 22 参） */
        static Object buildLaunchItem(android.os.IBinder token) {
            try {
                Class<?> lai = Class.forName("android.app.servertransaction.LaunchActivityItem");
                Constructor<?>[] ks = lai.getDeclaredConstructors();
                for (Constructor<?> k : ks) {
                    k.setAccessible(true);
                    Class<?>[] pt = k.getParameterTypes();
                    // ★ 必须用 24 参构造器：22 参那个是「重建 Activity」用的，
                    //   Intent / ActivityInfo 为 null（探针实测 item 打出来 intent=null,info=null）。
                    if (pt.length == 24) {
                        Object[] a = new Object[24];
                        for (int i = 0; i < 24; i++) a[i] = defFor(pt[i], i);
                        // 显式放 Intent 与 ActivityInfo（构造器签名里分别是 #1 与 #3）
                        // ★ 必须指向「真的有 <activity> 的 APK」。BasicDreams 只有 <service>，用它投递必然失败。
                        String actApk = System.getenv("HAPP_ACT_APK") != null
                                ? System.getenv("HAPP_ACT_APK") : "/system/app/EasterEgg/EasterEgg.apk";
                        // ★包名不再靠 APK 里是否含 "EasterEgg" 猜：那样任何别的 APK 都会被
                        //   映射成 com.android.dreams.basic（真机重跑 CaptivePortal 时踩到，
                        //   intent 被打成 com.android.dreams.basic/.Colors，等于没换对象）。
                        //   优先用 HAPP_ACT_PKG 显式指定，否则从 APK 路径倒数第二段推导。
                        String actPkg = System.getenv("HAPP_ACT_PKG");
                        if (actPkg == null || actPkg.length() == 0) {
                            String p2 = actApk.replace('\\', '/');
                            int slash = p2.lastIndexOf('/');
                            String dir = slash > 0 ? p2.substring(0, slash) : p2;
                            int slash2 = dir.lastIndexOf('/');
                            actPkg = slash2 >= 0 ? dir.substring(slash2 + 1) : "com.android.egg";
                            if (actPkg.equals("EasterEgg")) actPkg = "com.android.egg";
                        }
                        String actCls = System.getenv("HAPP_ACT_CLS");
                        if (actCls == null || actCls.length() == 0) {
                            if (actPkg.equals("com.android.egg")) {
                                actCls = "com.android.egg.landroid.MainActivity";
                            } else {
                                // 别的 APK 猜不出类名 —— 显式提示，不要静默用错类
                                System.out.println("LAUNCH_WARN HAPP_ACT_CLS not set for pkg=" + actPkg);
                                actCls = actPkg + ".MainActivity";
                            }
                        }
                        android.content.Intent in = new android.content.Intent();
                        in.setClassName(actPkg, actCls);
                        android.content.pm.ActivityInfo ai = new android.content.pm.ActivityInfo();
                        ai.packageName = actPkg;
                        ai.name = actCls;
                        ai.applicationInfo = new android.content.pm.ApplicationInfo();
                        ai.applicationInfo.packageName = actPkg;
                        ai.applicationInfo.sourceDir = actApk;
                        ai.applicationInfo.publicSourceDir = actApk;
                        ai.applicationInfo.dataDir = "/data/local/tmp";
                        ai.applicationInfo.uid = 2000;
                        ai.exported = true;
                        for (int i = 0; i < 24; i++) {
                            if (pt[i] == android.content.Intent.class) a[i] = in;
                            else if (pt[i] == android.content.pm.ActivityInfo.class) a[i] = ai;
                            else if (pt[i] == android.os.IBinder.class && a[i] == null) a[i] = token;
                        }
                        System.out.println("LAUNCH ctor24 ok intent=" + in + " info=" + ai.name);
                        return k.newInstance(a);
                    }
                }
            } catch (Throwable t) {
                Throwable c = (t instanceof InvocationTargetException) ? ((InvocationTargetException) t).getTargetException() : t;
                System.out.println("LAUNCH_BUILD_ERR " + c);
                StackTraceElement[] st = c.getStackTrace();
                for (int i = 0; i < st.length && i < 8; i++) System.out.println("  lb at " + st[i]);
            }
            return null;
        }

        static Object defFor(Class<?> c, int idx) {
            if (c == int.class) return Integer.valueOf(idx == 0 ? 0 : 0);
            if (c == boolean.class) return Boolean.FALSE;
            if (c == long.class) return Long.valueOf(0L);
            if (c == float.class) return Float.valueOf(0f);
            if (c == android.content.Intent.class) {
                android.content.Intent in = new android.content.Intent();
                in.setClassName("com.android.dreams.basic", "com.android.dreams.basic.Colors");
                return in;
            }
            if (c == android.content.pm.ActivityInfo.class) {
                try {
                    android.content.pm.ActivityInfo ai = new android.content.pm.ActivityInfo();
                    ai.packageName = "com.android.dreams.basic";
                    ai.name = "com.android.dreams.basic.Colors";
                    ai.applicationInfo = new android.content.pm.ApplicationInfo();
                    ai.applicationInfo.packageName = "com.android.dreams.basic";
                    ai.applicationInfo.sourceDir = "/system/app/BasicDreams/BasicDreams.apk";
                    ai.applicationInfo.publicSourceDir = "/system/app/BasicDreams/BasicDreams.apk";
                    ai.exported = true;
                    return ai;
                } catch (Throwable t) { return null; }
            }
            if (c == android.content.res.Configuration.class) {
                return new android.content.res.Configuration(android.content.res.Resources.getSystem().getConfiguration());
            }
            if (c == java.util.List.class) return new java.util.ArrayList<Object>();
            // ★ LaunchActivityItem(24 参) 会把 ActivityWindowInfo 拷一份，
            //   传 null 会在 ActivityWindowInfo.set() 里 NPE（探针实测）。
            if (c.getName().equals("android.window.ActivityWindowInfo")) {
                try {
                    Object awi = c.getConstructor().newInstance();
                    return awi;
                } catch (Throwable t) {
                    System.out.println("AWI_ERR " + t);
                    return null;
                }
            }
            if (c == java.lang.String.class) return "unknown";
            return null;
        }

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
                        // ── R233：尝试真的投递一次 LaunchActivityItem，看能走到哪一步 ──
                        // 目的不是「把 Activity 显示出来」（那需要 WMS），而是把失败点从
                        // 「没有 AMS 给的 IBinder token」推进到下一个真实墙上。
                        try {
                            Class<?> at2 = Class.forName("android.app.ActivityThread");
                            Object cur2 = at2.getMethod("currentActivityThread").invoke(null);
                            Object binderObj = null;
                            for (java.lang.reflect.Field fb : at2.getDeclaredFields()) {
                                if (fb.getType().getName().equals("android.app.ActivityThread$ApplicationThread")) {
                                    fb.setAccessible(true);
                                    binderObj = fb.get(cur2);
                                    break;
                                }
                            }
                            System.out.println("LAUNCH appThread=" + binderObj);
                            if (binderObj != null) {
                                Class<?> cti = Class.forName("android.app.servertransaction.ClientTransaction");
                                // SDK36 没有 obtain 静态方法；正路是用 public 构造器 ClientTransaction(IApplicationThread)
                                Object tx = cti.getConstructor(Class.forName("android.app.IApplicationThread"))
                                        .newInstance(binderObj);
                                // token 用我们自己的 Binder —— 正面应对「没有 AMS 给的 IBinder token」那堵墙
                                android.os.IBinder token = new android.os.Binder();
                                TOKEN = token;
                                TOKEN2 = new android.os.Binder();
                                System.out.println("LAUNCH tx=" + tx + " token=" + token);
                                Object item = buildLaunchItem(token);
                                if (item != null) {
                                    // addCallback 是 private（探针实测），必须 setAccessible
                                    Method addCb = cti.getDeclaredMethod("addCallback",
                                            Class.forName("android.app.servertransaction.ClientTransactionItem"));
                                    addCb.setAccessible(true);
                                    addCb.invoke(tx, item);
                                    System.out.println("LAUNCH item added " + item);
                                    // ==== R233 第四层：查 ActivityThread 的内部状态，找出 mActivities 为何不生成 ====
                                    try {
                                        java.lang.reflect.Field fi = at2.getDeclaredField("mInstrumentation");
                                        fi.setAccessible(true);
                                        System.out.println("LAUNCH mInstrumentation=" + fi.get(cur2));
                                        java.lang.reflect.Field fap = at2.getDeclaredField("mInitialApplication");
                                        fap.setAccessible(true);
                                        System.out.println("LAUNCH mInitialApplication=" + fap.get(cur2));
                                        Object sysCl = at2.getMethod("getSystemContext").invoke(cur2);
                                        System.out.println("LAUNCH systemContext=" + sysCl);
                                        java.lang.reflect.Field fh = at2.getDeclaredField("mH");
                                        fh.setAccessible(true);
                                        System.out.println("LAUNCH mH=" + fh.get(cur2));
                                        // mH 是否还有未处理消息（队列里有没有东西）
                                        Object h = fh.get(cur2);
                                        java.lang.reflect.Field mq = h.getClass().getSuperclass().getDeclaredField("mQueue");
                                        mq.setAccessible(true);
                                        Object q = mq.get(h);
                                        System.out.println("LAUNCH mQueue=" + q);
                                    try {
                                        java.lang.reflect.Field fpk = at2.getDeclaredField("mPackages");
                                        fpk.setAccessible(true);
                                        Object pk = fpk.get(cur2);
                                        System.out.println("LAUNCH mPackages=" + pk);
                                        if (pk instanceof java.util.Map) {
                                            java.util.Map<?,?> pm = (java.util.Map<?,?>) pk;
                                            System.out.println("LAUNCH mPackages size=" + pm.size());
                                            for (Object k : pm.keySet()) {
                                                Object v = pm.get(k);
                                                Object real = (v instanceof java.lang.ref.WeakReference) ? ((java.lang.ref.WeakReference<?>) v).get() : v;
                                                System.out.println("LAUNCH pkg " + k + " -> " + real);
                                            }
                                        }
                                        java.lang.reflect.Field fpi = at2.getDeclaredField("mBoundApplication");
                                        fpi.setAccessible(true);
                                        Object ba = fpi.get(cur2);
                                        System.out.println("LAUNCH mBoundApplication=" + ba);
                                        if (ba != null) {
                                            java.lang.reflect.Field finfo = ba.getClass().getDeclaredField("info");
                                            finfo.setAccessible(true);
                                            Object lap = finfo.get(ba);
                                            System.out.println("LAUNCH ba.info=" + lap);
                                            try {
                                                Object ours = null;
                                                java.lang.reflect.Field fpk2 = at2.getDeclaredField("mPackages");
                                                fpk2.setAccessible(true);
                                                Object pk2 = fpk2.get(cur2);
                                                if (pk2 instanceof java.util.Map) {
                                                    Object v2 = ((java.util.Map<?,?>) pk2).get("com.android.dreams.basic");
                                                    ours = (v2 instanceof java.lang.ref.WeakReference) ? ((java.lang.ref.WeakReference<?>) v2).get() : v2;
                                                }
                                                System.out.println("LAUNCH ours=" + ours + " framework=" + lap);
                                                if (ours != null && ours != lap) {
                                                    finfo.set(ba, ours);
                                                                    System.out.println("LAUNCH ba.info REPLACED with ours (includeCode=true)");
                                                    // 最小区分实验：直接让 Instrumentation 造一个 Activity 实例，
                                                    // 判断卡点到底是「类加载/实例化」还是「框架流程没走到」
                                                    // ★ 必须在主线程调 newActivity（否则 Activity 构造里的 Handler 报
                                                    //   "Can't create handler inside thread that has not called Looper.prepare()"）
                                                    try {
                                                        final Object inst = fi.get(cur2);
                                                        final Class<?> instrC = Class.forName("android.app.Instrumentation");
                                                        final Method mA = instrC.getMethod("newActivity",
                                                                ClassLoader.class, String.class, android.content.Intent.class);
                                                        // ★ 根因：AmsHook.class.getClassLoader() 的 DexPathList 只有 amshook.dex，
                                                        //   没有 APK —— Activity 类加载不到。
                                                        //   造一个真 PathClassLoader：APK 在前（applicationInfo.sourceDir），我们的 dex 在后。
                                                        // ★ BasicDreams 里根本没有 <activity>（只有 <service name=Colors>，继承 DreamService），
                                                        //   所以必须换一个真有 Activity 的 APK。EasterEgg 有 com.android.egg.landroid.MainActivity。
                                                        String apkPath = System.getenv("HAPP_ACT_APK") != null
                                                                ? System.getenv("HAPP_ACT_APK")
                                                                : "/system/app/EasterEgg/EasterEgg.apk";
                                                        String actCls = System.getenv("HAPP_ACT_CLS") != null
                                                                ? System.getenv("HAPP_ACT_CLS")
                                                                : "com.android.egg.landroid.MainActivity";
                                                        ClassLoader cl2 = new dalvik.system.PathClassLoader(
                                                                apkPath, ClassLoader.getSystemClassLoader());
                                                        final ClassLoader fcl = cl2;
                                                        final String factCls = actCls;
                                                        // ★包名优先取 HAPP_ACT_PKG：原来只有「APK 路径含某个关键字」的四条
                                                        //   硬编码分支，别的 APK（例如我们自己的 app.dsh.runtime）全部落到
                                                        //   com.android.egg —— 于是探针日志里的 pkg 是错的，证据不可归因。
                                                        String fpkgTmp = System.getenv("HAPP_ACT_PKG");
                                                        if (fpkgTmp == null || fpkgTmp.length() == 0) {
                                                            fpkgTmp = "com.android.egg";
                                                            if (apkPath.contains("CaptivePortalLogin")) fpkgTmp = "com.android.captiveportallogin";
                                                            else if (apkPath.contains("Traceur")) fpkgTmp = "com.android.traceur";
                                                            else if (apkPath.contains("SimAppDialog")) fpkgTmp = "com.android.simappdialog";
                                                            else if (apkPath.contains("dreams")) fpkgTmp = "com.android.dreams.basic";
                                                            else if (apkPath.contains("/data/app/")) {
                                                                // 第三级：从安装路径剥离包名。
                                                                //   /data/app/~~X/app.dsh.runtime-<hash>[-<hash>]/base.apk
                                                                //   → 取目录名里第一个含 '.' 的 '-' 段。
                                                                String qq = apkPath.replace('\\', '/');
                                                                int s1 = qq.lastIndexOf('/');
                                                                String d1 = s1 > 0 ? qq.substring(0, s1) : qq;
                                                                int s2 = d1.lastIndexOf('/');
                                                                String lf = s2 >= 0 ? d1.substring(s2 + 1) : d1;
                                                                int dsh = lf.indexOf('-');
                                                                String hd = dsh > 0 ? lf.substring(0, dsh) : lf;
                                                                if (hd.indexOf('.') > 0) fpkgTmp = hd;
                                                            }
                                                        }
                                                        final String fpkg = fpkgTmp;
                                                        // ★推导未命中时必须吵：落到默认 com.android.egg 意味着日志里的 pkg
                                                        //   是不可信的（12-11 前就是这样，探针报告写成 egg 才暴露）。
                                                        if (System.getenv("HAPP_ACT_PKG") == null
                                                                && fpkg.equals("com.android.egg")
                                                                && !apkPath.contains("EasterEgg")) {
                                                            System.out.println("LAUNCH_PKG_WARN unresolved apk=" + apkPath
                                                                    + " defaulting to com.android.egg (set HAPP_ACT_PKG)");
                                                        }
                                                        System.out.println("LAUNCH_PKG resolved=" + fpkg + " from apk=" + apkPath);
                                                        final java.util.concurrent.CountDownLatch l2 =
                                                                new java.util.concurrent.CountDownLatch(1);
                                                        android.os.Handler mh2 = new android.os.Handler(android.os.Looper.getMainLooper());
                                                        mh2.post(new Runnable() {
                                                            public void run() {
                                                                for (int li = 0; li < 2; li++) {
                                                                try {
                                                                    // A→B：第二次可用 HAPP_ACT2_CLS 换一个类（同 APK 内），
                                                                    // 这样两次启动就是两个不同 Activity，而不是同一个类起两遍。
                                                                    String clsUse = factCls;
                                                                    String pkgUse = fpkg;
                                                                    if (li == 1) {
                                                                        String c2 = System.getenv("HAPP_ACT2_CLS");
                                                                        if (c2 != null && c2.length() > 0) clsUse = c2;
                                                                        String p2 = System.getenv("HAPP_ACT2_PKG");
                                                                        if (p2 != null && p2.length() > 0) pkgUse = p2;
                                                                    }
                                                                    Object act = mA.invoke(inst, fcl, clsUse,
                                                                            android.content.Intent.makeMainActivity(
                                                                                    new android.content.ComponentName(pkgUse, clsUse)));
                                                                    System.out.println("LAUNCH_NEWACT" + li + " ok " + act + " class=" + (act != null ? act.getClass().getName() : "null"));
                                                                    // 直接反射调 handleLaunchActivity，绕开 TransactionExecutor
                                                                    try {
                                                                        Class<?> atx = Class.forName("android.app.ActivityThread");
                                                                        Class<?> recC = Class.forName("android.app.ActivityThread$ActivityClientRecord");
                                                                        Object rec = recC.getDeclaredConstructor().newInstance();
                                                                        java.lang.reflect.Field ftok = recC.getDeclaredField("token");
                                                                        ftok.setAccessible(true);
                                                                        ftok.set(rec, (li == 0) ? TOKEN : TOKEN2);
                                                                        // intent 是 package-private（探针实测），getField 只找 public → NoSuchFieldException
                                                                        java.lang.reflect.Field fint = recC.getDeclaredField("intent");
                                                                        fint.setAccessible(true);
                                                                        fint.set(rec, android.content.Intent.makeMainActivity(
                                                                                new android.content.ComponentName(fpkg, factCls)));
                                                                        java.lang.reflect.Field finf = recC.getDeclaredField("activityInfo");
                                                                        finf.setAccessible(true);
                                                                        String apkForRec2 = System.getenv("HAPP_ACT_APK") != null
                                                                                ? System.getenv("HAPP_ACT_APK")
                                                                                : "/system/app/EasterEgg/EasterEgg.apk";
                                                                        android.content.pm.ActivityInfo ai2 = new android.content.pm.ActivityInfo();
                                                                        ai2.packageName = fpkg;
                                                                        ai2.name = factCls;
                                                                        ai2.applicationInfo = new android.content.pm.ApplicationInfo();
                                                                        ai2.applicationInfo.packageName = fpkg;
                                                                        ai2.applicationInfo.sourceDir = apkForRec2;
                                                                        ai2.applicationInfo.publicSourceDir = apkForRec2;
                                                                        finf.set(rec, ai2);
                                                                        java.lang.reflect.Field fpkg2 = recC.getDeclaredField("packageInfo");
                                                                        fpkg2.setAccessible(true);
                                                                        try {
                                                                            java.lang.reflect.Field fpk3 = at2.getDeclaredField("mPackages");
                                                                            fpk3.setAccessible(true);
                                                                            Object mk = fpk3.get(cur2);
                                                                            if (mk instanceof java.util.Map) {
                                                                                Object v3 = ((java.util.Map<?,?>) mk).get(fpkg);
                                                                                Object real3 = (v3 instanceof java.lang.ref.WeakReference) ? ((java.lang.ref.WeakReference<?>) v3).get() : v3;
                                                                                fpkg2.set(rec, real3);
                                                                            }
                                                                        } catch (Throwable ig3) { System.out.println("HLA_PKG_ERR " + ig3); }
                                                                        // ★ mPackages 里只有 dreams.basic，没有 egg → rec.packageInfo 为 null。
                                                                        //   performLaunchActivity 需要一个「类加载器能装 APK」的 LoadedApk，这里直接造一个。
                                                                        try {
                                                                            Class<?> lapkC = Class.forName("android.app.LoadedApk");
                                                                            Class<?> compatC2 = Class.forName("android.content.res.CompatibilityInfo");
                                                                            Object compat2 = compatC2.getField("DEFAULT_COMPATIBILITY_INFO").get(null);
                                                                            android.content.pm.ApplicationInfo aiE = ai2.applicationInfo;
                                                                            aiE.dataDir = "/data/local/tmp";
                                                                            aiE.nativeLibraryDir = "/system/lib64";
                                                                            aiE.flags |= 0x4;
                                                                            String apkForRec = System.getenv("HAPP_ACT_APK") != null
                                                                                    ? System.getenv("HAPP_ACT_APK")
                                                                                    : "/system/app/EasterEgg/EasterEgg.apk";
                                                                            ClassLoader clE = new dalvik.system.PathClassLoader(
                                                                                    apkForRec,
                                                                                    ClassLoader.getSystemClassLoader());
                                                                            java.lang.reflect.Constructor<?> cE = lapkC.getConstructor(
                                                                                    Class.forName("android.app.ActivityThread"),
                                                                                    android.content.pm.ApplicationInfo.class, compatC2,
                                                                                    ClassLoader.class, boolean.class, boolean.class, boolean.class);
                                                                            Object lapE = cE.newInstance(cur2, aiE, compat2, clE,
                                                                                    Boolean.FALSE, Boolean.TRUE, Boolean.FALSE);
                                                                            fpkg2.set(rec, lapE);
                                                                            System.out.println("HLA rec.packageInfo SET " + lapE);
                                                                        } catch (Throwable ig4) { System.out.println("HLA_PKG_SET_ERR " + ig4); }
                                                                        System.out.println("HLA rec.packageInfo=" + fpkg2.get(rec));
                                                                        System.out.println("HLA record=" + rec);
                                                                        Method hla = null;
                                                                        for (Method mm2 : atx.getDeclaredMethods()) {
                                                                            if (mm2.getName().equals("handleLaunchActivity")) { hla = mm2; break; }
                                                                        }
                                                                        if (hla == null) { System.out.println("HLA_MISSING"); }
                                                                        else {
                                                                            // 探针实测：SDK36 是 4 参
                                                                            // handleLaunchActivity(ActivityClientRecord, PendingTransactionActions, int, Intent)
                                                                            Object pta = null;
                                                                            Class<?> ptaC = Class.forName("android.app.servertransaction.PendingTransactionActions");
                                                                            try { pta = ptaC.getConstructor().newInstance(); } catch (Throwable ig2) { }
                                                                            final int n = hla.getParameterCount();
                                                                            Object[] aa = new Object[n];
                                                                            Class<?>[] pp = hla.getParameterTypes();
                                                                            aa[0] = rec;
                                                                            for (int k = 1; k < n; k++) {
                                                                                if (pp[k] == ptaC) aa[k] = pta;
                                                                                else if (pp[k] == int.class) aa[k] = Integer.valueOf(0);
                                                                                else if (pp[k] == android.content.Intent.class)
                                                                                    aa[k] = android.content.Intent.makeMainActivity(
                                                                                            new android.content.ComponentName(fpkg, factCls));
                                                                                else if (pp[k].getName().equals("android.app.ActivityThread")) aa[k] = cur2;
                                                                            }
                                                                            System.out.println("HLA sig n=" + n);
                                                                            hla.setAccessible(true);
                                                                            hla.invoke(cur2, aa);
                                                                            System.out.println("HLA returned normally");
                                                                        }
                                                                        java.lang.reflect.Field fam = atx.getDeclaredField("mActivities");
                                                                        fam.setAccessible(true);
                                                                        Object mm3 = fam.get(cur2);
                                                                        System.out.println("HLA mActivities=" + mm3);
                                                                    } catch (Throwable t14) {
                                                                        Throwable cx3 = (t14 instanceof java.lang.reflect.InvocationTargetException)
                                                                                ? ((java.lang.reflect.InvocationTargetException) t14).getTargetException() : t14;
                                                                        System.out.println("HLA_ERR " + cx3);
                                                                        StackTraceElement[] s3 = cx3.getStackTrace();
                                                                        for (int k2 = 0; k2 < s3.length && k2 < 8; k2++) System.out.println("  hla at " + s3[k2]);
                                                                    }
                                                                } catch (Throwable tt) {
                                                                    Throwable cx2 = (tt instanceof java.lang.reflect.InvocationTargetException)
                                                                            ? ((java.lang.reflect.InvocationTargetException) tt).getTargetException() : tt;
                                                                    System.out.println("LAUNCH_NEWACT_ERR " + cx2);
                                                                }
                                                                }
                                                                l2.countDown();
                                                            }
                                                        });
                                                        l2.await(20, java.util.concurrent.TimeUnit.SECONDS);
                                                    } catch (Throwable t13) {
                                                        Throwable cx = (t13 instanceof java.lang.reflect.InvocationTargetException) ? ((java.lang.reflect.InvocationTargetException) t13).getTargetException() : t13;
                                                        System.out.println("LAUNCH_NEWACT_ERR " + cx);
                                                    }
                                                }
                                            } catch (Throwable t12) { System.out.println("LAUNCH_REPLACE_ERR " + t12); }
                                        }
                                    } catch (Throwable t11) { System.out.println("LAUNCH_PKG_ERR " + t11); }
                                    } catch (Throwable t10) { System.out.println("LAUNCH_STATE_ERR " + t10); }
                                    try {
                                        for (java.lang.reflect.Field fx : cti.getDeclaredFields()) {
                                            fx.setAccessible(true);
                                            Object vx = fx.get(tx);
                                            if (vx instanceof java.util.List)
                                                System.out.println("LAUNCH tx." + fx.getName() + " size=" + ((java.util.List<?>) vx).size());
                                        }
                                    } catch (Throwable t9) { System.out.println("LAUNCH_TXF_ERR " + t9); }
                                    // ★ 补上 lifecycle state request（R233 探针查明它为空导致不推进）
                                    try {
                                        Class<?> rai = Class.forName("android.app.servertransaction.ResumeActivityItem");
                                        Object resume = rai.getConstructor(android.os.IBinder.class, boolean.class, boolean.class)
                                                .newInstance(token, Boolean.FALSE, Boolean.FALSE);
                                        Method setLs = cti.getDeclaredMethod("setLifecycleStateRequest",
                                                Class.forName("android.app.servertransaction.ActivityLifecycleItem"));
                                        setLs.setAccessible(true);
                                        setLs.invoke(tx, resume);
                                        System.out.println("LAUNCH lifecycle=ResumeActivityItem " + resume);
                                    } catch (Throwable t8) { System.out.println("LAUNCH_LS_ERR " + t8); }
                                    Method sched = binderObj.getClass().getMethod("scheduleTransaction", cti);
                                    sched.invoke(binderObj, tx);
                                    System.out.println("LAUNCH delivered (no exception)");
                                    // 先验证主线程 Looper 到底在不在处理消息（这决定了是「没投递」还是「投了没人跑」）
                                    try {
                                        final java.util.concurrent.CountDownLatch latch =
                                                new java.util.concurrent.CountDownLatch(1);
                                        android.os.Handler mh = new android.os.Handler(android.os.Looper.getMainLooper());
                                        boolean posted = mh.post(new Runnable() {
                                            public void run() {
                                                System.out.println("LOOPER_MARK main thread ran our Runnable");
                                                latch.countDown();
                                            }
                                        });
                                        boolean ok = latch.await(3, java.util.concurrent.TimeUnit.SECONDS);
                                        System.out.println("LOOPER posted=" + posted + " main_ran=" + ok
                                                + " mainThread=" + android.os.Looper.getMainLooper().getThread().getName());
                                    } catch (Throwable t7) { System.out.println("LOOPER_ERR " + t7); }
                                    // 给主线程一点时间处理消息，再看 mActivities 有没有真的建起来
                                    try { Thread.sleep(3000); } catch (Throwable ig) { }
                                    try {
                                        java.lang.reflect.Field fa = at2.getDeclaredField("mActivities");
                                        fa.setAccessible(true);
                                        Object map = fa.get(cur2);
                                        System.out.println("LAUNCH mActivities=" + map);
                                        if (map instanceof java.util.Map) {
                                            java.util.Map<?, ?> mm = (java.util.Map<?, ?>) map;
                                            System.out.println("LAUNCH mActivities size=" + mm.size());
                                            for (Object k : mm.keySet()) {
                                                Object rec = mm.get(k);
                                                System.out.println("LAUNCH record key=" + k + " rec=" + rec);
                                            }
                                        }
                                    } catch (Throwable t6) { System.out.println("LAUNCH_MACT_ERR " + t6); }
                                } else {
                                    System.out.println("LAUNCH item build failed");
                                }
                            }
                        } catch (Throwable t5) {
                            Throwable c5 = (t5 instanceof InvocationTargetException) ? ((InvocationTargetException) t5).getTargetException() : t5;
                            System.out.println("LAUNCH ERR " + c5);
                            StackTraceElement[] s5 = c5.getStackTrace();
                            for (int i = 0; i < s5.length && i < 10; i++) System.out.println("  at " + s5[i]);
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

        static android.os.IBinder TOKEN;
        static android.os.IBinder TOKEN2;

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
                // ★ 关键：baseLoader 必须是「能加载目标 APK 的 PathClassLoader」。
                //   用 AmsHook.class.getClassLoader() 会得到空 DexPathList → performLaunchActivity 报
                //   ClassNotFoundException: Didn't find class "…" on path: DexPathList[[]]。
                String apkForLoader = System.getenv("HAPP_ACT_APK") != null
                        ? System.getenv("HAPP_ACT_APK") : "/system/app/BasicDreams/BasicDreams.apk";
                ClassLoader apkLoader = new dalvik.system.PathClassLoader(apkForLoader,
                        ClassLoader.getSystemClassLoader());
                Object loaded = ctor.newInstance(cur, ai, compat, apkLoader,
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
