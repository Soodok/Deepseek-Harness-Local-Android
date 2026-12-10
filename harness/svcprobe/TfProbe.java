import java.lang.reflect.*;

public class TfProbe {
  static void p(String s) { System.out.println(s); }

  static void dump(String tag) throws Exception {
    Class<?> tf = Class.forName("android.graphics.Typeface");
    String[] names = {"DEFAULT","DEFAULT_BOLD","SANS_SERIF","SERIF","MONOSPACE"};
    for (String n : names) {
      try { Field f = tf.getDeclaredField(n); f.setAccessible(true); p(tag + " " + n + "=" + f.get(null)); }
      catch (Throwable t) { p(tag + " " + n + " ERR " + t); }
    }
  }

  public static void main(String[] a) throws Exception {
    Class<?> tf = Class.forName("android.graphics.Typeface");
    dump("BEFORE");
    Object made = null;
    try {
      Method create = tf.getMethod("create", String.class, int.class);
      made = create.invoke(null, "sans-serif", Integer.valueOf(0));
      p("CREATE sans-serif -> " + made);
    } catch (Throwable t) { p("CREATE ERR " + t); }
    if (made != null) {
      Class<?> sysf = Class.forName("android.graphics.SystemFonts");
      p("SystemFonts.getDefault() = " + sysf.getMethod("getDefault").invoke(null));
      String[] names = {"DEFAULT","DEFAULT_BOLD","SANS_SERIF","SERIF","MONOSPACE"};
      for (String n : names) {
        try {
          Field f = tf.getDeclaredField(n);
          f.setAccessible(true);
          Object cur = f.get(null);
          if (cur == null) { f.set(null, made); p("SET " + n + " ok -> " + f.get(null)); }
          else p("SKIP " + n + " already " + cur);
        } catch (Throwable t) { p("SET " + n + " ERR " + t); }
      }
    }
    dump("AFTER");
    try {
      Object paint = Class.forName("android.graphics.Paint").getConstructor().newInstance();
      Method mt = paint.getClass().getMethod("measureText", String.class);
      p("MEASURE text=hello width=" + mt.invoke(paint, "hello"));
    } catch (Throwable t) { p("MEASURE ERR " + t); }
    p("TFPROBE_DONE");
  }
}
