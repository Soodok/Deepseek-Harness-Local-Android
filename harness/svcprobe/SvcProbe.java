import android.os.IBinder;
import java.lang.reflect.Method;

public class SvcProbe {
  public static void main(String[] args) throws Exception {
    Class<?> sm = Class.forName("android.os.ServiceManager");
    System.out.println("SM_CLASS=ok");

    Method listServices = sm.getMethod("listServices");
    String[] list = (String[]) listServices.invoke(null);
    System.out.println("SVC_COUNT=" + (list == null ? -1 : list.length));
    if (list != null && list.length > 0) {
      System.out.println("SVC_FIRST=" + list[0]);
    }

    Method getService = sm.getMethod("getService", String.class);
    for (String n : new String[]{"activity", "package", "window", "power", "display", "input"}) {
      IBinder b = (IBinder) getService.invoke(null, n);
      System.out.println("GET " + n + " = " + b);
      if (b != null) {
        try { System.out.println("  desc=" + b.getInterfaceDescriptor()); } catch (Throwable t) { System.out.println("  desc_err=" + t); }
      }
    }
    System.out.println("SVCPROBE_DONE");
  }
}
