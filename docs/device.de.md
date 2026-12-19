# Android-Gerätefunktionen

[Startseite](../README.de.md) · [Lokale Entwicklung](engineering.de.md)

Diese technischen Notizen beziehen sich auf mehrere Versionen. Welche Funktionen verfügbar sind, hängt von Laufzeit, Android-Version und Berechtigungen ab.

**Ein echtes PTY, in nativem C geschrieben**
Web-Terminals wirken einfach, sind hier aber die härteste Schicht. Upstream
`dsh-subprocess-local` scheitert zweimal an Android: Der Process-Inspector akzeptiert
nur `linux` / `darwin` / `win32` und wirft `terminal inspection is unsupported on
platform android` (Termux-node meldet `process.platform === "android"`, nicht
`linux`), und `node-pty` hat keine Android-Builds, weshalb der Collector einen Stub
einsetzt, der beim ersten Aufruf wirft. Wir patchen den Inspector so, dass `android`
als linux gilt, und schrieben **581 Zeilen C** (`dsh_pty.c` + `dsh_pty_exec.c`,
`posix_spawn` + `openpty`); node-pty ist ein Shim auf diesen nativen Helfer. Ergebnis:
ein **echtes bash-Terminal** — `top`, `vim` und andere tty-Programme laufen.

**14 Android-Anpassungspatches — eine Desktop-Engine aufs Telefon biegen**
Der unsichtbarste und aufwändigste Teil. Upstream setzt einen Linux-Desktop voraus,
und jede dieser Annahmen ist auf Android ein Absturz: die PTY-Plattformprüfung;
PTC-Worker, die `LD_LIBRARY_PATH` leeren (Android hat kein ldconfig, bionic-node
findet `libz.so.1` nicht) plus Bootstrap-Pfad-Fallback; 14 moderne Web-APIs, die
alten WebViews fehlen; Dateisystem-Pfad- und Rechte-Semantik; `openPath`, das
`xdg-open` / `open` / `start` aufruft; Attachment-URI-Behandlung; bash, das bei
installiertem Termux `/data/data/com.termux/...` liest; `bin/curl` ohne
`LD_LIBRARY_PATH`; und die Toolchain-Variablen, ohne die Python / Perl / Git /
ImageMagick / Rust in PTC stillschweigend ausfallen. Jeder Patch ist **fail-fast**:
Verschiebt ein Upstream-Refactoring einen Anker, **bricht der Build ab** statt zu
warnen — ein fehlender Patch heißt eine kaputte Funktion für Nutzer.

**Runtime-Wechsel mit Two-Phase-Commit**
Ein Runtime-Wechsel darf weder „löschen dann entpacken" sein (hinterlässt ein
Fenster, in dem nichts läuft) noch ein naives Umbenennen aller Top-Level-Einträge
(jede Unterbrechung hinterlässt einen gemischten Alt/Neu-Baum — und die
Vollständigkeitsprüfung erkennt das **nicht**: neues `bin/` mit altem `lib/` kommt
durch, weil nur Ankerdateien und Node-Architektur geprüft werden). Seit v1.4.26
entpacken wir nach `engine.staging`, prüfen es (Anker + Executable-Bit +
**ELF-Architektur**), schreiben ein **`.runtime-swap`-Intent-Journal**, benennen
Einträge einzeln um, behalten `engine.old` bis die Engine erstmals Healthy erreicht,
und erkennen beim nächsten Start einen halbfertigen Wechsel und stellen wieder her.
Das ist Two-Phase-Commit auf einem Dateisystem; vom OEM gekillt zu werden ist auf
Android normal — ohne das ist jedes Runtime-Update ein Glücksspiel.
Siehe [docs/RUNTIME_SWAP.md](RUNTIME_SWAP.md).

**Vollständige Ausführung von Agent-Aufgaben**
Gib dem Agenten Aufgaben: Dateien lesen und schreiben, Shell-Befehle ausführen, Volltextsuche, Projekte verwalten — bionic bash / ripgrep / pnpm / curl sind mit geprüftem ELF-Abhängigkeitsabschluss im APK enthalten. Echte Ausführungskraft, keine reine Chat-Hülle.

**Sofortige Vorschau dessen, was er baut**
Der Agent startet einen lokalen HTTP-Server (mit dem mitgelieferten node) und übergibt dir einen `http://127.0.0.1:<Port>`-Link — antippen zum Live-Vorschauen, ein Tipp zurück zur Startseite. In der Praxis verifiziert mit Mini-Games, statischen Seiten und API-Diensten.

**Agent-Fähigkeiten, die du nach Bedarf skalierst**
Drei Berechtigungsstufen, jederzeit verfügbar — Normal (Sandbox, Standard) deckt den Alltag ab; im Shizuku-Modus kann der Agent Befehle auf adb-Ebene ausführen (Prozessverwaltung / Systemeigenschaften, ohne Root); der Root-Modus gewährt vollen Lese-/Schreibzugriff (doppelte Bestätigung + automatische Sicherung). Optionen, deren Fähigkeit noch nicht bereitsteht, werden automatisch ausgegraut.

**Das Smartphone steuern (nicht „blind")**
Sobald du den Accessibility-Dienst aktivierst, kann der Agent **Bildschirminhalte lesen** (Text + Koordinaten) und gezielt nach Text oder Koordinaten tippen, um andere Apps zu automatisieren. (Accessibility muss in den Systemeinstellungen manuell eingeschaltet werden.)

**Push-Benachrichtigung bei erledigten Aufgaben**
Der Agent verschickt eine Android-Systembenachrichtigung, wenn eine lange Aufgabe fertig ist — so verpasst du im Hintergrund nichts.

**Daten bleiben strikt lokal**
Die Engine lauscht ausschließlich auf `127.0.0.1`; Sitzungen, Zugangsdaten und Arbeitsbereiche liegen im privaten Verzeichnis der App — beim Gerätewechsel oder Deinstallieren verschwinden sie genau dorthin, wo du es entscheidest.

**Selbstheilung, wenn etwas kaputtgeht**
Fehlerhafte Plugin-Konfigurationen werden automatisch auf den letzten gesunden Snapshot zurückgesetzt; die Engine startet nach einem Absturz mit exponentiellem Backoff neu; ein Vordergrunddienst hält lange Aufgaben vor der Systembereinigung am Leben.

**Erweiterungszentrum: Umgebungen per One Tap**
Das integrierte Erweiterungszentrum bietet **19 Umgebungserweiterungen** — Python, Go, Rust, Clang, OpenJDK, Git, Ruby, PHP, Perl, Lua, SQLite, FFmpeg, ImageMagick, OpenSSH, ADB, Vim und mehr — per One Tap herunterladen (und auch wieder deinstallieren), mit rot/gelb/grün Zustandsverwaltung und live Fortschrittsbalken in der Zeile. Direktverbindung zu chinesischen Mirrors (TUNA → USTC → BFSU → Termux offiziell, mit automatischem Failover), automatische Auflösung des Abhängigkeitsabschlusses, SHA-256-Prüfung und atomares Veröffentlichen. Nach der Installation wird die Shebang-Interpreter-Kette automatisch repariert (`sh`/`env`, sowie absolute Auflösung von extension-übergreifendem `perl`/`python`), sodass Skripte wie `env python3` auch ohne PATH laufen. Jede Zeile bietet **⟳ Neu installieren** (überschreibender Neu-Download, der historische Teilinstallationen repariert); die Installationsprotokolle erfassen die Eintragsanzahl pro Paket und prüfen, ob alle deklarierten Executables vorhanden sind. Die `bin`-Abhängigkeiten aller 19 Erweiterungen werden von `scripts/audit-extension-closures.py` **auf ELF-Ebene auditiert** (jede `NEEDED`-Bibliothek muss vom Abhängigkeitsabschluss abgedeckt sein, sodass Lücken in den Upstream-Metadaten früh auffallen).

**WebUI vom Computer öffnen (LAN)**
Einstellungen → Erweiterungen → **LAN-WebUI-Zugriff**. Nach dem Aktivieren öffnet ein Browser im selben Netzwerk `http://<Handy-IP>:3090` und erhält die **native dsh-WebUI, die auf dem Handy läuft** — dieselbe Oberfläche, keine Nachbildung. Jedes Mal wird ein zufälliger **6-stelliger Code** erzeugt (in die Zwischenablage kopiert, einmal angezeigt), und eine dauerhafte Benachrichtigung mit **Stopp**-Schaltfläche bleibt in der Statusleiste; Stoppen beendet den Proxy-Prozess wirklich (auch im Normalmodus). Der Proxy patcht nur seine eigenen Antworten (Secure-Context-APIs, Loopback-Prüfungen, `/api`-Same-Origin, WebSocket-Upgrades) und ändert keine Engine-Dateien. Für Terminal oder Dateitransfer gibt es weiterhin SSH über die OpenSSH-Erweiterung. Siehe [docs/LAN_WEBUI.en.md](LAN_WEBUI.en.md).

**Community-Plugins per One Tap**
Einstellungen → Erweiterungen → **Community-Plugins**: dsh-Ökosystem-Plugins auf npm suchen und mit einem Tipp installieren bzw. deinstallieren — komplett in der App. Ergebnisse werden auf Kompatibilität gefiltert, Installationen zeigen Fortschritt und Fehlergrund, und Plugins erscheinen sofort im Plugin-Panel der WebUI. Beide Stores ergänzen sich: **Plugins erweitern die Fähigkeiten des Agenten, Erweiterungen liefern die Kommandozeilenumgebung.**

**Kompilieren auf dem Smartphone**
Die Toolchains Clang / Go / Rust / Java / Ruby sind auf echten Geräten verifiziert: Kernel-Header (ndk-sysroot) sowie CPATH / LIBRARY_PATH / RUSTFLAGS / GOTMPDIR werden automatisch injiziert, sodass `clang hello.c -o hello && ./hello` einfach funktioniert; zusammen mit der namensbasierten Prozessverwaltung `psx`/`killx` und einem binärsicheren `curl` erledigt der Agent echte Entwicklungsarbeit auf dem Smartphone. **Parallele Dienste bleiben unter 400 MB Speicherbedarf.**

**Agent erweitert sich selbst**
Der Agent nutzt nicht nur das Erweiterungszentrum, sondern handelt eigenständig: Er installiert in einer Sitzung Umgebungen über die lokale Bridge und aktiviert sie automatisch (und erinnert dich anschließend daran, die Engine neu zu starten). Im Root-Modus hat er sich sogar die Android-SDK-Kommandozeilenwerkzeuge selbst installiert.

## 📚 Funktionsdetails

Zu jeder Fähigkeit gibt es ein eigenes Dokument (Design-Abwägungen, Messwerte, Fehlersuche):

| Dokument | Inhalt |
|---|---|
| [Barrierefreiheit & Gerätesteuerung](ACCESSIBILITY.en.md) | Lesen/Tippen/Eingeben/Wischen über 21 Primitive; mehrschichtige Vision, Verifikation pro Schritt; gemessen ~1,45 s/Schritt |
| [Designnotizen zur geschlossenen Schleife](LOCAL_CLOSED_LOOP.md) | Design und Entwicklung der Entscheidungs-Engine auf dem Gerät |
| [UI-Plugins für schmale Bildschirme](NARROW_UI.en.md) | Seitenleiste über volle Breite / Einstellungen neu angeordnet / rechtes Panel bildschirmfüllend |
| [LAN-WebUI](LAN_WEBUI.en.md) | Reverse-Proxy, 6-stelliger Code, dauerhafte Erinnerung und Stopp-Kette |
| [Spracheingabe](VOICE_INPUT.en.md) | zwei Erkennungskanäle, Sende-Deduplizierung, Panel-Parking, bekanntes Problem |
| [Desktop-Pet](pet/README.md) | plugin-gesteuertes System-Overlay: Einrichtung und Grenzen ([Anleitung](pet/PET_GUIDE.md)), Bridge und Interna ([Architektur](pet/PET_ARCHITECTURE.md)), Funktionsumfang und nächste Schritte ([Roadmap](pet/PET_ROADMAP.md)) |
| [Benachrichtigungen & Hintergrund](NOTIFICATIONS.en.md) | KI-Fortschritt, Aufgabenende, LAN-Erinnerung, sauberes Beenden |
| [Versionshinweise (Archiv)](release-notes/) | `RELEASE_NOTES_*.md` je Version (ab v1.3.0) außerhalb des Repo-Roots archiviert |
