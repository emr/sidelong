#!/usr/bin/env python3
"""Fills a CI runner's home folder with made-up agents and usage for the README screenshots. Run by run.sh. It refuses to
run anywhere else, because it replaces what AI tools and Sidelong keep in the home folder, and Claude Code's login."""
import datetime as dt
import json
import os
import pathlib
import plistlib
import random
import subprocess
import sys

if os.environ.get("GITHUB_ACTIONS") != "true":
    sys.exit("Only runs on a GitHub Actions runner: it overwrites files in ~.")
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


# What the agents on this Mac did in the week before today: from and to in hours after four in the morning, what it was about, and
# what they said at the end.
WEEK = {
    1: [("atlas-web", 4.5, 7.2, "Save the maps on the phone", "18 files changed, and the tests pass."),
        ("atlas-web", 8, 9.1, "Try three ways to pack the tiles", "The second one is half the size."),
        ("tide-tables", 5, 6.4, "Read the harbor times", "All 212 harbors are in."),
        ("recipe-box", 6, 8.6, "Read the ingredients from a photo", "It reads 9 of 10 photos right."),
        ("paper-lantern", 9.5, 11.8, "Measure the startup, step by step", "Most of it is one large picture."),
        ("garden-planner", 10, 11, "List the plants by month", "The list has 64 plants.")],
    2: [("atlas-web", 5, 9.5, "Split the map into tiles", "The map now loads in pieces."),
        ("birdwatch", 6, 7.5, "Find the best photo of a bird", "It picks the sharpest one."),
        ("recipe-box", 7, 10.2, "Convert cups to grams", "It knows 140 ingredients.")],
    3: [("tide-tables", 8, 9.3, "Draw the tide as a curve", "The curve is on the first page.")],
    4: [("atlas-web", 5.2, 8, "Read how the map is drawn", "I wrote it down in the docs."),
        ("garden-planner", 6, 9.7, "Move the beds with a finger", "Beds snap to the grid."),
        ("paper-lantern", 7, 8.5, "Make the pictures smaller", "They take a third of the space."),
        ("recipe-box", 9, 12, "Share a recipe", "Sharing works between two phones.")],
    5: [("birdwatch", 5, 7, "Count the birds of a week", "The numbers match the notebook."),
        ("atlas-web", 6.5, 10.8, "Zoom without waiting", "Zooming is smooth now.")],
    6: [("recipe-box", 6, 8.8, "Sort recipes by season", "Every recipe has a season."),
        ("tide-tables", 7, 9, "Move to the new database", "All tables moved.")],
}
today = (now.astimezone() - dt.timedelta(hours=4)).replace(hour=4, minute=0, second=0, microsecond=0)


def on(day, hours):
    return today - dt.timedelta(days=day) + dt.timedelta(hours=hours)


def requests(project, day):
    """When a day's requests were: every few minutes of that work, or here and there on the days before that week."""
    if day == 0:
        return [now - dt.timedelta(minutes=m) for m in bursts(TODAY[project])]
    if day in WEEK:
        return [on(day, start) + dt.timedelta(minutes=m) for p, start, end, *_ in WEEK[day] if p == project for m in range(0, int((end - start) * 60), 3)]
    quiet = 0.25 if (now - dt.timedelta(days=day)).weekday() >= 5 else 1
    return [now - dt.timedelta(days=day, minutes=rnd.randint(5, 600)) for _ in range(int(PROJECTS[project] * quiet * rnd.uniform(1, 9)))]


# Claude Code: a month of usage per project, with today's in pieces of work.
TODAY = {"atlas-web": [(455, 380), (260, 205)], "tide-tables": [(300, 240)], "recipe-box": [(420, 330)], "garden-planner": [(190, 130)],
         "paper-lantern": [(350, 290)], "birdwatch": []}
n = 0
for project in PROJECTS:
    lines = []
    for day in range(30):
        for t in requests(project, day):
            n += 1
            lines.append(usage(t.astimezone(dt.timezone.utc), project, rnd.choices([OPUS, SONNET, HAIKU], [6, 3, 1])[0], n))
    lines.sort(key=lambda e: e["timestamp"])
    write(home / f".claude/projects/-Users-me-{project}/history.jsonl", "\n".join(map(json.dumps, lines)))


# Codex: a month of usage in two projects.
for project in ("recipe-box", "birdwatch"):
    lines = [{"type": "session_meta", "payload": {"id": project, "cwd": f"/Users/me/{project}"}},
             {"type": "turn_context", "payload": {"model": "gpt-5.2-codex", "cwd": f"/Users/me/{project}"}}]
    for day in range(29, -1, -1):
        for i, minutes in enumerate(bursts([(230, 200)]) if day == 0 else [] if day in WEEK else [600 - 40 * i for i in range(rnd.randint(2, 14))]):
            cached = rnd.randint(40_000, 200_000)
            lines.append({"type": "token_usage_record", "timestamp": iso(now - dt.timedelta(days=day, minutes=minutes)),
                          "payload": {"response_id": f"{project}-{day}-{i}", "usage": {
                              "input_tokens": cached + rnd.randint(1000, 9000), "cached_input_tokens": cached,
                              "output_tokens": rnd.randint(300, 5000)}}})
    log = home / f".codex/sessions/2026/01/01/rollout-{project}.jsonl"
    write(log, "\n".join(map(json.dumps, lines)))
    os.utime(log, (now.timestamp() - 12000,) * 2)     # else it's a session of right now


# Claude Code: running sessions. Each needs a live process with its pid.
# `turns` are the earlier ones, as minutes ago from and to, what they were about, and what the agent said at the end. `waits` are
# the times the agent waited for an answer.
history, waited, agents_of = {}, {}, {}


def ago(start, end):
    return {"start": swift(now - dt.timedelta(minutes=start)), "end": swift(now - dt.timedelta(minutes=end))}


def remember(agent, turns, title, name=None, host="d1", waits=()):
    history[agent] = [ago(*t[:2]) | {"title": t[2] if len(t) > 2 else title, "projects": [name or agent]} | ({"said": t[3]} if len(t) > 3 else {}) for t in turns]
    waited[agent] = [ago(*w) for w in waits]
    agents_of[agent] = {"name": name or agent, "host": host, "isHere": host == "d1", "ids": [agent]}


def session(project, title, status, minutes, turns=(), tool=None, reply=None, waits=(), **extra):
    pid = subprocess.Popen(["/bin/sleep", "3600"], start_new_session=True).pid
    sid = f"00000000-0000-4000-8000-{pid:012d}"
    t = now - dt.timedelta(minutes=minutes)
    remember(f"claude-code:{pid}|{int(now.timestamp() + 1)}", turns, title, project, waits=waits)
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
session("tide-tables", "Fix the time zone bug", "busy", 6, [(95, 70), (52, 31)], tool="Run the unit tests", waits=[(70, 52)])
session("recipe-box", "Import recipes from a photo", "busy", 14, [(118, 80), (74, 50)], tool="Build the app")
session("garden-planner", "Write the release notes", "idle", 9, [(88, 9)], reply="The release notes are ready for you to read.")

# Codex: a session that finished. The app tells it by its process and by the end of its log.
codex = home / "bin/codex"
codex.parent.mkdir(exist_ok=True)
subprocess.run(["clang", "-x", "c", "-", "-o", codex], input=b"#include <unistd.h>\nint main(void) { sleep(3600); }", check=True)
subprocess.Popen([codex], cwd=home, start_new_session=True)
write(home / ".codex/sessions/2026/01/02/rollout-cups.jsonl", "\n".join(json.dumps({"timestamp": iso(now - dt.timedelta(minutes=m)), "type": kind, "payload": what}) for m, kind, what in [
    (58, "session_meta", {"id": "cups", "cwd": "/Users/me/recipe-box"}),
    (58, "event_msg", {"type": "user_message", "message": "Convert cups to grams"}),
    (20, "event_msg", {"type": "agent_message", "message": "All 140 ingredients are converted, and the tests pass."}),
    (20, "event_msg", {"type": "task_complete"})]))
remember("codex:cups", [(104, 88), (58, 20)], "Convert cups to grams", "recipe-box")

for day, work in WEEK.items():
    for i, (project, start, end, title, said) in enumerate(work):
        minutes = [(now - on(day, h)).total_seconds() / 60 for h in (start, end)]
        remember(f"earlier|{day}|{i}", [(*minutes, title, said)], None, project, waits=[(minutes[1], minutes[1] - rnd.choice([4, 11, 26, 48]))] if i % 2 == 0 else ())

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
    {"id": "a5", "name": "Tester", "status": "idle", "runtime_id": "r1"},
    {"id": "a6", "name": "Designer", "status": "idle", "runtime_id": "r2"},
    {"id": "a7", "name": "Translator", "status": "idle", "runtime_id": "r2"},
]


def run(i, agent, runtime, issue, minutes, folder, status="running", ended=None):
    at = iso(now - dt.timedelta(minutes=minutes))
    return {"id": i, "agent_id": agent, "runtime_id": runtime, "status": status, "issue_id": issue, "work_dir": folder, "created_at": at,
            "started_at": None if status == "queued" else at, "completed_at": ended and iso(now - dt.timedelta(minutes=ended))}


answers = {
    "workspace list": [{"id": "w1"}], "runtime list": runtimes, "agent list": agents,
    "agent tasks a1": [run("t1", "a1", "r2", "i1", 11, "/home/me/atlas-web"), run("t4", "a1", "r2", "i4", 2, "/home/me/atlas-web")],
    "agent tasks a2": [run("t2", "a2", "r2", "i2", 34, "/home/me/birdwatch")],
    "agent tasks a3": [run("t3", "a3", "r1", "i3", 4, "/Users/me/paper-lantern")],
    "agent tasks a4": [run("t5", "a4", "r3", "i5", 90, None, "queued"), run("t6", "a4", "r3", "i6", 80, None, "queued")],
    "agent tasks a5": [run("t7", "a5", "r1", "i7", 21, "/Users/me/tide-tables", "completed", 9)],
    "agent tasks a6": [run("t8", "a6", "r2", "i8", 200, "/home/me/atlas-web", "completed", 180)],
    "agent tasks a7": [run("t9", "a7", "r2", "i9", 9000, "/home/me/atlas-web", "completed", 8900)],
    "issue get i1": {"identifier": "ATL-41", "title": "Review the map cache"},
    "issue get i2": {"identifier": "BIRD-7", "title": "Document the sighting API"},
    "issue get i3": {"identifier": "PAP-12", "title": "Find the slow startup"},
    "issue get i4": {"identifier": "ATL-44", "title": "Review the login"},
    "issue get i5": {"identifier": "ATL-46", "title": "Plan the summer"},
    "issue get i6": {"identifier": "TIDE-5", "title": "Plan the next harbors"},
    "issue get i7": {"identifier": "TIDE-3", "title": "Test the tide curve"},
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

# Orca: bots and a worktree with chats, from a stand-in for the app, which has to run, and its command-line tool.
orca = home / "Applications/Orca.app/Contents"


def chat(name, title, state, minutes, tool=None, said=None, bot=True):
    return {"path": f"/Users/me/{name}", ("bot" if bot else "displayName"): name, "workspaceKind": None if bot else "git", "agents": [{
        "paneKey": title, "orcaSessionId": title.replace(" ", "-"), "state": state, "conversationName": title, "toolName": tool,
        "lastAssistantMessage": said, "stateStartedAt": (now - dt.timedelta(minutes=minutes)).timestamp() * 1000}]}


answers = {"worktree": {"worktrees": [
    chat("helper", "Weekly summary", "working", 6, "Web search"), chat("helper", "Order parts", "done", 14, said="The parts arrive on Thursday."),
    chat("inbox", "Sort receipts", "working", 1, "Read"), chat("atlas-tiles", "Try the new tiles", "done", 130, bot=False)]}, "environment": {"environments": []}}
write(orca / "Resources/bin/orca", f"""#!/usr/bin/python3
import json, sys
print(json.dumps({{"result": json.loads({json.dumps(json.dumps(answers))}).get(sys.argv[1])}}))
""", 0o755)
write(orca / "Info.plist", plistlib.dumps({"CFBundleExecutable": "Orca", "CFBundleIdentifier": "io.github.emr.sidelong.demo", "CFBundlePackageType": "APPL",
                                           "LSUIElement": True}).decode())
(orca / "MacOS").mkdir(exist_ok=True)
subprocess.run(["clang", "-x", "objective-c", "-", "-framework", "AppKit", "-o", orca / "MacOS/Orca"],
               input=b"#import <AppKit/AppKit.h>\nint main(void) { [NSApplication sharedApplication]; [NSApp run]; }", check=True)
subprocess.run(["open", orca.parent], check=True)

# Claude Projects, as its service answers. run.sh makes an app that reads these files instead of asking it, but still wants a login.
def thread(title, status, minutes, steps=None, isRead=True):
    """`minutes` ago was its last reply."""
    session = {"id": f"cse_{title}", "title": title} | ({"steps_completed": str(steps[0]), "steps_total": str(steps[1])} if steps else {})
    return {"id": f"thread_{title}", "thread_status": status, "has_unread": not isRead, "thread_waits_on_live_prompt": False,
            "last_reply_at": iso(now - dt.timedelta(minutes=minutes)), "bound_sessions": [session], "thread_url": "https://claude.ai/code/project/chan_demo"}


channels = {
    "atlas": ("Atlas", "🗺️", [
        thread("Fix the login loop", "needs_input", 4, isRead=False), thread("Choose the colors of the map", "needs_input", 9, isRead=False),
        thread("Add offline maps", "working", 12, (5, 8)), thread("Speed up search", "working", 3, (2, 6)),
        thread("Plan the 2.0 release", "review_ready", 26, (8, 8), isRead=False), thread("Draft the changelog", "idle", 300)]),
    "tides": ("Tide Tables", "🌊", [thread("Move to the new API", "working", 41), thread("Check the harbor times", "idle", 1300)]),
    "birds": ("Birdwatch", None, [thread("Count birds in photos", "review_ready", 18, isRead=False), thread("Name the photos", "idle", 500)]),
    "lantern": ("Paper Lantern", "🏮", [thread("Shadow study", "idle", 420), thread("Fold in 3D", "idle", 540)]),
}
write(home / "claude-projects/v1/code/channels", json.dumps({"data": [
    {"id": id, "name": name, "icon": icon, "membership": {"role": "owner"}, "last_activity_at": iso(now)} for id, (name, icon, _) in channels.items()]}))
for id, (_, _, threads) in channels.items():
    write(home / f"claude-projects/v1/code/channels-{id}", json.dumps({"sections": [{"status": "all", "data": threads}]}))
write(home / ".claude.json", json.dumps({"oauthAccount": {"organizationUuid": "demo"}}))
login = {"claudeAiOauth": {"accessToken": "made-up", "subscriptionType": "max", "expiresAt": (now.timestamp() + 86400) * 1000}}
subprocess.run(["security", "add-generic-password", "-U", "-A", "-s", "Claude Code-credentials", "-a", "me", "-w", json.dumps(login)], check=True)

remember("d1|Bug hunter", [(310, 262, "Fix the crash at launch"), (100, 84, "Find the slow startup")], None, "Bug hunter")
remember("d2|Reviewer", [(400, 372, "Review the new login"), (110, 96, "Review the map cache"), (60, 41, "Review the map cache")], None, "Reviewer", "d2")
remember("d1|Tester", [(21, 9, "Test the tide curve")], None, "Tester")
remember("helper", [(240, 225, "Weekly summary")], None, "helper")
remember("d2|Docs writer", [(270, 160, "Write the setup guide")], None, "Docs writer", "d2")
remember("d3|Planner", [(440, 395, "Plan the next release")], None, "Planner", "d3")
remember("lantern", [(350, 290, "Fold the lantern in 3D", "It folds, but the shadow still jumps.")], None, "paper-lantern")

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

# TEMPORARY: ChatGPT and Copilot, to look at their cards.
import sqlite3
minutes = lambda m: iso(now - dt.timedelta(minutes=m))
state = sqlite3.connect(home / ".codex/state_5.sqlite")
state.executescript("CREATE TABLE threads (id TEXT, title TEXT, name TEXT, project_id TEXT); CREATE TABLE projects (id TEXT, name TEXT);"
                    "INSERT INTO projects VALUES ('p1', 'Night Sky'), ('p2', 'Tea Shop'), ('p3', 'Bike Trip');")
for i, (project, folder, title, begin, last, kind) in enumerate([
        ("p1", "night-sky", "Draw the moon phases", 14, 1, "works"), ("p1", "night-sky", "Name every star", 25, 3, "asks"),
        ("p1", "night-sky", "Read the star list", 60, 12, "done"), ("p2", "tea-shop", "Count the stock", 40, 6, "fails"),
        ("p3", "bike-trip", "Plan the second day", 400, 380, "done"), (None, "poster", "Make a poster", 9, 2, "works")]):
    id = f"00000000-0000-4000-9000-{i:012d}"
    state.execute("INSERT INTO threads VALUES (?, ?, NULL, ?)", (id, title, project))
    end = {"works": ("response_item", {"type": "function_call", "name": "shell", "call_id": "c", "arguments": json.dumps({"command": ["bash", "-lc", "make"]})}),
           "asks": ("response_item", {"type": "function_call", "name": "request_user_input", "call_id": "c", "arguments": json.dumps({"questions": [{"question": "Which language are the names in?"}]})}),
           "fails": ("event_msg", {"type": "task_complete", "error": {"message": "You've hit your usage limit."}}), "done": ("event_msg", {"type": "task_complete"})}[kind]
    log = home / f".codex/sessions/2026/01/02/rollout-app{i}.jsonl"
    write(log, "\n".join(json.dumps({"timestamp": minutes(m), "type": k, "payload": what}) for m, k, what in [
        (begin, "session_meta", {"id": id, "cwd": f"/Users/me/{folder}", "originator": "Codex Desktop"}), (begin, "event_msg", {"type": "task_started"}),
        (begin, "event_msg", {"type": "user_message", "message": title}), (last, "event_msg", {"type": "agent_message", "message": "The list has 9,110 stars."}), (last, *end)]))
state.commit(); state.close()
gh = pathlib.Path("/opt/homebrew/bin/gh")
gh.unlink(missing_ok=True)
tasks = [{"id": str(i), "name": title, "state": kind, "session_count": 1, "created_at": minutes(begin), "updated_at": minutes(last),
          "html_url": f"https://github.com/me/{repo}/tasks/{i}"} for i, (repo, title, kind, begin, last) in enumerate([
              ("atlas-web", "Translate the menu", "in_progress", 21, 2), ("tide-tables", "Update the libraries", "waiting_for_user", 70, 8), ("birdwatch", "Fix the build", "failed", 33, 9)])]
write(gh, f"#!/usr/bin/python3\nprint({json.dumps(json.dumps({'tasks': tasks}))})\n", 0o755)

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
settings = {"app.uiScale": 1.2, "usage.limits": json.dumps(plans).encode(),
            "displays.askedForComputers": True, "runtimes.claudeProjects": True, "runtimes.history": json.dumps({"turns": history, "waits": waited, "agents": agents_of}).encode()}
subprocess.run(["defaults", "import", "io.github.emr.sidelong", "-"], input=plistlib.dumps(settings), check=True)
