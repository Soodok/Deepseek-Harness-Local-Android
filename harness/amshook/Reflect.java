import java.lang.reflect.*;
public class Reflect {
    public static void main(String[] a) throws Exception {
        for (String name : a) {
            Class<?> c = Class.forName(name);
            System.out.println("== " + name);
            for (Method m : c.getDeclaredMethods()) System.out.println("  M " + m);
            for (Constructor<?> k : c.getDeclaredConstructors()) System.out.println("  C " + k);
            for (Field f : c.getDeclaredFields()) System.out.println("  F " + f);
        }
    }
}
