#!/usr/bin/env bash
set -euo pipefail

MPD_ROOT="${RMPC_MUSIC_DIR:-$HOME/Musique}"

dry_run=false
for arg in "$@"; do
    case "$arg" in
        --dry-run)
            dry_run=true
            ;;
        -h | --help)
            echo "Usage: delete-song.sh [--dry-run]"
            echo "From a terminal: remove the currently playing song from the queue and trash its file."
            echo "From rmpc (!d): same for the selected song(s). --dry-run only prints the plan."
            exit 0
            ;;
        *)
            echo "delete-song: unknown argument: $arg" >&2
            exit 2
            ;;
    esac
done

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

report() {
    local msg="$1"
    if [ "$in_rmpc" = true ]; then
        rmpc remote --pid "$PID" status "$msg" --timeout 8000 >/dev/null 2>&1 || true
    elif command -v notify-send >/dev/null 2>&1; then
        notify-send "rmpc" "$msg" >/dev/null 2>&1 || true
    fi
}

# Terminal safety net: confirm before destroying anything. rmpc (!d) stays instant.
if [ "$dry_run" = false ] && [ "$in_rmpc" = false ] && [ -t 0 ]; then
    printf 'Remove from queue and trash:\n'
    for i in "${!songs[@]}"; do
        printf '  %s\n' "${labels[$i]}"
        printf '    %s\n' "${songs[$i]}"
    done
    read -r -p "Continue? [y/N] " reply
    case "$reply" in
        [yY] | [yY][eE][sS]) ;;
        *)
            echo "Aborted."
            exit 0
            ;;
    esac
fi

if [ "$dry_run" = false ]; then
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
    if [ "$dry_run" = true ]; then
        label=$(basename "$rel")
        for i in "${!songs[@]}"; do
            if [ "${songs[$i]}" = "$rel" ]; then
                label="${labels[$i]}"
                break
            fi
        done
        printf 'Would trash: %s\n    %s\n' "$label" "$file"
        trashed=$((trashed + 1))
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

if [ "$dry_run" = true ]; then
    printf 'Dry run: would trash %s file(s), %s missing, %s invalid\n' "$trashed" "$missing" "$failed"
    exit 0
fi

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
