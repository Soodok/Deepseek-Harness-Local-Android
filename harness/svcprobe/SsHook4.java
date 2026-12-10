import java.lang.reflect.*;

// SsHook4：后台线程每 200ms 探一次 javaObjectForIBinder 路径，
// 定位「从第几毫秒开始失败」——圈出破坏发生在哪个启动阶段。
public class SsHook4 {
  static final long T0 = System.currentTimeMillis();
  static volatile boolean stop = false;
  static int lastOk = -1, firstFail = -1;

  static void tick() {
    long el = System.currentTimeMillis() - T0;
    try {
      Class<?> sm = Class.forName("android.os.ServiceManager");
      Method get = sm.getMethod("getService", String.class);
      Object b = get.invoke(null, "activity");
      String nm = (b == null) ? "null" : b.getClass().getSimpleName();
      if (!"BinderProxy".equals(nm)) System.out.println("POLL " + el + "ms ODD " + nm);
      else { lastOk = (int) el; if (el < 6000) System.out.println("POLL " + el + "ms ok"); }
    } catch (Throwable t) {
      if (firstFail < 0) firstFail = (int) el;
      System.out.println("POLL " + el + "ms FAIL " + t);
    }
  }

  public static void main(String[] args) throws Exception {
    System.out.println("SS4 start");
    Thread th = new Thread(new Runnable() {
      public void run() {
        while (!stop) {
          tick();
          try { Thread.sleep(200); } catch (Throwable t) { }
        }
      }
    });
    th.setDaemon(true);
    th.start();
    try { installProxy(); } catch (Throwable t) { System.out.println("SS4_PROXY_ERR " + t); }
    long t1 = System.currentTimeMillis() - T0;
    System.out.println("SS4 calling SystemServer.main at " + t1 + "ms");
    try {
      Class<?> ss = Class.forName("com.android.server.SystemServer");
      Method m = ss.getMethod("main", String[].class);
      m.invoke(null, (Object) new String[0]);
    } catch (InvocationTargetException ite) {
      System.out.println("SS4_SS_THREW " + ite.getCause());
    }
    stop = true;
    System.out.println("SS4 lastOk=" + lastOk + "ms firstFail=" + firstFail + "ms");
  }

  static void installProxy() throws Exception {
    Class<?> amCls = Class.forName("android.app.ActivityManager");
    Object s = null;
    for (Field f : amCls.getDeclaredFields()) {
      if (!f.getType().getName().equals("android.util.Singleton")) continue;
      f.setAccessible(true);
      Object v = f.get(null);
      if (v != null) { s = v; break; }
    }
    if (s == null) { System.out.println("SS4_SINGLETON_NOT_FOUND"); return; }
    Class<?> iface = Class.forName("android.app.IActivityManager");
    Object proxy = Proxy.newProxyInstance(SsHook4.class.getClassLoader(), new Class<?>[]{iface}, new InvocationHandler() {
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
    mi.set(s, proxy);
    System.out.println("SS4_PROXY_INSTALLED");
  }
}
