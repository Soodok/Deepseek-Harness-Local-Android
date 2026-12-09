import android.os.Binder;
import android.os.IBinder;
import java.lang.reflect.Method;

// Add a service then stay alive, so the host can poll while our process exists.
public class AddHold {
  public static void main(String[] args) throws Exception {
    Class<?> sm = Class.forName("android.os.ServiceManager");
    Method add = null;
    for (Method m : sm.getMethods()) {
      if (m.getName().equals("addService") && m.getParameterCount() == 3) add = m;
    }
    if (add == null) { System.out.println("NO_ADD3"); return; }
    String name = args.length > 0 ? args[0] : "dsh_holdprobe";
    int secs = args.length > 1 ? Integer.parseInt(args[1]) : 8;
    IBinder b = new Binder();
    Object r = add.invoke(null, name, b, false);
    System.out.println("ADD3_RET=" + r);
    Method get = sm.getMethod("getService", String.class);
    IBinder got = (IBinder) get.invoke(null, name);
    System.out.println("SELF_READBACK=" + (got == b));
    System.out.println("HOLD_START " + name + " " + secs + "s");
    Thread.sleep(secs * 1000L);
    System.out.println("HOLD_END");
  }
}
