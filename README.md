# padazz89 (Gamepad Manager)

Shanwan Gamepad Plus "jailbreak": Aktivierung ohne WLAN, der qx-Server laeuft nur solange
der BT-Controller verbunden ist (0% Last im Idle, Stopp 3 Min nach Trennen).

Manuell aus: `su -c "echo off > /data/local/tmp/gpfix/policy"`

---

Root-Module (Magisk / KernelSU) fuer den automatisierten Betrieb des Gamepad-Plus-Servers

## Was neu ist in v5.5.0 (vs. v5.4.4)

**Warum: nach Factory-Reset fiel die Aktivierung nach ~20s raus.**

**Boot (`service.sh`)**
- **Watchdog-Gesundheit = Prozess + Port, nicht Property**: Nach Factory-Reset haengt
  `init.svc.adbd` auf `stopped` waehrend adbd laeuft. Der alte Check startete adbd dann
  alle 20s neu (`ctl.start`-Flood) und warf den App-ADB-Client ab. Jetzt: gesund =
  `pidof adbd` UND Port 5555; Props (`ro.debuggable`, `ro.adb.secure`, ...) nur bei
  Abweichung pro Zyklus heilen.
- Einmaliger Boot-Desync-Heal (Property != Prozess) + Boot-Verifikationszeile ins Log.
- Default-Konfig wird bei Modul-Version-Wechsel migriert (`.modver`), Hot-Reload-Dateien bleiben.

**Gouverneur (`gpfix/gp_manager.sh`)**
- **Koenigswahl via atomarem Lock-Verzeichnis** (`mkdir governor.lock`): beendet den
  PID-Race, der 2 gleichzeitige Gouverneure erlaubte (unabhaengige idle-Zaehler killten
  den Server gegenseitig).
- **App-Autostop Default AUS** (`appstop=off`): selbst bei N nie force-stoppen, solange
  der qx-Server laeuft — waehrend einer Spielsitzung ist die App IMMER Hintergrund.
- **Crash-Detektion**: ungewollter Server-Weggang wird protokolliert.

**Spawn (`gpfix/start_server.sh`)**
- **SIGBUS-Fix**: `libqxserver.so` wird nur deployed wenn kein Server laeuft und danach
  `chattr +i` — Replace-while-mmap der App warf `SIGBUS`/`BUS_ADRERR` im qx-Server.

**Geprüft:** 40 Min. Dauerlauf mit Controller, 0 `ctl.start adbd` seit Boot, kein Force-Stop, kein SIGBUS, ein Gouverneur.

## Was neu ist in v5.4.4 (vs. v5.3)

**Gouverneur (`gpfix/gp_manager.sh`)**
- **App-Autostop**: App im Hintergrund (`appstop`-Ticks je 5s; off = aus). Entladed RAM, Aufwachschlafzuege des Ad-SDKs laufen leer
- **Nice-19 Enforcement** pro Tick: drueckt die -10-Selbstboostung der Vendor-.so runter (Scheduler kann das Konto setzen, solange der Server ueber den Governor-Spawn laeuft)
- **cpuset-Einbindung**: Server wird pro Tick in `/dev/cpuset/restricted` (CPU 2-5 = Silberkerne) gezogen, wo die Zugriffsberechtigung reicht (best-effort; App-eigene Spawns wehrten sich)
- **pgrep-Fastpath**: Servererkennung seit 10.10.2026 um Faktor ~30 schneller (kein proc-Scan mehr trotz hunderten Prozesse)
- Exhaustiv geprüft: keine false-positives der alten proc-Suche mehr (was "Server-RespawnChurn" hiess, war probe-Selbstmatch)

**Spawn (`gpfix/start_server.sh`)**
- renice auf 19 + cpuset-Einbindung *beim* Spawn (inherited nice, bevor libqxserver die eigene Booinisierung tut)

**Boot (`service.sh`)**
- Batterie-Whitelist-Eintrag der App wird bei jedem Boot **entfernt** (Reinstall setzt ihn zuruck) + `standby bucket = restricted` — dadurch sind Hintergrund-Aufwachschlafzuege durch die App minimal
- appstop-Konfig wird bei Update/Boot nur deployt, wenn Datei fehlt (eure Hot-Reload-Werte bleiben)

**Hot-Reload-Konfig**
```
/data/local/tmp/gpfix/appstop  <n> | off   (App-Autostop Ticks*5s, default off)
/data/local/tmp/gpfix/grace    <n>         (Stopp nach Trennung, 36 = 3 Min)
/data/local/tmp/gpfix/policy   off         (Gouverneur pause)
```

## Begleit-App (companion APK)

Das Release enthaelt die bereinigte Shanwan-"Gamepad Plus"-App (`gpad_clean_v2.apk`):
42.7 → 35.1 MB (−17.8 %), DEX −37 % (Ad-Klassen + pairip-Lizenzlogik heraus),
104 → 28 Manifest-Komponenten (Activities/Services/Provider/Receiver der Pangle-/
bytedance-Ad-SDKs entfernt), 3 Permissions weg (CHECK_LICENSE, ASU-DID, AD_ID),
`android:persistent` (Boot-Autostart) und `largeHeap` aus dem Manifest, single-APK
inkl. arm64-Split-Merge mit den 5 Kern-Libs. Signiert mit dem gpad-Keystore,
installierbar wie jede normale App (`adb install -r gpad_clean_v2.apk`).
App-Autostop und Batterie-Optimierung uebernimmt das Modul oben.

von ShanWan (`com.qx.gamingroom`) auf Android.

**Funktionen**

- **Ohne WLAN aktivieren** — ADB-Root-Kanal laeuft dauerhaft, die App-Aktivierung
  funktioniert dadurch auch wenn Wireless-Debugging nicht an ist.
- **On-Demand-Server** — Der qx-Server `app_process64` laeuft NUR solange der BT-Controller
  verbunden ist. Kein Controller = 0 CPU-Last, keine Batterie.
- **Auto-Stop** — 3 Minuten nach dem Trennen des Controllers wird der Server sauber beendet.
- **Offline-first** — Die App braucht keinen laufenden Server mehr zum „Aktivieren";
  der Start passiert automatisch sobald der Controller da ist.
- **Asset-Repair** — Fehlende Server-Dateien (`QXToolMain.jar`, `libqxserver.so`, ...,
  z.B. nach App-Updates) werden beim Boot automatisch aus der installierten APK wiederhergestellt.
- **ADB-TCP-Watchdog** — haelt `adb_wifi_enabled=1` solange WLAN verbunden ist.
- **Log-Rotation** — `manager.log` rotiert bei 64 KB (`manager.log.1`).

## Installation

1. ZIP-Datei aus den [Releases](https://github.com/vandalsquad187/Padazz89/releases) laden.
2. In **Magisk** oder **KernelSU** (Module > from storage) installieren.
3. Reboot.
4. Controller verbinden -> Server startet automatisch. Fertig.

> Hinweis: Die App muss mindestens einmal geoeffnet/gemappt gewesen sein, damit
> `Android/data/com.qx.gamingroom/files/server` existiert.

## Konfiguration (Hot-Reload)

Dateien liegen unter `/data/local/tmp/gpfix/`:

| Datei     | Wirkung                                                                 |
|-----------|-------------------------------------------------------------------------|
| `policy`  | Inhalt `off` = Governor pausiert (nur manueller Betrieb). Loeschen reaktiviert. |
| `grace`   | Gnadenzeit in 5-Sekunden-Zyklen. Default `36` (= 3 Min). Beispiel `60` = 5 Min. |
| `appstop` | App-Autostop in 5-Sekunden-Zyklen nach "App im Hintergrund". `off` = Default; solange der Server laeuft wird nie gestoppt. |

```sh
su -c 'echo off > /data/local/tmp/gpfix/policy'   # Temporär ausschalten
su -c 'rm /data/local/tmp/gpfix/policy'           # Wieder aktivieren
su -c 'echo 60 > /data/local/tmp/gpfix/grace'     # Gnade auf 5 Minuten
su -c 'echo 6 > /data/local/tmp/gpfix/appstop'    # App-Autostop nach 30 s im Hintergrund
su -c 'echo off > /data/local/tmp/gpfix/appstop'  # App-Autostop aus
```

## Fortschritt / Troubleshooting

```sh
su -c 'pgrep -af "gp_manager[.]sh"'               # laeuft der Governor?
su -c 'pgrep -af "app_process6[4]"'               # laeuft der Server?
su -c 'tail -5 /data/local/tmp/gpfix/manager.log' # Log prüfen
```

## Struktur

```
module.prop  id deklaration (padazz89)
service.sh   Boot-Setup: ADB-Kanal (gesund = Prozess+Port), Watchdog, Whitelist/Bucket-Reset, Asset-Repair, Governor-Start
gpfix/       start_server.sh (Server-Launcher: renice 19 + cpuset restricted + .so-Schutz)
             gp_manager.sh  (Governor v5.5: Lock-Koenigswahl, On-Demand, Crash-Log, Autostop off)
             repair_assets.sh (stellt Server-Assets aus APK wieder her)
config/      grace, appstop (Default-Konfiguration)
```

Nicht fuer kommerzielle Nutzung. Viel Spass damit. :)