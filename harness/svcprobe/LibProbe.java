import java.io.*;
import java.lang.reflect.*;

// LibProbe：System.loadLibrary 是否触发第二份 libandroid_runtime.so？
// 触发后 javaObjectForIBinder 路径是否还正常？
public class LibProbe {
  static int countCopies() {
    int lines = 0;
    try {
      BufferedReader r = new BufferedReader(new FileReader("/proc/self/maps"));
      String s;
      while ((s = r.readLine()) != null) if (s.contains("libandroid_runtime.so")) lines++;
      r.close();
    } catch (Throwable t) { System.out.println("MAPS_ERR " + t); }
    return lines;
  }

  static String probeIface(String tag) {
    try {
      Class<?> sm = Class.forName("android.os.ServiceManager");
      Method g = sm.getMethod("getService", String.class);
      Object b = g.invoke(null, "activity");
      String nm = (b == null) ? "null" : b.getClass().getSimpleName();
      System.out.println(tag + " getService=" + nm);
      return nm;
    } catch (Throwable t) {
      System.out.println(tag + " getService FAIL " + t);
      return "ERR";
    }
  }

  public static void main(String[] a) throws Exception {
    System.out.println("LP start maps=" + countCopies());
    probeIface("BEFORE");
    String[] libs = {"android_servers", "android_runtime", "binder_ndk"};
    for (String lib : libs) {
      try {
        System.loadLibrary(lib);
        System.out.println("LOADED " + lib + " maps=" + countCopies());
      } catch (Throwable t) {
        System.out.println("LOAD_FAIL " + lib + " " + t);
      }
    }
    System.out.println("AFTER_LOAD maps=" + countCopies());
    probeIface("AFTER_LOAD");
    System.out.println("LP_DONE maps=" + countCopies());
  }
}
