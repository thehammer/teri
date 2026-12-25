#!/usr/bin/env python3
"""Render the briefing's Plans section from `nostromo lambert list --json`.

Reads the JSON on stdin and prints markdown. Pure: no network.
Usage: plans_section.py [--now <RFC 3339>]
"""
import json
import sys
from datetime import datetime, timezone

MAX_ROWS = 10
FAILURE = "Plans: Lambert could not be reached."

REASONS = [
    ("job_failed", "a task failed"),
    ("job_awaiting", "a job is waiting on you"),
    ("unresolved_conflict", "two tasks collide, unresolved"),
    ("approach_changed_upstream", "an approach it relied on changed"),
    ("stale", None),
    ("status_drift", "its status disagrees with its jobs"),
    ("ready_to_ship", "everything merged: mark done?"),
    ("auto_decided", "the framer made a choice for you to review"),
    ("epoch_superseded", "its PRD changed since it was framed"),
]


def parse_time(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def stale_text(node, now):
    last = (node.get("activity") or {}).get("last_activity_at")
    if last:
        try:
            days = max((now - parse_time(last)).days, 0)
            return f"quiet for {days} days"
        except (ValueError, TypeError):
            pass
    return "quiet for a while"


def look_reason(node, now):
    attention = node.get("attention") or []
    for key, words in REASONS:
        if key in attention:
            return words or stale_text(node, now)
    return None


def flight_row(node):
    parts = []
    progress = node.get("progress")
    if progress:
        parts.append(f"{progress.get('done', 0)}/{progress.get('total', 0)}")
    running = (node.get("activity") or {}).get("jobs_active", 0)
    ready = node.get("ready_tasks", 0)
    tail = []
    if running:
        tail.append(f"{running} running")
    if ready:
        tail.append(f"{ready} ready")
    text = " ".join(parts)
    if tail:
        text += (", " if text else "") + ", ".join(tail)
    title = node.get("title") or node.get("node_id", "?")
    return f"- {title} {text}".rstrip()


def render(data, now):
    nodes = data.get("nodes") or []
    blocked, look, flight = [], [], []
    for n in nodes:
        title = n.get("title") or n.get("node_id", "?")
        if "blocked_on_operator" in (n.get("attention") or []):
            blocked.append(f"- {title}: " + (n.get("operator_question") or "a decision waits on you"))
            continue
        reason = look_reason(n, now)
        if reason:
            look.append(f"- {title}: {reason}")
        elif n.get("status") == "in-progress":
            flight.append(flight_row(n))

    rows = [("**Blocked on you:**", blocked), ("**Needs a look:**", look), ("**In flight:**", flight)]
    out = ["### Plans"]
    budget = MAX_ROWS
    cut = 0
    for label, items in rows:
        if not items:
            continue
        shown = items[:budget]
        budget -= len(shown)
        cut += len(items) - len(shown)
        if shown:
            out.append(label)
            out.extend(shown)
    if cut:
        out.append(f"and {cut} more in flight")
    if not (blocked or look or flight):
        out.append("Nothing in flight")
    unreg = data.get("unregistered") or []
    if unreg:
        out.append(f"{len(unreg)} PRDs are not yet Lambert nodes")
    return "\n".join(out)


def main(argv):
    now = datetime.now(timezone.utc)
    if "--now" in argv:
        now = parse_time(argv[argv.index("--now") + 1])
    if now.tzinfo is None:
        now = now.replace(tzinfo=timezone.utc)
    raw = sys.stdin.read()
    try:
        data = json.loads(raw)
        if not isinstance(data, dict) or not isinstance(data.get("nodes", []), list):
            raise ValueError("bad shape")
        print(render(data, now))
    except Exception:
        print(FAILURE)


if __name__ == "__main__":
    main(sys.argv[1:])
