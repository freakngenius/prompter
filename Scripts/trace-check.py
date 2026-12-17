#!/usr/bin/env python3
"""Judges a Prompter frame trace for smooth scrolling.

A trace comes from the app launched with -frameTrace (Documents/frame-trace.csv): one row per
display frame the engine drives, with the frame time, where the text is ("shown", rounded to
device pixels by the scroll view), the exact position the engine aims for when it has one,
whether it is running, whether it is in voice mode, and how many words it has heard.

Usage: Scripts/trace-check.py TRACE.csv [--max-gap 0.025] [--pixel 0.5]

Each running stretch is judged on its own, skipping its first 0.3 s (the scroll starting):
  every mode  no gap between frames over --max-gap seconds, no backward step, and no step
              larger than 2.5 times the median step of the previous 0.5 s (never less than
              two pixels, so pixel rounding alone is not a jump)
  voice mode  while words keep coming (one within the last second): no still stretch over
              0.25 s, and the exact position, when recorded, moves on at least 95% of
              frames; after the words stop for 2 s or more, the text rests within 1.5 s
Exit 0 when every stretch passes, 1 when one fails, 2 when there is nothing to judge.
"""
import argparse
import bisect
import collections
import csv
import statistics
import sys

SKIP = 0.3
WINDOW = 0.5
JUMP_RATIO = 2.5
SPEAKING = 1.0
STILL_MAX = 0.25
PAUSE_MIN = 2.0
REST_MAX = 1.5
MOVING_MIN = 0.95
MOVE_EPS = 0.01


def read(path):
    rows = []
    with open(path, newline="") as f:
        for r in csv.DictReader(f):
            rows.append({
                "t": float(r["time"]),
                "shown": float(r["shown"]),
                "exact": float(r["exact"]) if r["exact"] else None,
                "running": r["running"] == "1",
                "speech": r["speech"] == "1",
                "cursor": int(r["cursor"]),
            })
    return rows


def stretches(rows):
    """Running frames in one mode, split where frames stop for more than half a second."""
    out, cur = [], []
    for r in rows:
        if not r["running"]:
            if cur:
                out.append(cur)
                cur = []
            continue
        if cur and (r["speech"] != cur[-1]["speech"] or r["t"] - cur[-1]["t"] > 0.5):
            out.append(cur)
            cur = []
        cur.append(r)
    if cur:
        out.append(cur)
    return out


def judge(stretch, origin, max_gap, pixel):
    frames = [r for r in stretch if r["t"] >= stretch[0]["t"] + SKIP]
    if len(frames) < 20:
        return None
    pairs = list(zip(frames, frames[1:]))
    gaps = [b["t"] - a["t"] for a, b in pairs]
    steps = [(b["t"], b["shown"] - a["shown"]) for a, b in pairs]
    problems = []

    long_gaps = [(b["t"], b["t"] - a["t"]) for a, b in pairs if b["t"] - a["t"] > max_gap]
    for t, g in long_gaps[:3]:
        problems.append(f"gap {g * 1000:.0f} ms at {t - origin:.2f}s")
    backward = [(t, s) for t, s in steps if s < -MOVE_EPS]
    for t, s in backward[:3]:
        problems.append(f"backward {s:.2f} pt at {t - origin:.2f}s")

    jumps, worst = [], 0.0
    history = collections.deque()
    for t, s in steps:
        while history and history[0][0] < t - WINDOW:
            history.popleft()
        if len(history) >= 5:
            limit = max(2 * pixel, JUMP_RATIO * statistics.median(abs(x) for _, x in history))
            worst = max(worst, s / limit)
            if s > limit:
                jumps.append((t, s, limit))
        history.append((t, s))
    for t, s, limit in jumps[:3]:
        problems.append(f"jump {s:.2f} pt (limit {limit:.2f}) at {t - origin:.2f}s")

    median_gap = statistics.median(gaps)
    line = (f"{'voice' if frames[0]['speech'] else 'fixed'}  {frames[-1]['t'] - frames[0]['t']:.1f}s  "
            f"{len(frames)} frames  {1 / median_gap:.0f} fps  gaps>{max_gap * 1000:.0f}ms {len(long_gaps)} "
            f"(worst {max(gaps) * 1000:.0f} ms)  backward {len(backward)}  jumps {len(jumps)} (worst {worst:.2f}x limit)")
    failed = bool(long_gaps or backward or jumps)

    if frames[0]["speech"]:
        words = [b["t"] for a, b in zip(stretch, stretch[1:]) if b["cursor"] > a["cursor"]]

        def speaking(t):
            i = bisect.bisect_right(words, t)
            return i > 0 and t - words[i - 1] <= SPEAKING

        longest, still_from, longest_at = 0.0, None, None
        moving = total = 0
        for a, b in pairs:
            if not speaking(b["t"]):
                still_from = None
                continue
            if abs(b["shown"] - a["shown"]) < MOVE_EPS:
                still_from = a["t"] if still_from is None else still_from
                if b["t"] - still_from > longest:
                    longest, longest_at = b["t"] - still_from, still_from
            else:
                still_from = None
            if a["exact"] is not None and b["exact"] is not None:
                total += 1
                moving += abs(b["exact"] - a["exact"]) > 1e-6
        line += f"  still {longest:.2f}s"
        if longest > STILL_MAX:
            failed = True
            problems.append(f"still {longest:.2f}s while words kept coming, from {longest_at - origin:.2f}s")
        if total:
            share = moving / total
            line += f"  exact moving {share:.0%}"
            if share < MOVING_MIN:
                failed = True
                problems.append(f"exact position moved on only {share:.0%} of frames while words kept coming")

        ends = [w for w, nxt in zip(words, words[1:] + [frames[-1]["t"]]) if nxt - w >= PAUSE_MIN]
        rests = []
        for w in ends:
            later = [nxt for nxt in words if nxt > w]
            stop = later[0] if later else frames[-1]["t"]
            last_move = w
            for a, b in pairs:
                if w < b["t"] < stop and abs(b["shown"] - a["shown"]) >= MOVE_EPS:
                    last_move = b["t"]
            rests.append(last_move - w)
        if rests:
            line += "  rest " + ", ".join(f"{r:.2f}s" for r in rests)
            for w, r in zip(ends, rests):
                if r > REST_MAX:
                    failed = True
                    problems.append(f"still moving {r:.2f}s after the words stopped at {w - origin:.2f}s")

    return failed, line, problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("trace")
    parser.add_argument("--max-gap", type=float, default=0.025)
    parser.add_argument("--pixel", type=float, default=0.5, help="points per device pixel (0.5 on 2x screens)")
    args = parser.parse_args()
    try:
        rows = read(args.trace)
    except (OSError, KeyError, ValueError) as error:
        print(f"cannot read {args.trace}: {error}", file=sys.stderr)
        return 2
    if not rows:
        print("empty trace", file=sys.stderr)
        return 2
    origin = rows[0]["t"]
    judged = 0
    failed_any = False
    for stretch in stretches(rows):
        result = judge(stretch, origin, args.max_gap, args.pixel)
        if result is None:
            continue
        judged += 1
        failed, line, problems = result
        failed_any |= failed
        print(f"{'FAIL' if failed else 'PASS'}  {line}")
        for problem in problems:
            print(f"      {problem}")
    if not judged:
        print("nothing to judge: no running stretch longer than a fraction of a second", file=sys.stderr)
        return 2
    return 1 if failed_any else 0


if __name__ == "__main__":
    sys.exit(main())
