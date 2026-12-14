import java.lang.reflect.*;

public class SsHook2 {
  static Object amSingleton;

  public static void main(String[] args) throws Exception {
    System.out.println("SSHOOK start");
    try { installProxy(); } catch (Throwable t) { System.out.println("SSHOOK_PROXY_ERR " + t); }
    System.out.println("SSHOOK calling SystemServer.main");
    try {
      Class<?> ss = Class.forName("com.android.server.SystemServer");
      Method m = ss.getMethod("main", String[].class);
      m.invoke(null, (Object) new String[0]);
    } catch (InvocationTargetException ite) {
      System.out.println("SSHOOK_SS_THREW " + ite.getCause());
    }
    System.out.println("SSHOOK returned (unexpected)");
  }

  static void installProxy() throws Exception {
    Class<?> amCls = Class.forName("android.app.ActivityManager");
    for (Field f : amCls.getDeclaredFields()) {
      if (!f.getType().getName().equals("android.util.Singleton")) continue;
      f.setAccessible(true);
      Object v = f.get(null);
      if (v == null) continue;
      amSingleton = v;
      System.out.println("SSHOOK_SINGLETON=" + f.getName());
      break;
    }
    if (amSingleton == null) { System.out.println("SSHOOK_SINGLETON_NOT_FOUND"); return; }
    Class<?> iface = Class.forName("android.app.IActivityManager");
    Object proxy = Proxy.newProxyInstance(SsHook2.class.getClassLoader(), new Class<?>[]{iface}, new InvocationHandler() {
      public Object invoke(Object p, Method m, Object[] a) {
        System.out.println("SSHOOK_AMS_CALL " + m.getName() + " nargs=" + (a == null ? 0 : a.length));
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
    System.out.println("SSHOOK_PROXY_INSTALLED");
  }
}
