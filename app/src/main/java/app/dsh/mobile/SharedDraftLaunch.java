package app.dsh.mobile;

import java.util.LinkedHashSet;

/** Main-thread gate shared by receivers while Android is bringing the chat to the foreground. */
final class SharedDraftLaunch {
    enum Target { NONE, MAIN, CHAT }
    private final LinkedHashSet<String> forwarded = new LinkedHashSet<>();
    private boolean opening;

    Target request(String batch, boolean chatAlive) {
        if (!forwarded.add(batch)) return Target.NONE;
        if (forwarded.size() > 64) forwarded.remove(forwarded.iterator().next());
        if (chatAlive) return Target.CHAT;
        if (opening) return Target.NONE;
        opening = true;
        return Target.MAIN;
    }

    void ready() { opening = false; }
    void failed(String batch) {
        forwarded.remove(batch);
        ready();
    }
}
