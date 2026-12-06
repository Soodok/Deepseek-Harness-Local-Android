package app.dsh.mobile.engine;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;

/** Distinguishes a fresh profile from an inaccessible one without reading the whole manifest. */
final class ProfileAccess {
    enum State { MISSING, DENIED, READABLE }

    static State inspect(File home) {
        Path manifest = home.toPath().resolve("profiles/web/package.json");
        try {
            if (!Files.readAttributes(manifest, BasicFileAttributes.class).isRegularFile()) return State.DENIED;
            try (InputStream stream = Files.newInputStream(manifest)) {
                stream.read();
                return State.READABLE;
            }
        } catch (NoSuchFileException e) {
            return State.MISSING;
        } catch (IOException | SecurityException e) {
            return State.DENIED;
        }
    }

    /** Called as the app uid after chown. Never descend through a linked directory. */
    static void repairOwnerModes(File home) {
        File profiles = new File(home, "profiles");
        File web = new File(profiles, "web");
        for (File dir : new File[]{home, profiles, web}) {
            if (!Files.isDirectory(dir.toPath(), LinkOption.NOFOLLOW_LINKS)) return;
            dir.setExecutable(true, true);
            dir.setReadable(true, true);
            dir.setWritable(true, true);
        }
        File manifest = new File(web, "package.json");
        if (Files.isRegularFile(manifest.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            manifest.setReadable(true, true);
            manifest.setWritable(true, true);
        }
    }
}
