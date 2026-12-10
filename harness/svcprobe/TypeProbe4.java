import java.lang.reflect.Field;
import java.lang.reflect.Modifier;

public class TypeProbe4 {
  public static void main(String[] args) throws Exception {
    Class<?> tf = android.graphics.Typeface.class;
    Field lazy = tf.getDeclaredField("ENABLE_LAZY_TYPEFACE_INITIALIZATION");
    lazy.setAccessible(true);
    Field mods = Field.class.getDeclaredField("accessFlags");
    mods.setAccessible(true);
    mods.setInt(lazy, lazy.getModifiers() & ~Modifier.FINAL);
    System.out.println("LAZY_BEFORE=" + lazy.get(null));
    lazy.setBoolean(null, false);
    System.out.println("LAZY_AFTER=" + lazy.get(null));
    System.out.println("DEFAULT_NOW=" + tf.getField("DEFAULT").get(null));
    System.out.println("TP4_DONE");
  }
}
