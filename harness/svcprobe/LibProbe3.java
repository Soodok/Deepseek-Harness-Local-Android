import java.io.*;
import java.lang.reflect.*;

public class LibProbe3 {
  static int copies() {
    int n = 0;
    try {
      BufferedReader r = new BufferedReader(new FileReader("/proc/self/maps"));
      String s;
      while ((s = r.readLine()) != null) if (s.contains("libandroid_runtime.so")) n++;
      r.close();
    } catch (Throwable t) { }
    return n;
  }

  public static void main(String[] a) throws Exception {
    System.out.println("LP3 start copies=" + copies());
    // 找出我们自己的 classloader
    ClassLoader mine = LibProbe3.class.getClassLoader();
    System.out.println("MY_CL=" + mine);
    System.out.println("PARENT_CL=" + (mine == null ? "null" : mine.getParent()));
    try {
      Method m = Runtime.class.getDeclaredMethod("loadLibrary0", ClassLoader.class, String.class);
      m.setAccessible(true);
      Object res = m.invoke(Runtime.getRuntime(), (Object) null, "android_servers");
      System.out.println("BOOT_LOAD ok res=" + res);
    } catch (Throwable t) {
      System.out.println("BOOT_LOAD FAIL " + t);
      Throwable c = t.getCause();
      if (c != null) System.out.println("  cause " + c);
    }
    System.out.println("LP3 after copies=" + copies());
    try {
      Class<?> sm = Class.forName("android.os.ServiceManager");
      Object b = sm.getMethod("getService", String.class).invoke(null, "activity");
      System.out.println("GS=" + (b == null ? "null" : b.getClass().getSimpleName()));
    } catch (Throwable t) { System.out.println("GS FAIL " + t); }
    System.out.println("LP3_DONE copies=" + copies());
  }
}
