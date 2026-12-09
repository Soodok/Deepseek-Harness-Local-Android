import android.os.Binder;
import android.os.IBinder;
import java.lang.reflect.Method;

public class AddProbe {
  public static void main(String[] args) throws Exception {
    Class<?> sm = Class.forName("android.os.ServiceManager");
    Method add = null;
    for (Method m : sm.getMethods()) {
      if (m.getName().equals("addService")) {
        System.out.println("ADDSIG " + m.getParameterCount() + " " + m.getParameterTypes()[0].getName());
        if (m.getParameterCount() == 2) add = m;
      }
    }
    if (add == null) { System.out.println("NO_ADD2"); return; }
    String name = args.length > 0 ? args[0] : "dsh_addprobe";
    IBinder b = new Binder();
    add.invoke(null, name, b);
    System.out.println("ADD_CALLED " + name);
    Method get = sm.getMethod("getService", String.class);
    IBinder got = (IBinder) get.invoke(null, name);
    System.out.println("READBACK " + name + " = " + got + " same=" + (got == b));
    System.out.println("ADDPROBE_DONE");
  }
}
