#!/bin/sh
#
# The tmux pane an agent session runs in. Sourced, never executed: by
# claude_hook.sh, which reads the session's topic and title off the pane, and
# by set_window_state.sh, which marks the pane's window.
#
# The environment is not consulted: TMUX_PANE survives on the daemon that
# supervises background sessions, inherited from whichever window happened to
# start it, and every session under it would be attributed to that window.
# Two chains tie a hook to a pane and nothing else does. A foreground session,
# fresh or resumed with --resume, runs under the pane's shell, so the shell is
# an ancestor of the hook. A background session runs under the daemon, so its
# hook has no pane of its own; once it is attached, the client in the pane
# names the session on its command line, and the pane is the client's.
# Neither chain holds for an unattached background session, which gets no
# pane.
#
# A session started from inside another agent, a one-shot run from its Bash
# tool, reaches the pane through the agent that started it and owns none of
# it. The walk counts the claude processes it passes, the session's own
# included, and prints the count after the pane: a second one is the parent,
# and the pane is the parent's. Nothing in the environment tells the two
# apart, since Claude Code sets CLAUDECODE and CLAUDE_CODE_CHILD_SESSION for
# the hooks of a session started by hand as much as for a nested one.
#
# POSIX sh, so that set_window_state.sh, which runs on every tool call, stays
# sh. The walk reads one snapshot of the process table and one of the panes,
# rather than a ps per ancestor.

# Prints "<pane> <claude processes passed>" for the first pane whose shell is
# the process or one of its ancestors, or prints nothing and fails.
pane_of_process() {
    {
        tmux list-panes -a -F 'pane #{pane_pid} #{pane_id}' 2>/dev/null
        ps -axo pid=,ppid=,comm= 2>/dev/null
    } | awk -v start="$1" '
        $1 == "pane" { pane[$2] = $3; next }
        {
            parent[$1] = $2
            comm = $0
            sub(/^ *[0-9]+ +[0-9]+ +/, "", comm)
            n = split(comm, part, "/")
            name[$1] = part[n]
        }
        END {
            pid = start; agents = 0
            while (pid > 1 && (pid in parent || pid in pane)) {
                if (name[pid] == "claude") agents++
                if (pid in pane) { print pane[pid], agents; found = 1; exit }
                pid = parent[pid]
            }
            exit !found
        }'
}

# Prints "<pane> <claude processes passed>" for the session whose hook is the
# calling process, or prints nothing and fails. The session's id is needed
# only for a background session, to find the client attached to it.
session_pane() {
    _session_id="$1"
    pane_of_process $$ && return
    [ -z "$_session_id" ] && return 1
    _client=$(pgrep -f "claude (attach|--resume|-r) $(printf '%.8s' "$_session_id")" | head -1)
    [ -n "$_client" ] && pane_of_process "$_client"
}
