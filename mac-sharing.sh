#!/bin/bash
set -euo pipefail

rex='/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex'
domain="gui/$(id -u)"
prefix=local.omarchy-workstation
lan_mouse='^/Applications/Lan Mouse.app/Contents/MacOS/lan-mouse( |$)'
microphone='^/Users/[^/]+/Applications/Omarchy Microphone\.app/Contents/MacOS/roc-send( |$)'
agents=(audio wake microphone clipboard display-activity)

loaded() {
    /bin/launchctl print "$domain/$prefix.$1" >/dev/null 2>&1
}

enable_agent() {
    local target="$domain/$prefix.$1" file="$HOME/Library/LaunchAgents/$prefix.$1.plist"
    /bin/launchctl enable "$target"
    if ! loaded "$1"; then
        /bin/launchctl bootstrap "$domain" "$file"
    fi
    loaded "$1"
}

disable_agent() {
    local target="$domain/$prefix.$1"
    /bin/launchctl disable "$target" || return
    if loaded "$1"; then
        /bin/launchctl bootout "$target"
    fi
}

stop_processes() {
    local pattern=$1
    /usr/bin/pkill -TERM -u "$(id -u)" -f "$pattern" || true
    for ((attempt=0; attempt<8; attempt++)); do
        if ! /usr/bin/pgrep -u "$(id -u)" -f "$pattern" >/dev/null; then return; fi
        sleep .1
    done
    /usr/bin/pkill -KILL -u "$(id -u)" -f "$pattern" || true
}

remote() {
    local result session block
    result=$("$rex" -S Omarchy --timeout 5s new 'Omarchy Sharing' --keep-open --json -- \
        /usr/bin/bash -c 'exec "$HOME/.local/lib/omarchy-workstation/sharing-switch.sh" "$1"' sharing-switch "$1") || return
    session=$(printf '%s' "$result" | /usr/bin/plutil -extract session_id raw -) || return
    [[ "$session" == session:* ]] || return 1
    local failed=0
    if ! block=$(printf '%s' "$result" | /usr/bin/plutil -extract initial_windows.0.block_ids.0 raw -) ||
        [[ "$block" != block:* ]]; then
        failed=1
    elif ! "$rex" -S Omarchy --timeout 5s wait -s "$session" "$block" --for 18s; then
        "$rex" -S Omarchy --timeout 5s capture -s "$session" -b "$block" --trim --unwrap >&2 || true
        failed=1
    fi
    "$rex" -S Omarchy --timeout 5s session kill "$session" >/dev/null 2>&1 || true
    return "$failed"
}

case "${1:-}" in
    on)
        remote on
        for agent in "${agents[@]}"; do enable_agent "$agent"; done
        ;;
    off)
        failed=0
        disable_agent input || failed=1
        stop_processes "$lan_mouse"
        for agent in "${agents[@]}"; do disable_agent "$agent" || failed=1; done
        stop_processes "$microphone"
        remote off || failed=1
        exit "$failed"
        ;;
    input-on)
        if ! /usr/bin/pgrep -u "$(id -u)" -f "${lan_mouse}daemon" >/dev/null; then
            /usr/bin/open -g -j -a '/Applications/Lan Mouse.app'
        fi
        ;;
    input-off)
        stop_processes "$lan_mouse"
        ;;
    *) exit 2 ;;
esac
