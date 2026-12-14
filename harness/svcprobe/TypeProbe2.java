public class TypeProbe2 {
  public static void main(String[] args) {
    try {
      Object def = android.graphics.Typeface.class.getField("DEFAULT").get(null);
      System.out.println("TF_DEFAULT=" + def);
      Object sg = android.graphics.Typeface.class.getField("SANS_SERIF").get(null);
      System.out.println("TF_SANS=" + sg);
      android.graphics.Typeface b = android.graphics.Typeface.create((android.graphics.Typeface) def, android.graphics.Typeface.BOLD);
      System.out.println("TF_CREATE_BOLD=" + b);
      android.graphics.Typeface d = android.graphics.Typeface.create("sans-serif", android.graphics.Typeface.NORMAL);
      System.out.println("TF_CREATE_FAMILY=" + d);
    } catch (Throwable t) {
      System.out.println("TF_ERR=" + t);
    }
    System.out.println("TFPROBE_DONE");
  }
}
