#!/usr/bin/env python3
"""results-figures.py publishes one session: the newest that has every game for both runtimes.

Synthetic sessions (dated 2099, after any real row) appended to out/results.csv's rows, each case checked against what
load() picks:
- a session that runs across midnight UTC is one session, all 18 rows (2026-12-02: a matrix ran 23:36-00:22 UTC;
  grouped by date, its second half -- which happened to cover every cell -- would have been published alone);
- two sessions on one day, two hours apart, are two: the newer is taken alone;
- a newer session that does not cover every cell (one runtime only, an A/B) is passed over.
"""
import csv, datetime as dt, importlib.util, pathlib, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("results_figures", HERE / "results-figures.py")
rf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rf)
rows = list(csv.DictReader((HERE.parent / "out" / "results.csv").open(encoding="utf-8")))
fields, template = list(rows[0].keys()), rows[-1]
CELLS = [(g, rt) for g in ("bunnymark", "endless-runner", "canvasmark") for rt in ("webview", "migo")]


def session(start: dt.datetime, runtimes=("webview", "migo")) -> list[dict]:
    out = []
    for i, (game, runtime) in enumerate(CELLS * 3):
        row = dict(template, game=game, runtime=runtime)
        row["timestamp"] = (start + dt.timedelta(seconds=150 * i)).strftime("%Y-%m-%dT%H:%M:%SZ")
        out.append(row)
    return [r for r in out if r["runtime"] in runtimes]


def picked(extra: list[dict]) -> list[str]:
    path = pathlib.Path(tempfile.mkdtemp()) / "results.csv"
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows + extra)
    rf.CSV_PATH = path
    _, kept, _ = rf.load()
    return sorted(r["timestamp"] for g in kept.values() for rs in g.values() for r in rs)


failures = 0
def check(name: str, ok: bool, got) -> None:
    global failures
    print(("PASS" if ok else "FAIL") + f": {name}" + ("" if ok else f" (got {got})"))
    failures += not ok

midnight = session(dt.datetime(2099, 12, 1, 23, 40))
got = picked(midnight)
check("a session across midnight UTC is one session", len(got) == 18 and got[0] == midnight[0]["timestamp"]
      and got[-1].startswith("2099-12-02"), (len(got), got[:1], got[-1:]))
got = picked(session(dt.datetime(2099, 12, 1, 8, 0)) + session(dt.datetime(2099, 12, 1, 10, 0)))
check("two sessions on one day are two; the newer is taken alone", len(got) == 18 and got[0] == "2099-12-01T10:00:00Z",
      (len(got), got[:1]))
got = picked(midnight + session(dt.datetime(2099, 12, 3, 9, 0), runtimes=("migo",)))
check("a newer session missing a runtime is passed over", len(got) == 18 and got[0] == midnight[0]["timestamp"],
      (len(got), got[:1]))
sys.exit(1 if failures else 0)
