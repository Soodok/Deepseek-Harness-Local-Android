import java.lang.reflect.*;

/**
 * 进程内假 AMS：把 ActivityManager 里的 IActivityManager 单例换成动态 Proxy，
 * 这样 ActivityThread 的 attachApplication 会直接调到我们自己的 Java 代码，
 * 我们能拿到真正的 IApplicationThread 对象（不用解析 binder 线格式）。
 */
public class AmsHook {
    static Object amSingleton;

    public static void main(String[] args) throws Exception {
        installProxy();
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
                System.out.println("ATTACH impl=" + thread.getClass().getName());
                dumpCallbacks(thread);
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
            } catch (Throwable t) {
                System.out.println("CB_DUMP_ERR " + t);
            }
        }
    }
}
