#!/system/bin/sh
# padazz89 gp_manager v5.4 (Governor)
# Startet/stoppt den Gamepad-Plus-Server NACH BEDARF (0% Last ohne Controller).
# v5.4: App-UI Autostop - App im Hintergrund > APPSTOP*5s (Default 60s) force-stop.
#       Konfig hot-reload: DIR/appstop: N=Zyklen, off=nie stoppen (Default 12).
# v5.3: Koenigswahl inkl. cmdline-Pruefung - PID-Wiederverwendung nach Reboot
#       wird als stale erkannt und uebernommen (atomares mv, Konvergenz in 1 Runde).
# Konfig (hot-reload): DIR/policy=off = pause, DIR/grace = Zyklen * 5s
DIR=/data/local/tmp/gpfix
SRV_FILE=$DIR/start_server.sh
LOCK=$DIR/server.lock
LOG=$DIR/manager.log
POLICY=$DIR/policy
GRACE_FILE=$DIR/grace
GOVPID=$DIR/gov.pid
WARN=$DIR/.enforce_warn
APPSTOP_FILE=$DIR/appstop

log() {
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
    mv -f "$LOG" "$LOG.1" 2>/dev/null
  fi
  echo "[$(date '+%F %T')] $*" >> "$LOG"
}

# Koenigswahl: nur eine lebende Governor-Instanz. Fremde PID ohne Governor-cmdline = stale.
lead() {
  if [ -r "$GOVPID" ]; then
    OLD=$(cat "$GOVPID" 2>/dev/null)
    if [ -n "$OLD" ] && [ "$OLD" != "$$" ] && [ -d "/proc/$OLD" ]; then
      cmd=$(tr '\0' ' ' < "/proc/$OLD/cmdline" 2>/dev/null)
      case "$cmd" in
        *gp_manager.sh*) exit 0;;
      esac
    fi
  fi
  echo "$$" > "$GOVPID.tmp.$$" 2>/dev/null || exit 0
  mv -f "$GOVPID.tmp.$$" "$GOVPID" 2>/dev/null || exit 0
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
      # Nice-Ziel 19 (max): libqxserver boostet sich selbst auf -10 und auf
      # CPU 0-7 (cpuset top-app). Nice ERHOEHN ist same-uid immer erlaubt
      # (ohne Caps) - jede Tick-Pruefung drueckt es zurueck. Luecke von
      # max 5s pro Boost Fenster. 19 = laufe, verliert gegen JEDES Spiel.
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
while true; do
  lead

  GRACE=$(cat "$GRACE_FILE" 2>/dev/null || echo 36)
  case "$GRACE" in ''|*[!0-9]*) GRACE=36;; esac
  [ "$GRACE" -lt 1 ] && GRACE=1

  if [ "$(cat "$POLICY" 2>/dev/null)" = "off" ]; then
    sleep 30
    continue
  fi

  if controller_connected; then
    if [ -z "$(server_pids)" ]; then
      start_server_once
    fi
    idle=0
  else
    [ -n "$(server_pids)" ] && idle=$((idle+1))
    if [ "$idle" -ge "$GRACE" ] && [ -n "$(server_pids)" ]; then
      for p in $(server_pids); do
        kill "$p" 2>/dev/null
      done
      log "server beendet (controller getrennt, gnade abgelaufen)"
      idle=0
    fi
  fi
  enforce_server

  # v5.4: App-UI Autostop (hot-reload via DIR/appstop; off = nie stoppen)
  APPSTOP=$(cat "$APPSTOP_FILE" 2>/dev/null || echo 12)
  case "$APPSTOP" in
    off|Off|OFF) APPSTOP=0;;
    ''|*[!0-9]*) APPSTOP=12;;
  esac
  if [ "$APPSTOP" -lt 1 ]; then
    : # off -> nie force-stoppen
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
