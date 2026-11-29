#!/system/bin/sh
# padazz89 Gamepad Manager - Boot-Setup (v5.5)
# v5.5: Watchdog-Gesundheit = adbd-Prozess + Port (NICHT init.svc.adbd).
#       Nach Factory-Reset haengt init.svc.adbd auf 'stopped' waehrend adbd laeuft;
#       der alte Check startete adbd dann alle 20s neu und warf den App-ADB-Client
#       ab -> Aktivierung fiel nach ~20s raus. Props werden jetzt pro Zyklus geheilt.
MOD=/data/adb/modules/padazz89
DIR=/data/local/tmp/gpfix
LOG=$DIR/manager.log

mkdir -p "$DIR"

# --- ADB-Root-Kanal (immer aktiv, kein Netz noetig) ---
resetprop -n ro.debuggable 1
resetprop -n ro.adb.secure 0
setprop service.adb.root 1
setprop service.adb.tcp.port 5555
setprop persist.adb.tcp.port 5555
settings put global development_settings_enabled 1
settings put global adb_enabled 1

# adbd fruehzeitig hochziehen; heilt Property-Desync (Property!=Prozess) einmalig
if [ "$(getprop init.svc.adbd 2>/dev/null)" != "running" ] && pidof adbd >/dev/null 2>&1; then
  stop adbd 2>/dev/null; sleep 1
fi
setprop service.adb.tcp.port 5555
start adbd 2>/dev/null

# Watchdog: haelt den ADB-Kanal stabil, ohne bei Gesundheit zu stoebern.
#   Gesund = adbd-Prozess lebt UND Port 5555 lauscht.
#   Nur bei echtem Ausfall: Port setzen (wenn !=5555) + Neustart.
#   Props/Settings pro Zyklus pruefen und nur bei Abweichung setzen.
nohup sh -c '
while true; do
  # 1) kritische Props/Settings - nur bei Abweichung anfassen (kein Flap)
  [ "$(getprop ro.debuggable 2>/dev/null)" = "1" ] || resetprop -n ro.debuggable 1 2>/dev/null
  [ "$(getprop ro.adb.secure 2>/dev/null)" = "0" ] || resetprop -n ro.adb.secure 0 2>/dev/null
  [ "$(getprop service.adb.root 2>/dev/null)" = "1" ] || setprop service.adb.root 1 2>/dev/null
  [ "$(settings get global adb_enabled 2>/dev/null)" = "1" ] || settings put global adb_enabled 1 2>/dev/null

  # 2) adbd gesund? Prozess + TCP-5555
  healthy=1
  pidof adbd >/dev/null 2>&1 || healthy=0
  if [ "$healthy" = 1 ]; then
    if command -v ss >/dev/null 2>&1; then
      ss -ltn 2>/dev/null | grep -q ":5555 " || healthy=0
    else
      grep -q ":15B3 " /proc/net/tcp 2>/dev/null || healthy=0
    fi
  fi
  if [ "$healthy" != 1 ]; then
    [ "$(getprop service.adb.tcp.port 2>/dev/null)" = "5555" ] || setprop service.adb.tcp.port 5555 2>/dev/null
    pidof adbd >/dev/null 2>&1 || stop adbd 2>/dev/null
    start adbd 2>/dev/null
  fi

  # 3) Wireless-Debugging nur halten, solange WLAN wirklich verbunden
  if [ "$(cmd wifi status 2>/dev/null | grep -c "Wifi is connected")" -ge 1 ]; then
    [ "$(settings get global adb_wifi_enabled 2>/dev/null)" != "1" ] && settings put global adb_wifi_enabled 1
  fi
  sleep 20
done' >/dev/null 2>&1 &

# Auf Boot-Abschluss warten, damit Storage und Settings verfuegbar sind
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do sleep 5; done
sleep 8

# Skripte + Default-Konfig aus dem Modul bereitstellen (ueberschreibt Skripte bei Update, Konfig nur wenn fehlt)
for s in start_server.sh gp_manager.sh repair_assets.sh; do
  cp -f "$MOD/gpfix/$s" "$DIR/$s"
  chmod 755 "$DIR/$s"
done
[ -f "$DIR/grace" ]     || cp -f "$MOD/config/grace"     "$DIR/grace"
[ -f "$DIR/appstop" ]   || cp -f "$MOD/config/appstop"   "$DIR/appstop"

# v5.4 Effizienz: App-Bucket 'restricted' (weckt nie per Job/Alarm ausser durch App-Nutzung).
# Persistiert im System, aber bei jedem Boot erneut setzen ist billig und heilt Resets.
# User-Whitelist-Eintrag (Batterie-Ausnahme) wuerde die App als EXEMPTED (5) pinnen
# und 'restricted' ignorieren - deshalb zuerst entfernen.
dumpsys deviceidle whitelist -com.qx.gamingroom >/dev/null 2>&1
am set-standby-bucket com.qx.gamingroom restricted >/dev/null 2>&1

# Fehlende Server-Assets (App-Updates koennen sie killen) aus der APK wiederherstellen
"$DIR/repair_assets.sh" >> "$LOG" 2>&1

# ADB-Kanal final verifizieren: adbd-Prozess + Port (kein Property-Loop)
i=0
while [ "$i" -lt 12 ]; do
  adb_ok=1
  pidof adbd >/dev/null 2>&1 || adb_ok=0
  [ "$adb_ok" = 1 ] && { ss -ltn 2>/dev/null | grep -q ":5555 " || adb_ok=0; }
  [ "$adb_ok" = 1 ] && break
  sleep 5
  i=$((i+1))
  setprop service.adb.tcp.port 5555
  setprop service.adb.root 1
  resetprop -n ro.debuggable 1 2>/dev/null
  resetprop -n ro.adb.secure 0 2>/dev/null
  settings put global adb_enabled 1 2>/dev/null
  pidof adbd >/dev/null 2>&1 || { stop adbd 2>/dev/null; sleep 1; }
  start adbd 2>/dev/null
done
# Post-Reset-Sichtbarkeit im Log
echo "[boot $(date '+%F %T')] adb_check pid=$(pidof adbd 2>/dev/null || echo -) port5555=$(ss -ltn 2>/dev/null | grep -c ':5555 ') adb_enabled=$(settings get global adb_enabled 2>/dev/null) ro.debuggable=$(getprop ro.debuggable 2>/dev/null)" >> "$LOG"

# Governor: alle Alt-Instanzen killen, Lock/Switch aueraeumen, genau eine starten
for d in /proc/[0-9]*; do
  read -r c < "$d/comm" 2>/dev/null || continue
  [ "$c" = "sh" ] || continue
  cmd=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)
  case "$cmd" in
    *gp_manager.sh*) kill "${d#/proc/}" 2>/dev/null;;
  esac
done
sleep 1
rm -f "$DIR/gov.pid" "$DIR/gov.pid.tmp."* 2>/dev/null
rm -rf "$DIR/governor.lock"
setsid /system/bin/sh "$DIR/gp_manager.sh" >/dev/null 2>&1 </dev/null &
