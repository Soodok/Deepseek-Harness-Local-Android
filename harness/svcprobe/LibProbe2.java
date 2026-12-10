import java.io.*;

public class LibProbe2 {
  static void dump(String tag) {
    System.out.println("--- " + tag + " ---");
    try {
      BufferedReader r = new BufferedReader(new FileReader("/proc/self/maps"));
      String s;
      while ((s = r.readLine()) != null) {
        if (s.contains("libandroid_servers.so") || s.contains("libandroid_runtime.so")
            || s.contains("libart.so") || s.contains("libbinder")) {
          String[] p = s.split("\\s+");
          System.out.println("  " + p[0] + " " + p[p.length - 1]);
        }
      }
      r.close();
    } catch (Throwable t) { System.out.println("ERR " + t); }
  }

  public static void main(String[] a) throws Exception {
    dump("BEFORE");
    try { System.loadLibrary("android_servers"); System.out.println("LOADED"); }
    catch (Throwable t) { System.out.println("LOAD_FAIL " + t); }
    dump("AFTER");
    System.out.println("LP2_DONE");
  }
}
