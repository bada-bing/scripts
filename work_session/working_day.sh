#!/usr/bin/env bash
#
# Says which day it is. A day turns at 04:00 rather than at midnight, so work
# done after midnight still belongs to the day before, with its plan and its
# record. This is the one definition of that turn: work, errand and everything
# reading a day's journal or its intervals ask here, so they always agree.
#
# Usage:
#   working_day.sh                     the day it is now, as YYYY-MM-DD
#   working_day.sh of <epoch>          the day that moment belongs to
#   working_day.sh edges [<day>]       the day, when it starts and when it ends,
#                                      tab-separated, the two edges in epoch
#                                      seconds; the day it is now without <day>
#   working_day.sh date <day> <HH:MM>  the calendar date that clock time falls
#                                      on in the day: the next one before the
#                                      turn
#
# Only the plan and the record follow this day. The parameters stay on calendar
# days, as their sources record them.

set -uo pipefail

# The hour the day turns at.
TURN=4

valid_day() {
    if [[ ! "${1:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        echo "Error: the day must be YYYY-MM-DD, got '${1:-}'" >&2
        exit 1
    fi
}

next_date() { date -j -v+1d -f '%Y-%m-%d' "$1" '+%Y-%m-%d'; }

# Read off the local clock rather than by subtracting the hours, which would
# be an hour out on the two days the clocks change.
day_of() {
    local date hour
    date=$(date -r "$1" '+%Y-%m-%d') || exit 1
    hour=$(date -r "$1" '+%H')
    if (( 10#$hour < TURN )); then
        date -j -v-1d -f '%Y-%m-%d' "$date" '+%Y-%m-%d'
    else
        printf '%s\n' "$date"
    fi
}

turn_of() { date -j -f '%Y-%m-%d %H:%M:%S' "$1 $(printf '%02d' "$TURN"):00:00" '+%s'; }

case "${1:-}" in
    "")
        day_of "$(date '+%s')"
        ;;

    of)
        if [[ ! "${2:-}" =~ ^[0-9]+$ ]]; then
            echo "Error: of needs a moment in epoch seconds, got '${2:-}'" >&2
            exit 1
        fi
        day_of "$2"
        ;;

    edges)
        day="${2:-$(day_of "$(date '+%s')")}"
        valid_day "$day"
        printf '%s\t%s\t%s\n' "$day" "$(turn_of "$day")" "$(turn_of "$(next_date "$day")")"
        ;;

    date)
        valid_day "${2:-}"
        if [[ ! "${3:-}" =~ ^([0-9]{1,2}):[0-9]{2}$ ]]; then
            echo "Error: '${3:-}' is not a time like 16:00" >&2
            exit 1
        fi
        if (( 10#${BASH_REMATCH[1]} < TURN )); then
            next_date "$2"
        else
            printf '%s\n' "$2"
        fi
        ;;

    *)
        echo "Usage: $(basename "$0") [of <epoch> | edges [<day>] | date <day> <HH:MM>]" >&2
        exit 1
        ;;
esac
