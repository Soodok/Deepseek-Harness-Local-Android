import java.lang.reflect.*;

// SsHook3：在 SystemServer.main() 之前和之后各测一次 javaObjectForIBinder 路径，
// 判断 mid==null 是全程如此，还是被某个阶段破坏的。
public class SsHook3 {
  static Object amSingleton;

  static String probeIBinder(String tag) {
    try {
      Class<?> sm = Class.forName("android.os.ServiceManager");
      Method get = sm.getMethod("getService", String.class);
      Object b = get.invoke(null, "activity");
      String cls = (b == null) ? "null" : b.getClass().getName();
      System.out.println(tag + " binder=" + cls);
      return cls;
    } catch (Throwable t) {
      System.out.println(tag + " FAIL " + t);
      return "ERR";
    }
  }

  public static void main(String[] args) throws Exception {
    System.out.println("SS3 start");
    probeIBinder("BEFORE_MAIN");
    try { installProxy(); } catch (Throwable t) { System.out.println("SS3_PROXY_ERR " + t); }
    probeIBinder("AFTER_PROXY");
    System.out.println("SS3 calling SystemServer.main");
    try {
      Class<?> ss = Class.forName("com.android.server.SystemServer");
      Method m = ss.getMethod("main", String[].class);
      m.invoke(null, (Object) new String[0]);
    } catch (InvocationTargetException ite) {
      System.out.println("SS3_SS_THREW " + ite.getCause());
    }
    System.out.println("SS3 returned");
  }

  static void installProxy() throws Exception {
    Class<?> amCls = Class.forName("android.app.ActivityManager");
    for (Field f : amCls.getDeclaredFields()) {
      if (!f.getType().getName().equals("android.util.Singleton")) continue;
      f.setAccessible(true);
      Object v = f.get(null);
      if (v == null) continue;
      amSingleton = v;
      break;
    }
    if (amSingleton == null) { System.out.println("SS3_SINGLETON_NOT_FOUND"); return; }
    Class<?> iface = Class.forName("android.app.IActivityManager");
    Object proxy = Proxy.newProxyInstance(SsHook3.class.getClassLoader(), new Class<?>[]{iface}, new InvocationHandler() {
      public Object invoke(Object p, Method m, Object[] a) {
        Class<?> rt = m.getReturnType();
        if (rt == void.class) return null;
        if (rt == boolean.class) return Boolean.FALSE;
        if (rt == int.class) return Integer.valueOf(0);
        if (rt == long.class) return Long.valueOf(0L);
        if (rt == float.class) return Float.valueOf(0f);
        if (rt == double.class) return Double.valueOf(0d);
        return null;
      }
    });
    Field mi = Class.forName("android.util.Singleton").getDeclaredField("mInstance");
    mi.setAccessible(true);
    mi.set(amSingleton, proxy);
    System.out.println("SS3_PROXY_INSTALLED");
  }
}
