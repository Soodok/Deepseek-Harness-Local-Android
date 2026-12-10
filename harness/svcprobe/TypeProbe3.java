import java.lang.reflect.Field;

public class TypeProbe3 {
  public static void main(String[] args) throws Exception {
    Class<?> tf = android.graphics.Typeface.class;
    for (String n : new String[]{"DEFAULT", "DEFAULT_BOLD", "SANS_SERIF", "SERIF", "MONOSPACE"}) {
      try {
        Field f = tf.getField(n);
        System.out.println("FIELD " + n + " = " + f.get(null) + " type=" + f.getType().getName());
      } catch (Throwable t) { System.out.println("FIELD " + n + " ERR " + t); }
    }
    for (java.lang.reflect.Field f : tf.getDeclaredFields()) {
      if (java.lang.reflect.Modifier.isStatic(f.getModifiers())) {
        f.setAccessible(true);
        try { System.out.println("  DECL " + f.getName() + " = " + f.get(null)); }
        catch (Throwable t) { System.out.println("  DECL " + f.getName() + " ERR"); }
      }
    }
    System.out.println("TP3_DONE");
  }
}
