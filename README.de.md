# ![DSH Mobile · DeepSeek Harness für Android · Auf dem Smartphone entwickeln wie am PC](docs/promo/local-build-de.png)

<h3 align="center">Die meisten ähnlichen Projekte konzentrieren sich auf Oberfläche und Portierung.<br>DSH Mobile bringt zwei andere Dinge: <b>eine vollständige Build-Umgebung auf dem Smartphone</b> und <b>einen Agenten, der das Smartphone selbst bedienen kann</b>.</h3>

<p align="center">
  <b>Nativer Start 2,3 s · Linux-Container Ende-zu-Ende 1,33 s · 2,4 ms pro Befehl in Linux<br>
  20 Toolchains · Signiertes APK auf dem Smartphone bauen · 176 Geräterouten · Ohne Root</b><br>
  <sub>Start: auf OnePlus 15T / Android 16 gemessen, siehe <a href="docs/STARTUP_MEASUREMENT.md">Startmessung</a> · 2,4 ms: Vergleich auf demselben Gerät (OPPO PLZ110 / Android 16), siehe <a href="docs/LOCAL_ENGINEERING.md">lokale Entwicklung</a> · Routenzahl laut Live-Ausgabe von <code>dev raw</code></sub>
</p>

<p align="center">
  <b><a href="https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest">Android-Stable herunterladen</a></b> ·
  <a href="#leistung">Leistung</a> ·
  <a href="#build-umgebung">Build-Umgebung</a> ·
  <a href="#smartphone-steuerung">Smartphone-Steuerung</a> ·
  <a href="#installation">Installation</a> ·
  <a href="docs/README.md">Doku</a><br>
  <sub><a href="README.md">简体中文</a> · <a href="README_EN.md">English</a> · Deutsch</sub>
</p>

[![Downloads](https://img.shields.io/github/downloads/Soodok/Deepseek-Harness-Local-Android/total?style=for-the-badge&label=downloads&color=2563eb)](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases)
[![Stars](https://img.shields.io/github/stars/Soodok/Deepseek-Harness-Local-Android?style=for-the-badge&color=f59e0b)](https://github.com/Soodok/Deepseek-Harness-Local-Android/stargazers)
[![Release](https://img.shields.io/github/v/release/Soodok/Deepseek-Harness-Local-Android?style=for-the-badge&color=16a34a)](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest)

[![CI](https://github.com/Soodok/Deepseek-Harness-Local-Android/actions/workflows/android-build.yml/badge.svg)](https://github.com/Soodok/Deepseek-Harness-Local-Android/actions/workflows/android-build.yml)
![Platform](https://img.shields.io/badge/Platform-Android%208.0%2B%20~%2016-3ddc84?logo=android&logoColor=white)
[![Telegram](https://img.shields.io/badge/Telegram-Join_group-26A5E4?logo=telegram&logoColor=white)](https://t.me/+4VN3pYyH6i8yNDA1)
[![Afdian](https://img.shields.io/badge/%E7%88%B1%E5%8F%91%E7%94%B5-%E8%B5%9E%E5%8A%A9%E4%BD%9C%E8%80%85-946ce6?style=for-the-badge&logo=heart&logoColor=white)](https://afdian.com/a/114514soodok)

---

## Leistung

### Nativer Kaltstart

| Szenario | Gerät | Kaltstart bis Engine bereit |
|---|---|---|
| Echtes Gerät | OnePlus 15T (Android 16) | **2,3 s** |
| Echtes Gerät, Median aus 5 Läufen | OPPO PLZ110 (Android 16) | **3,79 s** (3,38 – 4,37 s) |
| Mittelklasse | Verschiedene Android-Hersteller | **5 – 6 s** |
| Speicherarmes Gerät | Unisoc-Uhr (3 GB RAM) | **13 s** |
| Emulator | x86_64 / 2,5 GB | **2,2 – 2,7 s** |

<sub>Messung: vom System-`Start proc` bis zur bestandenen Engine-Gesundheitsprüfung, ohne WebView-Erstbild. Messskript und Rohdaten pro Lauf: [docs/STARTUP_MEASUREMENT.md](docs/STARTUP_MEASUREMENT.md).</sub>

### Linux-Container

| Kennzahl | Gemessen |
|---|---|
| Von null zu Linux zu Engine bereit, Median Ende-zu-Ende | **1,33 s** (Container-Ebene 0,8%) |
| Container-Start | **31 ms** |
| Alpine-Kaltstart / Ubuntu-Kaltstart | 0,1-s-Bereich / 2,6 – 4,2 s |

Vergleich auf demselben Gerät (OPPO PLZ110 / Android 16 / Kernel 6.12.38, siehe [lokale Entwicklung](docs/LOCAL_ENGINEERING.md)):

| Kennzahl | `dsh_alpine` (ohne Root) | `chroot` (braucht Root) | `proot` (ohne Root) |
|---|---|---|---|
| Ein Befehl in Linux | **2,4 ms** | 1,6 ms | 19 – 33 ms |
| Speicher beim Engine-Betrieb | 180 – 186 MB | 181 – 187 MB | — |
| Datei-IO | etwa **30×** `proot` | — | Basis |
| syscall | **2,7×** `proot` | — | Basis |

8 – 14× schneller als `proot`, nur etwa 1 ms langsamer als das Root-only `chroot`; der Loader selbst belegt 1,8 MB RSS.

---

## Build-Umgebung

**20 Toolchains, per Ein-Klick im Extension Center installierbar.** Die Java-/Android-Kette baut direkt auf dem Smartphone ein signiertes APK.

| Kategorie | Toolchain | Binärdateien |
|---|---|---|
| C / C++ | Clang / LLVM | `clang` `clang++` `make` |
| JVM | OpenJDK 17 | `java` `javac` `jar` |
| Android-Build | android-buildtools | `aapt` `aapt2` `apksigner` `gradle` `d8` |
| Build-System | CMake | `cmake` |
| Rust | Rust | `rustc` `cargo` |
| Go | Go | `go` `gofmt` |
| Python | Python | `python3` `pip3` |
| Weitere Sprachen | Ruby / PHP / Lua / Perl | `ruby` `gem` `php` `lua` `perl` |
| Versionskontrolle | Git | `git` |
| Packen | Archivers | `zip` `unzip` `xz` |
| Medien | FFmpeg / ImageMagick | `ffmpeg` `ffprobe` `magick` `convert` |
| Datenbank | SQLite | `sqlite3` |
| Remote | OpenSSH / ADB | `ssh` `scp` `adb` `fastboot` |
| Lokale Inferenz | llama.cpp | `llama-server` `llama-cli` `llama-embedding` |
| Editor | Vim | `vim` |

Zusätzliche Pakete: Reverse Engineering (radare2, jadx, binwalk), Netzwerk (tailscale, wireguard, frp), Debugging (gdb, strace, valgrind) und mehr.

Repo klonen, dateiübergreifend ändern, Tests laufen lassen, lokalen Server starten und in der App über `127.0.0.1` ansehen — alles auf dem Smartphone, ohne PC, Root oder Termux. Anpassungsnotizen: [LOCAL_ENGINEERING](docs/LOCAL_ENGINEERING.md).

### Laufzeitumgebungen

| Was du ausführen willst | Welche Umgebung |
|---|---|
| Übliche Node-/Python-/Go-/Rust-/C-Toolchains | Natives bionic |
| Vorkompilierte CLIs nur als glibc-Build | Ubuntu (`apt` für Abhängigkeiten) |
| Systemsoftware über `apk add` / `apt install` | Alpine oder Ubuntu |
| glibc-eigene Bibliotheken wie jemalloc / libnuma | Ubuntu (glibc 2.39) |

| Distribution | libc | Paketmanager | Quelle |
|---|---|---|---|
| Alpine 3.22 | musl | `apk` | Im APK enthalten, offline nutzbar |
| Ubuntu 24.04 base | glibc 2.39 | `apt` | Wird beim ersten Netzwerkzugriff geladen |

Alle drei Umgebungen teilen Arbeitsbereich und Konfiguration; ein Wechsel erfordert keine Neuinstallation.

---

## Smartphone-Steuerung

**1354 Berechtigungserklärungen · 176 HTTP-Routen · 21 unabhängige Fähigkeitsschalter**<br>
<sub>Zahlen ändern sich mit Versionen; maßgeblich ist die Live-Ausgabe von `dev raw` und `GET /dev/help`. Schalter sind standardmäßig alle aus und werden einzeln vom Nutzer freigegeben.</sub>

| Fähigkeit | Beschreibung |
|---|---|
| **Bildschirm lesen + bedienen** | Barrierefreiheits-Baum, Screenshots, OCR; Tippen / Langdrücken / Wischen / Ziehen / Pinch / Eingabe, mit automatischer Ergebnisprüfung |
| **Aktionsvisualisierung** | Zeichnet auf dem Bildschirm, wo der Agent tippen wird |
| **Virtuelle Hardware** | Registriert Tastatur-/Maus-/Medientasten-Eingabegeräte (Root) |
| **Netz pro App trennen** | Traffic per App-UID abfragen, Netzwerk einer einzelnen App kappen (Root) |
| **Bluetooth** | Scan, GATT, RFCOMM; Smartphone als BLE-Peripheriegerät oder als Bluetooth-Tastatur für andere Geräte |
| **Benachrichtigungen** | Lesen, Sammelzusammenfassung, direkt antworten |
| **Sensoren** | Beschleunigung / Gyroskop / Licht / Nähe / Schrittzähler / Magnetfeld / Luftdruck, Szenenerkennung |
| **Persönliche Daten** | Kalender / Kontakte / SMS / Anrufliste, vier unabhängige Berechtigungen |
| **Gerätesteuerung** | WLAN / Bluetooth / Lautstärke / Helligkeit / Taschenlampe / Vibration / Medien / Erinnerungen / Geofence / NFC-Tag lesen |
| **Systemebene** | Vollständige Befehle für Prozesse, Dateien, Properties, Dienste, Pakete, Mounts und Logs im Root-Modus |

Vollständige Listen: [Gerätefunktionen und Schalter](docs/DEVICE_REFERENCE.md) · [Berechtigungen und Umfang](docs/CAPABILITY_MAP.md) · [Barrierefreiheit und Aktionsprüfung](docs/ACCESSIBILITY.md)

<details>
<summary><b>Vollständige Fähigkeitsübersicht</b></summary>

| Ebene | Fähigkeit |
|---|---|
| **Sehen** | Barrierefreiheits-Baum (Koordinaten / Rolle / klickbar), Screenshots (ohne MediaProjection-Abfrage), OCR-Fallback, Frame-Differenz, Bildschirmänderungs-Überwachung |
| **Handeln** | Tippen / Langdrücken / Doppeltippen / Wischen / Ziehen / Pinch / Eingabe / Taste / App starten / Intent bauen / Scroll-Suche / Scroll-Sammeln / Warten / Bedingungen |
| **Geschlossener Regelkreis** | Ein `PICK → ACT → VERIFY → RETRY`-Executor aus 21 Aktionsprimitiven; bei Fehlern wechselt er Anker, Aktion oder Pfad und gibt Fehlerbelege (Kandidaten, Screenshot, Grund) an die Entscheidungsschicht zurück |
| **Visualisierung** | `dev hand` zeichnet den nächsten Tipp des Agenten auf den Bildschirm: Grün = Tippen / Orange = Langdrücken / Blau = Wischen, blendet nach 2,5 s aus, frisst keine Berührungen |
| **Wahrnehmung** | Akku / Temperatur / Lautstärke / Speicher / Netzwerk / Vordergrund-App / Beschleunigung / Gyroskop / Licht / Nähe / Schrittzähler / Magnetfeld / Luftdruck |
| **Kontext** | `dev context` liefert in einem Aufruf Zeit + Bildschirm + Sperre + Doze + Akku + Netzwerk + Vordergrund-App + Benachrichtigungsübersicht + ob gestört werden soll |
| **Persönliche Daten** | Kalender / Kontakte / SMS / Anrufliste (**vier unabhängige Berechtigungen**) |
| **Benachrichtigungen** | Liste / Zusammenfassung / **direkte Antwort (RemoteInput)** |
| **Steuerung** | WLAN / Bluetooth / Lautstärke / Helligkeit / Taschenlampe / Vibration / Mediensitzung / Erinnerungen / Geofence / NFC-Tag lesen |
| **Funk** | Bluetooth-Scan + Advertising + GATT + RFCOMM, Smartphone als BLE-Peripheriegerät, Smartphone als Bluetooth-Tastatur, HCI-Binärlog-Analyse, WLAN-Link und Capture |
| **Netzwerk** | Traffic per App-UID abfragen, **Firewall-Regel pro UID einfügen** (nur die Ziel-App, nicht das Gerät selbst) |
| **Virtuelle Hardware** | Tastatur / Maus / Medientasten über `/dev/uhid` als Eingabegeräte registrieren |
| **Systemebene** | Das `root`-Gate-Skript bietet 19 Unterbefehle: Prozess / Datei / Property / Dienst / Paket / Einstellungen / Netzwerk / Mount / Log / beliebiger Befehl |

</details>

### Drei Berechtigungsmodi

| Modus | Engine-Identität | Was möglich ist |
|---|---|---|
| **Normal** | App-Sandbox-Identität | Arbeitsbereich, Dateien, Shell, Node, PTY, Plugins, die meisten normalen Android-Fähigkeiten |
| **Shizuku** | App-Identität + Shell-Brücke | `dumpsys` / `cmd` / `pm` / `am`, einige Systemoperationen |
| **Root** | uid 0 | `/dev/uhid`-Virtuelleingabe, UID-Firewall, Doze-Allowlist, Systemprozesse und -dateien, Funk auf tiefer Ebene |

**Vier selbst auferlegte Root-Regeln** (Projektauflagen, keine Systemgrenzen):

1. `rm` / `exec` / `prop set` / `pm uninstall` sind **standardmäßig Dry-Run** und verlangen explizit `confirm=1`.
2. Schutz kritischer Prozesse: Befehle auf `init` / `zygote` / `zygote64` / `system_server` / `surfaceflinger` / `servicemanager` / `logd` / `vold` / `netd` werden immer abgelehnt.
3. `rm` löscht nicht wirklich: verschiebt in die Quarantäne `/data/local/tmp/dsh-root-trash/<batch>/`, wiederherstellbar mit `root undo <batch>`.
4. **SELinux-Policies werden nie geändert**: kein `setenforce` / `supolicy` / `magiskpolicy` / `sepolicy-inject` im ausführbaren Code.

---

## Routenvergleich

Jede Route trifft andere Kompromisse; die Tabelle vergleicht Schwerpunkte, kein Ranking. Bei UI-Reife, Portierungsabdeckung und Ökosystemgröße sind andere Projekte besser.

| | Leichter Chat-Port | Handgebautes Linux | `proot`-Container | **DSH Mobile** |
|---|---|---|---|---|
| Stärke | Schneller Einstieg, leichte UI | Vollständige Umgebung, volle Kontrolle | Etablierter Weg, Linux ohne Root zu fahren | Build-Umgebung + Smartphone-Fähigkeiten zugleich |
| Root nötig | Nein | Nein | Nein | Nein (voller Kanal verfügbar, wenn gerootet) |
| Zusätzliches Linux nötig | Nein | Ja | Meist | Nein |
| Nativer Start | In leichten Szenarien schneller | Minuten | Ab 10 s | 2,3 s<sup>1</sup> |
| Container-Start | N/A | Minuten | Braucht volle Rootfs | 1,33 s Ende-zu-Ende (Container-Ebene 0,8%) |
| Rootless-Container-Leistung | — | N/A | 19 – 33 ms/Befehl<sup>2</sup> | 2,4 ms/Befehl<sup>2</sup> |
| C / C++ auf dem Smartphone | Meist nicht | Ja | Ja | Ja |
| Java / APK auf dem Smartphone | Meist nicht | Teilweise | Teilweise | Ja (JDK 17 + gradle + aapt2 + apksigner) |
| glibc-Kompatibilität | Nein | Ja | Ja | Optionaler Container (Alpine + Ubuntu, zwei Rootfs) |
| Smartphone-Fähigkeiten für den Agenten | Meist über die Oberfläche | Selbst schreiben | Selbst schreiben | 176 Routen / 42 Katalogbereiche / 21 Schalter |
| Root-Fähigkeiten | Nein | Nachrüsten | Nachrüsten | 19 Unterbefehle + vier Selbstauflagen |
| Sofort nach Installation nutzbar | Ja | Nein | Nein | Ja |

<sub><sup>1</sup> OnePlus 15T / Android 16, siehe [Startmessung](docs/STARTUP_MEASUREMENT.md). <sup>2</sup> Vergleich auf demselben Gerät (OPPO PLZ110 / Android 16), siehe [lokale Entwicklung](docs/LOCAL_ENGINEERING.md). Ausführlicher Routenvergleich: [docs/android-agent-routes.md](docs/android-agent-routes.md).</sub>

<p align="center">
  <img src="docs/promo/native-sessions.png" width="30%" alt="Gespräche nach Arbeitsbereich durchsuchen und Titel suchen">
  <img src="docs/promo/native-models.png" width="30%" alt="Modelle nach Anbieter suchen und Denkaufwand wählen">
  <img src="docs/promo/native-devices.png" width="30%" alt="Zwischen lokalen und verbundenen Geräten wechseln und Verbindungsstatus prüfen">
</p>

<p align="center"><sub>Arbeitsbereiche &amp; Gespräche　·　Modell &amp; Denkaufwand　·　Gerätewechsel<br>Entwickler-Oberfläche, mit Beispieldaten.</sub></p>

---

## Installation

**Voraussetzungen: Android 8.0+, 64-Bit-ARM (`arm64-v8a`).** Modelle sind nicht im APK; die Inferenz läuft über die API oder den Modellservice, den du konfigurierst, und braucht Netzwerk.

Wähle ein Paket unter **Assets** der [Release-Seite](https://github.com/Soodok/Deepseek-Harness-Local-Android/releases/latest) (Größen stehen dort; siehe [Paket wählen](docs/GETTING_STARTED.md#选择安装包)):

| Paket | Beschreibung |
|---|---|
| **Vollpaket** `arm64-v8a-release.apk` | Laufzeit enthalten, sofort nutzbar, startet offline. Empfohlen |
| Lites Paket `-noruntime.apk` | Kleineres APK; lädt die Laufzeit beim ersten Start |
| Emulator-Paket `x86_64` | Für x86_64-Emulatoren |

Erster Start: Laufzeitmodus wählen → warten, bis die Laufzeit bereit ist → Modell-API-Schlüssel konfigurieren oder anmelden → Arbeitsbereich wählen. Build-Umgebung prüfen (zuerst Clang im Extension Center installieren):

```text
Erstelle hello.c, das Hello from Android ausgibt. Kompiliere es mit clang zu hello, führe es aus und schick mir die Befehle, den Exit-Code und die Ausgabe.
```

Erwartete Ausgabe `Hello from Android`, Exit-Code `0`. [Prüfschritte](docs/GETTING_STARTED.md#试一次本地编译)

| Laufzeitmodus | Beschreibung |
|---|---|
| **Normal** | Kein Root nötig; Engine, Kompilieren, Dateien und die meisten normalen Fähigkeiten funktionieren |
| Shizuku | Ergänzt `dumpsys` / `cmd` / `pm` / `am` und ähnliche Systemoperationen |
| Root | Öffnet Systemebenen-Fähigkeiten: virtuelle Eingabe, Netz pro App trennen, Systemprozesse und -dateien |

**Barrierefreiheit muss manuell aktiviert werden:** Einstellungen → Bedienungshilfen → `DSH Screen Tap`; unter Android 13+ zusätzlich „Vollständige Gerätesteuerung erlauben" bestätigen. Die App kann sie nicht still aktivieren.

**Linux-Umgebung ist optional:** In den Einstellungen in den Linux-Modus wechseln; Alpine wird offline bereitgestellt, Ubuntu lädt beim ersten Mal etwa 30 MB.

---

## Werbung · Infistar

> Der folgende Block ist eine Werbeanzeige. DSH Mobile ist an keinen Modellanbieter gebunden; ohne sie funktioniert alles.

<a href="https://www.infistar.cc/register?aff=DEEPSEEKHARNESSL&amp;ref_source=link"><img src="docs/promo/infistar-zh-2x1-DSH-Mobile.png" alt="Infistar-Werbung" width="420"></a>

Noch keine passende Drittanbieter-API? Laut Infistar genügt ein API-Schlüssel für Claude, GPT, Gemini, Grok, DeepSeek und weitere Modelle.

- **Registrieren**: [über den Empfehlungslink bei Infistar anmelden](https://www.infistar.cc/register?aff=DEEPSEEKHARNESSL&ref_source=link) (der Link trägt Empfehlungsparameter). Startguthaben und ähnliche Aktionen richten sich nach den Regeln des Anbieters; dieses Projekt garantiert weder das Guthaben noch die Auszahlung.
- **Vorlage nutzen**: In nativen Builds mit dieser Vorlage: Einstellungen → Modellkonfiguration → Infistar öffnen, „Vorbelegung" wählen, die Serveradresse prüfen und dann den API-Schlüssel dieses Anbieters eintragen, Modelle erkennen lassen und speichern.
- **Keine Pflicht**: Du kannst auch andere Anbieter in der Modellkonfiguration eintragen oder dich bei deinem eigenen Modelldienst anmelden. API-Nutzung, Datenverarbeitung und Abrechnung richten sich nach dem gewählten Anbieter.

---

## Vollständige Fähigkeitsliste

Die unten nach Gruppen aufgeführten Endpunkte, Fähigkeitsschalter, Gate-Skripte und Aktionsprimitive stammen aus früheren Versionen. Zahlen ändern sich mit Versionen; **maßgeblich ist die Live-Ausgabe von `dev` / `dev raw` und [Gerätefunktionen und Schalter](docs/DEVICE_REFERENCE.md).**

<details>
<summary>Endpunktliste</summary>

**Wahrnehmung**

| Endpunkt | Fähigkeit |
| --- | --- |
| `GET /dev/status` | Geräteübersicht: Akku / Temperatur / Lautstärke / Bildschirm / Speicher / Netzwerk / Vordergrund-App |
| `GET /dev/ping` | Ob Brücke und Barrierefreiheit online sind (schnellster Health-Check) |
| `GET /dev/sensors` | Sensorwerte: `type=accel\|gyro\|light\|proximity\|step\|magnet\|pressure` |
| `GET /dev/notifications` | Aktuelle Benachrichtigungen (braucht Benachrichtigungszugriff), `limit=20` |
| `GET /dev/media` | Aktuelle Mediensitzung: Titel / Künstler / Fortschritt / Wiedergabestatus |

**Persönliche Daten** (jeweils eigene Berechtigung)

| Endpunkt | Fähigkeit |
| --- | --- |
| `GET /dev/calendar` | Termine abfragen; `from` / `to` als Millisekunden-Zeitstempel |
| `GET /dev/contacts` | Kontakte suchen: `q=<Stichwort> limit=20` |
| `GET /dev/sms` | SMS lesen: `q=<Stichwort> limit=20` |
| `GET /dev/calls` | Anrufliste: `limit=20` (braucht `READ_CALL_LOG`) |

**Steuerung**

| Endpunkt | Fähigkeit |
| --- | --- |
| `POST /dev/control` | `op=wifi\|bt\|volume\|brightness\|torch\|vibrate`; WLAN / Bluetooth liefern unter Android 10+ `user_confirmation_required` |
| `POST /dev/clipboard` | Zwischenablage lesen / schreiben |
| `POST /dev/media` | Mediensteuerung: `op=play\|pause\|toggle\|next\|previous\|stop\|seek\|volume\|stream-volume` |
| `POST /dev/sms` | SMS-Editor öffnen (sendet nicht selbst; der Nutzer bestätigt) |
| `POST /dev/notify-reply` | Auf eine beantwortbare Benachrichtigung im Namen des Nutzers antworten (RemoteInput) |
| `POST /dev/calendar` | Termin anlegen |

**Planung**

| Endpunkt | Fähigkeit |
| --- | --- |
| `POST /dev/remind` | Erinnerung anlegen mit `in_seconds=` oder `at=<ISO8601>`, `repeat={"kind":"once\|daily\|weekday"}`; offline und überlebt Neustarts |
| `GET /dev/remind-list` | Alle Erinnerungen auflisten |
| `POST /dev/remind-cancel` | Erinnerung abbrechen |

**Funk auf tiefer Ebene und Wahrnehmungserweiterungen**

| Endpunkt | Fähigkeit | Root nötig |
| --- | --- | :-: |
| `POST /dev/bt` | Bluetooth tief: `op=status\|enable\|disable\|scan\|advertise\|connect\|services\|read\|write\|rfcomm\|log`; `log` unterstützt `format=binary` zum Parsen von HCI-Captures | Teilweise |
| `POST /dev/wifi-radio` | WLAN tief: `op=status\|scan\|enable\|disable\|link\|capture` | Capture braucht Root |
| `POST /dev/net` | Traffic / Netz pro App (UID) trennen; Abfrage braucht kein Root, Blockieren schon | Blockieren braucht Root |
| `POST /dev/ble` | Smartphone als BLE-Peripheriegerät (GATT-Server), andere Geräte lesen/schreiben deine Characteristics | |
| `POST /dev/bt-hid` | Smartphone als Bluetooth-Tastatur für andere Geräte (HID Device; manche OEMs blockieren das) | |
| `POST /dev/pulse` | Morsecode per Vibration: Ergebnis ohne Bildschirm und Ton | |
| `GET /dev/context` | Kontextbus: Zeit / Bildschirm / Sperre / Doze / Akku / Netzwerk / Vordergrund-App / Benachrichtigungsübersicht + `should_nudge` | |
| `POST /dev/nudge` | Gate für proaktive Hinweise: Ruhezeiten / Bildschirm aus / gesperrt / Doze / 30-Minuten-Cooldown pro Schlüssel; jeder Treffer lehnt ab und nennt den Grund | |
| `POST /dev/hand` | „Hand des Agenten"-Visualisierung: `op=tap\|path\|clear\|hide\|status\|debugbg` | |
| `GET /dev/notify-digest` | Benachrichtigungsübersicht: Zählung pro App + letzter Zeitpunkt (kein Text) | |
| `POST /dev/scene` | Szenenerkennung aus Sensoren: dark / covered / outdoor / still / moving / walking / running / altitude_change | |
| `POST /dev/screenwatch` | Bildschirmänderung: nur `changed_ratio` / `mean_delta` / Änderungsraster, kein Video, kein Bild | |
| `POST /dev/doze` | Self-Service für die Akku-Optimierungs-Allowlist: `op=add\|remove\|list`, meldet, ob es gewirkt hat | |
| `GET /dev/nfc` | NFC-Hardwarestatus | |
| `POST /dev/nfc` | NFC-Tag im Vordergrund lesen (NDEF-Text und Rohbytes); kein Schreiben, keine Kartenemulation | |
| `POST /dev/geofence` | Geofence: `op=list\|add\|remove\|clear` | |

**Bildschirm und Interaktion**

| Endpunkt | Fähigkeit |
| --- | --- |
| `POST /dev/dialog` | Dialogerkennung: geometrische Heuristik (paarige Bottom-Buttons) findet Systemdialoge und sichere Buttons |
| `POST /dev/verify` | Prüfen, ob eine Aktion wirklich gewirkt hat (Bildschirm vorher/nachher), `expect=` / `gone=true\|false` / `timeout_ms=` |
| `GET /dev/record` | Status der Bildschirmaufnahme |
| `POST /dev/record` | Bildschirmaufnahme; `op=audio` nimmt Audio anderer Apps auf |
| `GET /dev/hid` | Status virtueller HID-Geräte |
| `POST /dev/hid` | Virtuelle HID-Geräte: Tastatur / Maus / Medientasten registrieren und Tasten injizieren; `op=status\|create\|key\|tap\|text\|mouse\|destroy` |

**Berechtigungs-Self-Service und Diagnose**

| Endpunkt | Fähigkeit |
| --- | --- |
| `GET /dev/perms` | Berechtigungsübersicht: deklariert / erteilt / fehlend (plus `GET /dev/perms/status` für Details) |
| `POST /dev/perms` | Berechtigungen erteilen, Body `{"force":true}` |
| `POST /dev/perms/revoke` | Angegebene Berechtigungen entziehen, Body `{"perms":[...]}` |
| `GET /diag` | Brücken-Selbstdiagnose: Port / Token / Barrierefreiheit / Fähigkeitsschalter |

</details>

<details>
<summary>Fähigkeitsschalter</summary>

Jede Fähigkeit braucht deine Freigabe und ist standardmäßig aus. Schalter liegen in den `capabilities`-Einstellungen mit dem Schlüsselpräfix `cap.`:

| Schalter | Deckt ab |
| --- | --- |
| `status` | Geräteübersicht, Kontextbus |
| `sensor` | Sensorwerte, Szenenerkennung |
| `notify` | Proaktive Hinweise |
| `notify_read` | Benachrichtigungsliste, Übersicht |
| `notify_action` | Benachrichtigungen im Namen des Nutzers beantworten |
| `clipboard` | Zwischenablage lesen / schreiben |
| `control` | Hardwareschalter, Vibration, Doze-Allowlist, Dialogerkennung, Aktionsprüfung, „Hand des Agenten" |
| `wifi` | WLAN tief |
| `bt` | Bluetooth tief, BLE-Peripherie, Bluetooth-HID |
| `sched` | Erinnerungen |
| `media` | Mediensitzung lesen / schreiben |
| `personal_calendar` | Kalender lesen / schreiben |
| `personal_contacts` | Kontakte |
| `personal_sms` | SMS lesen / schreiben |
| `personal_calls` | Anrufliste |
| `personal` | Hauptschalter für persönliche Daten |
| `rf` | NFC, Geofence |
| `screen_capture` | Bildschirmänderungs-Überwachung, Bildschirmaufnahme |
| `hid` | Virtuelle HID-Geräte |
| `net` | Traffic-Abfrage und Netz pro UID trennen |
| `root` | Systemweite Gate-Skripte |

</details>

<details>
<summary>Gate-Skripte</summary>

Gate-Skripte sind Kommandozeilen-Einstiege, die der Agent direkt aufruft — sparsamer als `dev api` und besser skriptbar:

| Gate-Skript | Zweck |
| --- | --- |
| `dev` | Einheitlicher selbsterklärender Einstieg: Katalog, Nutzung, Ausführung, direkte API-Aufrufe, Routentabelle |
| `scr` | Bildschirm-Skript: dump / shot / tap / input / swipe / key / find / changed / batch |
| `loop` | Lokaler Regelkreis-Executor: mehrstufigen Plan auf einmal, `PICK → ACT → VERIFY → RETRY` |
| `fast` | „Denkschalter" für Barrierefreiheitsarbeit: Störungen kurz abschalten |
| `root` | System-Unterbefehle: `info` `ps` `kill` `cat` `ls` `rm` `undo` `cp` `mv` `chmod` `chown` `prop` `svc` `pm` `settings` `net` `mount` `journal` `exec` |
| `hid` | Einmaliger virtueller HID-Executor: `probe` / `create` / `tap` / `text` / `key` / `mouse` |
| `mcp` | Geräte-MCP-Server (stdio JSON-RPC): `serve` / `list` / `selftest` / `probe` |
| `psx` | Prozesse auflisten |
| `killx` | Prozesse per PID oder Namensmuster beenden |
| `say` | Text vorlesen |
| `media` | Aktuell laufende Medien steuern |
| `notify` | Benachrichtigung senden |
| `notify-reply` | Auf eine beantwortbare Benachrichtigung im Namen des Nutzers antworten |
| `remind` | Erinnerungen |
| `bt-radio` | Bluetooth-Anwendungsschicht: Scan / Advertising / GATT / RFCOMM |
| `wifi-radio` | WLAN tief (über `iw`): Scan (inkl. versteckter SSIDs) / Link / Capture |
| `device-control` | Hardwareschalter |
| `device-status` | Einmalige Geräteaufnahme |
| `device-ping` | Schnellster Health-Check (Brücke + Barrierefreiheit) |
| `dev-calendar` / `dev-clip` / `dev-contacts` / `dev-sms` / `dev-phone` | Endpunkte für persönliche Daten |
| `dev-dialog` / `dev-verify` | Dialogerkennung und Aktionsprüfung |
| `dev-geofence` / `dev-nfc` | Geofence und NFC |
| `dev-record` / `dev-sensors` | Bildschirmaufnahme und Sensoren |
| `getperm` / `grantperm` / `revokeperm` | Berechtigungen abfragen, erteilen, entziehen |
| `_dsh_http.sh` | Gemeinsame Bibliothek: HTTP-Client über bash-eigenes `/dev/tcp`; kein eigener Einstieg |

Aktionsprimitive von `loop`:

`tap` `tap_text` `double_tap` `long_press` `swipe` `drag` `pinch` `input` `key` `launch` `intent` `scroll` `scroll_find` `scroll_collect` `set_switch` `collect` `repeat` `repeat_until` `back_to` `sleep` `noop`

</details>

---

## Grenzen

- **Kein On-Device-LLM**: Modelle sind nicht im APK; die Inferenz läuft über die API oder den Modellservice, den du konfigurierst.
- **Keine Sicherheits-Sandbox**: Auch die Linux-Umgebung isoliert keinen nicht vertrauenswürdigen Code; im Root-Modus hat der Agent Lese-/Schreibzugriff auf das ganze Gerät.
- **Manche Berechtigungen gehen nicht still**: Barrierefreiheit, Aufnahme-Freigabe, WLAN-/Bluetooth-Schalter unter Android 13+ und Ähnliches brauchen deine manuelle Bestätigung; verweigert das System, kommt `user_confirmation_required` statt eines vorgetäuschten Erfolgs.
- **Lange Aufgaben können unterbrochen werden**: Force-Stop, aggressive Energiesparer, Hersteller-Hintergrundfreezing und Neustarts können eine Aufgabe abbrechen; neu starten.
- **Barrierefreiheit liest nicht alles**: Reines Canvas, Spiele und einige geschützte Seiten liefern keinen brauchbaren Baum.
- **Wofür du es nicht nutzen darfst**: keine virtuelle Eingabe, Barrierefreiheit oder Root zum Umgehen von Risikokontrollen, Täuschen anderer oder Bedienen nicht autorisierter Geräte.

---

## FAQ

**Braucht es Root?** Nein. Der Normalmodus führt Engine, Kompilieren, Dateien und die meisten normalen Fähigkeiten schon aus; Root öffnet nur zusätzlich die Systemebene.

**Braucht der Linux-Arbeitsbereich Root?** Nein. Er läuft komplett in der App-Sandbox.

**Kann man wirklich ein APK auf dem Smartphone bauen?** Ja — OpenJDK 17 + gradle + aapt2 + apksigner + d8, alles nach Installation der `android-buildtools`-Erweiterung verfügbar.

**Erlaubt das Vollpaket Offline-Chat?** Nein. Das Vollpaket enthält die gesamte bionic-Node-Laufzeit (418,1 MB entpackt, 15292 Dateien) und keine Modellgewichte. Cloud-Modelle brauchen weiter Netzwerk, und zusätzliche Tools laden vielleicht Abhängigkeiten.

**Alpine oder Ubuntu?** Standard ist Alpine (klein, offline, schnell); nimm Ubuntu, wenn du glibc-only vorkompilierte Programme oder das `apt`-Ökosystem brauchst.

**Warum finde ich den Compiler nicht?** Prüfe zuerst, ob die aktuelle Sitzung lokal oder auf einem Remote-Host läuft, und dann, in welcher Umgebung die Erweiterung installiert ist. Lass den Agenten `command -v clang` ausführen, um den aktuellen Pfad zu sehen.

**Ich habe das Gerät gewechselt und meine Gespräche sind weg?** Die Gesprächsliste folgt dem aktuellen Host; wechsle zurück auf lokal, um sie wiederzusehen.

**Die Fähigkeit „existiert", aber der Agent kennt sie nicht?** Alle fünf Bedingungen müssen gelten: ① Implementierung in der Brücke registriert; ② im Fähigkeitskatalog eingetragen; ③ Fähigkeitsschalter von dir freigegeben; ④ Umgebungshandbuch aktualisiert; ⑤ Engine neu gestartet. Selbstcheck:

```bash
dev
dev api GET /dev/help
dev api GET /dev/routes
```

**Wie öffne ich die Telefon-WebUI vom Computer?** Aktiviere LAN-WebUI in den Einstellungen, starte den Proxy und nutze den Einmalcode, siehe [LAN-WebUI](docs/LAN_WEBUI.en.md). **Das legt einen Agenten offen, der Dateien bearbeiten und Befehle ausführen kann — nur in vertrauenswürdigen Netzen nutzen und danach wieder abschalten.**

**Kann ich es zusammen mit einer handgebauten Linux-Umgebung nutzen?** Ja, es läuft dieselbe Engine, der Unterschied liegt nur in der Laufzeitschicht.

### Mehr ausprobieren

| Aufgabe | Einstieg |
|---|---|
| Offizielle DeepSeek-Gespräche importieren | [Exportformat, Einstiege und Größenlimits](docs/GETTING_STARTED.md#导入官方对话) |
| Ein Gespräch auf einem anderen Gerät fortsetzen | [Geräte wechseln und koppeln](docs/GETTING_STARTED.md#连接其他设备) |
| Builds nur in einem Remote-Verzeichnis ausführen | [SSH-Arbeitsbereiche](docs/SSH.md) |
| Die Telefon-Oberfläche im Computer-Browser öffnen | [LAN-WebUI](docs/LAN_WEBUI.en.md) |

---

## Haftungsausschluss

Unabhängiges Community-Projekt, **nicht mit DeepSeek verbunden**.

Nur auf Geräten nutzen, die du besitzt oder für die du ausdrücklich autorisiert bist. Die Systemgrenzen von Normal / Shizuku / Root sind völlig verschieden; im Root-Modus können vom Agenten erzeugte Befehle Systemdateien, App-Daten, Netzwerkregeln und Gerätekonfiguration ändern oder löschen.

Risiken und Folgen trägst du selbst: Datenverlust, App- oder Systemschaden, ein nicht mehr startfähiges Gerät, Konto- oder Nutzungsbedingungen-Risiken sowie Folgen von Root / Shizuku / Barrierefreiheit / Automatisierung.

API-Nutzung, Datenverarbeitung und Abrechnungsregeln der Modellanbieter bestimmt der von dir konfigurierte Dienstendpunkt.

---

## Feedback

- [Problem melden oder Funktion vorschlagen](https://github.com/Soodok/Deepseek-Harness-Local-Android/issues/new/choose) · [Sicherheitsproblem privat melden](SECURITY.md) · [Beitragen und lokal bauen](CONTRIBUTING.md)
- QQ-Gruppe: 1128769016 · [Telegram](https://t.me/+4VN3pYyH6i8yNDA1)

Beim Issue bitte Gerätemodell, Android-Version, App-Version, Laufzeitmodus und kürzeste Reproduktionsschritte angeben und vorher Schlüssel, Konten und private Gespräche aus den Logs entfernen.

## Das Projekt unterstützen

Alles ist kostenlos und Open Source. [Entwicklung über Afdian unterstützen](https://afdian.com/a/114514soodok) — Spenden finanzieren Tests auf echten Geräten und Wartung und schalten keine Funktionen frei.

## Mitwirkende und Dank

Dank an alle Mitwirkenden; die vollständige Liste steht unter [Contributors](https://github.com/Soodok/Deepseek-Harness-Local-Android/graphs/contributors). Dank auch an Upstream und Ökosystem: DeepSeek Harness, AOSP, die bionic-Toolchain, Node.js, ripgrep, OpenSSH, SQLite, FFmpeg, llama.cpp.

Die Abwägungen des modularen Ansatzes und die Abstraktionen „Endpunktvertrag / Berechtigungsbus / Fähigkeitsflächen-Registry" orientieren sich an der Modulkategorisierung im DSHA-Diskussionsentwurf „New Life Plan"; Dank an **@133563825as-ai** und das **DSHA-New-Life-Mitwirkungsteam**. Der Entwurf war zum Zitierzeitpunkt noch nicht öffentlich; Erklärung, Umfang, Zeitlinie und Entschuldigung stehen in [docs/ATTRIBUTION.md](docs/ATTRIBUTION.md).

## Lizenz

Soweit nicht anders angegeben, steht der Repository-Inhalt (Kotlin, Java, XML, Skripte, Probes) unter der [MIT License](LICENSE).

`app/src/main/cpp/dsh_alpine.c` und seine Laufzeitimplementierung stehen ebenfalls unter der [MIT License](LICENSE), konsistent mit der Wurzel-Lizenz. Ursprüngliche Lizenzen von Drittanbietern: [NOTICE](NOTICE).
