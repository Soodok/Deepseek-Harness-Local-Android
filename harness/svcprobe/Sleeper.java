public class Sleeper {
  public static void main(String[] a) throws Exception {
    System.out.println("SLEEP start");
    long t0 = System.currentTimeMillis();
    Thread.sleep(4000);
    System.out.println("SLEEP done ms=" + (System.currentTimeMillis() - t0));
  }
}
