package app.dsh.mobile;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.*;

/** Private staged files, published one complete share at a time. All callers run off the UI thread. */
final class SharedDraftFiles {
    private static final long BYTE_LIMIT = 20L * 1024 * 1024;
    interface Opener { InputStream open() throws IOException; }
    static final class Source {
        final String name;
        final Opener opener;
        Source(String name, Opener opener) { this.name = name; this.opener = opener; }
    }
    static final class Item {
        final String id;
        final File file;
        final boolean confirmed;
        Item(String id, File file, boolean confirmed) {
            this.id = id;
            this.file = file;
            this.confirmed = confirmed;
        }
    }

    private static File owner(File root, String session) {
        if (session == null) return new File(root, "pending");
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(session.getBytes(StandardCharsets.UTF_8));
            return new File(root, Base64.getUrlEncoder().withoutPadding().encodeToString(hash));
        } catch (NoSuchAlgorithmException impossible) { throw new AssertionError(impossible); }
    }
    private static File[] children(File parent) throws IOException {
        if (!parent.exists()) return new File[0];
        File[] files = parent.listFiles();
        if (files == null) throw new IOException("Unreadable share directory");
        Arrays.sort(files);
        return files;
    }
    private static void erase(File file) throws IOException {
        if (file.isDirectory()) for (File child : children(file)) erase(child);
        Files.deleteIfExists(file.toPath());
    }
    private static void move(File file, File dest) throws IOException {
        Files.createDirectories(dest.getParentFile().toPath());
        Files.move(file.toPath(), dest.toPath(), StandardCopyOption.ATOMIC_MOVE);
    }

    static String newBatch() { return System.currentTimeMillis() + "-" + UUID.randomUUID(); }

    static synchronized void stage(File root, String batch, String session, List<Source> files) throws IOException {
        if (batch == null || !batch.matches("[0-9]+-[a-f0-9-]{36}")) throw new IOException("Invalid share ID");
        File receipts = new File(root, ".received");
        File receipt = new File(receipts, batch);
        if (receipt.exists()) return;
        // Recover a publication interrupted between the directory rename and the receipt.
        for (File dir : children(root)) {
            if (!dir.getName().startsWith(".") && new File(dir, batch).isDirectory()) {
                Files.createDirectories(receipts.toPath());
                receipt.createNewFile();
                return;
            }
        }
        if (files.isEmpty() || files.size() > 5) throw new IOException("Invalid share file count");
        File work = new File(root, ".incoming");
        // There is one writer in this process. A leftover staging area was never published.
        erase(work);
        long remaining = BYTE_LIMIT;
        byte[] buffer = new byte[64 * 1024];
        try {
            for (int i = 0; i < files.size(); i++) {
                Source source = files.get(i);
                if (source.name.isEmpty() || source.name.startsWith(".") ||
                    source.name.contains("/") || source.name.contains("\\")) throw new IOException("Invalid file name");
                File dir = new File(work, i + "/data");
                Files.createDirectories(dir.toPath());
                try (InputStream in = source.opener.open(); OutputStream out = new FileOutputStream(new File(dir, source.name))) {
                    if (in == null) throw new IOException("Unreadable share");
                    int read;
                    while ((read = in.read(buffer)) != -1) {
                        remaining -= read;
                        if (remaining < 0) throw new IOException("Share exceeds 20 MiB");
                        out.write(buffer, 0, read);
                    }
                }
            }
            move(work, new File(owner(root, session), batch));
            Files.createDirectories(receipts.toPath());
            receipt.createNewFile();
        } finally { erase(work); }
    }

    static synchronized List<Item> list(File root, String session) throws IOException {
        File dir = owner(root, Objects.requireNonNull(session));
        for (File batch : children(owner(root, null))) move(batch, new File(dir, batch.getName()));
        List<Item> items = new ArrayList<>();
        for (File batch : children(dir)) {
            for (File slot : children(batch)) {
                File[] data = children(new File(slot, "data"));
                if (data.length == 1) items.add(new Item(batch.getName() + "/" + slot.getName(), data[0],
                                                        new File(slot, "confirmed").isFile()));
            }
        }
        return items;
    }

    static synchronized boolean hasFiles(File root, String session) throws IOException {
        return children(owner(root, null)).length != 0 || children(owner(root, session)).length != 0;
    }
    private static File slot(File root, String session, String id) {
        if (id == null || !id.matches("[0-9]+-[a-f0-9-]{36}/[0-4]")) return null;
        return new File(owner(root, Objects.requireNonNull(session)), id);
    }
    static synchronized boolean confirm(File root, String session, String id) throws IOException {
        File slot = slot(root, session, id);
        if (slot == null || !slot.isDirectory()) return false;
        File receipt = new File(slot, "confirmed");
        return receipt.isFile() || receipt.createNewFile();
    }
    static synchronized boolean remove(File root, String session, String id) throws IOException {
        File slot = slot(root, session, id);
        if (slot == null || !slot.isDirectory()) return false;
        erase(slot);
        File batch = slot.getParentFile();
        if (children(batch).length == 0) Files.delete(batch.toPath());
        return true;
    }
}
