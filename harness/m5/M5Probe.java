import java.lang.reflect.Method;

/**
 * R152 探针：能否用 System.load(绝对路径) 从 clns-1 命名空间加载 apex 里的库。
 * 背景：SystemServer.run 里 System.loadLibrary("android_servers") 会因
 * libandroid_servers.so 的 DT_NEEDED(libadb_pairing_server.so) 在 clns-1 里找不到而失败。
 * 若绝对路径 load 能成功，就能在 SystemServer 之前把这些依赖预先装进进程，
 * 让后续 DT_NEEDED 解析直接命中已加载的库。
 */
public class M5Probe {
    public static void main(String[] args) throws Exception {
        String[] libs = {
            "/apex/com.android.adbd/lib64/libadb_pairing_server.so",
            "/system/lib64/libandroid_servers.so",
        };
        for (String p : libs) {
            try {
                System.load(p);
                System.out.println("LOAD_OK   " + p);
            } catch (Throwable t) {
                System.out.println("LOAD_FAIL " + p + " :: " + t.getClass().getSimpleName()
                        + ": " + String.valueOf(t.getMessage()).replace('\n', ' '));
            }
        }
        // 对照：走 loadLibrary（命名空间查找）是否也失败
        try {
            System.loadLibrary("android_servers");
            System.out.println("LIBRARY_OK android_servers");
        } catch (Throwable t) {
            System.out.println("LIBRARY_FAIL android_servers :: " + t.getClass().getSimpleName()
                    + ": " + String.valueOf(t.getMessage()).replace('\n', ' '));
        }
        System.out.println("PROBE_DONE");
    }
}
