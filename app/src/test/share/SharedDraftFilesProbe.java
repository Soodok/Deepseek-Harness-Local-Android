package app.dsh.mobile;

import java.io.*;
import java.nio.file.*;
import java.util.*;

public final class SharedDraftFilesProbe {
    static SharedDraftFiles.Source file(String name, int value, int length) {
        return new SharedDraftFiles.Source(name, () -> {
            byte[] bytes = new byte[length];
            Arrays.fill(bytes, (byte) value);
            return new ByteArrayInputStream(bytes);
        });
    }
    public static void main(String[] args) throws Exception {
        var launches = new SharedDraftLaunch();
        assert launches.request("first", false) == SharedDraftLaunch.Target.MAIN;
        assert launches.request("first", false) == SharedDraftLaunch.Target.NONE;
        assert launches.request("second", false) == SharedDraftLaunch.Target.NONE;
        launches.ready();
        assert launches.request("second", true) == SharedDraftLaunch.Target.NONE;
        assert launches.request("third", true) == SharedDraftLaunch.Target.CHAT;
        assert launches.request("third", true) == SharedDraftLaunch.Target.NONE;
        File root = new File(args[0], "inbox");
        String request = SharedDraftFiles.newBatch();
        var sources = List.of(file("same.txt", 1, 5), file("same.txt", 2, 3));
        SharedDraftFiles.stage(root, request, null, sources);
        assert SharedDraftFiles.hasFiles(root, "a");
        SharedDraftFiles.stage(root, request, null, sources);
        var a = SharedDraftFiles.list(root, "a");
        assert a.size() == 2 && !a.get(0).id.equals(a.get(1).id);
        assert Files.readAllBytes(a.get(0).file.toPath())[0] == 1;
        assert a.get(1).file.getName().equals("same.txt");
        assert SharedDraftFiles.list(root, "b").isEmpty();
        assert !SharedDraftFiles.hasFiles(root, "b");
        String id = a.get(0).id;
        assert !SharedDraftFiles.confirm(root, "b", id);
        assert SharedDraftFiles.confirm(root, "a", id);
        assert SharedDraftFiles.confirm(root, "a", id);
        assert SharedDraftFiles.list(root, "a").get(0).confirmed;
        SharedDraftFiles.stage(root, SharedDraftFiles.newBatch(), "b", List.of(file("session-b", 3, 2)));
        assert SharedDraftFiles.list(root, "a").size() == 2;
        assert SharedDraftFiles.list(root, "b").size() == 1;
        assert !SharedDraftFiles.remove(root, "b", id);
        assert SharedDraftFiles.remove(root, "a", id);
        assert SharedDraftFiles.list(root, "a").size() == 1;
        assert SharedDraftFiles.remove(root, "a", a.get(1).id);
        SharedDraftFiles.stage(root, request, null, List.of(new SharedDraftFiles.Source("expired", () -> {
            throw new AssertionError("replayed Intent reopened a consumed stream");
        })));
        assert SharedDraftFiles.list(root, "restored").isEmpty();
        SharedDraftFiles.stage(root, SharedDraftFiles.newBatch(), "a", sources);
        assert SharedDraftFiles.list(root, "a").size() == 2;
        assert !SharedDraftFiles.confirm(root, "a", "../../outside");
        for (var invalid : List.of(
            List.of(file("first", 1, 1), file("too-big", 0, 20 * 1024 * 1024)),
            List.of(file("../escape", 1, 1)),
            Collections.nCopies(6, file("file", 1, 1)))) {
            try { SharedDraftFiles.stage(root, SharedDraftFiles.newBatch(), null, invalid); throw new AssertionError("accepted invalid batch"); }
            catch (IOException expected) { }
            assert SharedDraftFiles.list(root, "new").isEmpty();
        }
    }
}
