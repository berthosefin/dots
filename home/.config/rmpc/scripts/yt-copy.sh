#!/usr/bin/env sh
# Copy the YouTube link(s) of the current/selected rmpc song(s) to the clipboard.
#
# Usage:
#   ytc              # from a normal shell, uses `rmpc song`
#   ExternalCommand  # from rmpc, uses $SELECTED_SONGS / $CURRENT_SONG
#
# Cache layout: <music_dir>/rmpc/cache/youtube/<youtube-id>.<ext>
# so the URL is simply https://youtu.be/<youtube-id>

set -u

files=${SELECTED_SONGS:-${CURRENT_SONG:-}}

if [ -z "$files" ]; then
    files=$(rmpc song 2>/dev/null | jq -r 'if .file then .file else empty end')
fi

[ -n "$files" ] || exit 0

urls=$(
    printf '%s\n' "$files" | while IFS= read -r file; do
        [ -n "$file" ] || continue
        name=${file##*/}
        printf 'https://youtu.be/%s\n' "${name%.*}"
    done
)

[ -n "$urls" ] || exit 0

if [ -n "${WAYLAND_DISPLAY:-}" ] && command -v wl-copy >/dev/null 2>&1; then
    printf '%s' "$urls" | wl-copy
elif command -v xclip >/dev/null 2>&1; then
    printf '%s' "$urls" | xclip -selection clipboard
else
    echo "yt-copy: neither wl-copy (Wayland) nor xclip found" >&2
    exit 1
fi

count=$(printf '%s\n' "$urls" | wc -l)

if [ "$count" -eq 1 ]; then
    message="Lien YouTube copié : $urls"
else
    message="$count liens YouTube copiés"
fi

if [ -n "${PID:-}" ] && command -v rmpc >/dev/null 2>&1; then
    rmpc remote --pid "$PID" status "$message" --timeout 8000 >/dev/null 2>&1 && exit 0
fi

command -v notify-send >/dev/null 2>&1 && notify-send "Presse-papiers" "$message"
