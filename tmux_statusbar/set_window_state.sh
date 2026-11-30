#!/bin/sh

# Records the state of a long-running process on the tmux window it runs in,
# so the status bar can mark which window is busy and which one wants you.
#
# Not specific to any tool: coding agents drive it from their hooks, but any
# wrapper script around slow work can call it too. The state is stored as a
# window-scoped user option, which the Tokyo Night theme renders in
# window-status-format and in choose-tree, and which Tell-Tale reads
# for its menu-bar marker and its Waiting list.
#
# Usage: set_window_state.sh busy|waiting|clear|seen|toggle [target-pane]
#
# busy, waiting and clear say what the process is doing, and are what hooks
# call. seen and toggle are Miki's side of it: seen is called by tmux when a
# window is switched to, and takes a waiting marker off once the window has
# stayed in view; toggle is the key binding, which takes any marker off and
# puts a waiting one on a window that carries none.
#
# The target defaults to the pane the calling process runs in, which is what
# hooks want. Key bindings pass #{pane_id} explicitly, since run-shell runs
# in no pane.

state="$1"
target="$2"

# Claude Code's hooks hand the session in on stdin, as a JSON object with
# "transcript_path" and "session_id". A key binding or a wrapper hands nothing
# in. The session's id is the transcript's name, as claude_hook.sh takes it,
# since the input's is a fresh one on every resume.
input=""
if [ ! -t 0 ] && [ "$1" != "seen" ] && [ "$1" != "toggle" ]; then
    input=$(cat)
fi
transcript=$(printf '%s' "$input" | sed -n 's/.*"transcript_path":"\([^"]*\)".*/\1/p' | head -1)
session_id=$(printf '%s' "$input" | sed -n 's/.*"session_id":"\([^"]*\)".*/\1/p' | head -1)
[ -n "$transcript" ] && session_id=$(basename "$transcript" .jsonl)

# Without a target, the pane is found as claude_hook.sh finds it, never read
# off TMUX_PANE: a background session inherits that from the daemon, which
# names the window the daemon started from, not the session's. An unattached
# background session has no pane and marks nothing. Neither does a session
# started from inside another agent, which would mark the parent's window,
# and at its end clear the parent's marker and transcript.
if [ -z "$target" ]; then
    . "$(dirname "$0")/../agent_sessions/session_pane.sh"
    found=$(session_pane "$session_id") || exit 0
    target="${found% *}"
    [ "${found#* }" -gt 1 ] && exit 0
fi

# Outside tmux there is no window to mark.
[ -z "$target" ] && exit 0

# How long a window has to stay in view before switching to it counts as
# having seen it. Cycling past a window on the way to another one is shorter
# than this, so the windows passed through keep their markers.
SEEN_DELAY=2

# Whether Miki is looking at the target's window. The marker belongs to the
# window, so which of its panes is active does not matter here.
window_in_view() {
    [ "$(tmux display-message -p -t "$target" \
        '#{&&:#{window_active},#{session_attached}}' 2>/dev/null)" = "1" ]
}

# Set by toggle, which marks a window Miki is looking at on purpose.
keep_in_view=""

case "$state" in
    seen)
        # Only a waiting marker is an acknowledgement to give. A busy one
        # says the process is still running, whoever looks at it.
        sleep "$SEEN_DELAY"
        window_in_view || exit 0
        [ "$(tmux show-option -qvw -t "$target" @window_state 2>/dev/null)" = "waiting" ] || exit 0
        state="dismiss"
        ;;
    toggle)
        case "$(tmux show-option -qvw -t "$target" @window_state 2>/dev/null)" in
            busy | waiting) state="dismiss" ;;
            *)
                state="waiting"
                keep_in_view=1
                ;;
        esac
        ;;
esac

# The window carries the session's transcript path as a user option beside
# the state, so the discussion view can read what the session says and does,
# the way it reads @window_state. Only the end of the session, "clear", takes
# it off the window; a key binding or a wrapper hands nothing in and leaves it
# as it is. The argument is read rather than $state, which a watched pane
# turns from waiting into clear below.
if [ "$1" = "clear" ]; then
    tmux set-option -uw -t "$target" @claude_transcript 2>/dev/null
elif [ -n "$transcript" ]; then
    tmux set-option -w -t "$target" @claude_transcript "$transcript" 2>/dev/null
fi

# Being asked for attention while Miki is already looking at the pane is not
# worth a marker - he can see it. Treat that as "seen" and clear instead, so
# a finished turn in the focused pane does not leave a red window behind.
if [ "$state" = "waiting" ] && [ -z "$keep_in_view" ]; then
    watched=$(tmux display-message -p -t "$target" \
        '#{&&:#{pane_active},#{&&:#{window_active},#{session_attached}}}' 2>/dev/null)
    [ "$watched" = "1" ] && state="clear"
fi

# What the window carries now, so the nudge below can fire on changes only.
# Anything that is not one of the two known states counts as no state.
previous=$(tmux show-option -qvw -t "$target" @window_state 2>/dev/null)
case "$previous" in busy | waiting) ;; *) previous="" ;; esac

case "$state" in
    busy)
        tmux set-option -w -t "$target" @window_state busy 2>/dev/null
        # The busy marker animates, which needs a process pushing frames.
        # run-shell -b hands it to the tmux server, so it outlives the hook
        # that called this. Starting a second one is a no-op.
        tmux run-shell -b "$(dirname "$0")/spin_window_state.sh" 2>/dev/null
        ;;
    waiting)
        tmux set-option -w -t "$target" @window_state waiting 2>/dev/null
        ;;
    *)
        # Anything else, including no argument, clears the marker. Taking
        # the marker off as seen or toggled lands here too, and leaves the
        # transcript path on the window, since the session goes on.
        tmux set-option -uw -t "$target" @window_state 2>/dev/null
        state=""
        ;;
esac

# The status bar reads the option itself, so it needs no telling. Surfaces
# outside tmux do: Tell-Tale's menu-bar marker polls, and a poll interval
# long enough to be cheap is also long enough to show a window as waiting
# after the wait ended. So push the change to it.
#
# Only on an actual transition. The busy path fires on every tool call of
# every agent, and waking Raycast that often to say nothing changed would
# cost more than the marker is worth. The interval still covers a nudge that
# does not land - Raycast being closed, the extension not installed - so
# failing here is not worth noticing.
if [ "$state" != "$previous" ]; then
    open -g "raycast://extensions/miki/telltale/status?launchType=background" 2>/dev/null
fi

exit 0
