import os
import subprocess
import sys

HERE = os.path.dirname(__file__)
SCRIPT = os.path.join(HERE, "..", "scripts", "cpu_clusters.py")


def snapshot(tmp_path, name, threads):
    """threads: (tid, name, stat_ticks, {(cluster, khz): ticks})"""
    lines = []
    for tid, comm, stat, states in threads:
        lines.append(f"T 100 {tid} {stat} {comm}".rstrip())
        for cluster in sorted({c for c, _ in states}):
            lines.append(cluster)
            lines += [f"{khz} {t}" for (c, khz), t in sorted(states.items()) if c == cluster]
    path = tmp_path / name
    path.write_text("\n".join(lines) + "\n")
    return str(path)


def run(*args):
    return subprocess.run([sys.executable, SCRIPT, *args], capture_output=True, text=True, check=True).stdout


def two_builds(tmp_path):
    before = snapshot(tmp_path, "a", [
        (12, "Thread-3", 1000, {("cpu4", 2362000): 1000, ("cpu6", 2861000): 0}),
        (9, "V8 DefaultWorke", 50, {("cpu0", 1805000): 50}),
    ])
    # Over 10 s at 100 Hz: thread 12 runs 700 ticks on cpu4 and 250 on cpu6; the worker 30 ticks on cpu0.
    after = snapshot(tmp_path, "b", [
        (12, "Thread-3", 1950, {("cpu4", 2362000): 1700, ("cpu6", 2861000): 250}),
        (9, "V8 DefaultWorke", 80, {("cpu0", 1805000): 80}),
    ])
    return before, after


def test_the_default_output_is_the_process_by_cluster(tmp_path):
    before, after = two_builds(tmp_path)
    out = run(before, after, "100", "10")
    assert "cpu_cpu0_pct=3.0" in out
    assert "cpu_cpu4_pct=70.0" in out
    assert "cpu_cpu6_pct=25.0" in out
    assert "cluster_check=ok" in out
    assert "Thread-3" not in out


def test_threads_are_listed_busiest_first_with_their_cluster_split_and_clock(tmp_path):
    before, after = two_builds(tmp_path)
    lines = run("--threads", "5", before, after, "100", "10").splitlines()
    assert lines[0].split() == ["thread", "tid", "cpu%", "cpu0", "cpu4", "cpu6", "GHz"]
    busiest = lines[1].split()
    # Busiest first, not in thread-id order: the worker's id is the lower.
    assert busiest[:2] == ["Thread-3", "12"]
    assert busiest[2:6] == ["95.0", "0.0", "70.0", "25.0"]
    # 700 ticks at 2.362 GHz and 250 at 2.861 GHz: the clock it ran at, averaged over its own time.
    assert busiest[6] == f"{(700 * 2.362 + 250 * 2.861) / 950:.2f}"
    # The table replaces the process lines rather than adding to them.
    assert not any("=" in line for line in lines)


def test_a_thread_name_with_spaces_is_kept_whole(tmp_path):
    before, after = two_builds(tmp_path)
    lines = run("--threads", "5", before, after, "100", "10").splitlines()
    assert lines[2].startswith("V8 DefaultWorke ")
    assert lines[2].split()[2:4] == ["9", "3.0"]


def test_a_snapshot_from_before_names_were_recorded_still_reads(tmp_path):
    before = snapshot(tmp_path, "a", [(7, "", 0, {("cpu4", 1000000): 0})])
    after = snapshot(tmp_path, "b", [(7, "", 100, {("cpu4", 1000000): 100})])
    assert "cpu_cpu4_pct=10.0" in run(before, after, "100", "10")
    assert run("--threads", "1", before, after, "100", "10").splitlines()[1].split()[:3] == ["?", "7", "10.0"]
