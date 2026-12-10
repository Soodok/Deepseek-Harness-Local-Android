public class DexProbe2 {
  static void probe(ClassLoader cl, String label) {
    String[] names = {
      "com.android.server.SystemServer",
      "com.android.server.PackageWatchdog"
    };
    for (String n : names) {
      boolean ok;
      try { Class.forName(n, false, cl); ok = true; } catch (Throwable t) { ok = false; }
      System.out.println("  " + label + " | " + n + " -> " + (ok ? "FOUND" : "MISSING"));
    }
  }
  public static void main(String[] args) throws Exception {
    String[] paths = {
      "/system/framework/services.jar",
      "/data/local/tmp/svc2.dex",
      "/data/local/tmp/svc3.dex",
      "/system/framework/framework.jar"
    };
    for (String p : paths) {
      java.io.File f = new java.io.File(p);
      if (!f.exists()) { System.out.println("SKIP " + p + " (missing)"); continue; }
      System.out.println("PROBE " + p + " size=" + f.length());
      try {
        ClassLoader cl = new dalvik.system.PathClassLoader(p, ClassLoader.getSystemClassLoader());
        probe(cl, p.substring(p.lastIndexOf('/') + 1));
      } catch (Throwable t) { System.out.println("  LOADER_ERR " + t); }
    }
    System.out.println("DEXPROBE2_DONE");
  }
}
