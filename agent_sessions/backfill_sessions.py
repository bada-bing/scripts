#!/usr/bin/env python3
"""
backfill_sessions - give the sessions of a span their name, key and note.

The hook records a session from its first prompt on; everything before the
store has a transcript and no record, and most records the hook wrote have
no note. This works through a span at a time, in three steps:

  1. digest   what each session was asked and did, one JSON line per
              session, for an agent to read instead of the transcript
  2. propose  the agent writes one proposal per session to a file:
              {"id", "key", "slug", "note"}
  3. write    every proposal is checked, then written through
              `agent_session.sh write`, the store's one writer

What is written:

- A session with no record gets one: the id, the directory from its cwd,
  how it was started, and the name <prefix>:<slug>. The prefix is the key
  when the session served a task, else the tmux session it would have run
  in: `default` for the toolbox, the KB and anything else, the repository's
  directory for one under ~/Developer/src. A name the session was already
  given by hand is kept.
- The key is set where the session served a task with a page.
- A note, one line in the imperative, only where there is no key and the
  session is not a one-shot: a name with a key already says what it was.
- A record keeps the name, the key and the note it has. With --recorded,
  the records of the span with no name get one, and those with neither key
  nor note get the key or else the note.

A Timewarrior interval holding all of a session's prompts is printed as a
hint for the key, never taken as one.

A transcript with no prompt typed by hand, a /clear or an exit before
anything was asked, is left out, as the hook leaves it out.

Usage:
  backfill_sessions.py <from> <to> [--recorded]                  what is in the span
  backfill_sessions.py <from> <to> [--recorded] --digest         step 1
  backfill_sessions.py <from> <to> [--recorded] --write <file>   step 3

<from> and <to> are YYYY-MM-DD, <to> exclusive. Without --recorded the span's
sessions with no record are taken; with it, the records in the span with no
name, or with neither key nor note. --write takes a proposal for every one of
them and writes nothing unless all of them check.
"""

import argparse
import collections
import datetime
import glob
import json
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
AGENT_SESSION = os.path.join(SCRIPT_DIR, "agent_session.sh")
FIND_TASK_PAGE = os.path.join(SCRIPT_DIR, "..", "work_session", "find_task_page.sh")
SRC = os.path.join(HOME, "Developer", "src") + os.sep

# A user entry that is not a prompt typed by hand: a slash command, what it
# printed, and the notices Claude Code injects as user turns.
NOT_A_PROMPT = (
    "<command-name>", "<command-message>", "<local-command-caveat>",
    "<local-command-stdout>", "<local-command-stderr>", "<task-notification>",
)
SLUG = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)?$")


def parse_time(value):
    """An ISO timestamp, UTC, as an aware datetime."""
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))


def prompt_text(message):
    """The text of a user message, or empty for one that carries none."""
    content = message.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(x.get("text", "") for x in content
                        if isinstance(x, dict) and x.get("type") == "text")
    return ""


def is_prompt(text):
    text = text.strip()
    return bool(text) and not text.startswith(NOT_A_PROMPT)


def tool_call(block):
    """A tool call as one short line: its name and what it acted on."""
    target = block.get("input") or {}
    what = (target.get("command") or target.get("file_path") or target.get("path")
            or target.get("pattern") or target.get("skill") or target.get("description") or "")
    return (block.get("name", "") + " " + " ".join(str(what).split()))[:120]


def read_claude(path):
    """The facts of a Claude Code transcript, its prompts and its tool calls."""
    facts = {"agent": "claude", "id": os.path.basename(path)[:-len(".jsonl")],
             "directory": "", "entrypoint": "", "title": ""}
    first = None
    prompts, tools = [], []
    with open(path, errors="replace") as f:
        for line in f:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("timestamp") and first is None:
                first = parse_time(e["timestamp"])
            facts["directory"] = facts["directory"] or e.get("cwd") or ""
            facts["entrypoint"] = facts["entrypoint"] or e.get("entrypoint") or ""
            if e.get("type") == "custom-title":
                facts["title"] = e.get("customTitle") or ""
            message = e.get("message") or {}
            if (e.get("type") == "user" and not e.get("isMeta")
                    and message.get("role") == "user" and e.get("timestamp")):
                text = prompt_text(message)
                if is_prompt(text):
                    prompts.append((parse_time(e["timestamp"]), text))
            elif e.get("type") == "assistant" and isinstance(message.get("content"), list):
                tools += [tool_call(b) for b in message["content"]
                          if isinstance(b, dict) and b.get("type") == "tool_use"]
    return facts, first, prompts, tools


def read_pi(path):
    """The facts of a pi session: its first line names the id and the cwd.
    pi records no entry point, so it is written cli, as check-session does."""
    facts = {"agent": "pi", "id": "", "directory": "", "entrypoint": "cli", "title": ""}
    first = None
    prompts, tools = [], []
    with open(path, errors="replace") as f:
        for line in f:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            message = e.get("message") or {}
            if e.get("type") == "session":
                facts["id"] = e.get("id", "")
                facts["directory"] = e.get("cwd", "")
                first = parse_time(e["timestamp"])
            elif e.get("type") == "session_info" and e.get("name"):
                facts["title"] = e["name"]
            elif e.get("type") == "message" and message.get("role") == "user":
                text = prompt_text(message)
                if is_prompt(text) and e.get("timestamp"):
                    prompts.append((parse_time(e["timestamp"]), text))
            elif e.get("type") == "message" and isinstance(message.get("content"), list):
                tools += [b.get("name", "") + " " + json.dumps(b.get("arguments", ""))[:100]
                          for b in message["content"] if isinstance(b, dict) and b.get("type") == "toolCall"]
    return facts, first, prompts, tools


def store_records():
    """Every record in the store, by (agent, id)."""
    out = subprocess.run(["sqlite3", "-json", store_path(),
                          "SELECT agent, id, directory, entrypoint, topic, title, note FROM sessions;"],
                         capture_output=True, text=True, check=True).stdout
    return {(r["agent"], r["id"]): r for r in json.loads(out or "[]")}


def store_path():
    return os.environ.get("AGENT_SESSION_STORE") or os.path.join(
        os.environ.get("DATA_DIR", os.path.join(HOME, "Developer/toolbox/private/data")),
        "agent_session", "sessions.db")


def tagged_intervals():
    """Every Timewarrior interval carrying a task's identity, %KEY, as
    (start, end, key). An open interval ends now."""
    out = subprocess.run(["timew", "export", ":all"], capture_output=True, text=True, check=True).stdout
    now = datetime.datetime.now(datetime.timezone.utc)
    intervals = []
    for i in json.loads(out):
        keys = [t[1:] for t in i.get("tags", []) if t.startswith("%")]
        if not keys:
            continue
        start = datetime.datetime.strptime(i["start"], "%Y%m%dT%H%M%SZ").replace(tzinfo=datetime.timezone.utc)
        end = (datetime.datetime.strptime(i["end"], "%Y%m%dT%H%M%SZ").replace(tzinfo=datetime.timezone.utc)
               if "end" in i else now)
        intervals.append((start, end, keys[0]))
    return intervals


_pages = {}


def has_page(key):
    if key not in _pages:
        _pages[key] = subprocess.run([FIND_TASK_PAGE, key], capture_output=True).returncode == 0
    return _pages[key]


def timewarrior_key(prompts, intervals):
    """The key of the one tagged interval holding every prompt, when its key
    has a page: a hint, since inside an interval side questions are asked."""
    first, last = prompts[0][0], prompts[-1][0]
    holding = [i for i in intervals if i[0] <= first and last <= i[1]]
    if len(holding) == 1 and has_page(holding[0][2]):
        return holding[0][2]
    return ""


def prefix_without_key(directory):
    """The tmux session a session with no task would have run in: the
    repository's, named as the sessionizer names it, under ~/Developer/src,
    and default anywhere else."""
    if directory.startswith(SRC):
        return directory[len(SRC):].split(os.sep)[0].replace(".", "-")
    return "default"


def given_name(s):
    """The name a session keeps: one with a colon, an address, or with spaces,
    given by hand. A single bare word is the hook's fallback for a window
    never named, default or a key alone, and is replaced."""
    name = s["record"].get("title") or s["facts"]["title"]
    return name if (":" in name or " " in name) else ""


def local(dt, fmt="%Y-%m-%d %H:%M"):
    return dt.astimezone().strftime(fmt)


def short(path):
    return path.replace(HOME, "~", 1)


def digest(s):
    """What an agent needs to name a session: the facts, the prompts, the
    tools it used and what they acted on. Long sessions keep their first
    and last prompts."""
    prompts = [" ".join(t.split())[:300] for _, t in s["prompts"]]
    if len(prompts) > 14:
        prompts = prompts[:10] + [f"... {len(prompts) - 14} more ..."] + prompts[-4:]
    counts = collections.Counter(t.split(" ", 1)[0] for t in s["tools"])
    seen, targets = set(), []
    for t in s["tools"]:
        if " " in t and t not in seen:
            seen.add(t)
            targets.append(t)
    f = s["facts"]
    return {
        "id": f["id"], "agent": f["agent"], "entrypoint": f["entrypoint"],
        "directory": short(f["directory"]),
        "ran": f"{local(s['prompts'][0][0])} to {local(s['prompts'][-1][0])}",
        "prefix_without_key": prefix_without_key(f["directory"]),
        "name_already": given_name(s),
        "key_already": s["record"].get("topic", ""),
        "timewarrior_key": s["hint"],
        "prompts": prompts,
        "tools": dict(counts.most_common()),
        "tool_targets": targets[:20],
    }


def check(proposals, sessions, recorded):
    """Every session has exactly one proposal, and every proposal is one
    that may be written. Returns the errors, empty when all check."""
    errors = []
    by_id = {}
    for p in proposals:
        if p.get("id") in by_id:
            errors.append(f"{p.get('id')}: proposed twice")
        by_id[p.get("id")] = p
    ids = {s["facts"]["id"] for s in sessions}
    errors += [f"{i}: not a session of the span" for i in by_id if i not in ids]
    errors += [f"{i}: no proposal" for i in ids if i not in by_id]
    for s in sessions:
        p = by_id.get(s["facts"]["id"])
        if not p:
            continue
        i, key, slug, note = p["id"], p.get("key", ""), p.get("slug", ""), p.get("note", "")
        had_key = s["record"].get("topic", "")
        if key and had_key and key != had_key:
            errors.append(f"{i}: already has the key {had_key}")
        key = key or had_key
        unknown = set(p) - {"id", "key", "slug", "note"}
        if unknown:
            errors.append(f"{i}: unknown field {', '.join(sorted(unknown))}")
        if key and not has_page(key):
            errors.append(f"{i}: {key} has no task page")
        if not (given_name(s) or SLUG.match(slug)):
            errors.append(f"{i}: slug {slug!r} is not one or two lowercase words joined by a hyphen")
        if note and key:
            errors.append(f"{i}: a note is only for a session with no key")
        if note and s["facts"]["entrypoint"] == "sdk-cli":
            errors.append(f"{i}: a one-shot takes no note")
        if note and (note.endswith(".") or "\n" in note):
            errors.append(f"{i}: a note is one line with no period")
        if recorded and not (key or note or s["record"].get("note") or s["facts"]["entrypoint"] == "sdk-cli"):
            errors.append(f"{i}: a record with no key needs a note")
    return errors


def main():
    parser = argparse.ArgumentParser(description="Give the sessions of a span their name, key and note.")
    parser.add_argument("start", help="YYYY-MM-DD, inclusive")
    parser.add_argument("end", help="YYYY-MM-DD, exclusive")
    parser.add_argument("--recorded", action="store_true",
                        help="the hook's records with neither key nor note, instead of sessions with no record")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--digest", action="store_true", help="print what each session was asked and did")
    mode.add_argument("--write", metavar="FILE", help="check the proposals in FILE and write them")
    args = parser.parse_args()

    tz = datetime.datetime.now().astimezone().tzinfo
    span_start = datetime.datetime.strptime(args.start, "%Y-%m-%d").replace(tzinfo=tz)
    span_end = datetime.datetime.strptime(args.end, "%Y-%m-%d").replace(tzinfo=tz)

    records = store_records()
    intervals = tagged_intervals()
    sessions = []
    left_out = collections.Counter()
    files = [(read_claude, p) for p in glob.glob(os.path.join(HOME, ".claude/projects/*/*.jsonl"))]
    files += [(read_pi, p) for p in glob.glob(os.path.join(HOME, ".pi/agent/sessions/*/*.jsonl"))]
    for reader, path in files:
        facts, first, prompts, tools = reader(path)
        if first is None or not (span_start <= first < span_end):
            continue
        record = records.get((facts["agent"], facts["id"]))
        if args.recorded:
            if not record:
                left_out["no record"] += 1
                continue
            has_name = ":" in record["title"] or " " in record["title"]
            wants_note = not (record["topic"] or record["note"] or record["entrypoint"] == "sdk-cli")
            if has_name and not wants_note:
                left_out["a name and a key, a note or a one-shot"] += 1
                continue
        elif record:
            left_out["a record"] += 1
            continue
        if not prompts:
            left_out["no prompt"] += 1
            continue
        prompts.sort()
        sessions.append({"facts": facts, "first": first, "prompts": prompts, "tools": tools,
                         "record": record or {}, "hint": timewarrior_key(prompts, intervals)})
    sessions.sort(key=lambda s: s["first"])

    if args.digest:
        for s in sessions:
            print(json.dumps(digest(s), ensure_ascii=False))
        return

    if not args.write:
        what = "records with no name, or with neither key nor note" if args.recorded else "sessions with no record"
        print(f"{len(sessions)} {what}, from {args.start} to {args.end} (exclusive):")
        for s in sessions:
            f = s["facts"]
            name = s["record"].get("title") or f["title"]
            print(f"  {local(s['first'])}  {f['agent']:6} {f['id'][:8]}  {f['entrypoint']:14} {short(f['directory'])}"
                  f"{'  [' + name + ']' if name else ''}{'  key from Timewarrior: ' + s['hint'] if s['hint'] else ''}")
        print("Left out: " + (", ".join(f"{n} with {why}" for why, n in left_out.items()) or "none") + ".")
        return

    with open(args.write) as f:
        proposals = json.load(f)
    errors = check(proposals, sessions, args.recorded)
    if errors:
        print("Nothing written:", file=sys.stderr)
        for e in errors:
            print(f"  {e}", file=sys.stderr)
        sys.exit(1)

    by_id = {p["id"]: p for p in proposals}
    written = 0
    for s in sessions:
        f, p = s["facts"], by_id[s["facts"]["id"]]
        key = s["record"].get("topic") or p.get("key", "")
        note = s["record"].get("note") or p.get("note", "")
        title = given_name(s) or f"{key or prefix_without_key(f['directory'])}:{p['slug']}"
        record = dict(s["record"] or f, topic=key, title=title, note=note)
        result = subprocess.run([AGENT_SESSION, "write"], input=json.dumps(record), text=True,
                                capture_output=True)
        if result.returncode != 0:
            print(f"Error: {f['agent']} {f['id']}: {result.stderr.strip()}", file=sys.stderr)
            continue
        written += 1
        print(f"  {f['id'][:8]}  {record['title']:40} {key or '-':12} {note}")
    print(f"Wrote {written} of {len(sessions)} records.")
    if written != len(sessions):
        sys.exit(1)


if __name__ == "__main__":
    main()
