#!/usr/bin/env bash
set -euo pipefail

MPD_ROOT="${RMPC_MUSIC_DIR:-$HOME/Musique}"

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

# Display labels: song title when available, filename otherwise.
declare -a labels=()
for rel in "${songs[@]}"; do
    label=""
    if [ -n "$rel" ]; then
        info=$(rmpc song --path "$rel" 2>/dev/null || true)
        case "$info" in
            '{'*)
                label=$(printf '%s' "$info" | jq -r '.metadata.title // empty' 2>/dev/null | head -n 1 | tr '\n\r' '  ' | sed 's/[[:space:]]*$//' || true)
                ;;
        esac
        [ -n "$label" ] || label=$(basename "$rel")
    fi
    labels+=("$label")
done

# Feedback goes where the user is looking: rmpc status bar inside rmpc,
# plain stdout in a terminal (no desktop notification). No confirmation
# prompt anywhere: the operation is reversible via the trash.
report() {
    local msg="$1"
    if [ "$in_rmpc" = true ]; then
        rmpc remote --pid "$PID" status "$msg" --timeout 8000 >/dev/null 2>&1 || true
    else
        printf '%s\n' "$msg"
    fi
}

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

trashed=0
failed=0
missing=0
declare -A update_paths=()

for rel in "${songs[@]}"; do
    [ -n "$rel" ] || continue
    case "$rel" in
        /* | ../* | */../* | .. | */..)
            failed=$((failed + 1))
            continue
            ;;
    esac
    file="$MPD_ROOT/$rel"
    if [ ! -f "$file" ]; then
        missing=$((missing + 1))
        continue
    fi
    if gio trash "$file"; then
        trashed=$((trashed + 1))
        dir=$(dirname "$rel")
        if [ "$dir" = "." ]; then
            update_paths["$rel"]=1
        else
            update_paths["$dir"]=1
        fi
    else
        failed=$((failed + 1))
    fi
done

# Targeted MPD updates only for the affected paths, not a full rescan.
if [ "$trashed" -gt 0 ]; then
    for path in "${!update_paths[@]}"; do
        rmpc update "$path" >/dev/null 2>&1 &
    done
fi

if [ "$trashed" -eq 1 ] && [ "$failed" -eq 0 ] && [ "$missing" -eq 0 ]; then
    msg="Removed from queue and trashed: ${labels[0]}"
elif [ "$trashed" -gt 0 ] && [ "$failed" -eq 0 ] && [ "$missing" -eq 0 ]; then
    msg="$trashed songs removed from queue and trashed"
else
    msg="Trashed $trashed file(s), $failed failed, $missing missing"
fi

report "$msg"
