public class DexProbe {
  public static void main(String[] args) throws Exception {
    String jar = "/system/framework/services.jar";
    System.out.println("JAR=" + jar);
    ClassLoader cl = new dalvik.system.PathClassLoader(jar, ClassLoader.getSystemClassLoader());
    System.out.println("LOADER=" + cl);
    String[] names = {
      "com.android.server.SystemServer",
      "com.android.server.PackageWatchdog",
      "com.android.server.am.ActivityManagerService",
      "com.android.server.pm.PackageManagerService"
    };
    for (String n : names) {
      try {
        Class<?> c = Class.forName(n, false, cl);
        System.out.println("  OK " + n + " loader=" + c.getClassLoader());
      } catch (Throwable t) {
        System.out.println("  FAIL " + n + " -> " + t);
      }
    }
    System.out.println("DEXPROBE_DONE");
  }
}
