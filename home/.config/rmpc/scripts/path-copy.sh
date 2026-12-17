#!/usr/bin/env sh
# Copy the absolute path(s) of the current/selected rmpc song(s) to the clipboard.
#
# Usage:
#   fpc              # from a normal shell, uses `rmpc song`
#   ExternalCommand  # from rmpc, uses $SELECTED_SONGS / $CURRENT_SONG
#
# Absolute path resolution:
#   1. metadata.realuri from `rmpc song --path` when the song is a local file
#   2. <music_dir>/<relative path> otherwise (music_dir defaults to ~/Musique)
#   3. the value as-is for remote streams (http://, https://, ...)

set -u

MUSIC_DIR="${RMPC_MUSIC_DIR:-$HOME/Musique}"

files=${SELECTED_SONGS:-${CURRENT_SONG:-}}

if [ -z "$files" ]; then
    files=$(rmpc song 2>/dev/null | jq -r 'if .file then .file else empty end')
fi

[ -n "$files" ] || exit 0

report() {
    if [ -n "${PID:-}" ] && command -v rmpc >/dev/null 2>&1; then
        rmpc remote --pid "$PID" status "$1" --timeout 8000 >/dev/null 2>&1 && return 0
    fi
    if command -v notify-send >/dev/null 2>&1; then
        notify-send "Presse-papiers" "$1" >/dev/null 2>&1 || true
    fi
}

paths=$(
    printf '%s\n' "$files" | while IFS= read -r file; do
        [ -n "$file" ] || continue
        case "$file" in
            http://* | https://* | mms://* | rtsp://*)
                printf '%s\n' "$file"
                continue
                ;;
        esac
        info=$(rmpc song --path "$file" 2>/dev/null || true)
        realuri=""
        case "$info" in
            '{'*)
                realuri=$(printf '%s' "$info" | jq -r '.metadata.realuri // empty' 2>/dev/null | head -n 1)
                ;;
        esac
        if [ -n "$realuri" ]; then
            printf '%s\n' "$realuri"
        else
            printf '%s\n' "$MUSIC_DIR/$file"
        fi
    done
)

[ -n "$paths" ] || exit 0

copied=false
if [ -n "${WAYLAND_DISPLAY:-}" ] && command -v wl-copy >/dev/null 2>&1; then
    if printf '%s' "$paths" | wl-copy; then
        copied=true
    fi
fi
if [ "$copied" = false ] && command -v xclip >/dev/null 2>&1; then
    if printf '%s' "$paths" | xclip -selection clipboard; then
        copied=true
    fi
fi
if [ "$copied" = false ]; then
    echo "path-copy: failed to copy to clipboard (no working wl-copy/xclip)" >&2
    exit 1
fi

count=$(printf '%s\n' "$paths" | wc -l)

if [ "$count" -eq 1 ]; then
    message="Chemin copié : $paths"
else
    message="$count chemins copiés"
fi

report "$message"
