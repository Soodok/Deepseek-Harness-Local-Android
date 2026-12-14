import android.app.Application;

/** 自研 Application：验证「进程里跑的是我们自己的类」。 */
public class MyApp extends Application {
    public MyApp() { System.out.println("MYAPP_CTOR"); }
    @Override public void onCreate() {
        super.onCreate();
        System.out.println("MYAPP_ON_CREATE pkg=" + getPackageName());
    }
}
