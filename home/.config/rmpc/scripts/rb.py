#!/usr/bin/python3

"""
rb — search onlineradiobox.com and add stations to the MPD queue.

Usage:
  rb <query>            search (5 results by default)
  rb -l N <query>       show up to N results (max 20, onlineradiobox caps a page at ~20)
  rb -c CC <query>      search within country CC (e.g. 'rb -c mg vatsy')
  rb -p <query>         add the chosen station, then start playback
  rb --rofi [query]     pick query and station in rofi, add to queue (no autoplay)

Dependencies: python3, curl, mpc (verified at startup).
The MPD connection follows $MPD_HOST / $MPD_PORT, otherwise mpc defaults.
"""

import html
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse

SEARCH_URL = "https://onlineradiobox.com/search/"
MAX_PAGE = 20  # onlineradiobox renders at most ~20 results per request
DEFAULT_LIMIT = 5
USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:126.0) Gecko/20100101 Firefox/126.0"


def die(msg):
    sys.exit(f"rb: {msg}")


def require(cmd):
    """Exit with an install hint if the command is not on the PATH."""
    if shutil.which(cmd) is None:
        die(
            f"required command '{cmd}' not found"
            f" (install it: 'apt install {cmd}' / 'dnf install {cmd}' / 'pacman -S {cmd}')"
        )


# ---------------------------------------------------------------------------
# search (onlineradiobox.com HTML)
# ---------------------------------------------------------------------------


def _attr(blob, name):
    """Return the value of an HTML attribute, or ''."""
    m = re.search(rf'\b{re.escape(name)}="([^"]*)"', blob, re.I)
    return html.unescape(m.group(1).strip()) if m else ""


def _text(blob, class_):
    """Return the text of the first element with the given class, or ''."""
    m = re.search(
        rf'class="[^"]*\b{re.escape(class_)}\b[^"]*"[^>]*>(.*?)</',
        blob,
        re.S | re.I,
    )
    if not m:
        return ""
    return html.unescape(re.sub(r"<[^>]+>", "", m.group(1)).strip())


def parse_stations(body):
    """Parse <li class="stations__station"> blocks out of an onlineradiobox page."""
    stations = []
    starts = [m.start() for m in re.finditer(r'<li class="stations__station"', body, re.I)]
    for i, a in enumerate(starts):
        b = starts[i + 1] if i + 1 < len(starts) else len(body)
        block = body[a:b]

        stream = _attr(block, "stream")
        if not stream:
            continue  # not a playable result row
        name = _attr(block, "radioName") or _text(block, "station__title__name")
        # the name attribute may contain HTML entities (e.g. &#39;)
        name = html.unescape(name)
        codec = _attr(block, "streamType") or "?"
        # country: the flag link carries the country name in its title
        cm = re.search(r'class="[^"]*\bi-flag\b[^"]*"[^>]*title="([^"]*)"', block, re.I)
        country = html.unescape(cm.group(1).strip()) if cm else ""
        # listeners: either an attribute on the play button or a metric cell
        listeners = 0
        lm = re.search(r'\blisteners="(\d+)"', block, re.I)
        if lm:
            listeners = int(lm.group(1))
        else:
            tm = re.search(r'class="i-listeners"[^>]*>\s*(\d+)', block, re.I)
            if tm:
                listeners = int(tm.group(1))

        stations.append(
            {
                "name": name,
                "country": country,
                "codec": codec,
                "bitrate": 0,  # onlineradiobox does not publish bitrate
                "listeners": listeners,
                "url": stream,
                "url_resolved": stream,
            }
        )
    return stations


def search(query, limit, country):
    params = {"q": query, "hits_per_page": str(limit)}
    if country:
        params["c"] = country
    url = f"{SEARCH_URL}?{urllib.parse.urlencode(params)}"
    r = subprocess.run(
        ["curl", "-sS", "-A", USER_AGENT, "--max-time", "15", url],
        capture_output=True,
        text=True,
    )
    if r.returncode != 0 or not r.stdout:
        die("could not reach onlineradiobox.com")
    stations = parse_stations(r.stdout)
    stations.sort(key=lambda s: s.get("listeners", 0), reverse=True)
    return stations[:limit]  # the site ignores hits_per_page; honour the requested limit here


# ---------------------------------------------------------------------------
# MPD
# ---------------------------------------------------------------------------


def mpc(*args):
    return subprocess.run(["mpc", *args], capture_output=True, text=True)


def discover_playlist_dir():
    """Return MPD's playlist directory from its config (or a default)."""
    env = os.environ.get("MPD_PLAYLIST_DIR")
    if env:
        return os.path.expanduser(env)
    xdg = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    for path in [
        os.path.join(xdg, "mpd", "mpd.conf"),
        os.path.expanduser("~/.mpdconf"),
        os.path.expanduser("~/.mpd/mpd.conf"),
        "/etc/mpd.conf",
        "/etc/mpd/mpd.conf",
    ]:
        if not os.path.isfile(path):
            continue
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                for line in f:
                    line = line.strip()
                    if not line or line.startswith("#"):
                        continue
                    m = re.match(r"^([A-Za-z_][A-Za-z0-9_-]*)\s+(.+)$", line)
                    if not m or m.group(1) != "playlist_directory":
                        continue
                    val = m.group(2).strip()
                    if val.startswith('"'):
                        val = val[1 : val.find('"', 1)]
                    else:
                        val = val.split("#", 1)[0].strip()
                    val = val.replace("%h%", os.path.expanduser("~"))
                    val = os.path.expanduser(val)
                    if not os.path.isabs(val):
                        val = os.path.join(os.path.dirname(path), val)
                    return val
        except OSError:
            continue
    return os.path.expanduser("~/.config/mpd/playlists")


def add_station(url, name, play):
    """Add the station to the queue, keeping its name when possible."""
    if name:
        # MPD derives a loaded stream's name from the #EXTINF line of a
        # playlist file, and keeps it in the queue after the stored
        # playlist is removed.
        tag = f"_rb_{int(time.time() * 1000)}_{os.getpid()}"
        path = os.path.join(discover_playlist_dir(), f"{tag}.m3u")
        try:
            with open(path, "w", encoding="utf-8") as f:
                f.write("#EXTM3U\n")
                f.write(f"#EXTINF:-1,{name}\n")
                f.write(f"{url}\n")
        except OSError as e:
            print(f"  (could not write temporary playlist: {e})")
            name = None
        if name:
            r = mpc("load", tag)
            mpc("rm", tag)
            try:
                os.remove(path)
            except OSError:
                pass
            if r.returncode == 0:
                if play:
                    mpc("play")
                return
            print("  (load failed, retrying with a plain add)")

    r = mpc("add", url)
    if r.returncode != 0:
        die(f"mpc add failed: {r.stderr.strip() or 'no response'}")
    if play:
        mpc("play")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def parse_args(argv):
    limit = DEFAULT_LIMIT
    play = False
    country = ""
    rofi = False
    positional = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("-l", "--limit"):
            i += 1
            if i >= len(argv):
                die("option -l requires a number (e.g. rb -l 15 jazz)")
            try:
                limit = int(argv[i])
            except ValueError:
                die(f"invalid limit: {argv[i]!r}")
            if limit < 1:
                die("limit must be >= 1")
            if limit > MAX_PAGE:
                print(f"  note: onlineradiobox caps results at {MAX_PAGE} per request "
                      f"(requested {limit}, using {MAX_PAGE})")
                limit = MAX_PAGE
        elif a in ("-c", "--country"):
            i += 1
            if i >= len(argv):
                die("option -c requires a country code (e.g. rb -c mg vatsy)")
            country = argv[i].strip().lower()
            if not re.fullmatch(r"[a-z]{2}", country):
                die(f"invalid country code: {argv[i]!r} (expected 2 letters, e.g. mg)")
        elif a in ("-p", "--play"):
            play = True
        elif a == "--rofi":
            rofi = True
        elif a in ("-h", "--help"):
            print(__doc__)
            sys.exit(0)
        else:
            positional.append(a)
        i += 1
    return " ".join(positional).strip(), limit, play, country, rofi


def select_station(stations):
    print(f"{len(stations)} result(s):")
    for idx, s in enumerate(stations, 1):
        country = s.get("country") or "-"
        codec = s.get("codec") or "-"
        listeners = s.get("listeners") or 0
        print(f"  {idx:>2}. {s.get('name') or '?'}  —  {country}  —  {codec}  —  {listeners} listeners")
    while True:
        try:
            raw = input("Pick a number (Enter to cancel): ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return None
        if not raw:
            return None
        try:
            n = int(raw)
        except ValueError:
            print("  invalid number")
            continue
        if 1 <= n <= len(stations):
            return stations[n - 1]
        print(f"  invalid number (1-{len(stations)})")


def rofi_prompt(prompt):
    """Ask for a text query in rofi. Empty output means cancelled."""
    r = subprocess.run(
        ["rofi", "-dmenu", "-p", prompt],
        input="",
        capture_output=True,
        text=True,
    )
    return r.stdout.strip()


def rofi_select(stations, prompt):
    """Pick a station in rofi. Returns (station, url) or None if cancelled.

    The URL is appended after a tab so it can be recovered from the chosen line.
    """
    lines = []
    for s in stations:
        name = " ".join((s.get("name") or "?").split())
        country = s.get("country") or "-"
        codec = s.get("codec") or "-"
        listeners = s.get("listeners") or 0
        url = s.get("url_resolved") or s.get("url") or ""
        lines.append(f"{name}  —  {country}  —  {codec}  —  {listeners} listeners\t{url}")
    r = subprocess.run(
        ["rofi", "-dmenu", "-p", prompt, "-no-custom"],
        input="\n".join(lines),
        capture_output=True,
        text=True,
    )
    chosen = r.stdout.strip()
    if not chosen:
        return None
    url = chosen.rsplit("\t", 1)[-1].strip()
    station = next((s for s in stations if (s.get("url_resolved") or s.get("url")) == url), None)
    return (station, url) if station else None


def notify(message):
    """rmpc status bar when launched from rmpc, desktop notification otherwise."""
    pid = os.environ.get("PID")
    if pid:
        r = subprocess.run(
            ["rmpc", "remote", "--pid", pid, "status", message, "--timeout", "8000"],
            capture_output=True,
            text=True,
        )
        if r.returncode == 0:
            return
    if shutil.which("notify-send"):
        subprocess.run(["notify-send", "rmpc", message], capture_output=True, text=True)


def main():
    query, limit, play, country, rofi_mode = parse_args(sys.argv[1:])
    require("curl")
    require("mpc")

    if rofi_mode:
        require("rofi")
        if not query:
            query = rofi_prompt("Radio search")
            if not query:
                return
        stations = search(query, limit, country)
        if not stations:
            notify(f"rb: no results for {query!r}")
            return
        picked = rofi_select(stations, "Station")
        if not picked:
            return
        station, url = picked
        name = " ".join((station.get("name") or "").split())
        add_station(url, name, play)
        notify(f"Added: {name or url}")
        return

    if not query:
        try:
            query = input("Search radio: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            sys.exit(130)
        if not query:
            die("empty query")

    stations = search(query, limit, country)
    if not stations:
        die(f"no results for {query!r}" + (f" in country '{country}'" if country else ""))

    s = select_station(stations)
    if s is None:
        return

    url = s.get("url_resolved") or s.get("url")
    name = " ".join((s.get("name") or "").split())
    if not url:
        die("station has no usable url")

    add_station(url, name, play)
    print(f"Added: {name}" if name else f"Added: {url}")


if __name__ == "__main__":
    main()
