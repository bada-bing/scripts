#!/usr/bin/env python3
"""Render a day's journal `## Measurements` block from life_sextant (`sxt`).

The sxt-era successor to db_to_logseq.py. Instead of the legacy health.db, it asks
`sxt report --json --keys` for the day's recorded values and writes them as
`key:: value` property lines under the journal's `## Measurements` block, which sits
under `# Observations` beside `## Work`. The journal is a faithful mirror of the store:
canonical sxt key names, present values only. Only `## Measurements` is replaced, and
`## Work` is left as it is.

Unlike the old script, this one guarantees the journal exists: a missing-or-empty
`journals/YYYY_MM_DD.md` is first materialized from the Logseq `_DAILY_TEMPLATE_`
(read live from pages/_templates_.md, so editing the template changes new journals),
so a headless run needs no Logseq-app visit. A journal that exists and has no
`## Measurements` under `# Observations` is an error, never repaired by appending one.

`sxt` is invoked with DATA_DIR/ENV_DIR so it resolves the same store the scheduled
sync uses. No API tokens needed — `report` only reads the local store.

Usage: sxt_journal_to_logseq.py [YYYY-MM-DD] [--dry-run]   (date defaults to today)
"""

import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime
from pathlib import Path

LOGSEQ = Path.home() / "Documents/Logseq/KB"
JOURNALS = LOGSEQ / "journals"
TEMPLATES = LOGSEQ / "pages/_templates_.md"
DAILY_TEMPLATE = "_DAILY_TEMPLATE_"

# A bullet whose sole content is a `<…>` cue (e.g. `<Placeholder>`). Emptied on headless
# materialization — the empty bullet stays (still filled by hand), the dead token goes.
PLACEHOLDER_RE = re.compile(r"^(\s*-)\s*<[^>]*>\s*$")

TOOLBOX = Path.home() / "Developer/toolbox"
SXT = shutil.which("sxt") or str(Path.home() / ".local/bin/sxt")


# --- sxt: the day's recorded values -------------------------------------------------------

def sxt_env() -> dict:
    env = dict(os.environ)
    env.setdefault("DATA_DIR", str(TOOLBOX / "private/data"))
    env.setdefault("ENV_DIR", str(TOOLBOX / "private/env"))
    return env


def report_keys(date: str) -> list:
    """`sxt report --json --keys --date <date>` → [{key, values, unit}, ...]."""
    out = subprocess.run(
        [SXT, "report", "--json", "--keys", "--date", date],
        capture_output=True, text=True, env=sxt_env(),
    )
    if out.returncode != 0:
        raise SystemExit(f"sxt report failed for {date}: {out.stderr.strip()}")
    return json.loads(out.stdout)


def render_value(values: list) -> str:
    """Join a key's recorded values into a single property value.

    Snapshots have one value (`266`, `no`); event keys have several
    (`training_session` → `["L","S"]`). Single-char codes concatenate (`LS`),
    otherwise comma-join for readability.
    """
    if len(values) == 1:
        return values[0]
    if all(len(v) == 1 for v in values):
        return "".join(values)
    return ", ".join(values)


def measurement_props(date: str) -> dict:
    """{key: rendered value} for every key with data on `date` (empty keys dropped)."""
    return {k["key"]: render_value(k["values"]) for k in report_keys(date) if k["values"]}


# --- journal skeleton from the Logseq daily template --------------------------------------

def daily_template_body() -> list:
    """The `_DAILY_TEMPLATE_` children, dedented one level — the journal skeleton.

    Skips the template's own property lines (`template-including-parent::`, `collapsed::`)
    and takes the tab-indented child bullets, dropping one tab so they sit at top level:
    `- # Plan\n`, `- # Observations\n`, `\t- ## Work\n`, `\t- ## Measurements\n`.
    """
    lines = TEMPLATES.read_text().splitlines(keepends=True)
    anchor = next(
        (i for i, ln in enumerate(lines) if ln.strip() == f"template:: {DAILY_TEMPLATE}"),
        None,
    )
    if anchor is None:
        raise SystemExit(f"{DAILY_TEMPLATE} not found in {TEMPLATES}")
    i = anchor + 1
    while i < len(lines) and not lines[i].startswith("\t"):  # skip trailing property lines
        i += 1
    body = []
    while i < len(lines) and lines[i].startswith("\t"):
        line = lines[i][1:]  # dedent one tab
        cue = PLACEHOLDER_RE.match(line.rstrip("\n"))
        body.append(cue.group(1) + "\n" if cue else line)  # keep the empty bullet, drop the token
        i += 1
    if not body:
        raise SystemExit(f"{DAILY_TEMPLATE} has no indented body in {TEMPLATES}")
    return body


# --- the ## Measurements block ------------------------------------------------------------

PARENT = "# Observations"
HEADING = "## Measurements"


def _heading(line: str) -> str:
    """A bullet's heading text, tolerating the leading `- ` Logseq may drop at top level."""
    stripped = line.strip()
    return stripped[2:] if stripped.startswith("- ") else stripped


def _depth(line: str):
    """How many tabs deep a bullet sits, or None for an empty line or a property line."""
    body = line.lstrip("\t")
    if not body.strip() or body[0].isspace():
        return None
    return len(line) - len(body)


def find_measurements_block(lines: list):
    """(start, end) of `## Measurements` under `# Observations`, or None. `end` is exclusive.

    The block is looked for one tab in, under its parent and nowhere else, and runs until
    the next bullet at its own depth or above.
    """
    parent = next(
        (i for i, ln in enumerate(lines) if _depth(ln) == 0 and _heading(ln) == PARENT),
        None,
    )
    if parent is None:
        return None
    start = None
    for i in range(parent + 1, len(lines)):
        depth = _depth(lines[i])
        if depth == 0:
            break
        if depth == 1 and _heading(lines[i]) == HEADING:
            start = i
            break
    if start is None:
        return None
    end = len(lines)
    for i in range(start + 1, len(lines)):
        depth = _depth(lines[i])
        if depth is not None and depth <= 1:
            end = i
            break
    return start, end


def render_measurements_block(props: dict, header: str) -> list:
    """The `## Measurements` heading (preserved verbatim) plus one `key:: value` line per prop."""
    lines = [header if header.endswith("\n") else header + "\n"]
    for i, key in enumerate(sorted(props)):
        prefix = "\t\t- " if i == 0 else "\t\t  "
        lines.append(f"{prefix}{key}:: {props[key]}\n")
    return lines


# --- sync ---------------------------------------------------------------------------------

def sync_journal(date: str, dry_run: bool) -> None:
    path = JOURNALS / (date.replace("-", "_") + ".md")
    original = path.read_text() if path.exists() else ""
    created = not original.strip()
    base = "".join(daily_template_body()) if created else original
    lines = base.splitlines(keepends=True)

    props = measurement_props(date)
    block = find_measurements_block(lines)
    if not block:
        raise SystemExit(f"no {HEADING} under {PARENT} in {path.name}")
    start, end = block
    lines = lines[:start] + render_measurements_block(props, lines[start]) + lines[end:]

    # Logseq writes a journal with no trailing newline, and a rendered line always ends
    # with one, so whatever the journal had is restored.
    new_text = "".join(lines)
    if not base.endswith("\n"):
        new_text = new_text.rstrip("\n")
    summary = ", ".join(f"{k}={v}" for k, v in sorted(props.items())) or "no data"
    verb = "created" if created else "synced"

    if dry_run:
        print(f"[dry-run] would be {verb} — {path.name}: {summary}")
        b = find_measurements_block(new_text.splitlines(keepends=True))
        if b:
            sys.stdout.write("".join(new_text.splitlines(keepends=True)[b[0]:b[1]]))
        return

    if new_text != original:
        path.write_text(new_text)
    print(f"{path.name} {verb}: {summary}")


def main():
    args = sys.argv[1:]
    dry_run = "--dry-run" in args
    args = [a for a in args if a != "--dry-run"]
    if args:
        try:
            target = datetime.strptime(args[0], "%Y-%m-%d")
        except ValueError:
            print("Usage: sxt_journal_to_logseq.py [YYYY-MM-DD] [--dry-run]", file=sys.stderr)
            sys.exit(1)
    else:
        target = datetime.now()
    sync_journal(target.strftime("%Y-%m-%d"), dry_run)


if __name__ == "__main__":
    main()
