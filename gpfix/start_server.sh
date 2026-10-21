#!/system/bin/sh
SRV=/storage/emulated/0/Android/data/com.qx.gamingroom/files/server
export CLASSPATH=$SRV/QXToolMain.jar
# BadaZz89-Fix: qx-Server nie auf die Gold-Kerne lassen.
# - taskset 03f (CPU 0-5, Silber): Self-Affinity, braucht keine Capabilities
# - nice ABSOLUT auf 5: "nice -n" ist inkrementell, der Aufrufer kann -10
#   haben (su/ksud), daraus wuerde sonst -5 also HOEHERE Prio als das Spiel
cur=$(/system/bin/awk '{print $19}' /proc/$$/stat)
# Nice-Ziel 19 (max de-prio): libqxserver boostet sich spaeter NACH -10, der
# Governor drueckt pro Tick zurueck. Spawn startet gleich mit hoher Gnade.
[ -n "$cur" ] && /system/bin/renice -n $((19 - cur)) -p $$ 2>/dev/null
# cpuset-Klemmung (CPUs 2-5) schon beim Spawn - libqxserver kann sie
# spaeter nicht wieder aufloesen, sched_setaffinity wird vom Kernel
# auf den cpuset-Bereich zugeschnitten.
[ -e /dev/cpuset/restricted/cgroup.procs ] && echo $$ > /dev/cpuset/restricted/cgroup.procs 2>/dev/null
exec /system/bin/taskset 03f /system/bin/app_process64 /storage/emulated/0/Android/data/com.qx.gamingroom/files/server com.qxtool.QXToolMain /storage/emulated/0/Android/data/com.qx.gamingroom/files com.qx.gamingroom 5 >> $SRV/c.txt 2>&1
