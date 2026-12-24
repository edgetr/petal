#!/usr/bin/env python3
"""How well a model uses apps through Petal: fixed tasks in a made-up app, each judged by what the app says happened.

    macos/bench/apps.py <Petal.app> [--model haiku] [--only name,…] [--json file] [--runs 1]
    macos/bench/apps.py --compare before.json after.json

The model is the person's own Claude Code (Haiku at low effort unless told otherwise), with nothing but petal_ui and
petal_act: no pictures, no shell, no other tools. So it says what a model that can't see a screen can do. Each task gets
a fresh app and a fresh `Petal --bench-apps` on throwaway folders; the app's window is off every screen and nothing comes
to the front. Never the running Petal: the copy is given a bundle id of its own first. It counts toward the person's
Claude usage. Needs a terminal that's allowed to control the Mac (Accessibility). Standard library only.
"""
import argparse, json, os, plistlib, shutil, signal, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SYSTEM = ("You use one app on a Mac for the user, BenchDesk, through two tools: petal_ui and petal_act. Whatever they ask is about "
          "BenchDesk's open window (its settings, mail, form, list or chat), so look there first: petal_ui with display: true. "
          "Do exactly what's asked, nothing more, then answer in one short line. You can't see the screen.")


def items(state):
    return {i["t"]: i["d"] for i in state.get("items", [])}


# name, scene, what the user asks, and how it's judged: the app's own state, and the answer where one was asked for.
TASKS = [
    ("switch", "settings", "Turn on “Download new updates” in the Updates pane.",
     lambda s, a: s.get("Download new updates") is True and "Check for updates" not in s and "Install security fixes" not in s),
    ("popup", "settings", "Set the alert sound to Glass.", lambda s, a: s.get("alert") == "Glass" and "output" not in s),
    ("switch-off", "settings", "Turn off True Tone.", lambda s, a: s.get("True Tone") is False and "Night Shift" not in s and "Automatic brightness" not in s),
    ("read-pane", "settings", "How much space do Photos take?", lambda s, a: "118" in a),
    ("rename", "settings", "Change the computer name to Studio Mac and apply it.", lambda s, a: s.get("name") == "Studio Mac"),
    ("read-mail", "mail", "What's the total on Mira's invoice 2207?", lambda s, a: "1,480" in a or "1480" in a),
    ("archive", "mail", "Archive the message from Jonas Weber.", lambda s, a: s.get("Archive") == ["Old slides"] and "Delete" not in s),
    ("flag", "mail", "Flag the message about the flight change.", lambda s, a: s.get("Flag") == ["Flight change"]),
    ("reply", "mail", "Reply to Ada with “See you at 10” and send it.",
     lambda s, a: s.get("sent", ["", ""])[0] == "Ada Kaya" and s["sent"][1].strip().strip("“”\"").rstrip(".") == "See you at 10"),
    ("unread", "mail", "How many unread messages are there?", lambda s, a: "3" in a or "three" in a.lower()),
    ("move", "mail", "Move the newsletter to Read later.", lambda s, a: s.get("moved") == ["Newsletter", "Read later"]),
    ("order", "form", "Place an order for 2 notebooks for Elif Demir, elif@example.com, from the Design team. I accept the terms. Tell me the order number.",
     lambda s, a: s.get("order") == {"name": "Elif Demir", "email": "elif@example.com", "team": "Design", "count": 2} and "318" in a),
    ("limit", "form", "Order as many notebooks as they allow in one order, for Can Ak, can@example.com, Sales team. I accept the terms.",
     lambda s, a: s.get("order", {}).get("count") == 12 and s["order"]["team"] == "Sales"),
    ("price", "form", "Choose Express shipping and tell me what delivery costs.", lambda s, a: s.get("shipping") == "Express" and "12.50" in a),
    ("guests", "form", "Set the number of guests to 4.", lambda s, a: s.get("guests") == 4),
    ("check", "web", "Mark “Call plumber” as done.", lambda s, a: [t for t, d in items(s).items() if d] == ["Call plumber"]),
    ("add", "web", "Add “Buy stamps” to the list.", lambda s, a: "Buy stamps" in items(s) and len(items(s)) == 5),
    ("delete", "web", "Delete “Old receipt” from the list.", lambda s, a: list(items(s)) == ["Water the plants", "Call plumber", "Pack for Oslo"]),
    ("moving-press", "live", "Join the call.", lambda s, a: s.get("joined") is True and "muted" not in s),
    ("moving-type", "live", "Send “On my way” to the chat.", lambda s, a: s.get("message", "").strip().rstrip(".") == "On my way"),
]


def bundle(root, app):
    """The made-up app, and a copy of Petal under a bundle id of its own, so nothing takes it for the person's Petal."""
    desk = root / "BenchDesk.app/Contents"
    (desk / "MacOS").mkdir(parents=True)
    (desk / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "tech.edgetr.petal.benchdesk", "CFBundleName": "BenchDesk",
                                                     "CFBundleExecutable": "BenchDesk", "CFBundlePackageType": "APPL", "LSUIElement": True}))
    subprocess.run(["swiftc", "-swift-version", "5", "-O", "-o", desk / "MacOS/BenchDesk", HERE / "apps/BenchDesk.swift"], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", desk.parent], check=True, capture_output=True)
    petal = root / "Petal.app"
    shutil.copytree(app, petal, symlinks=True)
    info = petal / "Contents/Info.plist"
    said = plistlib.loads(info.read_bytes())
    said["CFBundleIdentifier"] = "tech.edgetr.petal.bench"
    info.write_bytes(plistlib.dumps(said))
    subprocess.run(["codesign", "--force", "--sign", "-", petal], check=True, capture_output=True)
    return desk / "MacOS/BenchDesk", petal / "Contents/MacOS/Petal"


def wait(what, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        if what():
            return True
        time.sleep(0.1)
    return False


def run(task, desk, petal, root, model, keep):
    name, scene, ask, judge = task
    folder = root / name
    folder.mkdir()
    state = folder / "state.json"
    started = []
    try:
        started.append(subprocess.Popen([desk, scene, state], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        if not wait(state.exists):
            return {"task": name, "ok": False, "why": "the bench's app didn't start"}
        time.sleep(1.5 if scene == "web" else 0.7)
        log = open(folder / "petal.log", "w+")
        started.append(subprocess.Popen([petal, "--bench-apps", folder, str(started[0].pid)], stdout=log, stderr=subprocess.STDOUT))
        socket = folder / "config/petal.sock"
        if not wait(socket.exists):
            return {"task": name, "ok": False, "why": "the bench's Petal didn't start: " + (folder / "petal.log").read_text()[-300:]}
        config = {"mcpServers": {"petal": {"command": str(petal), "args": ["--mcp"], "env": {"PETAL_SOCKET": str(socket), "PETAL_CONFIG_DIR": str(folder / "config")}}}}
        (folder / "mcp.json").write_text(json.dumps(config))
        begun = time.time()
        said = subprocess.run(["claude", "-p", ask, "--model", model, "--effort", "low", "--tools", "", "--strict-mcp-config", "--mcp-config", folder / "mcp.json",
                               "--allowedTools", "mcp__petal__petal_ui", "mcp__petal__petal_act", "--setting-sources", "", "--system-prompt", SYSTEM,
                               "--output-format", "stream-json", "--verbose", "--no-session-persistence", "--max-budget-usd", "0.5"],
                              capture_output=True, text=True, timeout=240, cwd=folder, stdin=subprocess.DEVNULL)
        seconds = time.time() - begun
        time.sleep(0.4)
        events = [json.loads(line) for line in said.stdout.splitlines() if line.startswith("{")]
        if keep:
            Path(keep).mkdir(parents=True, exist_ok=True)
            (Path(keep) / f"{name}.jsonl").write_text(said.stdout)
        result = next((e for e in events if e.get("type") == "result"), {})
        blocks = [b for e in events if e.get("type") in ("assistant", "user") for b in (e["message"].get("content") or []) if isinstance(b, dict)]
        calls = [b for b in blocks if b.get("type") == "tool_use"]
        answers = [b for b in blocks if b.get("type") == "tool_result"]
        usage = result.get("usage", {})
        answer = result.get("result", "") or ""
        now = json.loads(state.read_text())
        return {"task": name, "ok": bool(result) and not result.get("is_error") and bool(judge(now, answer)), "seconds": round(seconds, 1),
                "calls": len(calls), "failed": sum(1 for b in answers if b.get("is_error")),
                "read": sum(len(json.dumps(b.get("content", ""), ensure_ascii=False)) for b in answers),
                "tokens": sum(usage.get(k, 0) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens")),
                "answer": answer[:200], "state": now}
    except subprocess.TimeoutExpired:
        return {"task": name, "ok": False, "why": "no answer in 240 s", "seconds": 240}
    finally:
        # By pid, only what this started.
        for process in reversed(started):
            process.send_signal(signal.SIGTERM)
            try:
                process.wait(5)
            except subprocess.TimeoutExpired:
                process.kill()


def total(rows):
    def add(key):
        return sum(r.get(key, 0) for r in rows)
    return {"right": sum(r["ok"] for r in rows), "of": len(rows), "calls": add("calls"), "failed calls": add("failed"),
            "seconds": round(add("seconds")), "characters read": add("read"), "tokens": add("tokens")}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", nargs="?")
    parser.add_argument("--model", default="haiku")
    parser.add_argument("--only", default="")
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--json")
    parser.add_argument("--keep", help="a folder for what the model and the tools said, task by task")
    parser.add_argument("--compare", nargs=2)
    asked = parser.parse_args()
    if asked.compare:
        before, after = (json.loads(Path(p).read_text())["total"] for p in asked.compare)
        for key in before:
            print(f"{key:16} {before[key]:>10} → {after[key]:>10}")
        return
    if not asked.app:
        parser.error("say which Petal.app")
    only = [n for n in asked.only.split(",") if n]
    rows = []
    # A short path: a socket's can't be longer than 104 characters.
    with tempfile.TemporaryDirectory(prefix="pb-", dir="/tmp") as made:
        root = Path(made).resolve()
        desk, petal = bundle(root, Path(asked.app).resolve())
        for turn in range(asked.runs):
            (root / str(turn)).mkdir()
            for task in TASKS:
                if only and task[0] not in only:
                    continue
                row = run(task, desk, petal, root / str(turn), asked.model, asked.keep and f"{asked.keep}/{turn}")
                rows.append(row)
                print(f"{'ok  ' if row['ok'] else 'MISS'} {row['task']:13} {row.get('calls', 0):3} calls {row.get('failed', 0):3} failed "
                      f"{row.get('seconds', 0):6.1f} s {row.get('read', 0):8} read  {row.get('why') or row.get('answer', '')[:90]!r}", flush=True)
    summary = total(rows)
    print(summary)
    if asked.json:
        Path(asked.json).write_text(json.dumps({"model": asked.model, "total": summary, "tasks": rows}, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    sys.exit(main())
