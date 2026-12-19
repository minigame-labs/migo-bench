#!/usr/bin/env bash
# Which thread of a running app is busy, on which cluster, and at what clock.
#
#   SERIAL=<device> bash scripts/thread-cpu.sh <package> [window_s] [top]
#
# Two snapshots of every thread's time_in_state, window_s apart (default 10), taken by the same helper as the
# matrix's cluster columns (lib.sh _cluster_snapshot), printed per thread by cpu_clusters.py --threads. It reads
# whatever is running: start the game and let it settle first.
#
# Why per thread. The matrix's cpu_by_cluster sums the process, and a sum cannot say which thread is the
# bottleneck or where it ran. multicanvas-240 measured 18 fps on one build and 20 on the other with the same
# process total; per thread, one thread saturated a core in both, and in the faster build it spent a quarter to
# a half of its time on the 2.86 GHz cluster instead of the 2.36 GHz one.
set -eu
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib.sh"

PKG="${1:?usage: thread-cpu.sh <package> [window_s] [top]}"; WIN="${2:-10}"; TOP="${3:-12}"
require_one_device
clk=$("${ADB[@]}" shell getconf CLK_TCK | tr -d '\r'); clk=${clk:-100}
pids=$("${ADB[@]}" shell pidof "$PKG" 2>/dev/null | tr -d '\r')
[ -n "${pids// /}" ] || { echo "ERROR: $PKG is not running" >&2; exit 1; }
a=$(mktemp); b=$(mktemp); trap 'rm -f "$a" "$b"' EXIT
_cluster_snapshot $pids > "$a"; sleep "$WIN"; _cluster_snapshot $pids > "$b"
grep -q "^cpu" "$a" || { echo "ERROR: this kernel keeps no per-thread time_in_state" >&2; exit 1; }
python3 "$DIR/cpu_clusters.py" --threads "$TOP" "$a" "$b" "$clk" "$WIN"
