#!/usr/bin/env bash
set -euo pipefail

MPD_ROOT="$HOME/Musique"

# rmpc injects PID (and SELECTED_SONGS / CURRENT_SONG) into ExternalCommands.
in_rmpc=false
[ -n "${PID:-}" ] && in_rmpc=true

if [ "$in_rmpc" = true ]; then
    files=${SELECTED_SONGS:-${CURRENT_SONG:-}}
else
    # From a terminal: target the song currently playing.
    files=$(rmpc song 2>/dev/null | jq -r 'if .file then .file else empty end' || true)
fi

[ -n "$files" ] || exit 0

mapfile -t songs <<< "$files"

if [ "$in_rmpc" = true ] && [ -n "${SELECTED_SONGS:-}" ]; then
    # Remove the selected/hovered song(s) from the queue via rmpc's "d" keybind.
    rmpc remote --pid "$PID" keybind d >/dev/null 2>&1 || true
else
    # Remove the currently playing song from MPD's queue.
    # mpc positions are 1-based, so use mpc's own %position% value.
    pos=$(mpc current -f '%position%' 2>/dev/null || true)
    if [ -n "$pos" ]; then
        mpc del "$pos" >/dev/null 2>&1 || true
    fi
fi

for rel in "${songs[@]}"; do
    [ -n "$rel" ] || continue
    file="$MPD_ROOT/$rel"
    [ -f "$file" ] || continue
    gio trash "$file" || true
done

rmpc update >/dev/null 2>&1 &

count=${#songs[@]}
if [ "$count" -eq 1 ]; then
    msg="Removed from queue and trashed: $(basename "${songs[0]}")"
else
    msg="$count songs removed from queue and trashed"
fi

if [ "$in_rmpc" = true ]; then
    rmpc remote --pid "$PID" status "$msg" --timeout 8000 >/dev/null 2>&1 || true
else
    command -v notify-send >/dev/null 2>&1 && notify-send "rmpc" "$msg"
fi
