import java.lang.reflect.*;

// 探针：app_process 直启的进程里，JNI 原生方法注册到底有没有发生？
public class BinderProbe {
  static void t(String label, Runnable r) {
    try { r.run(); System.out.println(label + " OK"); }
    catch (Throwable x) { System.out.println(label + " FAIL " + x); }
  }
  public static void main(String[] a) throws Exception {
    Class<?> b = Class.forName("android.os.Binder");
    System.out.println("BINDER_CLASS=" + b);
    t("getCallingUid", new Runnable(){ public void run(){ android.os.Binder.getCallingUid(); }});
    t("getCallingPid", new Runnable(){ public void run(){ android.os.Binder.getCallingPid(); }});
    t("clearCallingIdentity", new Runnable(){ public void run(){ android.os.Binder.clearCallingIdentity(); }});
    System.out.println("-- static methods containing OrCreate/get --");
    for (Method m : b.getDeclaredMethods()) {
      String n = m.getName();
      if (n.contains("OrCreate") || n.equals("getOrCreate") || n.toLowerCase().contains("getorcreate"))
        System.out.println("  " + m);
    }
    System.out.println("-- all public static method names --");
    StringBuilder sb = new StringBuilder();
    for (Method m : b.getDeclaredMethods()) {
      if (Modifier.isStatic(m.getModifiers())) sb.append(m.getName()).append(' ');
    }
    System.out.println("  " + sb);
    System.out.println("BINDERPROBE_DONE");
  }
}
