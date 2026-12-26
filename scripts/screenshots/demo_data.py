#!/usr/bin/env python3
"""Fills a CI runner's home folder with made-up agents and usage for the README screenshots. Run by run.sh, which
refuses to run anywhere else: this writes to ~/.claude, ~/.config/sidelong and ~/Applications."""
import datetime as dt
import json
import pathlib
import plistlib
import random
import subprocess
import sys

home = pathlib.Path.home()
now = dt.datetime.now(dt.timezone.utc)
rnd = random.Random(7)
swift = lambda t: t.timestamp() - 978307200     # dates as Swift's JSONEncoder writes them: seconds since 2001
OPUS, SONNET, HAIKU = "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"
PROJECTS = {"atlas-web": 9, "recipe-box": 5, "tide-tables": 4, "garden-planner": 3, "paper-lantern": 2, "birdwatch": 1}


def write(path, text, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(mode)


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%S.000Z")


def usage(t, project, model, n):
    return {"type": "assistant", "timestamp": iso(t), "cwd": f"/Users/me/{project}", "requestId": f"req_{n}",
            "message": {"id": f"msg_{n}", "model": model, "content": [], "usage": {
                "input_tokens": rnd.randint(500, 4000), "cache_read_input_tokens": rnd.randint(60_000, 400_000),
                "cache_creation_input_tokens": rnd.randint(2_000, 20_000), "output_tokens": rnd.randint(300, 6_000)}}}


def bursts(minutes):
    """Today's requests, in pieces of work instead of here and there: minutes ago, from pairs of from and to."""
    return [m for start, end in minutes for m in range(start, end - 1, -3)]


# Claude Code: a month of usage per project. Today's shows in the Day view too.
TODAY = {"atlas-web": [(455, 380), (260, 205)], "tide-tables": [(300, 240)], "recipe-box": [(420, 330)], "garden-planner": [(190, 130)],
         "paper-lantern": [(350, 290)], "birdwatch": []}
n = 0
for project, weight in PROJECTS.items():
    lines = []
    for day in range(30):
        quiet = 0.25 if (now - dt.timedelta(days=day)).weekday() >= 5 else 1
        for minutes in bursts(TODAY[project]) if day == 0 else [rnd.randint(5, 600) for _ in range(int(weight * quiet * rnd.uniform(1, 9)))]:
            n += 1
            t = now - dt.timedelta(days=day, minutes=minutes)
            lines.append(usage(t, project, rnd.choices([OPUS, SONNET, HAIKU], [6, 3, 1])[0], n))
    lines.sort(key=lambda e: e["timestamp"])
    write(home / f".claude/projects/-Users-me-{project}/history.jsonl", "\n".join(map(json.dumps, lines)))


# Codex: a month of usage in two projects.
for project in ("recipe-box", "birdwatch"):
    lines = [{"type": "session_meta", "payload": {"id": project, "cwd": f"/Users/me/{project}"}},
             {"type": "turn_context", "payload": {"model": "gpt-5.2-codex", "cwd": f"/Users/me/{project}"}}]
    for day in range(29, -1, -1):
        for i, minutes in enumerate(bursts([(230, 200)]) if day == 0 else [600 - 40 * i for i in range(rnd.randint(2, 14))]):
            cached = rnd.randint(40_000, 200_000)
            lines.append({"type": "token_usage_record", "timestamp": iso(now - dt.timedelta(days=day, minutes=minutes)),
                          "payload": {"response_id": f"{project}-{day}-{i}", "usage": {
                              "input_tokens": cached + rnd.randint(1000, 9000), "cached_input_tokens": cached,
                              "output_tokens": rnd.randint(300, 5000)}}})
    write(home / f".codex/sessions/2026/01/01/rollout-{project}.jsonl", "\n".join(map(json.dumps, lines)))


# Claude Code: running sessions. Each needs a live process with its pid.
# `turns` are the earlier ones, as minutes ago from and to, and what they were about.
history, agents_of = {}, {}


def remember(agent, turns, title, name=None, host="d1"):
    history[agent] = [{"start": swift(now - dt.timedelta(minutes=t[0])), "end": swift(now - dt.timedelta(minutes=t[1])),
                       "title": t[2] if len(t) > 2 else title} for t in turns]
    agents_of[agent] = {"name": name or agent, "host": host, "isHere": host == "d1", "ids": [agent]}


def session(project, title, status, minutes, turns=(), tool=None, reply=None, **extra):
    pid = subprocess.Popen(["/bin/sleep", "3600"], start_new_session=True).pid
    sid = f"00000000-0000-4000-8000-{pid:012d}"
    t = now - dt.timedelta(minutes=minutes)
    remember(f"claude-code:{pid}", turns, title, project)
    write(home / f".claude/sessions/{pid}.json", json.dumps({
        "sessionId": sid, "cwd": f"/Users/me/{project}", "status": status, "kind": "interactive",
        "startedAt": now.timestamp() * 1000 + 1000, "statusUpdatedAt": t.timestamp() * 1000, **extra}))
    content = [{"type": "text", "text": reply}] if reply else []
    if tool:
        content.append({"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "make", "description": tool}})
    write(home / f".claude/projects/-Users-me-{project}/{sid}.jsonl", "\n".join(map(json.dumps, [
        {"type": "ai-title", "aiTitle": title},
        {"type": "assistant", "timestamp": iso(t), "message": {"content": content}}])))


session("atlas-web", "Add offline maps", "waiting", 2, [(71, 63), (58, 2)], tool="Run the end-to-end tests", waitingFor="permission prompt")
session("tide-tables", "Fix the time zone bug", "busy", 6, [(95, 70), (52, 31)], tool="Run the unit tests")
session("recipe-box", "Import recipes from a photo", "busy", 14, [(118, 80), (74, 50)], tool="Build the app")
session("garden-planner", "Write the release notes", "idle", 9, [(88, 9)], reply="The release notes are ready for you to read.")

# Multica: two machines, with a stand-in for its command-line tool.
runtimes = [
    {"id": "r1", "name": "Claude", "status": "online", "custom_name": "Mac (Personal)", "provider": "claude",
     "device_info": "studio-mac", "daemon_id": "d1"},
    {"id": "r2", "name": "Claude", "status": "online", "custom_name": "Linux (Workstation)", "provider": "claude",
     "device_info": "workstation", "daemon_id": "d2"},
    {"id": "r3", "name": "Claude", "status": "offline", "custom_name": "Windows (Workstation)", "provider": "claude",
     "device_info": "workstation", "daemon_id": "d3", "last_seen_at": iso(now - dt.timedelta(hours=20))},
]
agents = [
    {"id": "a1", "name": "Reviewer", "status": "working", "runtime_id": "r2"},
    {"id": "a2", "name": "Docs writer", "status": "working", "runtime_id": "r2"},
    {"id": "a3", "name": "Bug hunter", "status": "working", "runtime_id": "r1"},
    {"id": "a4", "name": "Planner", "status": "idle", "runtime_id": "r3"},
]


def run(i, agent, runtime, issue, minutes, folder):
    return {"id": i, "agent_id": agent, "runtime_id": runtime, "status": "running", "issue_id": issue,
            "work_dir": folder, "started_at": iso(now - dt.timedelta(minutes=minutes))}


answers = {
    "workspace list": [{"id": "w1"}], "runtime list": runtimes, "agent list": agents,
    "agent tasks a1": [run("t1", "a1", "r2", "i1", 11, "/home/me/atlas-web")],
    "agent tasks a2": [run("t2", "a2", "r2", "i2", 34, "/home/me/birdwatch")],
    "agent tasks a3": [run("t3", "a3", "r1", "i3", 4, "/Users/me/paper-lantern")], "agent tasks a4": [],
    "issue get i1": {"identifier": "ATL-41", "title": "Review the map cache"},
    "issue get i2": {"identifier": "BIRD-7", "title": "Document the sighting API"},
    "issue get i3": {"identifier": "PAP-12", "title": "Find the slow startup"},
}
write(home / "Applications/Multica.app/Contents/Resources/app.asar.unpacked/resources/bin/multica", f"""#!/usr/bin/python3
import json, sys
answers = json.loads({json.dumps(json.dumps(answers))})
words = sys.argv[1:]
while words and words[0].startswith("--"): words = words[2:]
key = " ".join(words[:3]) if " ".join(words[:3]) in answers else " ".join(words[:2])
print(json.dumps(answers.get(key, [])))
""", 0o755)
write(home / ".multica/daemon.id", "d1")

remember("d1|Bug hunter", [(310, 262, "Fix the crash at launch"), (100, 84, "Find the slow startup")], None, "Bug hunter")
remember("d2|Reviewer", [(400, 372, "Review the new login"), (110, 96, "Review the map cache"), (60, 41, "Review the map cache")], None, "Reviewer", "d2")
remember("d2|Docs writer", [(270, 160, "Write the setup guide")], None, "Docs writer", "d2")
remember("d3|Planner", [(440, 395, "Plan the next release")], None, "Planner", "d3")

# A monitor shared with a PC, with a stand-in for m1ddc.
write(home / ".config/sidelong/displays.json", json.dumps({
    "monitor": "DELL U2723QE", "macInput": 17, "pcInput": 15, "pcHost": "127.0.0.1", "travellingKeyboard": "Keychron"}))
write(pathlib.Path(sys.argv[1]), """#!/bin/sh
case "$*" in
  "display list") echo "[1] DELL U2723QE (demo)"; echo "[2] XENEON EDGE (demo)";;
  *"get input") echo 17;;
  *"get luminance") echo 70;;
  *"get contrast") echo 60;;
esac
""", 0o755)

# Settings, with plan limits as if just fetched and the agents' earlier turns.
CLAUDE = {"id": "claude-code", "name": "Claude Code", "symbol": "sparkle"}
CODEX = {"id": "codex", "name": "Codex", "symbol": "hexagon"}


def limits(tool, plan, *rows):
    return {"plan": plan, "signedOut": False, "updated": swift(now), "lastFetch": swift(now + dt.timedelta(hours=1)),
            "backoff": 0, "limits": [
                {"id": label, "tool": tool, "label": label, "usedPercent": percent, "updatedAt": swift(now),
                 "windowStart": swift(now + dt.timedelta(hours=hours - length)),
                 "resetsAt": swift(now + dt.timedelta(hours=hours)), "isEstimated": False}
                for label, percent, hours, length in rows]}


plans = {"claude-code": limits(CLAUDE, "Max", ("5h", 42, 2.2, 5), ("Week", 71, 72, 168), ("Opus", 38, 72, 168)),
         "codex": limits(CODEX, "Plus", ("5h", 18, 3.5, 5), ("Week", 55, 60, 168))}
settings = {"app.uiScale": 1.2, "usage.limits": json.dumps(plans).encode(), "usage.breakdownRange": 30,
            "displays.askedForComputers": True, "runtimes.history": json.dumps({"turns": history, "agents": agents_of}).encode()}
subprocess.run(["defaults", "import", "io.github.emr.sidelong", "-"], input=plistlib.dumps(settings), check=True)
