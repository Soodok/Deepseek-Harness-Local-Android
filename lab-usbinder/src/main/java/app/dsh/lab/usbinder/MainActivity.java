package app.dsh.lab.usbinder;

import android.app.Activity;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.util.Map;

/**
 * USBinder Lab —— 在普通 App 进程（无 root）里跑用户态 binder 的端到端测试。
 *
 * 流程：broker（服务注册表）→ server（注册 demo.echo）→ client2（查询 + 事务）
 * 判据：client2 回包 "echo:<payload>"。
 */
public class MainActivity extends Activity {
    private static final String TAG = "USBinderLab";
    private TextView out;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private Process broker, server;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        out = new TextView(this);
        out.setTextSize(12f);
        out.setPadding(24, 24, 24, 24);
        ScrollView sv = new ScrollView(this);
        sv.addView(out);
        setContentView(sv);
        new Thread(this::runAll, "usbinder-lab").start();
    }

    private void log(String s) {
        Log.i(TAG, s);
        ui.post(() -> out.append(s + "\n"));
    }

    private File copyAsset(String name, File dir) throws IOException {
        File f = new File(dir, name);
        try (InputStream in = getAssets().open("arm64-v8a/" + name);
             FileOutputStream fos = new FileOutputStream(f)) {
            byte[] buf = new byte[8192];
            int n;
            while ((n = in.read(buf)) > 0) fos.write(buf, 0, n);
        }
        //noinspection ResultOfMethodCallIgnored
        f.setExecutable(true, false);
        return f;
    }

    private String run(ProcessBuilder pb) {
        StringBuilder sb = new StringBuilder();
        try {
            pb.redirectErrorStream(true);
            Process p = pb.start();
            try (BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()))) {
                String line;
                while ((line = r.readLine()) != null) sb.append(line).append('\n');
            }
            int rc = p.waitFor();
            sb.append("[rc=").append(rc).append("]\n");
        } catch (Exception e) {
            sb.append("EXC: ").append(e).append('\n');
        }
        return sb.toString();
    }

    private void runAll() {
        try {
            File dir = new File(getFilesDir(), "ubin");
            //noinspection ResultOfMethodCallIgnored
            dir.mkdirs();
            File brokerBin = copyAsset("broker", dir);
            File serverBin = copyAsset("server", dir);
            File clientBin = copyAsset("client2", dir);
            File shim = copyAsset("libbinder_shim.so", dir);

            log("bin dir = " + dir);
            log(shim.getAbsolutePath() + " exists=" + shim.exists());

            // App 里 /data/local/tmp 不可写，套接字必须落在自己的 filesDir
            String sock = new File(dir, "usbinder.sock").getAbsolutePath();
            log("sock = " + sock);

            // 1) broker
            ProcessBuilder bpb = new ProcessBuilder(brokerBin.getAbsolutePath());
            bpb.environment().put("USBINDER_SOCK", sock);
            bpb.redirectErrorStream(true);
            broker = bpb.start();
            Thread.sleep(800);
            log("broker started, socket exists=" + new File(sock).exists());

            // 2) server（要带 LD_PRELOAD，让 /dev/binder 被接住）
            ProcessBuilder spb = new ProcessBuilder(serverBin.getAbsolutePath(), "demo.echo");
            Map<String, String> env = spb.environment();
            env.put("LD_PRELOAD", shim.getAbsolutePath());
            env.put("USBINDER_SOCK", sock);
            server = spb.start();
            Thread.sleep(1200);
            log("server started");

            // 3) client
            ProcessBuilder cpb = new ProcessBuilder(clientBin.getAbsolutePath(), "demo.echo", "hello-from-app");
            cpb.environment().put("LD_PRELOAD", shim.getAbsolutePath());
            cpb.environment().put("USBINDER_SOCK", sock);
            String res = run(cpb);
            log("---- client output ----");
            log(res);

            // 4) server 输出（收到事务的证明）
            server.destroy();
            log("---- done ----");
        } catch (Exception e) {
            log("FATAL: " + e);
            e.printStackTrace();
        }
    }

    @Override
    protected void onDestroy() {
        if (broker != null) broker.destroy();
        if (server != null) server.destroy();
        super.onDestroy();
    }
}
