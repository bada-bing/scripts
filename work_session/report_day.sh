#!/usr/bin/env bash
#
# Prints where the day stands: the time worked against the working time, and
# what comes next.
#
# Usage: report_day.sh
#
# The time worked is every interval recorded today, the open one up to now. The
# working time is the working-time:: property of [[SOA/Daily/DoD]].
#
# Nothing here is written anywhere. What comes next is the first item still open
# today that is not the current one, which is the open interval. The order is
# the one journal_work_block.sh agenda gives: the plan's own on a plan without
# segments, and on a plan with segments what the current segment holds, then
# its checkpoint, then the segments after it. A block of chores is named with
# its segment, as its interval is: M1:Administrivia, and a chore standing alone
# by its text. A checkpoint is confirmed
# and never worked, so where it comes next the command that confirms it is named.
# Until the day is planned, what comes next is planning it. On a plan that is not valid, what comes next is putting it
# right: journal_work_block.sh validate says what is wrong.

set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
LOGSEQ_GRAPH_PATH="${LOGSEQ_GRAPH_PATH:-$HOME/Documents/Logseq/KB}"

# A duration as the journal writes it.
spell() {
    local h=$(( $1 / 60 )) m=$(( $1 % 60 ))
    if   [[ "$h" -eq 0 ]]; then printf '%dm' "$m"
    elif [[ "$m" -eq 0 ]]; then printf '%dh' "$h"
    else printf '%dh%02dm' "$h" "$m"
    fi
}

# Today's intervals, counted from where the day turned, at 04:00, so one that
# crossed the turn counts only its part of today.
IFS=$'\t' read -r _ turn next_turn <<< "$("$SCRIPT_DIR/working_day.sh" edges)"
now=$(date '+%s')
worked=$(timew export "$(date -r "$turn" '+%Y-%m-%dT%H:%M:%S')" - "$(date -r "$next_turn" '+%Y-%m-%dT%H:%M:%S')" 2>/dev/null | jq --argjson from "$turn" --argjson now "$now" '
    def stamp: strptime("%Y%m%dT%H%M%SZ") | mktime;
    [.[] | ((if .end then (.end | stamp) else $now end)
            - ([(.start | stamp), $from] | max))]
    | map(select(. > 0)) | add // 0 | . / 60 | floor')

working=$(sed -n 's/^working-time:: *//p' "$LOGSEQ_GRAPH_PATH/pages/SOA%2FDaily%2FDoD.md" 2>/dev/null | head -1)
printf 'worked today: %s%s\n' "$(spell "$worked")" "${working:+ of $working}"

IFS=$'\t' read -r kind current <<< "$("$SCRIPT_DIR/get_active_identity.sh")"

# On a plan with segments the planning is what M0 holds, so the agenda below
# says what comes next before M0 is confirmed too.
segmented=$("$SCRIPT_DIR/journal_work_block.sh" segments 2>/dev/null | head -1)
if [[ -z "$segmented" && "${current:-}" != "Plan the day" ]] && ! "$SCRIPT_DIR/refuse_if_unplanned.sh" 2>/dev/null; then
    echo "next: Plan the day"
    exit 0
fi

problem=$("$SCRIPT_DIR/journal_work_block.sh" validate 2>/dev/null | head -1)
if [[ -n "$problem" ]]; then
    printf 'next: fix the plan: %s\n' "$problem"
    exit 0
fi

next=$("$SCRIPT_DIR/journal_work_block.sh" agenda 2>/dev/null \
    | awk -F'\t' -v cur="${current:-}" '
        $2 == "checkpoint" { print "work confirm " $1; exit }
        { what = ($2 == "entry" && $3 != "" && $4 ~ /^\[\[/) ? $3 : $4 }
        $2 == "block" { what = $1 ":" $4 }
        what == cur { next }
        { print what; exit }')
printf 'next: %s\n' "${next:-nothing left in the plan}"
