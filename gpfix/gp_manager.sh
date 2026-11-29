#!/system/bin/sh
# padazz89 gp_manager v5.5 (Governor)
# Startet/stoppt den Gamepad-Plus-Server NACH BEDARF (0% Last ohne Controller).
# v5.5: Koenigswahl via atomarem Lock-Verzeichnis (mkdir) - beendet den alten
#       PID-Race, der 2 gleichzeitige Gouverneure erlaubte.
#       App-Autostop: Default OFF; selbst bei N nie force-stoppen solange der
#       qx-Server laeuft (Force-Stop kiltet Overlay/Aktivierung mid-game).
#       Server-Crash (z.B. SIGBUS) wird protokolliert.
# v5.4: App-UI Autostop - App im Hintergrund > APPSTOP*5s (Default: off).
#       Konfig hot-reload: DIR/appstop: N=Zyklen, off=nie stoppen.
# v5.3: Koenigswahl inkl. cmdline-Pruefung.
# Konfig (hot-reload): DIR/policy=off = pause, DIR/grace = Zyklen * 5s
DIR=/data/local/tmp/gpfix
SRV_FILE=$DIR/start_server.sh
LOCK=$DIR/server.lock
LOG=$DIR/manager.log
POLICY=$DIR/policy
GRACE_FILE=$DIR/grace
GOVPID=$DIR/gov.pid
GOVLOCK=$DIR/governor.lock
WARN=$DIR/.enforce_warn
APPSTOP_FILE=$DIR/appstop

log() {
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
  fi
  echo "[$(date '+%F %T')] $*" >> "$LOG"
}

# Koenigswahl: atomares mkdir-Lock. Lebt der Inhaber als gp_manager => ich trete ab.
# Ist der Lock stale (Inhaber tot/fremd) => uebernehmen und Fremd-Instanzen killen.
lead() {
  if mkdir "$GOVLOCK" 2>/dev/null; then
    echo "$$" > "$GOVLOCK/pid" 2>/dev/null
    return 0
  fi
  OLD=$(cat "$GOVLOCK/pid" 2>/dev/null)
  [ "$OLD" = "$$" ] && return 0
  if [ -n "$OLD" ] && [ -d "/proc/$OLD" ]; then
    cmd=$(tr '\0' ' ' < "/proc/$OLD/cmdline" 2>/dev/null)
    case "$cmd" in
      *gp_manager.sh*) exit 0;;
    esac
  fi
  # stale Lock - hart uebernehmen
  rm -rf "$GOVLOCK" 2>/dev/null
  mkdir "$GOVLOCK" 2>/dev/null || exit 0
  echo "$$" > "$GOVLOCK/pid" 2>/dev/null
  # alle anderen gp_manager-Instanzen beenden (nur sh mit passender cmdline)
  for d in /proc/[0-9]*; do
    pid=${d#/proc/}
    [ "$pid" = "$$" ] && continue
    read -r c < "$d/comm" 2>/dev/null || continue
    [ "$c" = "sh" ] || continue
    cmd=$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null)
    case "$cmd" in
      *gp_manager.sh*) kill "$pid" 2>/dev/null;;
    esac
  done
  log "governor-lock uebernommen (stale), fremde Instanzen gekillt"
  return 0
}

lead

server_pids() {
  R="$(pgrep -f '^app\.shanwan\.gamepad:i$' 2>/dev/null | tr '\n' ' ')"
  case "$R" in '') ;; *) echo "${R% }"; return 0;; esac
  R="$(pgrep anwan 2>/dev/null | tr '\n' ' ')"
  case "$R" in '') ;; *) echo "${R% }"; return 0;; esac
  R=""
  for d in /proc/[0-9]*; do
    if [ -r "$d/comm" ] && grep -q "^anwan.gamepad:i$" "$d/comm"; then
      R="$R ${d#/proc/}"
    fi
  done
  echo "$R"
}

# BadaZz89-Fix: qx-Server nie auf den Gold-Kernen (6/7). libqxserver setzt die
# Mask selbst wieder auf alle Kerne zurueck, deshalb ist taskset -p NICHT
# ausreichend. Kernel-entranstet dem: der Prozess in /dev/cpuset/restricted
# (CPUs 2-5) verlagern - die cpuset cgroup klemmt sched_setaffinity des
# Prozesses PERMANENT auf 2-5 (ohne Capabilities, umlaufsame Punktepro Tick).
# Ohne cpuset: alter per-thread taskset als Fallback.
CG=/dev/cpuset/restricted/cgroup.procs
enforce_server() {
  for p in $(server_pids); do
    if [ -e "$CG" ]; then
      echo "$p" > "$CG" 2>/dev/null
    else
      for t in /proc/$p/task/*; do
        tid=${t##*/}
        m=$(/system/bin/taskset -p "$tid" 2>/dev/null | /system/bin/grep -oE '[0-9a-f]+$')
        [ "$m" = "3f" ] || /system/bin/taskset -p 03f "$tid" >/dev/null 2>&1
      done
    fi
    n=$(/system/bin/awk '{print $19}' /proc/$p/stat 2>/dev/null)
    case "$n" in
      ''|*[!0-9-]*) ;;
      # Nice-Ziel 19 (max de-prio): libqxserver boostet spaeter selbst auf -10,
      # der Governor draengt pro Tick zurueck. Spawn startet mit hoher Gnade.
      *) [ "$n" -lt 19 ] && /system/bin/renice -n $((19 - n)) -p "$p" >/dev/null 2>&1;;
    esac
    m=$(/system/bin/taskset -p "$p" 2>/dev/null | /system/bin/grep -oE '[0-9a-f]+$')
    if [ "$m" != "3c" ] && [ "$m" != "3f" ] && [ ! -f "$WARN" ]; then
      touch "$WARN" 2>/dev/null
      log "enforce fehlgeschlagen (mask=$m) - cpuset/taskset nicht wirksam"
    fi
  done
}

start_server_once() {
  [ -n "$(server_pids)" ] && return 0
  mkdir "$LOCK" 2>/dev/null || return 0
  setsid /system/bin/sh "$SRV_FILE" >/dev/null 2>&1 </dev/null &
  sleep 2
  rm -rf "$LOCK" 2>/dev/null
  if [ -n "$(server_pids)" ]; then
    log "server gestartet (controller verbunden)"
  fi
}

controller_connected() {
  dumpsys input 2>/dev/null | grep -q 'Wireless Controller'
}

# v5.4: App sichtbar (Fokus) oder nicht? Floating-Overlay des Paarungs-
# managers ist nicht fokussierbar und faelscht daher kein Vordergrund.
app_foreground() {
  dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp' | grep -q 'com.qx.gamingroom'
}

idle=0
appid=0
srv_seen=0
while true; do
  lead

  GRACE=$(cat "$GRACE_FILE" 2>/dev/null || echo 36)
  case "$GRACE" in ''|*[!0-9]*) GRACE=36;; esac
  [ "$GRACE" -lt 1 ] && GRACE=1

  if [ "$(cat "$POLICY" 2>/dev/null)" = "off" ]; then
    sleep 30
    continue
  fi

  CUR=$(server_pids)
  # Crash-Detektion: Server war da, ist weg, ohne dass wir ihn per Gnade beendet haben
  if [ -n "$srv_seen" ] && [ -z "$CUR" ] && [ "$idle" -eq 0 ]; then
    log "server CRASH (ungewollt verschwunden, kein Gnaden-Stopp) - Neustart folgt"
  fi
  [ -n "$CUR" ] && srv_seen=1 || srv_seen=0

  if controller_connected; then
    if [ -z "$CUR" ]; then
      start_server_once
    fi
    idle=0
  else
    [ -n "$CUR" ] && idle=$((idle+1))
    if [ "$idle" -ge "$GRACE" ] && [ -n "$CUR" ]; then
      for p in $CUR; do
        kill "$p" 2>/dev/null
      done
      log "server beendet (controller getrennt, gnade abgelaufen)"
      idle=0
      srv_seen=0
    fi
  fi
  enforce_server

  # App-Autostop (hot-reload DIR/appstop; Default off).
  # Hartregel: nie force-stoppen solange der qx-Server laeuft - waehrend einer
  # Spielsitzung ist die App IMMER Hintergrund, der Stop haette Overlay und
  # Aktivierung umgebracht (das passierte vor v5.5 nach ~60s).
  APPSTOP=$(cat "$APPSTOP_FILE" 2>/dev/null || echo off)
  case "$APPSTOP" in
    off|Off|OFF) APPSTOP=0;;
    ''|*[!0-9]*) APPSTOP=0;;
  esac
  if [ "$APPSTOP" -lt 1 ]; then
    : # off -> nie force-stoppen
  elif [ -n "$CUR" ]; then
    appid=0 # Server laeuft = Spielsitzung -> App am Leben lassen
  elif [ -z "$(pidof com.qx.gamingroom 2>/dev/null)" ]; then
    : # App laeuft nicht
  elif app_foreground; then
    appid=0
  else
    appid=$((appid+1))
    if [ "$appid" -ge "$APPSTOP" ]; then
      /system/bin/am force-stop com.qx.gamingroom >>"$LOG" 2>&1
      log "app force-stopped (im Hintergrund, gnade=${APPSTOP}x5s; qx-Server unveraendert)"
      appid=0
    fi
  fi

  sleep 5
done
