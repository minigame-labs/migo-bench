#!/usr/bin/env bash
# Shared helpers for the migo-bench harness: adb wiring, provenance, and the
# layered (system-level -> game-telemetry) fps capture.
set -eu

HARNESS_VERSION="1.0.0"
LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ADB_BIN="${ADB_BIN:-${ANDROID_HOME:+$ANDROID_HOME/platform-tools/adb}}"
ADB_BIN="${ADB_BIN:-adb}"
SERIAL="${SERIAL:-}"
ADB=("$ADB_BIN"); [[ -n "$SERIAL" ]] && ADB=("$ADB_BIN" -s "$SERIAL")

# Which bundled game asset dir the shells should load (default "game" = bunnymark).
# A second game (e.g. endless-runner) sets GAME_ASSET=game-endless-runner; every
# launch below threads it in via --es game_asset. Empty = shell's built-in default.
GAME_ASSET="${GAME_ASSET:-}"
_asset_extra() { [ -n "$GAME_ASSET" ] && printf -- '--es game_asset %s' "$GAME_ASSET" || true; }

# The extras BenchGameActivity needs when started from outside the process.
#
# `am start` cannot use MigoGameActivity's in-process config table, so the game
# id and entry point travel as intent extras and the config comes from the
# activity's own `onCreateRuntimeConfig()`. This is what lets the migo shell be
# one activity like the webview shell: the launcher used to deploy the game and
# build the config before forwarding, which put an activity transition and a
# full asset copy inside every measured launch that the webview side never paid.
_migo_launch_extras() { printf -- '--es migo_game_id bench --es migo_entry_point game.js'; }

require_one_device() {
  command -v "$ADB_BIN" >/dev/null 2>&1 || { echo "ERROR: adb not found at $ADB_BIN" >&2; exit 2; }
  if [[ -z "$SERIAL" ]]; then
    local n; n=$("${ADB[@]}" devices | grep -cw device || true)
    [[ "$n" -eq 1 ]] || { echo "ERROR: need exactly 1 device or SERIAL=; found $n" >&2; "${ADB[@]}" devices >&2; exit 2; }
  fi
  # Keep the screen on for the whole capture — a slept/locked screen stops the
  # game activity (top=false) and yields ZERO frames/telemetry.
  "${ADB[@]}" shell svc power stayon true >/dev/null 2>&1 || true
  "${ADB[@]}" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  "${ADB[@]}" shell wm dismiss-keyguard >/dev/null 2>&1 || true
}

adbsh() { "${ADB[@]}" shell "$@"; }

# ---------------------------------------------------------------------------
# Install only when the bytes on the device are not already the bytes we built.
#
# MEASURING.md §"Reproduction checklist" item 2 says no `adb install` between
# rounds, and both capture scripts installed before *every* run -- so the rule
# has never actually held for a single published row. It is not a formality:
# an install resets the app's ART profile, so the launches right after it run
# without the AOT-compiled code the app has in steady state. That is the exact
# mechanism that once put a WebView first frame of 522 ms into a published table
# when the steady-state figure was 354 ms.
#
# Within one matrix run the same APK is reinstalled once per cell -- nine times
# per runtime for a three-round, three-game matrix -- and every one of those
# resets the profile again.
#
# Compares by content hash rather than by version code: the version code does
# not move between two builds of the same source, which is exactly the case
# where reinstalling is pure damage.
# ---------------------------------------------------------------------------
install_if_changed() {  # <package> <apk>
  local pkg="$1" apk="$2" want have remote
  want="$(sha256sum "$apk" | cut -d' ' -f1)"
  remote="$("${ADB[@]}" shell "pm path $pkg 2>/dev/null" | head -1 | tr -d '\r' | sed 's/^package://')"
  if [ -n "$remote" ]; then
    have="$("${ADB[@]}" shell "sha256sum '$remote' 2>/dev/null" | awk '{print $1}' | tr -d '\r')"
    if [ -n "$have" ] && [ "$want" = "$have" ]; then
      echo "[install] $pkg unchanged; not reinstalling (ART profile kept)" >&2
      return 0
    fi
  fi
  echo "[install] $pkg changed or absent; installing -- the next launches run without an AOT profile" >&2
  "${ADB[@]}" install -r -d "$apk" >/dev/null
}


# ---------------------------------------------------------------------------
# The cold gate.
#
# MEASURING.md §4: every measurement waits for the same device state first, and
# the gate must report its own timeout -- a silent "waited forever then
# proceeded" turns a gated run into an ungated one that still looks gated.
#
# It lives here because two drivers need it and a second copy is how two tables
# end up quietly incomparable: the thresholds *are* the comparison. Kirin 990,
# where the big-cluster thermal cap and the util-driven governor both move the
# result: soc <= 35 C and cpu7 back at its full 2861 MHz.
# ---------------------------------------------------------------------------
_gate_read_int() { "${ADB[@]}" shell cat "$1" 2>/dev/null | tr -d '\r\n '; }

# The gate establishes its own precondition before it starts waiting.
#
# Three times now a run has sat in this loop for its full 420 s because a shell
# from the previous step was still resumed and rendering: the device cannot
# reach 35 C while something is drawing on it, so the gate times out and the row
# is recorded PROCEEDED-UNGATED -- a hot row that reads like a cold one.
# 2026-08-28 (capture_stress missing a force-stop), 2026-08-30 (an interrupted
# run leaving a foreground Activity), and 2026-09-02 (the matrix priming step).
# Every time the diagnosis was the same and the environment was blameless.
#
# So: stop every app the harness measures first, then wait. That is not
# destructive -- the harness force-stops around every measurement anyway -- and
# it is the half that actually matters: on 2026-09-02 the SoC fell 35675 ->
# 33023 mC within seconds of the force-stop. "Every" includes the C ABI host
# (capture-capi.sh): the gate stopped only the two shells until 2026-09-26, so a
# C host left running -- by `run.sh --runtime capi`, or an interrupted A/B --
# kept drawing through the whole wait. capi-ab.sh stopped it itself.
#
# The screen is deliberately left ON. `require_one_device` sets `svc power
# stayon true` because a slept or locked screen stops the game activity and
# yields zero frames, so blanking here would trade one silent failure for
# another.
_gate_quiesce() {
  local pkg
  for pkg in com.migo.bench.migo com.migo.bench.webview com.migo.chost; do
    "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
  done
}

# The cap is cpu7's scaling_max_freq, and the device decides who may read it. On 2026-11-18 the Mate 30's own
# services took it to 0660 system:system -- the shell had read it on 2026-11-16 -- and from then on every row timed
# out: a cap nobody can read was treated as a cap held down, so a phone at 22 C waited 420 s per cell and recorded
# PROCEEDED-UNGATED. Where the file cannot be read, the framework's own throttling verdict decides instead:
# `dumpsys thermalservice`'s Thermal Status, where 0 (NONE) means the platform asks nothing to throttle. The gate line
# names the signal that decided (max=<kHz>, or max=unreadable thermal=<status>), so a row gated one way can always be
# told from a row gated the other.
_gate_thermal_status() {
  "${ADB[@]}" shell dumpsys thermalservice 2>/dev/null | tr -d '\r' | sed -n 's/^Thermal Status: //p' | head -1
}

cold_gate() {  # <label> -> prints the outcome, never fails the run
  local label="${1:-}" start soc mx waited cap unthrottled status
  _gate_quiesce
  start=$(date +%s)
  while true; do
    soc=$(_gate_read_int /sys/class/thermal/thermal_zone0/temp)
    mx=$(_gate_read_int /sys/devices/system/cpu/cpu7/cpufreq/scaling_max_freq)
    waited=$(( $(date +%s) - start ))
    case "$mx" in
      ''|*[!0-9]*)
        status=$(_gate_thermal_status)
        cap="max=unreadable thermal=${status:-unknown}"
        if [ "${status:-}" = 0 ]; then unthrottled=1; else unthrottled=0; fi ;;
      *)
        cap="max=${mx}"
        if [ "$mx" -ge 2861000 ]; then unthrottled=1; else unthrottled=0; fi ;;
    esac
    if [ "${soc:-99999}" -le 35000 ] && [ "$unthrottled" = 1 ]; then
      echo "cold soc=${soc}mC ${cap} waited=${waited}s"; return 0
    fi
    if [ "$waited" -ge 420 ]; then
      echo "TIMEOUT waited=${waited}s soc=${soc}mC ${cap} PROCEEDED-UNGATED"; return 0
    fi
    sleep 5
  done
}

# provenance_kv <pkg>  -> key=value lines (migo_version filled by the caller)
provenance_kv() {
  echo "device_model=$(adbsh getprop ro.product.model | tr -d '\r')"
  echo "device_brand=$(adbsh getprop ro.product.brand | tr -d '\r')"
  echo "android_release=$(adbsh getprop ro.build.version.release | tr -d '\r')"
  echo "android_sdk=$(adbsh getprop ro.build.version.sdk | tr -d '\r')"
  echo "abi=$(adbsh getprop ro.product.cpu.abi | tr -d '\r')"
  echo "webview_version=$(adbsh dumpsys webviewupdate 2>/dev/null | awk -F': ' '/Current WebView package/{print $2}' | tr -d '\r')"
  echo "harness_version=$HARNESS_VERSION"
  echo "timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "app_version=$(adbsh dumpsys package "$1" 2>/dev/null | awk -F= '/versionName/{print $2; exit}' | tr -d ' \r')"
}

# capture_fps <pkg> <duration_sec> <out_prefix>
#   writes <out_prefix>_fps.txt (one fps value per line) and echoes "fps_source=<surfaceflinger|game-telemetry>".
#   Primary: SurfaceFlinger --latency present-timestamps (app-agnostic). Fallback (EMUI, all-zeros):
#   the game's own `fps=N` telemetry for BOTH runtimes (symmetric). See spec section 2.
capture_fps() {
  local pkg="$1" dur="$2" pfx="$3"
  "${ADB[@]}" shell dumpsys SurfaceFlinger --latency-clear >/dev/null 2>&1 || true
  "${ADB[@]}" logcat -c >/dev/null 2>&1 || true
  sleep "$dur"

  # 1) SurfaceFlinger: pick the app layer with the most non-zero present rows.
  local layers best_raw="" best_n=0 L raw n
  layers=$("${ADB[@]}" shell dumpsys SurfaceFlinger --list 2>/dev/null | tr -d '\r' | grep -F "$pkg" || true)
  while IFS= read -r L; do
    [ -z "$L" ] && continue
    raw=$("${ADB[@]}" shell dumpsys SurfaceFlinger --latency "'$L'" 2>/dev/null || true)
    n=$(printf '%s\n' "$raw" | awk 'NR>1 && $2+0>0 && $2+0<9.2e18{c++} END{print c+0}')
    if [ "${n:-0}" -gt "$best_n" ]; then best_n="$n"; best_raw="$raw"; fi
  done <<< "$layers"

  if [ "$best_n" -ge 10 ]; then
    printf '%s\n' "$best_raw" | python3 "$LIB_DIR/sf_fps.py" > "${pfx}_fps.txt"
    echo "fps_source=surfaceflinger"
    return 0
  fi

  # 2) Fallback: game telemetry (symmetric, both runtimes run the same game fps counter).
  "${ADB[@]}" logcat -d 2>/dev/null | grep -oE 'fps=[0-9]+' | sed 's/fps=//' > "${pfx}_fps.txt" || true
  echo "fps_source=game-telemetry"
}

# assert_renders <label>  -> fails the cell when the screen is one flat colour
#   that stays the same for five looks. Run after the settle and before any
#   measurement, on every arm alike. A runtime that stopped drawing still logs its
#   frame loop's fps=N, and that telemetry is the fps source on EMUI; see
#   screen_renders.py for the case that motivated it. The repeated looks are for
#   content that paints one colour on purpose and alternates it: multicanvas does,
#   every 30 frames, so its period is 1 s at 60 fps. The looks start 1.3 s apart
#   however long a screencap takes, which spreads them over that period. A fixed
#   wait after each screencap did not: 0.3 s and the Mate 30's 0.7 s add up to it.
assert_renders() {
  local first now timer
  sleep 1.3 & timer=$!
  first=$("${ADB[@]}" exec-out screencap | python3 "$LIB_DIR/screen_renders.py") && { echo "$first"; return 0; }
  for _ in 1 2 3 4; do
    wait "$timer"
    sleep 1.3 & timer=$!
    now=$("${ADB[@]}" exec-out screencap | python3 "$LIB_DIR/screen_renders.py") && { echo "$now"; return 0; }
    if [[ -n "$first" && "$now" != "$first" ]]; then echo "$first -> $now"; return 0; fi
  done
  echo "ERROR: $1 is not rendering (${first:-no screenshot}, unchanged in five looks 1.3 s apart); this cell measures nothing" >&2
  return 1
}

# capture_mem <pkg> <out_file>  -> dumpsys meminfo
capture_mem() { "${ADB[@]}" shell dumpsys meminfo "$1" > "$2" 2>/dev/null || true; }

# _amtime_ms <token>  ActivityManager time -> total ms. It prints "+868ms" when
# < 1s but "+1s43ms" (and "+1m2s..") once >= 1s, so a plain \d+ms regex silently
# drops every slow (low-end / throttled) start. Parse every unit.
_amtime_ms() {
  python3 -c "import re,sys;t=sys.argv[1];u={'h':3600000,'m':60000,'s':1000,'ms':1};print(sum(int(v)*u[x] for v,x in re.findall(r'(\d+)(ms|s|m|h)',t)))" "$1"
}

# _cpu_once <pkg> <renderer_match> <window_s>  -> one CPU% sample over <window_s>.
#   Re-resolves pids each call (a single dumpsys/SF stall or a momentarily idle
#   window must not poison the reading).
_cpu_once() {
  local pkg="$1" rmatch="$2" win="$3" clk pids p v t0=0 t1=0
  clk=$("${ADB[@]}" shell getconf CLK_TCK | tr -d '\r'); clk=${clk:-100}
  pids=$("${ADB[@]}" shell pidof "$pkg" 2>/dev/null | tr -d '\r')
  if [ -n "$rmatch" ]; then
    pids="$pids $("${ADB[@]}" shell "ps -A -o PID,ARGS 2>/dev/null | grep -i '$rmatch' | grep -v grep | awk '{print \$1}'" | tr -d '\r')"
  fi
  for p in $pids; do v=$("${ADB[@]}" shell "cat /proc/$p/stat 2>/dev/null" | awk '{print $14+$15}'); t0=$((t0 + ${v:-0})); done
  sleep "$win"
  for p in $pids; do v=$("${ADB[@]}" shell "cat /proc/$p/stat 2>/dev/null" | awk '{print $14+$15}'); t1=$((t1 + ${v:-0})); done
  awk "BEGIN{printf \"%.0f\", ($t1-$t0)/$clk/$win*100}"
}

# _cluster_snapshot <pids...> -> every thread's utime+stime and time_in_state,
#   in the format scripts/cpu_clusters.py reads. One shell per snapshot, so the
#   threads are read as close together in time as the device allows.
# A thread's name may hold spaces (`V8 DefaultWorker`), so its stat is read from
# after the `) ` that closes the name: the 12th and 13th fields from there are
# utime and stime. Counting from the start of the line read the wrong two for
# every such thread. The name itself ends the T line.
_cluster_snapshot() {
  "${ADB[@]}" shell "for p in $*; do for t in /proc/\$p/task/*; do \
    [ -r \$t/time_in_state ] || continue; \
    echo T \$p \${t##*/} \$(sed 's/.*) //' \$t/stat 2>/dev/null | awk '{s=\$12+\$13} END{print s+0}') \$(cat \$t/comm 2>/dev/null); \
    cat \$t/time_in_state 2>/dev/null; done; done" | tr -d '\r'
}

# capture_cpu_clusters <pkg> [renderer_match] [window_s] -> key=value lines:
#   CPU time per cluster and the cycles it ran (scripts/cpu_clusters.py), over
#   the same processes capture_cpu counts. Nothing on a kernel without per-task
#   time_in_state: the fields are absent rather than zero.
capture_cpu_clusters() {
  local pkg="$1" rmatch="${2:-}" win="${3:-6}" clk pids a b
  clk=$("${ADB[@]}" shell getconf CLK_TCK | tr -d '\r'); clk=${clk:-100}
  pids=$("${ADB[@]}" shell pidof "$pkg" 2>/dev/null | tr -d '\r')
  if [ -n "$rmatch" ]; then
    pids="$pids $("${ADB[@]}" shell "ps -A -o PID,ARGS 2>/dev/null | grep -i '$rmatch' | grep -v grep | awk '{print \$1}'" | tr -d '\r')"
  fi
  [ -n "${pids// /}" ] || return 0
  a=$(mktemp); b=$(mktemp)
  _cluster_snapshot $pids > "$a"; sleep "$win"; _cluster_snapshot $pids > "$b"
  if grep -q "^cpu" "$a"; then python3 "$(dirname "${BASH_SOURCE[0]}")/cpu_clusters.py" "$a" "$b" "$clk" "$win"; fi
  rm -f "$a" "$b"
}

# capture_cpu <pkg> [renderer_match]  -> prints app CPU% (multi-core, may exceed 100)
#   /proc/<pid>/stat (utime+stime) delta. For WebView pass "sandboxed_process" so
#   the chromium renderer's CPU is summed in (fair — same reason the renderer's
#   PSS is summed).
#   Robustness: a SINGLE 3s window occasionally reads absurdly low (~6%) when it
#   lands on a stalled/idle moment (observed on Migo right after the 60s fps
#   capture's SurfaceFlinger queries). We keep the screen awake and take the
#   MEDIAN of 3 windows over ~6s of active rendering, which rejects that outlier.
capture_cpu() {
  local pkg="$1" rmatch="${2:-}" a b c
  "${ADB[@]}" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  "${ADB[@]}" shell svc power stayon true >/dev/null 2>&1 || true
  a=$(_cpu_once "$pkg" "$rmatch" 2)
  b=$(_cpu_once "$pkg" "$rmatch" 2)
  c=$(_cpu_once "$pkg" "$rmatch" 2)
  printf '%s\n%s\n%s\n' "$a" "$b" "$c" | sort -n | sed -n '2p'
}

# game_ready_ms <pkg> <displayed_activity> <launch_activity> <runs>
#   Median of ActivityManager's "Fully drawn <pkg>/<disp>: +Nms" — process cold
#   start to reportFullyDrawn() (game-ready). Only shells that call reportFullyDrawn
#   emit it (migo does; webview would need a JS bridge). Empty if none seen.
game_ready_ms() {
  local pkg="$1" disp="$2" launch="$3" runs="$4" i ms tok vals=()
  for ((i=0; i<runs; i++)); do
    "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
    "${ADB[@]}" shell am kill-all >/dev/null 2>&1 || true
    sleep 2; "${ADB[@]}" logcat -c >/dev/null 2>&1 || true
    _extra=""; case "$pkg" in *bench.migo) _extra="$(_migo_launch_extras)";; esac
    "${ADB[@]}" shell am start -n "$pkg/$launch" $_extra $(_asset_extra) >/dev/null 2>&1
    sleep 8
    tok=$("${ADB[@]}" logcat -d 2>/dev/null | grep -oE "Fully drawn ${pkg}/${disp}: \+[0-9a-z]+ms" | head -1 | grep -oE '\+[0-9a-z]+ms')
    [ -n "$tok" ] && ms=$(_amtime_ms "$tok") || ms=""
    [ -n "$ms" ] && vals+=("$ms")
    "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
  done
  printf '%s\n' "${vals[@]}" | sort -n | awk '{a[NR]=$1} END{if(NR)print a[int((NR+1)/2)]}'
}

# cold_start_ms <pkg> <launch_activity> <displayed_activity> <runs>
#   Cold launches <runs> times; each reads ActivityManager's system-level
#   "Displayed <pkg>/<displayed_activity>: +Nms" (launch -> first surface frame).
#   Both shells are one activity, so launch == displayed on both sides.
#   Prints the median ms.
cold_start_ms() {
  local pkg="$1" launch="$2" disp="$3" runs="$4" i ms tok vals=()
  for ((i=0; i<runs; i++)); do
    "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
    "${ADB[@]}" shell am kill-all >/dev/null 2>&1 || true
    sleep 2
    "${ADB[@]}" logcat -c >/dev/null 2>&1 || true
    _extra=""; case "$pkg" in *bench.migo) _extra="$(_migo_launch_extras)";; esac
    "${ADB[@]}" shell am start -n "$pkg/$launch" $_extra $(_asset_extra) >/dev/null 2>&1
    sleep 8
    tok=$("${ADB[@]}" logcat -d 2>/dev/null | grep -oE "Displayed ${pkg}/${disp}: \+[0-9a-z]+ms" | head -1 | grep -oE '\+[0-9a-z]+ms')
    [ -n "$tok" ] && ms=$(_amtime_ms "$tok") || ms=""
    [ -n "$ms" ] && vals+=("$ms")
    "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
  done
  printf '%s\n' "${vals[@]}" | sort -n | awk '{a[NR]=$1} END{if(NR)print a[int((NR+1)/2)]}'
}

# capture_stress <pkg> <launch_activity> <duration_sec> <out_file>
#   Launches the game with game_asset=game-stress (deterministic in-game sprite
#   ramp, identical both sides), captures the `bunnies=N fps=M` telemetry stream.
#   Ramp = 500,1k,2k,3k,5k,8k,12k,20k @ 5s each (~40s) -> use duration >= 50.
capture_stress() {
  local pkg="$1" act="$2" dur="$3" outf="$4"
  "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
  sleep 2
  "${ADB[@]}" logcat -c >/dev/null 2>&1 || true
  local _extra=""; case "$pkg" in *bench.migo) _extra="$(_migo_launch_extras)";; esac
  "${ADB[@]}" shell am start -n "$pkg/$act" $_extra --es game_asset game-stress >/dev/null 2>&1
  sleep "$dur"
  "${ADB[@]}" logcat -d 2>/dev/null | grep -oE 'bunnies=[0-9]+ fps=[0-9]+' > "$outf" || true
  # The ramp ends at its heaviest step (20k bunnies) and nothing here was ever
  # telling the app to stop -- it stayed in the foreground, still rendering that
  # heaviest step, all the way through cold_gate's subsequent wait for the next
  # cell (up to 420s). cold_gate polls thermal state but never touches the app
  # under test, so a caller relying on it to gate the *next* cell's start was
  # gating against a device that could not cool: the thing generating the heat
  # was still running. Found by watching a real cooldown wait time out at 425s
  # while the SoC was still at 61.8C, having started the wait at the same
  # temperature the ramp reached.
  "${ADB[@]}" shell am force-stop "$pkg" >/dev/null 2>&1 || true
}
