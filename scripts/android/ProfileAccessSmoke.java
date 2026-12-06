package app.dsh.mobile.engine;

import java.io.File;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;

/** Run as an unprivileged Android uid with a private temporary parent directory. */
public final class ProfileAccessSmoke {
    private static void check(boolean ok, String label) {
        if (!ok) throw new AssertionError(label);
        System.out.println("PASS " + label);
    }

    public static void main(String[] args) throws Exception {
        Path tmp = Files.createTempDirectory(new File(args[0]).toPath(), "profile-smoke-");
        File home = tmp.resolve("home").toFile();
        Path web = home.toPath().resolve("profiles/web");
        Path profiles = web.getParent();
        Path manifest = web.resolve("package.json");
        Path other = tmp.resolve("outside");
        try {
            Files.createDirectories(web);
            check(ProfileAccess.inspect(home) == ProfileAccess.State.MISSING, "fresh install");
            Files.write(manifest, new byte[]{123, 125});
            Files.setPosixFilePermissions(profiles, PosixFilePermissions.fromString("r--------"));
            check(!manifest.toFile().exists(), "legacy exists hides EACCES");
            check(ProfileAccess.inspect(home) == ProfileAccess.State.DENIED, "unsearchable parent");
            ProfileAccess.repairOwnerModes(home);
            Files.setPosixFilePermissions(manifest, PosixFilePermissions.fromString("---------"));
            check(ProfileAccess.inspect(home) == ProfileAccess.State.DENIED, "mode 000");
            ProfileAccess.repairOwnerModes(home);
            check(ProfileAccess.inspect(home) == ProfileAccess.State.READABLE, "app can reopen");
            check(Files.readAllBytes(manifest)[0] == 123, "contents retained");
            Files.delete(manifest);
            Files.write(other, new byte[]{1});
            Files.setPosixFilePermissions(other, PosixFilePermissions.fromString("---------"));
            Files.createSymbolicLink(manifest, other.toAbsolutePath());
            ProfileAccess.repairOwnerModes(home);
            check(!Files.isReadable(other), "did not chmod symlink target");
            check(ProfileAccess.inspect(home) == ProfileAccess.State.DENIED, "still denied after repair");
        } finally {
            profiles.toFile().setExecutable(true, true);
            for (Path path : new Path[]{manifest, other, web, profiles, home.toPath(), tmp}) Files.deleteIfExists(path);
        }
    }
}
