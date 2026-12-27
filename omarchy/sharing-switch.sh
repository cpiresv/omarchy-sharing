#!/usr/bin/env bash
set -euo pipefail

[[ "$(uname -s)" == Linux ]] || exit 1
case "${1:-}" in
    on|off) mode=$1 ;;
    *) exit 2 ;;
esac

export PATH=/usr/local/bin:/usr/share/omarchy/bin:/usr/bin
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
export SYSTEMD_PAGER=cat
while IFS= read -r setting; do
    export "$setting"
done < <(systemctl --user show-environment |
    grep -E '^(WAYLAND_DISPLAY|HYPRLAND_INSTANCE_SIGNATURE|DISPLAY|OMARCHY_PATH)=')

exec 9>"$XDG_RUNTIME_DIR/omarchy-sharing-switch.lock"
flock -w 5 9

widget=nwilkens.crossover
mac_sink=mac-mini-roc
mac_source=mac-mini-microphone
local_sink=alsa_output.pci-0000_00_1f.3.analog-stereo
local_source=alsa_input.pci-0000_00_1f.3.analog-stereo

set_widget() {
    for key in clipboardSync seamIndicator macKeyboard autostart; do
        [[ "$(omarchy-shell shell setBarWidget "$widget" "$key" "$1" '{"section":"right"}')" == ok ]]
    done
}

use_audio() {
    local sink=$1 source=$2 previous_sink=$3 previous_source=$4
    local sink_id source_id stream device
    sink_id=$(pactl list short sinks | awk -v name="$previous_sink" '$2 == name {print $1}')
    source_id=$(pactl list short sources | awk -v name="$previous_source" '$2 == name {print $1}')
    pactl set-default-sink "$sink"
    pactl set-default-source "$source"
    while read -r stream device _; do
        if [[ "$device" == "$sink_id" ]]; then
            pactl move-sink-input "$stream" "$sink" || true
        fi
    done < <(pactl list short sink-inputs)
    while read -r stream device _; do
        if [[ "$device" == "$source_id" ]]; then
            pactl move-source-output "$stream" "$source" || true
        fi
    done < <(pactl list short source-outputs)
    for ((attempt=0; attempt<12; attempt++)); do
        if [[ "$(pactl get-default-sink)" == "$sink" ]] &&
            { [[ "$(pactl get-default-source)" == "$source" ]] ||
                { [[ "$source" == "$local_source" ]] &&
                    pw-metadata -n default 0 default.configured.audio.source | grep -Fq "\"$source\""; }; }; then
            return 0
        fi
        sleep .15
    done
    echo "Omarchy did not select the requested audio devices." >&2
    return 1
}

if [[ "$mode" == on ]]; then
    omarchy-shell local.display-sleep status | jq -e 'has("macActive")' >/dev/null
    systemctl --user enable --now omarchy-display-activity.service omarchy-mac-mic.service
    use_audio "$mac_sink" "$mac_source" "$local_sink" "$local_source"
    set_widget true
    [[ "$(omarchy-shell "$widget" start)" == ok ]]
    for ((attempt=0; attempt<36; attempt++)); do
        if omarchy-shell "$widget" state |
            jq -e '.daemonRunning and .emulation and .clipdRunning' >/dev/null; then
            exit 0
        fi
        sleep .25
    done
    echo "Omarchy input or clipboard service did not start." >&2
    exit 1
else
    systemctl --user disable --now omarchy-display-activity.service omarchy-mac-mic.service
    omarchy-shell -q local.display-sleep exchange idle
    set_widget false
    [[ "$(omarchy-shell "$widget" stop)" == ok ]]
    shared_mouse='^/usr/local/libexec/lan-mouse-crossover --emulation-backend wlroots daemon$'
    shared_clipboard="^$HOME/.local/bin/crossover-clipd run( |\$)"
    pkill -TERM -u "$UID" -f "$shared_mouse" || true
    pkill -TERM -u "$UID" -f "$shared_clipboard" || true
    use_audio "$local_sink" "$local_source" "$mac_sink" "$mac_source"
    for ((attempt=0; attempt<12; attempt++)); do
        if ! pgrep -u "$UID" -f "$shared_mouse|$shared_clipboard" >/dev/null &&
            omarchy-shell "$widget" state |
            jq -e '(.daemonRunning or .clipdRunning) | not' >/dev/null; then
            exit 0
        fi
        sleep .25
    done
    echo "Omarchy input or clipboard service did not stop." >&2
    exit 1
fi
