// 自研 Activity：用来证明「假 AMS 能承载我们自己的代码」，而不是只能跑系统 APK 里碰巧无害的类。
// 只做纯计算与打印，不碰资源、不碰窗口，因此不需要真实 WMS。
public class ProbeActivity extends android.app.Activity {
    @Override
    protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        System.out.println("PROBE_ACT_ON_CREATE pkg=" + getPackageName());
        System.out.println("PROBE_ACT_THREAD " + Thread.currentThread().getName());
        long sum = 0;
        for (int i = 1; i <= 1000; i++) sum += i;
        System.out.println("PROBE_ACT_SUM " + sum);
        System.out.println("PROBE_ACT_INTENT " + (getIntent() != null ? getIntent().getComponent() : "null"));
    }
}