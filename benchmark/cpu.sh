#!/bin/bash
# Logs the server's CPU use and puppetserver's memory every 2 seconds:
#   <epoch> <busy %> <steal %> <puppetserver RSS MB> <code cache used MB> <code cache reserved MB>
# to /var/tmp/bench/cpu.log. The code cache figures come from puppetserver's
# status service and are 0 while it isn't answering. Run as root on the
# server, with systemd-run so it outlives the shell:
#   systemd-run --unit bench-cpu --collect /root/cpu.sh
mkdir -p /var/tmp/bench
status='https://localhost:8140/status/v1/services/status-service?level=debug'

# Sums one field of the JVM's code heaps, in MB, from the status service's
# memory pools: "CodeHeap '<name>'":{...,"usage":{...,"max":N,"used":N}}.
code_heaps() {
  grep -o '"Code\(Heap\|Cache\)[^}]*}' <<< "$1" | grep -o "\"$2\":[0-9]*" |
    awk -F: '{ sum += $2 } END { printf "%d", sum / 1048576 }'
}

read -r _ u0 n0 s0 i0 w0 q0 sq0 st0 _ < /proc/stat
while sleep 2; do
  read -r _ u1 n1 s1 i1 w1 q1 sq1 st1 _ < /proc/stat
  tot=$(( (u1+n1+s1+i1+w1+q1+sq1+st1) - (u0+n0+s0+i0+w0+q0+sq0+st0) ))
  busy=$(( 100 * ((u1+n1+s1+q1+sq1) - (u0+n0+s0+q0+sq0)) / tot ))
  steal=$(( 100 * (st1 - st0) / tot ))
  pid=$(systemctl show -p MainPID --value puppetserver)
  rss=$(( $(ps -o rss= -p "$pid" 2>/dev/null || echo 0) / 1024 ))
  json=$(curl -sk --max-time 2 "$status")
  echo "$(date +%s) $busy $steal $rss $(code_heaps "$json" used) $(code_heaps "$json" max)" >> /var/tmp/bench/cpu.log
  u0=$u1 n0=$n1 s0=$s1 i0=$i1 w0=$w1 q0=$q1 sq0=$sq1 st0=$st1
done
