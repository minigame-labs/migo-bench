# migo-bench

[English](README.md) | [中文](README.zh-CN.md)

Reproducible **Migo vs Android System WebView** benchmarks — the same game, same device,
same interaction script, on both runtimes. The evidence behind Migo's positioning as the native
runtime that replaces the WebView.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/headline-dark.svg">
  <img alt="Migo vs Android System WebView across three games (v0.9.20, Mate 30): memory 27-50% lower, CPU 2.4-2.9x lower, first frame faster on two games (the third within noise), game-ready faster on two and slower on endless-runner; full data in RESULTS.md" src="assets/headline-light.svg" width="100%">
</picture>

<sub>Mate 30 · release build · 3 games (Pixi/WebGL, Phaser/WebGL, Canvas2D) · every bar traces to a pinned Migo version. Full per-metric tables → **[RESULTS.md](RESULTS.md)** (中文) / **[RESULTS.en.md](RESULTS.en.md)**.</sub>

> **Status — Migo is pre-1.0, actively shipping.** Each release publishes a runnable, attested AAR in [minigame-labs/migo-runtime/releases](https://github.com/minigame-labs/migo-runtime/releases), from v0.9.19 on — reproduce a number yourself with `--migo-aar release-tag:v0.9.20`. Tables measured with an earlier version name the version they used; those AARs are no longer published. This repo is the public, auditable evidence trail behind those numbers.

> This repo is both a **showcase** (adopters/skeptics can re-run it) and a **regression
> harness** (every Migo optimization/fix re-runs the same comparison against a baseline).
> A credible, reproducible benchmark *is* the marketing artifact — credibility is the sell.

## 📊 Results report

**[RESULTS.md（中文,默认）](RESULTS.md)** · **[RESULTS.en.md (English)](RESULTS.en.md)** —
device × game matrix + per-metric tables (memory, startup, fps + stress curve, CPU, energy).
TL;DR on a Huawei Mate 30 against the downloadable v0.9.20 release, across all three games (bunnymark Pixi, endless-runner Phaser, canvasmark Canvas2D), every cell proved to be rendering before it was measured: **memory Migo 27–50% less · CPU 2.4–2.9× less (3.7–4.2× fewer CPU cycles) · first frame 32–34% faster on bunnymark and canvasmark · game-ready 19% faster on bunnymark, 15% on canvasmark · fps a tie (60 median both sides; 1% low 59 vs 60).** Two readings go the other way or say nothing, and are stated as such: endless-runner game-ready is 27% *slower* on Migo this session (not a v0.9.20 regression — same-day v0.9.19 runs read alike), and its first frame is inside the noise — read §1. Measured 2026-12-01/02. endless-runner's memory lead fell from 45% to 27% because v0.9.20 now allocates the depth/stencil buffers Phaser asks for, which v0.9.19 silently failed to allocate (RESULTS §9.5); bunnymark and canvasmark are unaffected.
The Android **C ABI host** (no Java) against the Java SDK, same release and session (v0.9.9): no material regression in fps, CPU or memory — RESULTS §10.
✅ **Heavy-load scaling holds up** — stress-tested to 220k sprites (far past any real mini-game's normal load): the knee is at 40,000 sprites on both sides and the curve is level or 1–3 fps in Migo's favour the whole way. An earlier version of this line also claimed Migo ran cooler; that did not reproduce on 2026-08-23 and has been withdrawn — see RESULTS §4.

**[JITLESS.md](JITLESS.md)** — what a V8 that cannot generate code costs, measured on
hardware. HarmonyOS NEXT forbids third-party JIT, so this is the number that decides whether
Migo's performance there may be spoken about at all. Two findings: `--jitless` does not slow
WebAssembly down, it **removes** it (`typeof WebAssembly === "undefined"`); and while the three
steady-state games all tie at a vsync-capped 60 fps, the stress ramp shows the cap was hiding
everything — the 60 fps knee moves from **40,000 sprites to 2,000**, and at equal load jitless
returns 2.4× to 16× fewer frames.

**[CODEGEN.md](CODEGEN.md)** — whether raising the codegen level on the five hot crates buys
anything. It does not: twelve cells, not one moved above §4b's noise floor, for +1.29 MiB of
`.so` — enough to put `.text` 44 KB over its own size budget. Two cells did cross the floor, in
opposite directions, and both dissolve into a single round when you look at the paired deltas;
that is the clearest demonstration this repo has of why n=3 ranges are not evidence.

**[MEASURING.md](MEASURING.md)** — how to take a number here without fooling yourself.
Sixteen traps, each one of which has already cost this repo a wrong published number or a
wasted day. Read it before you re-measure anything.

## What it measures (and the honest weighting)

- **Headline — consistency & auditability + memory.** Migo bundles ONE runtime → identical
  behaviour everywhere; WebView drifts across OEM/OS/versions. Migo ships in the app, at a version the
  host pins; WebView is a black box that updates out-of-band. Memory footprint is measurably lower.
- **Supporting — efficiency.** cold-start (game-ready), PSS memory, CPU, energy, size.
- **Report-honestly — throughput.** fps usually ties; never led with. fps is Migo's *control*
  point (tunable, e.g. cap at 30 for battery), paired with energy.

### Measurement sources (system-level, app-agnostic; disclosed)

Every headline metric is read from Android, not the app's self-report. fps uses a **layered**
source recorded per row as `fps_source`:

1. **`dumpsys SurfaceFlinger --latency`** present-timestamps (true displayed rate; works for
   Migo's native SurfaceView and WebView) — auto-detected layer.
2. **Fallback** on restricted OEMs (EMUI/Huawei return all-zeros): the **game's own telemetry
   for BOTH runtimes** (identical instrumentation both sides = fair). Never mix a system source
   for one side with an app source for the other.

cold-start = `reportFullyDrawn()` + `am start -W`. memory = `dumpsys meminfo`.

## Layout

```
games/       game payloads (bunnymark Pixi/WebGL, endless-runner Phaser/WebGL, canvasmark Canvas2D)
shells/      webview-shell + migo-shell (Android, symmetric minimal apps, each loads one game directly);
             ios (Performance+ vs WKWebView) and macos (V8 vs WKWebView), the Apple arms
scripts/     lib.sh, capture-*.sh, run.sh, parse.py, compare.py, resolve-migo-aar.sh
baselines/   pinned reference result rows (regression gate compares new runs against these)
out/         results.csv, matrix.csv and the A/B sessions' CSVs that RESULTS.md publishes from; raw logs (gitignored)
tests/       parse.py, compare.py and cpu_clusters.py tests
.github/     host CI (pytest, script lint, webview-shell build, compare self-test)
```

## Discipline

- WebView baseline is a **modern** shell (compileSdk 34) — never an old template.
- Lead with consistency/memory; report fps honestly (it ties).
- Every result row carries **provenance**: migo version, device, WebView version, harness
  version, timestamp, `fps_source`. Results are tied to an exact Migo version (auditability).

## Reproduction runbook

```bash
export PATH=$PATH:$ANDROID_HOME/platform-tools           # adb
python3 scripts/parse.py --header-only > out/results.csv
# WebView baseline:
bash scripts/run.sh --runtime webview --game bunnymark --device <SERIAL> --duration 60 --cold-runs 3
# Migo (pin a version: local dev AAR, a release tag, or a git sha):
bash scripts/run.sh --runtime migo --game bunnymark --device <SERIAL> --duration 60 --cold-runs 3 \
     --migo-aar local:$HOME/wkspace/migo/platforms/android/dist/migo-release.aar
column -t -s, out/results.csv
```

The authoritative numbers, the device × game matrix, and every per-metric table live in
**[RESULTS.md](RESULTS.md)** (中文) / **[RESULTS.en.md](RESULTS.en.md)** — not duplicated here.

### Apple: Migo against WKWebView (iOS and macOS)

Run on a Mac with Xcode, XcodeGen and an authenticated `gh`. Both drivers resolve the
release's `migo-<v>-apple-sdk.zip`, build both arms, and prove the measurement on content of
known cost before any number from them is used (MEASURING.md §15). Results: RESULTS §11 (iOS)
and §12 (macOS).

```bash
# iOS -- the iPhone unlocked, Auto-Lock set to Never
bash scripts/ios-validate-measurement.sh --device <CoreDevice id> --udid <UDID> --version vX.Y.Z --team <TEAM>
bash scripts/ios-ab.sh                   --device <CoreDevice id> --udid <UDID> --version vX.Y.Z --team <TEAM>
# macOS -- display awake, session unlocked, nothing else running; on a two-GPU Mac pin one GPU
sudo pmset -a gpuswitch 1          # 1 discrete, 0 integrated; restore with 2 afterwards
bash scripts/macos-validate-measurement.sh --version vX.Y.Z
bash scripts/macos-ab.sh                   --version vX.Y.Z
```

### Stress scenario — fps-vs-load curve (`--scenario stress`, bunnymark only)

```bash
bash scripts/run.sh --runtime migo    --game bunnymark --device <SERIAL> --scenario stress --duration 55 --migo-aar local:...
bash scripts/run.sh --runtime webview --game bunnymark --device <SERIAL> --scenario stress --duration 55
# -> out/stress_{migo,webview}.csv  (runtime,sprites,fps_median)
```

A deterministic **in-game sprite ramp** (2k→220k, 5 s per stage — Pixi-ticker based, identical
both sides; `scripts/make-stress-game.sh` generates it from the normal bundle) drives the load
while the harness records `bunnies=N fps=M`. fps is plotted against N. The two curves track
each other across the whole ramp (Migo at parity, edging ahead at high load) — see RESULTS §4.
`scripts/stress-ab.sh` runs this cold-gated with per-cluster frequency logging.

## Regression workflow — compare against a baseline

The whole point of the framework: **any future Migo fix/optimization re-runs the same capture and
is diffed against a pinned baseline.** `scripts/compare.py` turns two `results.csv` into a verdict.

```bash
# 1) Showcase table — Migo vs WebView for a game (from one results.csv):
python3 scripts/compare.py --results out/results.csv --game bunnymark --vs-webview

# 2) Regression gate — a NEW Migo build vs the committed baseline (same game).
#    Exits non-zero if any metric regressed past --threshold (default 5%) -> gate a PR.
python3 scripts/compare.py --results out/results.csv --baseline baselines/mate30.csv --game bunnymark
```

Metrics carry a direction (memory/CPU/startup lower-better, fps higher-better); a change within
the threshold is treated as single-run noise. Baselines are committed under `baselines/` and
stamped with the Migo version they were captured against. `.github/workflows/ci.yml` runs the
host-side checks (pytest, script lint, the WebView shell build, and a compare self-test) on every
push — real-device capture stays local (a hosted runner has no phone).

## Migo version pinning

The harness takes `--migo-aar <release-tag:TAG | local:PATH | sha:SHA>` so a WIP fix benches against a
local dev AAR and published numbers pin a release tag. Every result stamps the resolved version.

## Game packages

Every release tag `vX.Y.Z` -- published beside the Migo runtime release of that
version -- attaches the three games as installable Migo game packages
(`bunnymark-<version>.zip`, `endless-runner-<version>.zip`,
`canvasmark-<version>.zip`) on
[Releases](https://github.com/minigame-labs/migo-bench/releases) and on the
[download page](https://minigame-labs.com/download.html): `game.js` and
`game.json` exactly as the Migo shell installs them, with the licence notices.
`scripts/package-games.py` builds them reproducibly, and CI runs it on every change.

## Contact

- Commercial licensing: licensing@minigame-labs.com
- Security reports: see [SECURITY.md](SECURITY.md)
