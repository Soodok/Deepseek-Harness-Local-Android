import java.lang.reflect.Method;

public class DmProbe {
  public static void main(String[] args) throws Exception {
    Class<?> c = Class.forName("com.android.server.display.DisplayControl");
    System.out.println("DC_LOADED=" + c.getName());
    for (Method m : c.getDeclaredMethods()) {
      System.out.println("  METHOD " + m.getName() + " native=" + java.lang.reflect.Modifier.isNative(m.getModifiers())
          + " params=" + m.getParameterCount());
    }
    try {
      System.loadLibrary("android_servers");
      System.out.println("LOADLIB android_servers OK");
    } catch (Throwable t) { System.out.println("LOADLIB FAIL " + t); }
    try {
      System.load("/system/lib64/libandroid_servers.so");
      System.out.println("LOAD absolute OK");
    } catch (Throwable t) { System.out.println("LOAD absolute FAIL " + t); }
    System.out.println("DMPROBE_DONE");
  }
}
