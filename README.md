# Omarchy Sharing

A small macOS menu bar app for a Mac that works next to an [Omarchy](https://omarchy.org) machine.

- **Sharing switch:** turns mouse, keyboard, audio, microphone and clipboard sharing on or off together.
- **Resource monitor:** shows the CPU, GPU, memory, network, free storage and busiest services of Omarchy and of any other Linux machine you add, side by side.
- **Screen sharing:** a button on each machine opens its screen in your remote desktop app.

This is an unofficial personal project. It is not affiliated with Omarchy.

## Resource monitor

The app runs `resource-stats.py` on each machine over SSH and reads one line of JSON about every 2 seconds. It connects only while the panel is open, and it installs nothing on the machines.

Each machine needs Python 3. GPU readings need an NVIDIA card with `nvidia-smi` or an AMD card, and CPU temperature needs the Intel `coretemp` or AMD `k10temp` sensor; without them the app leaves those readings out. Container names need a user who can run `docker ps`.

## Sharing switch

The switch controls services that you must already have. This repository does not set them up:

- On the Mac: [Lan Mouse](https://github.com/feschber/lan-mouse), the Rex app with a host named `Omarchy`, and the `local.omarchy-workstation.*` LaunchAgents named in `mac-sharing.sh`.
- On Omarchy: the `nwilkens.crossover` bar widget, and the services and audio devices named in `omarchy/sharing-switch.sh`. That script belongs at `~/.local/lib/omarchy-workstation/sharing-switch.sh`.
- `omarchy/display-probe.py` tells the Mac whether Omarchy has a screen that is on. It reads `OMARCHY_ADDRESS` and `MAC_ADDRESS` from its environment.

Without them, use only the resource monitor and leave the switch alone.

## Install

You need the Xcode command line tools and key-based SSH access to each machine.

```sh
cp config.example.json config.json   # then fill in your own values
./build.sh
```

`build.sh` installs the app in `~/Applications` and starts it at login.

| Setting | Meaning |
| --- | --- |
| `displayProbeAddress` | IP address where `display-probe.py` listens |
| `machines` | Machines to monitor, in the order they are shown |
| `machines[].name` | Name to show |
| `machines[].sshHost` | SSH address |
| `machines[].diskNames` | Names to show for mount points; others show their folder name |
| `machines[].screenSharing` | Optional link that the button opens, for example `rustdesk://` and the RustDesk ID or address, or `vnc://` and the address |

The Omarchy logo is a trademark, so it is not included. To use it as the menu bar icon, download `omarchy-logo.svg` from [omarchy.org/brand](https://omarchy.org/brand/) into this folder before you build. Otherwise the icon is an "O".

## Licence

[MIT](LICENSE)
