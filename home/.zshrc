# ==============================================================
# 1. ENVIRONMENT
# ==============================================================
export EDITOR="nvim"

# PATH
export PATH="$HOME/.local/bin:$HOME/.bin:$HOME/.cargo/bin:$HOME/.atuin/bin:$HOME/.filen-cli/bin:$PATH"

# ==============================================================
# 2. HISTORY
# ==============================================================
HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=50000

setopt EXTENDED_HISTORY        # record command timestamp + duration
setopt HIST_EXPIRE_DUPS_FIRST  # evict duplicates first when history is full
setopt HIST_IGNORE_DUPS        # ignore consecutive duplicates
# setopt HIST_IGNORE_ALL_DUPS    # remove older duplicates from the whole history
setopt HIST_IGNORE_SPACE       # commands prefixed with a space are not recorded
setopt HIST_VERIFY             # show the command before running it after !!
# setopt SHARE_HISTORY           # share history across open sessions
setopt INC_APPEND_HISTORY      # write each command immediately, not on shell exit

# ==============================================================
# 3. KEYBINDINGS
# ==============================================================

# Emacs mode
# bindkey -e

# Vi mode
bindkey -v
export KEYTIMEOUT=5   # reduce the delay after Escape (default 400ms, annoying)

# Cursor changes shape depending on mode (bar in insert, block in normal)
function zle-keymap-select() {
  case $KEYMAP in
    vicmd)
      echo -ne '\e[1 q' ;;  # blinking block
    viins|main)
      echo -ne '\e[5 q' ;;  # blinking bar
  esac
}
zle -N zle-keymap-select
echo -ne '\e[5 q' # bar on shell startup

# Ctrl+A / Ctrl+E work even in vim mode (lost by default)
bindkey -M viins '^A' beginning-of-line
bindkey -M viins '^E' end-of-line

# ==============================================================
# 4. ZAP — plugin manager
# ==============================================================
[ -f "${ZAP_DIR:-$HOME/.local/share/zap}/zap.zsh" ] && source "${ZAP_DIR:-$HOME/.local/share/zap}/zap.zsh"

plug "zsh-users/zsh-completions"

# Skip the security audit (Compaudit) on each opening
autoload -Uz compinit
if [[ ! -s "$HOME/.zcompdump" ]] || [[ -n "$(find "$HOME/.zcompdump" -mtime +0 2>/dev/null)" ]]; then
  compinit
else
  compinit -C
fi
alias compinit-full='autoload -Uz compinit && compinit'

# Compiles the dump into bytecode for faster loading
if [[ -s "$HOME/.zcompdump" && (! -s "$HOME/.zcompdump.zwc" || "$HOME/.zcompdump" -nt "$HOME/.zcompdump.zwc") ]]; then
  zcompile "$HOME/.zcompdump"
fi

plug "Aloxaf/fzf-tab"
plug "zsh-users/zsh-autosuggestions"

ZSH_HIGHLIGHT_HIGHLIGHTERS=(main)
plug "zsh-users/zsh-syntax-highlighting"   # must stay the LAST plugin loaded

# ==============================================================
# 5. TOOL INTEGRATIONS
# ==============================================================
# Shell init scripts, key bindings and completions for external tools.
# Add a new tool as its own block below.
# IMPORTANT: atuin must come after the other keybinding integrations
# (it overrides Ctrl+R and the up arrow). ntfy below only registers
# precmd/preexec hooks, so it can safely load after atuin.

# Cache eval — run a command and cache its output to avoid re-running on each shell open
zsh_cache_eval() {
  local name="$1" cache="$HOME/.cache/zsh/$1.zsh"
  shift
  if [[ ! -s "$cache" ]]; then
    mkdir -p "$HOME/.cache/zsh"
    "$@" > "$cache" 2>/dev/null
    zcompile "$cache"
  fi
  source "$cache"
}
alias zsh-cache-clear='rm -rf ~/.cache/zsh && mkdir -p ~/.cache/zsh'

# starship (prompt)
zsh_cache_eval starship starship init zsh

# fnm (node version manager)
# Must run fresh every shell: the output contains a per-shell multishell path
# (caching it would share one node version across all open terminals).
eval "$(fnm env --use-on-cd --shell zsh)"

# fzf (Ctrl+T files / Ctrl+R history)
zsh_cache_eval fzf fzf --zsh

# zoxide (smart cd)
zsh_cache_eval zoxide zoxide init zsh

# bun (JS runtime + completions)
export BUN_INSTALL="$HOME/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"
[[ -s "$BUN_INSTALL/_bun" ]] && source "$BUN_INSTALL/_bun"

# pay-respects
eval "$(pay-respects zsh)"

# atuin (history UI) — after the other keybinding blocks
zsh_cache_eval atuin atuin init zsh

# ntfy — only notify for commands longer than 60 seconds
eval "$(ntfy shell-integration -L 60)"

# ==============================================================
# 6. ALIASES
# ==============================================================

# Config quick edit
alias zshrc='$EDITOR ~/.zshrc'
alias zshr='source ~/.zshrc'

# Navigation
alias ..='cd ..'
alias ...='cd ../..'

# Eza
alias ls='eza --group-directories-first --icons=auto'
alias la='eza -a --group-directories-first --icons=auto'
alias ll='eza -lah --group-directories-first --icons=auto'
alias lt='eza --tree --level=2 --icons=auto'

# Systemctl
alias sc='sudo systemctl'
alias scu='systemctl --user'

# Git
alias glog='git log --oneline --graph --decorate'
alias gst='git status'
alias gaa='git add .'
alias gcm='git commit -m'
alias gp='git push'
alias gl='git pull'
alias gb='git branch'
alias lg='lazygit'

# czkawka
alias czk="czkawka-cli"

# rmpc
alias yts='rmpc searchyt --interactive'
alias mpt='rmpc togglepause'
alias mps='rmpc stop'
alias mpn='rmpc next'
alias mpp='rmpc prev'
alias mpz='rmpc togglerepeat'
alias mpx='rmpc togglerandom'
alias mrv='rmpc volume'

# rmpc scripts (terminal, hors rmpc, sans rofi)
alias rb="$HOME/.config/rmpc/scripts/rb.py"
alias delsong="$HOME/.config/rmpc/scripts/delete-song.sh"
alias ytc="$HOME/.config/rmpc/scripts/yt-copy.sh"
alias fpc="$HOME/.config/rmpc/scripts/path-copy.sh"

# Cloud — Drive = snapshot
# One-way copy
alias gdrive-backup='rclone copy ~/Documents/ThoSync gdrive:/ThoSync --progress'

# Vault Obsidian (FIT sync)
alias obrain-fix='git -C ~/Documents/Brainsthos fetch origin && git -C ~/Documents/Brainsthos reset --hard origin/main'

# ==============================================================
# 7. USEFUL FUNCTIONS
# ==============================================================

# Yazi: provides the ability to change the current working directory when exiting Yazi
function y() {
  local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
  command yazi "$@" --cwd-file="$tmp"
  IFS= read -r -d '' cwd < "$tmp"
  [ "$cwd" != "$PWD" ] && [ -d "$cwd" ] && builtin cd -- "$cwd"
  command rm -f -- "$tmp"
}

# mkcd: create a directory and cd into it
function mkcd() {
    [[ -z "$1" ]] && return 1
    mkdir -p -- "$1" && builtin cd -- "$1"
}

# yt-dlp
function yt() {
    local output="%(title)s.%(ext)s"
    local outdir=""
    local extra_args=()
    local playlist=0
    local quality=""
    local song=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -q)       quality="$2"; shift ;;
            -s)       song=1; extra_args+=(-x -f bestaudio --embed-thumbnail --embed-metadata --convert-thumbnails jpg) ;;  # song = audio
            -p)       playlist=1; output="%(playlist_index)s-%(title)s.%(ext)s" ;;
            -c)       extra_args+=(--cookies-from-browser firefox) ;;  # cookies Firefox
            -d)       outdir="$2"; shift ;;
            *)
              local arg="${1#\'}"; arg="${arg%\'}"
              (( playlist )) || extra_args+=(--no-playlist)
              extra_args+=("$arg")
              ;;
        esac
        shift
    done

    [[ $song -eq 0 && -n "$quality" ]] && extra_args+=(-S "res:${quality}")

    if [[ -n "$outdir" ]]; then
        mkdir -p -- "$outdir"
        output="$outdir/$output"
    fi

    noglob yt-dlp -o "$output" "${extra_args[@]}"
}

# laravel
[[ -f "$HOME/.config/laravel-cli/env.sh" ]] && . "$HOME/.config/laravel-cli/env.sh"
