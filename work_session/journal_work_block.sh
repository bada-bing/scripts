#!/usr/bin/env bash
#
# Reads and writes one heading block of a day's Logseq journal. This is the only
# script that edits journal text, so a block's shape is defined in one place
# rather than in every caller that wants to read or replace one.
#
# A journal holds two blocks about work, and they answer different questions:
#
#   # Plan     what is worked today - tasks by a link to their page and errands
#              by their text, whether captured by hand, taken from the backlog or
#              instantiated from a chore. Read and written both. Its order is the
#              prioritisation, so nothing sorts it. DONE on an entry says it is
#              done for today, and CANCELED, written by hand, that it is dropped
#              for today.
#   ## Work    where the time went, rendered from Timewarrior, under
#              "# Observations" and so named Observations/Work. Machine-owned:
#              render_work_actuals.sh replaces it wholesale.
#
# Neither is derivable from the other: an errand can take three intervals and not
# be done, and it can be done with no interval at all.
#
# The plan comes in two shapes. With segments, "# Plan" holds two blocks:
#
#   ## Scope     the tasks and errands of the day, a set whose order says nothing
#   ## Segments  the checkpoints M0, M1, ... M$ in order, each with what its
#                segment holds: references to entries of the scope, chores
#                standing alone, and the Administrivia block of chores
#
# A journal without them holds its entries under "# Plan" itself, in the order
# they are worked. "Plan" names the entries in either shape, so a caller asks
# for the plan and never for its shape: where the journal has a Scope, that is
# the block read and written.
#
# An entry is an immediate child of the block, and anything indented under it
# belongs to it and travels with it. An entry is addressed by its exact text, or
# by task key where it opens with a [[page]] link - which is how ## Work is
# rendered. A link further along the text is part of what the entry says.
#
# Usage:
#   journal_work_block.sh list                            [--block B] [--date D]
#   journal_work_block.sh segments                                    [--date D]
#   journal_work_block.sh agenda                                      [--date D]
#   journal_work_block.sh validate                                    [--date D]
#   journal_work_block.sh annotate <key> <text>            [--block B] [--date D]
#   journal_work_block.sh add      <text>                  [--block B] [--date D]
#   journal_work_block.sh add      < block                 [--block B] [--date D]
#   journal_work_block.sh mark     <key-or-exact-text>     [--block B] [--date D]
#   journal_work_block.sh mark     <key-or-exact-text> --segment      [--date D]
#   journal_work_block.sh mark     <exact-text> --checkpoint <name>   [--date D]
#   journal_work_block.sh add-chore <text> --checkpoint <name> [--alone] [--date D]
#   journal_work_block.sh confirm  <checkpoint>                       [--date D]
#   journal_work_block.sh rename   <exact-text> <new-text> [--block B] [--date D]
#   journal_work_block.sh remove   <key-or-exact-text>     [--block B] [--date D]
#   journal_work_block.sh replace  <line>...               [--block B] [--date D]
#   journal_work_block.sh diff                             [--date D]
#
# --block defaults to Plan, the block a person edits. A block under another is
# named by its path: Observations/Work. --date defaults to today,
# which turns at 04:00: working_day.sh says which day it is.
# add gives an entry of the scope an id::, unless the entry brings one, and
# references it at the end of the current segment: the first of M1, M2, ... not
# confirmed. M0 and M$ hold the planning and the close-up and no work, so
# nothing is referenced there. Once every such segment is confirmed, add is
# refused. remove takes an entry's references with it.
#
# validate prints what makes the plan invalid, one line each, and fails when there
# is any. A plan is valid when every entry of the scope not dropped for today is
# referenced in at least one segment, every errand in exactly one, and every
# reference points at an entry of the scope. A plan without segments is not
# validated.
#
# list prints TSV: marker, key, annotation, text, planned, id - the marker column
# is empty on anything not done or dropped for today, planned is a task's
# planned:: property and id the entry's id:: property, which a reference in a
# segment points at.
#
# segments prints the day's segments as TSV, one row per line of the block, in
# its order: kind, marker, checkpoint, text, id, time, block. It prints nothing
# for a plan without segments.
#
#   checkpoint  a segment's own line; text is its label, where it has one, and
#               time its confirmed:: property, the time it was confirmed
#   reference   an entry of the scope worked in the segment; id is the entry's,
#               and time what the reference carries as orientation
#   block       the segment's Administrivia block, which holds its chores of
#               upkeep
#   chore       a chore; block is the block it sits in, Administrivia, or
#               empty for a chore standing alone in the segment, which is any
#               other line of it
#   other       a line of "## Segments" that is no checkpoint
#
# A chore standing alone is worked and recorded under its own text, as an
# errand is. Whatever is nested under it, or under a reference, belongs to that
# line and is not read.
#
# agenda prints what is still open today in the order it is worked, as TSV:
# checkpoint, kind, key, text, id. It is the one reading of that order, whatever
# the plan's shape, so a caller asks what comes next and never where it is
# written. A plan without segments gives its entries not done or dropped for
# today, in the order of their blocks, with no checkpoint. A plan with segments
# gives, for each checkpoint not confirmed, in the order of "## Segments":
#
#   entry       a reference still open to an entry of the scope that is itself
#               not done or dropped for today; key and text are the entry's
#   block       a block of chores with a chore still open
#   chore       a chore standing alone, still open
#   checkpoint  the checkpoint itself, after what its segment holds; text is its
#               label, or its name where it has none
#
# So the first row is always in the current segment, the first not confirmed,
# and an entry referenced in two segments is printed in both.
#
# mark writes DONE on an entry, which says it is done for today. With --segment
# it writes DONE on the entry's reference in the current segment instead and
# leaves the entry open, for an entry a later segment still holds. With
# --checkpoint it writes DONE on a chore under that checkpoint, in the
# segment's block of chores or standing alone. A chore is addressed by its text
# and its checkpoint, since one chore can be due in two segments.
#
# add-chore puts a chore into the Administrivia block of a segment, the block
# its chores sit in, at the end of the segment. The block is written when the
# segment has none. With --alone the chore stands alone in the segment instead,
# below its references and the chores standing alone there, above its
# Administrivia block. A chore the segment already holds, in the block or
# alone, is left as it is, whatever its marker, so adding it twice is adding it
# once.
#
# confirm writes DONE on a checkpoint and the time on it, as its confirmed::
# property, which is where a segment ends. A checkpoint is confirmed in order,
# on a valid plan, once nothing in its segment is open: every reference is done,
# dropped or moved to a later segment, and every chore done or dropped.
# Otherwise it is refused, naming what is open.
#
# Dry runs work by applying the real edits to a working copy and diffing it
# against the journal, so what is shown is what would happen - not a guess.
#
#   --work-file <path>  operate on that copy, creating it from the journal (or
#                       the template) on first use. Several calls threaded
#                       through one copy compose, which is what a caller
#                       making more than one edit needs.
#   diff                print the copy's difference from the journal.
#   --dry-run           shorthand for a single edit: use a private copy, diff
#                       it, discard it.

set -uo pipefail

LOGSEQ_GRAPH_PATH="${LOGSEQ_GRAPH_PATH:-$HOME/Documents/Logseq/KB}"

verb="${1:-}"
shift || true

date_arg=""
work_file=""
block="Plan"
dry_run=false
in_segment=false
alone=false
under=""
args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --date)      date_arg="${2:-}"; shift 2 ;;
        --block)     block="${2:-}"; shift 2 ;;
        --work-file) work_file="${2:-}"; shift 2 ;;
        --dry-run)   dry_run=true; shift ;;
        --segment)   in_segment=true; shift ;;
        --checkpoint) under="${2:-}"; shift 2 ;;
        --alone)     alone=true; shift ;;
        *)           args+=("$1"); shift ;;
    esac
done

if [[ -z "$block" ]]; then
    echo "Error: --block needs a block's path, e.g. Plan or Observations/Work" >&2
    exit 1
fi

day="${date_arg:-$("$(dirname "$0")/working_day.sh")}"
if [[ ! "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "Error: --date must be YYYY-MM-DD, got '$day'" >&2
    exit 1
fi

journal="$LOGSEQ_GRAPH_PATH/journals/${day//-/_}.md"

# The line of a segment that holds its chores of upkeep.
CHORE_BLOCK="Administrivia"

# Where edits land: the journal itself, a copy the caller threads between
# calls, or a private copy for a one-shot dry run.
owns_copy=false
# Set while a verb has a further edit to make, so a dry run shows one diff of
# all of them.
more_edits=false
if [[ -n "$work_file" ]]; then
    target="$work_file"
elif $dry_run; then
    target=$(mktemp -u "${TMPDIR:-/tmp}/journal-work-block.XXXXXX")
    owns_copy=true
else
    target="$journal"
fi

# Only the template's indented children belong in a journal, dedented one
# level; the property lines under its own heading are skipped. Logseq applies
# :default-templates only when it creates the page itself, so a journal written
# here has to render the same skeleton - read live, never copied.
render_template() {
    awk '
        /^template:: _DAILY_TEMPLATE_$/ { found = 1; next }
        found && !body && /^\t/         { body = 1 }
        found && body {
            if ($0 !~ /^\t/) exit
            sub(/^\t/, "")
            print
        }
    ' "$LOGSEQ_GRAPH_PATH/pages/_templates_.md"
}

# True once there is a block to edit - either the journal exists, or a working
# copy has already been started from it.
have_block() {
    [[ -f "$target" || -f "$journal" ]]
}

ensure_target() {
    [[ -f "$target" ]] && return 0

    if [[ -f "$journal" && "$target" != "$journal" ]]; then
        cp "$journal" "$target"
        return 0
    fi

    [[ "$target" == "$journal" ]] || echo "would create $journal from _DAILY_TEMPLATE_" >&2
    render_template > "$target"
    if [[ ! -s "$target" ]]; then
        rm -f "$target"
        echo "Error: could not render _DAILY_TEMPLATE_ from $LOGSEQ_GRAPH_PATH/pages/_templates_.md" >&2
        return 1
    fi
}

show_diff() {
    local from=/dev/null
    [[ -f "$journal" ]] && from="$journal"
    diff -u --label "$journal" --label "$journal (would become)" "$from" "$1" || true
}

# Shared vocabulary for the awk programs below. A block is named by the path of
# headings that leads to it: "Plan" is "# Plan" at column 0, and
# "Observations/Work" is "## Work" one tab in, under "# Observations". A
# heading's level is its depth plus one, and a block is found only under the
# parents its path names - nowhere else, so a journal that lacks it is an error
# rather than a guess. At column 0 the heading loses its bullet when it is the
# file's first block. The block runs until the next line at its own depth or
# above. Entries are its immediate children, one tab deeper - anything deeper
# still belongs to an entry and is passed through.
#
# Finding the heading sets IND, the heading's indent, and ENTRY, what an entry
# of the block opens with.
read -r -d '' AWK_PRELUDE <<'PRELUDE'
# A property of the file's first block when that block has lost its bullet:
# Logseq writes it at column 0, as "collapsed:: true" under a folded "# Plan".
# It belongs to that block, so it neither closes a block nor a path's heading.
function is_bare_property(l) { return l ~ /^[A-Za-z0-9_.-]+:: / }

# Called on every line, since it also follows which of the path's headings the
# line sits under: OPEN counts them, and a line further out closes the rest.
function is_heading(l,   body, depth) {
    if (!NPARTS) NPARTS = split(BLOCK, PARTS, "/")
    if (is_bare_property(l)) return 0
    body = l
    sub(/^\t*/, "", body)
    depth = length(l) - length(body)
    if (body !~ /^[^[:space:]]/) return 0
    if (depth < OPEN) OPEN = depth

    sub(/^-[[:space:]]*/, "", body)
    sub(/[[:space:]]+$/, "", body)
    if (depth != OPEN || OPEN == NPARTS) return 0
    if (body != substr("######", 1, depth + 1) " " PARTS[depth + 1]) return 0

    OPEN = depth + 1
    if (OPEN < NPARTS) return 0
    IND = substr(l, 1, depth)
    ENTRY = IND "\t- "
    return 1
}

# True on the first line that no longer belongs to the block: one at the
# heading's depth or above. A property of the heading, indented by spaces, and
# an empty line both stay inside.
function is_block_end(l,   body) {
    if (is_bare_property(l)) return 0
    body = l
    sub(/^\t*/, "", body)
    return length(l) - length(body) <= length(IND) && body ~ /^[^[:space:]]/
}
function is_entry(l)        { return index(l, ENTRY) == 1 }
function entry_body(l)      { return substr(l, length(ENTRY) + 1) }

function marker_of(l,   m) {
    m = entry_body(l)
    if (m ~ /^(LATER|NOW|DONE|CANCELED) /) { sub(/ .*$/, "", m); return m }
    return ""
}

# An entry belongs to <key> when its link is [[key]] or [[key-...]]. Testing the
# substring rather than building a regex keeps dots and dashes in a task key
# from being read as regex operators.
function entry_for_key(l, key,   at, rest) {
    at = index(l, "[[" key)
    if (at == 0) return 0
    rest = substr(l, at + length(key) + 2, 1)
    return (rest == "]" || rest == "-")
}

# An entry with no [[page]] is addressed by its text - which is an errand's
# identity, so the marker is stripped off before comparing.
function entry_text(l) {
    l = entry_body(l)
    sub(/^(LATER|NOW|DONE|CANCELED) /, "", l)
    return l
}
PRELUDE

# Settles which block "Plan" names in the file given: its Scope where it has
# one, and "# Plan" itself otherwise. Called once the file is known to exist,
# since a journal created here takes its shape from the template.
resolve_block() {
    [[ "$block" == "Plan" && -f "$1" ]] || return 0
    if awk -v BLOCK="Plan/Scope" "$AWK_PRELUDE"'
            is_heading($0) { found = 1 }
            END { exit !found }' "$1"; then
        block="Plan/Scope"
    fi
}

# Fails when the target has no such block. A writer that found no heading would
# leave the journal as it was and report nothing, so what it was given would be
# lost in silence.
require_block() {
    ensure_target || return 1
    resolve_block "$target"
    if ! awk -v BLOCK="$block" "$AWK_PRELUDE"'
            is_heading($0) { found = 1 }
            END { exit !found }' "$target"; then
        printf 'Error: no %s block on %s\n' "$block" "$day" >&2
        $owns_copy && rm -f "$target"
        return 1
    fi
}

# True when the file's last byte is a newline. Command substitution strips
# trailing newlines, so a final newline leaves nothing behind to test.
ends_with_newline() {
    [[ -s "$1" ]] && [[ -z "$(tail -c1 "$1")" ]]
}

# Applies an awk program to the target and writes the result back. Trailing
# arguments are awk options.
transform() {
    local program="$1"; shift
    ensure_target || return 1
    resolve_block "$target"

    # Logseq writes a journal with no trailing newline, and awk terminates every
    # line it prints - so an edit would silently add one and every diff would
    # carry "\ No newline at end of file". Whatever the file had is restored.
    local had_newline=false
    ends_with_newline "$target" && had_newline=true

    local updated
    updated=$(mktemp) || return 1
    if ! awk -v BLOCK="$block" "$@" "$AWK_PRELUDE
$program" "$target" > "$updated"; then
        rm -f "$updated"
        return 1
    fi

    # Written through the same inode, so Logseq's watcher sees a modification
    # rather than a replacement and the file keeps its permissions.
    #
    # A failed write is reported: a caller that moves an errand here from
    # somewhere else deletes it there once this returns, so silence would lose it.
    if ! cat "$updated" > "$target"; then
        printf 'Error: could not write %s\n' "$target" >&2
        rm -f "$updated"
        return 1
    fi
    rm -f "$updated"

    if ! $had_newline && ends_with_newline "$target"; then
        truncate -s -1 "$target"
    fi

    if $owns_copy && ! $more_edits; then
        show_diff "$target"
        rm -f "$target"
    fi
}

# An edit of another block of the same file, as a verb that changes the scope
# and the segments together needs.
transform_block() {
    local saved="$block" status
    block="$1"; shift
    transform "$@"
    status=$?
    block="$saved"
    return $status
}

# What "segments" and "list" say about the file being edited, which in a dry run
# is the copy.
read_target() {
    "$0" "$1" --date "$day" --work-file "$target"
}

# Refuses a verb before it has written anything, discarding a dry run's copy.
refuse() {
    printf 'Error: %s\n' "$1" >&2
    [[ $# -gt 1 ]] && printf '%s\n' "${@:2}" >&2
    $owns_copy && rm -f "$target"
    exit 1
}

case "$verb" in
    list)
        # A working copy is read when one exists, so a caller mid-sequence sees
        # the state it has built up rather than the journal on disk.
        source_file="$journal"
        [[ -f "$target" ]] && source_file="$target"
        [[ -f "$source_file" ]] || exit 0
        resolve_block "$source_file"

        # An entry is printed once its block ends, since its planned:: and id::
        # properties sit on lines below it.
        awk -v BLOCK="$block" "$AWK_PRELUDE"'
            function flush() {
                if (pending) printf "%s\t%s\t%s\t%s\t%s\t%s\n", marker, key, annot, text, planned, id
                pending = 0
            }
            function property(l, name,   v) {
                v = substr(l, length(IND) + 2)
                sub("^  " name ":: *", "", v)
                sub(/[[:space:]]+$/, "", v)
                return v
            }
            is_heading($0)        { inblock = 1; next }
            inblock && is_block_end($0) { flush(); inblock = 0 }
            inblock && pending && index($0, IND "\t  planned:: ") == 1 { planned = property($0, "planned") }
            inblock && pending && index($0, IND "\t  id:: ") == 1      { id = property($0, "id") }
            inblock && is_entry($0) {
                flush()
                text = entry_body($0)
                marker = marker_of($0)
                if (marker != "") sub(/^(LATER|NOW|DONE|CANCELED) /, "", text)

                # Only a link the entry opens with names a page. A link further
                # along - "set up [[CHARLIE_09]] next" - is part of what the
                # entry says, and leaves it an ordinary errand.
                key = ""; annot = ""
                if (match(text, /^\[\[[^]]+\]\]/)) {
                    link = substr(text, RSTART + 2, RLENGTH - 4)
                    annot = substr(text, RSTART + RLENGTH)
                    sub(/^[[:space:]]+/, "", annot)
                    # A key is itself hyphenated (WFC-1146, BOOK-1), so it ends
                    # at the number, not at the first dash of the page name.
                    if (match(link, /^[A-Za-z0-9]+[-_][0-9]+/))
                        key = substr(link, RSTART, RLENGTH)
                }
                planned = ""; id = ""
                pending = 1
            }
            END { flush() }
        ' "$source_file"
        ;;

    segments)
        source_file="$journal"
        [[ -f "$target" ]] && source_file="$target"
        [[ -f "$source_file" ]] || exit 0

        # A checkpoint is an entry of the block, a line of its segment sits one
        # tab deeper and a chore of its block of chores one deeper still.
        # Anything else below that belongs to the line above it and is not read.
        awk -v BLOCK="Plan/Segments" -v CHORE_BLOCK="$CHORE_BLOCK" "$AWK_PRELUDE"'
            function row(kind, marker, text, id, time, blk) {
                printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n", kind, marker, checkpoint, text, id, time, blk
            }
            function split_marker(l,   m) {
                MARKER = ""
                if (l ~ /^(LATER|NOW|DONE|CANCELED) /) {
                    MARKER = l; sub(/ .*$/, "", MARKER)
                    sub(/^[A-Z]+ /, "", l)
                }
                return l
            }
            # A checkpoint is printed once the line after it is read, since its
            # confirmed:: property sits there.
            function flush_checkpoint() {
                if (held) row("checkpoint", held_marker, label, "", confirmed, "")
                held = 0
            }
            is_heading($0)              { inblock = 1; next }
            inblock && is_block_end($0) { flush_checkpoint(); inblock = 0 }
            !inblock                    { next }
            held && index($0, IND "\t  confirmed:: ") == 1 {
                confirmed = substr($0, length(IND) + 16)
                sub(/[[:space:]]+$/, "", confirmed)
                next
            }
            is_entry($0) {
                flush_checkpoint()
                chores_of = ""
                text = split_marker(entry_body($0))
                if (text ~ /^M([0-9]+|\$)( |$)/) {
                    checkpoint = text; sub(/ .*$/, "", checkpoint)
                    label = text; sub(/^[^ ]+ */, "", label)
                    held = 1; held_marker = MARKER; confirmed = ""
                } else {
                    checkpoint = ""
                    row("other", MARKER, text, "", "", "")
                }
                next
            }
            checkpoint != "" && index($0, ENTRY) != 1 && index($0, IND "\t\t- ") == 1 {
                flush_checkpoint()
                text = split_marker(substr($0, length(IND) + 5))
                if (match(text, /^\(\([^)]+\)\)/)) {
                    id = substr(text, 3, RLENGTH - 4)
                    time = substr(text, RLENGTH + 1)
                    sub(/^[[:space:]]+/, "", time); sub(/[[:space:]]+$/, "", time)
                    row("reference", MARKER, "", id, time, "")
                    chores_of = ""
                } else if (text == CHORE_BLOCK) {
                    row("block", MARKER, text, "", "", "")
                    chores_of = text
                } else {
                    row("chore", MARKER, text, "", "", "")
                    chores_of = ""
                }
                next
            }
            chores_of != "" && index($0, IND "\t\t\t- ") == 1 {
                text = split_marker(substr($0, length(IND) + 6))
                row("chore", MARKER, text, "", "", chores_of)
            }
            END { flush_checkpoint() }
        ' "$source_file"
        ;;

    agenda)
        source_file="$journal"
        [[ -f "$target" ]] && source_file="$target"
        [[ -f "$source_file" ]] || exit 0

        opts=(--date "$day")
        [[ -n "$work_file" ]] && opts+=(--work-file "$work_file")

        # The scope is read first, so a reference finds its entry. A row of the
        # segments opens with its kind, and a row of the scope with a marker or
        # nothing. A block is printed once its chores are read, and a checkpoint
        # once its segment is. A chore standing alone is a row of its own.
        awk -F'\t' '
            function is_open(m) { return m != "DONE" && m != "CANCELED" }
            function row(kind, key, text, id) {
                printf "%s\t%s\t%s\t%s\t%s\n", checkpoint, kind, key, text, id
            }
            function flush_block() {
                if (held && open_chores > 0) row("block", "", block, "")
                held = 0
            }
            function flush_segment() {
                flush_block()
                if (checkpoint != "" && !confirmed)
                    row("checkpoint", "", (label != "" ? label : checkpoint), "")
                checkpoint = ""
            }
            $1 !~ /^(checkpoint|reference|block|chore|other)$/ {
                if ($4 == "") next
                n++
                marker[n] = $1; key[n] = $2; text[n] = $4; id[n] = $6
                if ($6 != "") at[$6] = n
                next
            }
            { segmented = 1 }
            $1 == "checkpoint" {
                flush_segment()
                checkpoint = $3; label = $4; confirmed = ($2 == "DONE")
                next
            }
            $1 == "other" { flush_segment(); next }
            checkpoint == "" || confirmed { next }
            $1 == "reference" {
                flush_block()
                e = at[$5]
                if (e && is_open($2) && is_open(marker[e])) row("entry", key[e], text[e], id[e])
                next
            }
            $1 == "block" {
                flush_block()
                held = 1; block = $4; open_chores = 0
                next
            }
            $1 == "chore" && $7 == "" {
                flush_block()
                if (is_open($2)) row("chore", "", $4, "")
                next
            }
            $1 == "chore" && is_open($2) { open_chores++ }
            END {
                if (segmented) { flush_segment(); exit }
                for (e = 1; e <= n; e++)
                    if (is_open(marker[e])) row("entry", key[e], text[e], id[e])
            }
        ' <("$0" list "${opts[@]}"; "$0" segments "${opts[@]}")
        ;;

    validate)
        source_file="$journal"
        [[ -f "$target" ]] && source_file="$target"
        [[ -f "$source_file" ]] || exit 0
        resolve_block "$source_file"
        [[ "$block" == "Plan/Scope" ]] || exit 0

        opts=(--date "$day")
        [[ -n "$work_file" ]] && opts+=(--work-file "$work_file")
        segments=$("$0" segments "${opts[@]}")
        if [[ -z "$segments" ]]; then
            echo "the plan has no segments: add ## Segments with its checkpoints"
            exit 1
        fi

        # A row of the segments opens with its kind, and a row of the scope with
        # a marker or nothing. Each line printed says what is wrong and, where
        # there is a choice, what puts it right.
        awk -F'\t' '
            $1 !~ /^(checkpoint|reference|block|chore|other)$/ {
                n++
                what[n] = ($2 != "" && $4 ~ /^\[\[/) ? $2 : $4
                errand[n] = !($4 ~ /^\[\[/)
                marker[n] = $1
                id[n] = $6
                if ($6 != "") known[$6] = 1
                next
            }
            $1 == "other"     { problem("\"" $4 "\" under ## Segments is no checkpoint") }
            $1 == "reference" {
                refs[$5]++
                if (!known[$5]) problem($3 " references ((" $5 ")), which is not in the scope")
            }
            function problem(text) { print text; bad = 1 }
            END {
                for (i = 1; i <= n; i++) {
                    if (id[i] == "") { problem(what[i] " has no id::, so no segment can reference it"); continue }
                    if (marker[i] != "CANCELED" && !refs[id[i]])
                        problem(what[i] " is in no segment: reference it under a checkpoint, or drop it with CANCELED")
                    if (errand[i] && refs[id[i]] > 1)
                        problem(what[i] " is an errand in " refs[id[i]] " segments: an errand is worked in one")
                }
                exit bad
            }
        ' <("$0" list "${opts[@]}"; printf '%s\n' "$segments")
        ;;

    diff)
        [[ -f "$target" ]] || exit 0
        show_diff "$target"
        ;;

    annotate)
        key="${args[0]:-}"
        annot="${args[1]:-}"
        if [[ -z "$key" ]]; then
            echo "Usage: $(basename "$0") annotate <key> <text>" >&2
            exit 1
        fi
        # Nothing to annotate in a day that was never written.
        have_block || exit 0

        # The annotation replaces whatever trails the link, so re-running it
        # after a corrected Timewarrior interval overwrites rather than appends.
        transform '
            is_heading($0)        { inblock = 1; print; next }
            inblock && is_block_end($0) { inblock = 0 }
            inblock && is_entry($0) && entry_for_key($0, key) {
                if (match($0, /\[\[[^]]+\]\]/)) {
                    head = substr($0, 1, RSTART + RLENGTH - 1)
                    print (annot == "" ? head : head " " annot)
                    next
                }
            }
            { print }
        ' -v key="$key" -v annot="$annot"
        ;;

    add)
        # Two inputs, matching the errand backlog's. An argument is one entry's
        # text and gets the bullet and the indent it needs; a block on stdin is an
        # entry written out with its subtree, and is indented one level into the
        # block, on top of the block's own indent. Either way the text itself is carried verbatim, marker included
        # if the caller wrote one - which is how an entry with no [[page]] to look
        # up gets moved from one day to another.
        #
        # Lines are joined on a unit separator rather than newlines, since awk's
        # -v cannot carry one.
        us=$'\x1f'
        text="${args[0]:-}"
        if [[ -n "$text" ]]; then
            lines=$'\t- '"${text#- }"
        else
            # Not "block": that name is taken by the heading this script edits.
            piped=$(cat)
            if [[ -z "$piped" ]]; then
                echo "Usage: $(basename "$0") add <text>   (or pipe the block in)" >&2
                exit 1
            fi
            if [[ "$piped" != "- "* ]]; then
                echo "Error: a piped block must open with a top-level bullet" >&2
                printf '  got: %s\n' "$(head -1 <<< "$piped")" >&2
                exit 1
            fi
            lines=""
            while IFS= read -r line; do
                [[ -n "$lines" ]] && lines+="$us"
                lines+=$'\t'"$line"
            done <<< "$piped"
        fi

        require_block || exit 1

        # An entry of the scope carries an id::, which a reference in a segment
        # points at. It is written here, the one place every entry comes
        # through, below the entry's own lines and above anything nested under
        # it. An entry that brings its id keeps it.
        if [[ "$block" == "Plan/Scope" ]]; then
            IFS="$us" read -r -a entry_lines <<< "$lines"
            own=1
            while (( own < ${#entry_lines[@]} )) && [[ "${entry_lines[own]}" == $'\t  '* ]]; do
                own=$((own + 1))
            done
            entry_id=""
            for ((i = 1; i < own; i++)); do
                [[ "${entry_lines[i]}" == $'\t  id:: '* ]] && entry_id="${entry_lines[i]#$'\t  id:: '}"
            done
            if [[ -z "$entry_id" ]]; then
                entry_id=$(uuidgen | tr '[:upper:]' '[:lower:]')
                id_line=$'\t  id:: '"$entry_id"
                lines=""
                for ((i = 0; i < ${#entry_lines[@]}; i++)); do
                    (( i == own )) && lines+="$us$id_line"
                    [[ -n "$lines" ]] && lines+="$us"
                    lines+="${entry_lines[i]}"
                done
                (( own == ${#entry_lines[@]} )) && lines+="$us$id_line"
            fi

            # Where the reference goes is settled before anything is written,
            # so a refusal leaves the scope as it was.
            segments=$(read_target segments)
            segment=$(awk -F'\t' '$1 == "checkpoint" && $3 !~ /^M(0|\$)$/ && $2 != "DONE" { print $3; exit }' <<< "$segments")
            if [[ -n "$segments" && -z "$segment" ]]; then
                echo "Error: every segment of the day is confirmed, so nothing more is planned today" >&2
                echo "  for later: errand capture --backlog \"<text>\"" >&2
                $owns_copy && rm -f "$target"
                exit 1
            fi
            [[ -n "$segment" ]] && more_edits=true
        fi

        transform '
            function emit(   n, i, a) {
                n = split(lines, a, SEP)
                for (i = 1; i <= n; i++) print IND a[i]
            }
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) {
                if (!added) { emit(); added = 1 }
                inblock = 0
            }
            { print }
            END { if (inblock && !added) emit() }
        ' -v lines="$lines" -v SEP="$us" || exit 1

        # The reference goes below the segment's last reference, so a block of
        # chores at the end of the segment stays at its end.
        if $more_edits; then
            more_edits=false
            transform_block "Plan/Segments" '
                function flush(   i) {
                    if (!held) return
                    for (i = 1; i <= n; i++) {
                        print seg[i]
                        if (i == last) print IND "\t\t- ((" id "))"
                    }
                    held = 0; n = 0
                }
                function checkpoint_of(l) {
                    l = entry_text(l); sub(/ .*$/, "", l)
                    return l
                }
                is_heading($0) { inblock = 1; print; next }
                inblock && is_block_end($0) { flush(); inblock = 0 }
                inblock && is_entry($0) {
                    flush()
                    if (checkpoint_of($0) == segment) { held = 1; n = 1; last = 1; seg[1] = $0; next }
                }
                held {
                    seg[++n] = $0
                    if ($0 ~ ("^" IND "\t\t- ((LATER|NOW|DONE|CANCELED) )?\\(\\(")) last = n
                    next
                }
                { print }
                END { flush() }
            ' -v segment="$segment" -v id="$entry_id"
        fi
        ;;

    replace)
        # A projected block is written whole rather than patched: every existing
        # entry goes and the given lines take their place. With no lines the
        # block is emptied, which is the honest rendering of a day with no data.
        # A line opening with tabs is nested that many levels under the entry
        # before it. Joined on a unit separator rather than newlines: awk's -v
        # cannot carry a newline, and a journal line is a single line anyway.
        us=$'\x1f'
        lines=""
        for line in ${args[@]+"${args[@]}"}; do
            [[ -n "$lines" ]] && lines+="$us"
            lines+="$line"
        done

        require_block || exit 1
        transform '
            function emit(   n, i, a, tabs) {
                if (lines == "") return
                n = split(lines, a, SEP)
                for (i = 1; i <= n; i++) {
                    tabs = match(a[i], /^\t+/) ? RLENGTH : 0
                    print IND "\t" substr(a[i], 1, tabs) "- " substr(a[i], tabs + 1)
                }
            }
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) {
                if (!written) { emit(); written = 1 }
                inblock = 0
            }
            inblock && is_entry($0) { skip = 1; next }
            inblock && skip {
                if (is_entry($0) || is_block_end($0)) skip = 0
                else next
            }
            { print }
            END { if (inblock && !written) emit() }
        ' -v lines="$lines" -v SEP="$us"
        ;;

    mark)
        # Completion, written where the errand sits. Idempotent, so completing
        # something twice is not an error - but an entry that is not there is a
        # typo rather than a no-op, since the text is the errand's identity.
        key="${args[0]:-}"
        if [[ -z "$key" ]]; then
            echo "Usage: $(basename "$0") mark <key-or-exact-text>" >&2
            exit 1
        fi
        have_block || { printf 'Error: no %s block on %s\n' "$block" "$day" >&2; exit 1; }

        # A chore under a checkpoint. Settled before anything is written, so a
        # refusal leaves the plan as it was.
        if [[ -n "$under" ]]; then
            ensure_target || exit 1
            if ! read_target segments | awk -F'\t' -v c="$under" -v k="$key" '
                    $1 == "chore" && $3 == c && $4 == k { found = 1 }
                    END { exit !found }'; then
                refuse "$under holds no chore reading: $key"
            fi
            # A line of the segment is a chore standing alone, unless it is a
            # reference or the block of chores, whose lines are chores too.
            transform_block "Plan/Segments" '
                is_heading($0) { inblock = 1; print; next }
                inblock && is_block_end($0) { inblock = 0 }
                inblock && is_entry($0) {
                    current = entry_text($0); sub(/ .*$/, "", current)
                    in_chores = 0
                }
                inblock && !marked && current == checkpoint && index($0, IND "\t\t- ") == 1 {
                    rest = substr($0, length(IND) + 5)
                    sub(/^(LATER|NOW|DONE|CANCELED) /, "", rest)
                    in_chores = (rest == name)
                    if (!in_chores && rest == key && rest !~ /^\(\(/) { print IND "\t\t- DONE " rest; marked = 1; next }
                }
                inblock && !marked && current == checkpoint && in_chores && index($0, IND "\t\t\t- ") == 1 {
                    rest = substr($0, length(IND) + 6)
                    sub(/^(LATER|NOW|DONE|CANCELED) /, "", rest)
                    if (rest == key) { print IND "\t\t\t- DONE " rest; marked = 1; next }
                }
                { print }
            ' -v checkpoint="$under" -v key="$key" -v name="$CHORE_BLOCK"
            exit $?
        fi

        if ! "$0" list --block "$block" --date "$day" \
                ${work_file:+--work-file "$work_file"} \
             | awk -F'\t' -v k="$key" '$4 == k || $2 == k { found = 1 }
                                       END { exit !found }'; then
            printf 'Error: no entry in %s on %s: %s\n' "$block" "$day" "$key" >&2
            exit 1
        fi

        # The reference in the current segment, the first not confirmed, is
        # marked and the entry is left open. Everything is settled before
        # anything is written, so a refusal leaves the plan as it was.
        if $in_segment; then
            ensure_target || exit 1
            segments=$(read_target segments)
            [[ -n "$segments" ]] || refuse "the plan on $day has no segments"
            segment=$(awk -F'\t' '$1 == "checkpoint" && $2 != "DONE" { print $3; exit }' <<< "$segments")
            [[ -n "$segment" ]] || refuse "every segment of the day is confirmed"
            entry_id=$(read_target list | awk -F'\t' -v k="$key" '($2 == k || $4 == k) { print $6; exit }')
            if [[ -z "$entry_id" ]] || ! awk -F'\t' -v s="$segment" -v id="$entry_id" '
                    $1 == "reference" && $3 == s && $5 == id && $2 != "DONE" && $2 != "CANCELED" { found = 1 }
                    END { exit !found }' <<< "$segments"; then
                refuse "$segment holds no open reference to $key"
            fi

            transform_block "Plan/Segments" '
                is_heading($0) { inblock = 1; print; next }
                inblock && is_block_end($0) { inblock = 0 }
                inblock && is_entry($0) {
                    current = entry_text($0); sub(/ .*$/, "", current)
                }
                inblock && !marked && current == segment && index($0, IND "\t\t- ") == 1 {
                    rest = substr($0, length(IND) + 5)
                    if (rest ~ /^(DONE|CANCELED) /) { print; next }
                    sub(/^(LATER|NOW) /, "", rest)
                    if (index(rest, "((" id "))") == 1) {
                        print IND "\t\t- DONE " rest
                        marked = 1; next
                    }
                }
                { print }
            ' -v segment="$segment" -v id="$entry_id"
            exit $?
        fi

        transform '
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) { inblock = 0 }
            inblock && is_entry($0) && (entry_for_key($0, key) || entry_text($0) == key) {
                if (marker_of($0) == "DONE") { print; next }
                # An item dropped for today and then done after all is done.
                rest = entry_body($0)
                sub(/^CANCELED /, "", rest)
                print ENTRY "DONE " rest; next
            }
            { print }
        ' -v key="$key"
        ;;

    add-chore)
        text="${args[0]:-}"
        if [[ -z "$text" || -z "$under" ]]; then
            echo "Usage: $(basename "$0") add-chore <text> --checkpoint <name> [--alone]" >&2
            exit 1
        fi
        have_block || { printf 'Error: no journal on %s\n' "$day" >&2; exit 1; }
        ensure_target || exit 1

        segments=$(read_target segments)
        awk -F'\t' -v c="$under" '$1 == "checkpoint" && $3 == c { found = 1 } END { exit !found }' <<< "$segments" \
            || refuse "the plan on $day has no checkpoint $under"
        if awk -F'\t' -v c="$under" -v t="$text" '
                $1 == "chore" && $3 == c && $4 == t { found = 1 }
                END { exit !found }' <<< "$segments"; then
            $owns_copy && rm -f "$target"
            exit 0
        fi

        # The segment is held until its end is seen, since the chore goes
        # below the last chore of its block, or below everything else the
        # segment holds when the block has to be written. A chore standing
        # alone goes below the last line of the segment that is not the block,
        # with what is nested under it, or below the checkpoint and its
        # properties when there is none.
        transform_block "Plan/Segments" '
            function flush_alone(   i, at, line, owning) {
                at = 1
                for (i = 2; i <= n && index(seg[i], IND "\t  ") == 1; i++) at = i
                owning = 0
                for (i = 2; i <= n; i++) {
                    if (index(seg[i], IND "\t\t- ") == 1) {
                        line = substr(seg[i], length(IND) + 5)
                        sub(/^(LATER|NOW|DONE|CANCELED) /, "", line)
                        owning = (line != name)
                        if (owning) at = i
                    } else if (owning && i > at) {
                        at = i
                    }
                }
                for (i = 1; i <= n; i++) {
                    print seg[i]
                    if (i == at) print IND "\t\t- " text
                }
                held = 0; n = 0
            }
            function flush(   i, at, last) {
                if (!held) return
                if (alone) { flush_alone(); return }
                at = 0
                for (i = 2; i <= n; i++) {
                    line = seg[i]
                    if (index(line, IND "\t\t- ") != 1) continue
                    line = substr(line, length(IND) + 5)
                    sub(/^(LATER|NOW|DONE|CANCELED) /, "", line)
                    if (line == name) at = i
                }
                last = at
                for (i = at + 1; at && i <= n && index(seg[i], IND "\t\t\t") == 1; i++) last = i
                for (i = 1; i <= n; i++) {
                    print seg[i]
                    if (at && i == last) print IND "\t\t\t- " text
                }
                if (!at) {
                    print IND "\t\t- " name
                    print IND "\t\t\t- " text
                }
                held = 0; n = 0
            }
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) { flush(); inblock = 0 }
            inblock && is_entry($0) {
                flush()
                current = entry_text($0); sub(/ .*$/, "", current)
                if (current == checkpoint) { held = 1; n = 1; seg[1] = $0; next }
            }
            held { seg[++n] = $0; next }
            { print }
            END { flush() }
        ' -v checkpoint="$under" -v text="$text" -v name="$CHORE_BLOCK" -v alone="$($alone && echo 1 || echo 0)"
        ;;

    confirm)
        checkpoint="${args[0]:-}"
        if [[ -z "$checkpoint" ]]; then
            echo "Usage: $(basename "$0") confirm <checkpoint>" >&2
            exit 1
        fi
        have_block || { printf 'Error: no journal on %s\n' "$day" >&2; exit 1; }
        ensure_target || exit 1

        # Everything is settled before anything is written, so a refusal leaves
        # the plan as it was.
        segments=$(read_target segments)
        [[ -n "$segments" ]] || refuse "the plan on $day has no segments"
        state=$(awk -F'\t' -v c="$checkpoint" '
            $1 == "checkpoint" && $3 == c { print ($2 == "DONE" ? "confirmed" : "open"); exit }' <<< "$segments")
        [[ -n "$state" ]] || refuse "the plan on $day has no checkpoint $checkpoint"
        if [[ "$state" == "confirmed" ]]; then
            printf '%s is already confirmed\n' "$checkpoint"
            $owns_copy && rm -f "$target"
            exit 0
        fi
        first=$(awk -F'\t' '$1 == "checkpoint" && $2 != "DONE" { print $3; exit }' <<< "$segments")
        [[ "$first" == "$checkpoint" ]] || refuse "$first is confirmed before $checkpoint"

        problems=$(read_target validate)
        [[ -z "$problems" ]] || refuse "the plan is not valid" "$(sed 's/^/  /' <<< "$problems")"

        open=$(awk -F'\t' -v c="$checkpoint" '
            $1 == "chore" && $3 == c && $2 != "DONE" && $2 != "CANCELED" { print "  " $4 }' <<< "$segments"
            read_target agenda | awk -F'\t' -v c="$checkpoint" '
            $1 == c && $2 == "entry" { print "  " (($3 != "" && $4 ~ /^\[\[/) ? $3 : $4) }')
        [[ -z "$open" ]] || refuse "$checkpoint still holds open work" "$open" \
            "  decide each one: done, dropped for today, or moved to a later segment"

        transform_block "Plan/Segments" '
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) { inblock = 0 }
            inblock && is_entry($0) {
                own = 0
                name = entry_text($0); sub(/ .*$/, "", name)
                if (name == checkpoint) {
                    print ENTRY "DONE " entry_text($0)
                    print IND "\t  confirmed:: " at
                    own = 1; next
                }
            }
            inblock && own && index($0, IND "\t  confirmed:: ") == 1 { next }
            { print }
        ' -v checkpoint="$checkpoint" -v at="$(date '+%H:%M')"
        ;;

    rename)
        key="${args[0]:-}"
        new_text="${args[1]:-}"
        if [[ -z "$key" || -z "$new_text" ]]; then
            echo "Usage: $(basename "$0") rename <exact-text> <new-text>" >&2
            exit 1
        fi
        have_block || { printf 'Error: no %s block on %s\n' "$block" "$day" >&2; exit 1; }

        # A substitution on the one line, never a remove and an add: the entry
        # keeps its place, which is the prioritisation, and its subtree with it.
        # The marker is kept for the same reason - renaming says nothing about
        # whether the errand is done.
        if ! "$0" list --block "$block" --date "$day" \
                ${work_file:+--work-file "$work_file"} \
             | awk -F'\t' -v k="$key" '$4 == k { found = 1 } END { exit !found }'; then
            printf 'Error: no entry in %s on %s: %s\n' "$block" "$day" "$key" >&2
            exit 1
        fi

        transform '
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) { inblock = 0 }
            inblock && is_entry($0) && entry_text($0) == key {
                marker = marker_of($0)
                printf "%s%s%s\n", ENTRY, (marker == "" ? "" : marker " "), replacement
                next
            }
            { print }
        ' -v key="$key" -v replacement="$new_text"
        ;;

    remove)
        key="${args[0]:-}"
        if [[ -z "$key" ]]; then
            echo "Usage: $(basename "$0") remove <key-or-exact-text>" >&2
            exit 1
        fi
        have_block || exit 0

        # An entry of the scope takes its references with it, so none is left
        # pointing at nothing.
        ensure_target || exit 1
        gone_id=$(read_target list | awk -F'\t' -v k="$key" '($2 == k || $4 == k) && $6 != "" { print $6; exit }')
        [[ -n "$gone_id" ]] && more_edits=true

        # Selected by task key, or by its exact text when it has no [[page]] to
        # be keyed by. Anything indented under the entry belongs to it and goes
        # too.
        transform '
            is_heading($0) { inblock = 1; print; next }
            inblock && is_block_end($0) { inblock = 0 }
            inblock && is_entry($0) && (entry_for_key($0, key) || entry_text($0) == key) { skip = 1; next }
            inblock && skip {
                if (is_entry($0) || is_block_end($0)) skip = 0
                else next
            }
            { print }
        ' -v key="$key" || exit 1

        if $more_edits; then
            more_edits=false
            transform_block "Plan/Segments" '
                is_heading($0) { inblock = 1; print; next }
                inblock && is_block_end($0) { inblock = 0 }
                inblock && index($0, "((" id "))") && $0 ~ ("^" IND "\t\t- ") { next }
                { print }
            ' -v id="$gone_id"
        fi
        ;;

    *)
        echo "Error: unknown verb '$verb'" >&2
        sed -n '/^# Usage:/,/^#$/p' "$0" | sed 's/^# \{0,1\}//' >&2
        exit 1
        ;;
esac
