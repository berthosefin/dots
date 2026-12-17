#!/usr/bin/env bash
# Open rmpc's command mode (:) pre-filled with `searchyt --interactive `,
# so only the query and Enter are left to type.
#
# Why not run searchyt directly from an ExternalCommand: the interactive
# picker needs a real terminal ("stdout failed not terminal"). Emulating
# keystrokes keeps everything inside the running rmpc TUI instead.
#
# Meant to be run from an rmpc ExternalCommand (uses the injected $PID).

set -u

[ -n "${PID:-}" ] || exit 0

text='searchyt --interactive '

rmpc remote --pid "$PID" keybind ':' >/dev/null 2>&1 || exit 0
# Give the UI a beat to enter command mode before typing into it.
sleep 0.05

i=0
while [ "$i" -lt "${#text}" ]; do
    c=${text:i:1}
    i=$((i + 1))
    if [ "$c" = " " ]; then
        key='<Space>'
    else
        key=$c
    fi
    rmpc remote --pid "$PID" keybind "$key" >/dev/null 2>&1
done
