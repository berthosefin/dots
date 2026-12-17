#!/usr/bin/env sh
# Copy the YouTube link(s) of the current/selected rmpc song(s) to the clipboard.
#
# Usage:
#   ytc              # from a normal shell, uses `rmpc song`
#   ExternalCommand  # from rmpc, uses $SELECTED_SONGS / $CURRENT_SONG
#
# Cache layout: <music_dir>/rmpc/cache/youtube/<youtube-id>.<ext>
# so the URL is simply https://youtu.be/<youtube-id>. Songs outside that
# cache have no derivable link and are skipped instead of inventing one
# from their filename.

set -u

files=${SELECTED_SONGS:-${CURRENT_SONG:-}}

if [ -z "$files" ]; then
    files=$(rmpc song 2>/dev/null | jq -r 'if .file then .file else empty end')
fi

[ -n "$files" ] || exit 0

urls=$(
    printf '%s\n' "$files" | while IFS= read -r file; do
        [ -n "$file" ] || continue
        case "$file" in
            *"rmpc/cache/youtube/"*)
                name=${file##*/}
                printf 'https://youtu.be/%s\n' "${name%.*}"
                ;;
        esac
    done
)
skipped=$(printf '%s\n' "$files" | grep -cv 'rmpc/cache/youtube/' || true)
case "$skipped" in
    '' | *[!0-9]*) skipped=0 ;;
esac

report() {
    if [ -n "${PID:-}" ] && command -v rmpc >/dev/null 2>&1; then
        rmpc remote --pid "$PID" status "$1" --timeout 8000 >/dev/null 2>&1 && return 0
    fi
    if command -v notify-send >/dev/null 2>&1; then
        notify-send "Presse-papiers" "$1" >/dev/null 2>&1 || true
    fi
}

if [ -z "$urls" ]; then
    report "Aucun lien YouTube copié : pas un téléchargement YouTube de rmpc"
    exit 0
fi

copied=false
if [ -n "${WAYLAND_DISPLAY:-}" ] && command -v wl-copy >/dev/null 2>&1; then
    if printf '%s' "$urls" | wl-copy; then
        copied=true
    fi
fi
if [ "$copied" = false ] && command -v xclip >/dev/null 2>&1; then
    if printf '%s' "$urls" | xclip -selection clipboard; then
        copied=true
    fi
fi
if [ "$copied" = false ]; then
    echo "yt-copy: failed to copy to clipboard (no working wl-copy/xclip)" >&2
    exit 1
fi

count=$(printf '%s\n' "$urls" | wc -l)

if [ "$count" -eq 1 ]; then
    message="Lien YouTube copié : $urls"
else
    message="$count liens YouTube copiés"
fi
if [ "$skipped" -gt 0 ]; then
    message="$message ($skipped hors cache YouTube ignoré(s))"
fi

report "$message"
