#!/usr/bin/env bash
#
# Renders a day's "## Work" block, under "# Observations", from Timewarrior - the
# day's record: one entry per piece of work, with the time it adds up to and how
# many sittings that took.
#
#   - [[WFC-1146-integrate-umami]] 3h ×2
#   - fixed the deployment pipeline 40m ×1
#
# The time comes first because it is the fact being read; the count says how far the
# work was broken up. "S" for sessions sat exactly where a duration unit would.
#
# A linked entry is task work and a plain one is an adhoc, which is a consequence
# of where each takes its label rather than a flag anyone has to maintain.
#
# One-way and machine-owned. The block is replaced whole on every run, so a
# corrected or deleted interval is reflected simply by running this again, and
# nothing hand-written survives there - the day's errands belong in "# Plan".
# Only "## Work" is replaced: "## Measurements" beside it is left as it is.
#
# Tasks come first and errands after, each ordered by when its work started. An
# errand is small and there are many, so one list in time order would bury the
# task work among them.
#
# On a plan with segments the entries are grouped by segment, each under a line
# with the segment's total, every segment of the plan included:
#
#   - M1 1h15m
#   	- [[OPS_07-bootstrap_the_mac_mini]] 45m ×1
#   	- Buy a personal domain 15m ×1
#
# A segment runs from the confirmed:: time of the checkpoint before it, or from
# the turn of the day, to its own, and the current segment up to now. Work in
# two segments is an entry in each, with the time it took there. Time recorded
# after M$ is confirmed goes under MA, the addendum, shown only when it holds
# any. A plan without segments renders one list, as it always did.
#
# Usage: render_work_actuals.sh [YYYY-MM-DD] [--dry-run] [--work-file <path>]

set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
BLOCK="$SCRIPT_DIR/journal_work_block.sh"

day=""
dry_run=false
work_file=""
owns_copy=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)   dry_run=true; shift ;;
        --work-file) work_file="${2:-}"; shift 2 ;;
        *)           day="$1"; shift ;;
    esac
done

day="${day:-$("$SCRIPT_DIR/working_day.sh")}"
if [[ ! "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "Usage: $(basename "$0") [YYYY-MM-DD] [--dry-run]" >&2
    exit 1
fi

# The day's edges in epoch seconds, where it turns: at 04:00 local time, which
# working_day.sh owns. Timewarrior stores UTC, so reading the edges as UTC
# would shift every figure by the offset, which looks like a rounding error
# rather than a bug.
IFS=$'\t' read -r _ day_start day_end <<< "$("$SCRIPT_DIR/working_day.sh" edges "$day")"

block_opts="--block Observations/Work --date $day"
if [[ -n "$work_file" ]]; then
    block_opts="$block_opts --work-file $work_file"
elif $dry_run; then
    work_file=$(mktemp -u "${TMPDIR:-/tmp}/render-actuals.XXXXXX")
    block_opts="$block_opts --work-file $work_file"
    owns_copy=true
    trap '[[ -n "$work_file" ]] && rm -f "$work_file"' EXIT
fi

# "3h", "2h30m", "45m" - the shape used in the journal.
format_duration() {
    local total="$1" hours minutes
    hours=$((total / 3600))
    minutes=$(((total % 3600) / 60))
    if   ((hours > 0 && minutes > 0)); then printf '%dh%dm' "$hours" "$minutes"
    elif ((hours > 0));                then printf '%dh' "$hours"
    else                                    printf '%dm' "$minutes"
    fi
}

# The segments, each with the edges of the time it counts, as JSON. A segment
# runs from where the one before it ended - the turn of the day, for the first -
# to the confirmed:: time of its own checkpoint. The current segment, the first
# not confirmed, runs up to now, and a segment after it counts nothing yet, so
# its edges are null. A confirmed:: time before the turn of the day falls on the
# next calendar date, as the soa page reads it.
#
# The rows are split on a unit separator rather than on tabs: read collapses
# consecutive tabs, so an empty marker would shift every field after it.
now=$(date +%s)
segments=$(
    prev=$day_start
    current_seen=false
    count=0
    while IFS=$'\x1f' read -r kind marker checkpoint _ _ time _; do
        [[ "$kind" == "checkpoint" ]] || continue
        count=$((count + 1))
        from=$prev
        to=null
        if [[ "$marker" == "DONE" && "$time" =~ ^[0-9]{1,2}:[0-9]{2}$ && "$from" != null ]]; then
            to=$(date -j -f '%Y-%m-%d %H:%M:%S' "$day $time:00" '+%s')
            ((to < day_start)) && to=$((to + 86400))
            ((to < from)) && to=$from
        elif [[ "$marker" != "DONE" ]] && ! $current_seen; then
            current_seen=true
            [[ "$from" != null ]] && to=$((now < day_end ? now : day_end))
        fi
        [[ "$to" == null ]] && from=null
        prev=$to
        $current_seen && [[ "$marker" != "DONE" ]] && prev=null
        printf '{"name":"%s","from":%s,"to":%s}\n' "$checkpoint" "$from" "$to"
    done < <("$BLOCK" segments --date "$day" 2>/dev/null | tr '\t' '\037')

    # Once every checkpoint is confirmed, time recorded after M$ belongs to no
    # segment of the plan, so it goes under MA, the addendum.
    if ((count > 0)) && ! $current_seen && [[ "$prev" != null ]]; then
        printf '{"name":"MA","from":%s,"to":%s,"addendum":true}\n' "$prev" "$day_end"
    fi
)
segments=$(jq -s '.' <<< "$segments")

# The identity - what makes two intervals the same piece of work - is the tag
# marked with a "%" prefix for task work, and the annotation for an adhoc. So an
# adhoc groups by its own text, and relabelling one sitting of three splits it into
# its own entry. An interval with neither is reported rather than guessed at.
#
# The prefix is dropped by slicing rather than with ltrimstr, which raises on a
# null input in jq 1.8 - so an interval with no identity would abort the whole
# render instead of being skipped.
#
# Timewarrior stamps times as 20260809T103000Z, which is not ISO 8601 as jq
# reads it, hence strptime rather than fromdateiso8601. An open interval is
# measured up to now, so a running task still reports what it has accumulated.
#
# Timewarrior has no concept of a day and returns an interval whole for every day
# it touches, so each one is clamped to the day being rendered - otherwise a
# 02:00 to 06:00 interval would count four hours on both days. An interval
# reaching past an edge is flagged, so the entry can say it continues. Within
# the day, each interval is clamped to every segment it falls in the same way.
#
# A plan without segments is one segment with no name, the whole day.
#
# The rows come out in the order they are written: a segment's own row, then
# its entries. Fields are joined on a unit separator, for the reason above.
rows=$(
    timew export "$(date -r "$day_start" '+%Y-%m-%dT%H:%M:%S')" - "$(date -r "$day_end" '+%Y-%m-%dT%H:%M:%S')" 2>/dev/null | jq -r \
        --argjson ds "$day_start" --argjson de "$day_end" --argjson now "$now" --argjson segs "$segments" '
        def identity:
            ([.tags[]? | select(startswith("%"))] | first) as $tag
          | if $tag then { kind: "task", id: ($tag | .[1:]) }
            elif (.annotation // "") != "" then { kind: "adhoc", id: .annotation }
            else { kind: "-", id: "-" }
            end;
        def stamp: strptime("%Y%m%dT%H%M%SZ") | mktime;
        def row: map(tostring) | join("\u001f");

        (if ($segs | length) == 0 then [{ name: "", from: $ds, to: $de }] else $segs end) as $segments
      | map(
            (.start | stamp) as $s
          | (if .end then (.end | stamp) else $now end) as $e
          | identity as $i
          | { kind: $i.kind, id: $i.id, s: $s, e: $e }
        ) as $intervals

        # Time inside the day that no segment counts, which only a confirmed
        # checkpoint missing its confirmed:: time can leave.
      | ($intervals | map(([.e, $de] | min) - ([.s, $ds] | max) | if . > 0 then . else 0 end) | add // 0) as $day_total

      | [ $segments | to_entries[] | .key as $n | .value as $seg
          | ($intervals
              | map(
                    if $seg.from == null then empty else . end
                  | . + { seconds: (([.e, $seg.to, $de] | min) - ([.s, $seg.from, $ds] | max)) }
                  | select(.seconds > 0)
                  | . + { before: (.s < $ds and $seg.from <= $ds), after: (.e > $de and $seg.to >= $de) }
                )
              | group_by([.kind, .id])
              | map({
                    kind:     .[0].kind,
                    id:       .[0].id,
                    sessions: length,
                    seconds:  (map(.seconds) | add),
                    start:    (map(.s) | min),
                    before:   (map(.before) | any),
                    after:    (map(.after) | any)
                })
                # Tasks first, then errands, each in the order its work
                # started. An errand is small and frequent, so interleaving
                # would bury the task work under it. An interval with no
                # identity sorts with the errands and is dropped below either
                # way.
              | sort_by([(if .kind == "task" then 0 else 1 end), .start])
            ) as $entries
          | { seg: $seg, entries: $entries, seconds: ($entries | map(.seconds) | add // 0) }
          | select((.seg.addendum // false | not) or .seconds > 0)
        ] as $groups

      | ($groups | map(.seconds) | add // 0) as $counted
      | (if $day_total - $counted > 0 then ["gap", ($day_total - $counted)] | row else empty end),
        ($groups[]
          | (if .seg.name != "" then ["segment", .seg.name, .seconds] | row else empty end),
            (.entries[] | ["entry", .kind, .id, .sessions, .seconds, .before, .after] | row))
    '
)

# Built as whole lines, since the block is replaced rather than patched. An
# entry under a segment opens with a tab, which nests it there.
lines=()
indent=""
entries=0
while IFS=$'\x1f' read -r type kind id sessions seconds before after; do
    [[ -z "$type" ]] && continue

    if [[ "$type" == "gap" ]]; then
        echo "Warning: $(format_duration "$kind") on $day falls in no segment - a confirmed checkpoint has no confirmed:: time" >&2
        continue
    fi

    if [[ "$type" == "segment" ]]; then
        # Here kind is the segment's name and id its total.
        lines+=("$kind $(format_duration "$id")")
        indent=$'\t'
        echo "$kind: $(format_duration "$id")"
        continue
    fi

    # An interval with neither a % tag nor an annotation names no work, so there is
    # no entry it could belong to. Reported rather than dropped, so a missing line
    # is never a mystery.
    if [[ "$kind" == "-" ]]; then
        echo "Skipped $sessions interval(s) on $day with no identity" >&2
        continue
    fi

    # A task resolves its page, so renaming the page relabels the record. An adhoc
    # has no page: its annotation is the label, written as plain text, which is
    # what tells the two apart when reading the block.
    if [[ "$kind" == "task" ]]; then
        page="$id"
        if page_path=$("$SCRIPT_DIR/find_task_page.sh" "$id" 2>/dev/null); then
            page=$(basename "$page_path" .md)
        fi
        entry="[[$page]]"
    else
        entry="$id"
    fi

    annotation="$(format_duration "$seconds") ×${sessions}"
    line="$entry $annotation"

    # The arrows are for the reader: the figures are already right without them,
    # but a clamped 10m entry reads as wrong unless it says it continued.
    [[ "$before" == "true" ]] && line="→ $line"
    [[ "$after"  == "true" ]] && line="$line →"

    note=""
    [[ "$before" == "true" ]] && note+=" (continued from the previous day)"
    [[ "$after"  == "true" ]] && note+=" (continues into the next day)"

    lines+=("$indent$line")
    entries=$((entries + 1))
    echo "$indent$id: $annotation$note"
done <<< "$rows"

if ((entries == 0)); then
    echo "No intervals recorded on $day - the Work block holds no work" >&2
fi

# A journal with no block to render into is refused by the block script, and
# the render fails too rather than reporting a day it did not write.
"$BLOCK" replace $block_opts ${lines[@]+"${lines[@]}"} || exit 1

if $owns_copy; then
    "$BLOCK" diff --date "$day" --work-file "$work_file"
fi
