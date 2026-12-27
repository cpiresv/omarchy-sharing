# Omarchy Sharing

A small macOS menu bar app for a Mac that works next to an [Omarchy](https://omarchy.org) machine.

- **Sharing switch:** turns mouse, keyboard, audio, microphone and clipboard sharing on or off together.
- **Resource monitor:** shows Omarchy's CPU, GPU, memory, network, free storage and busiest services.

This is an unofficial personal project. It is not affiliated with Omarchy.

## Resource monitor

The app runs `resource-stats.py` on Omarchy over SSH and reads one line of JSON about every 2 seconds. It connects only while the panel is open, and it installs nothing on Omarchy.

Omarchy needs Python 3. GPU readings need an NVIDIA card with `nvidia-smi`, and CPU temperature needs the Intel `coretemp` sensor; without them the app leaves those readings out. Container names need a user who can run `docker ps`.

## Sharing switch

The switch controls services that you must already have. This repository does not set them up:

- On the Mac: [Lan Mouse](https://github.com/feschber/lan-mouse), the Rex app with a host named `Omarchy`, and the `local.omarchy-workstation.*` LaunchAgents named in `mac-sharing.sh`.
- On Omarchy: the `nwilkens.crossover` bar widget, and the services and audio devices named in `omarchy/sharing-switch.sh`. That script belongs at `~/.local/lib/omarchy-workstation/sharing-switch.sh`.
- `omarchy/display-probe.py` tells the Mac whether Omarchy has a screen that is on. It reads `OMARCHY_ADDRESS` and `MAC_ADDRESS` from its environment.

Without them, use only the resource monitor and leave the switch alone.

## Install

You need the Xcode command line tools and key-based SSH access to Omarchy.

```sh
cp config.example.json config.json   # then fill in your own values
./build.sh
```

`build.sh` installs the app in `~/Applications` and starts it at login.

| Setting | Meaning |
| --- | --- |
| `sshHost` | SSH address of Omarchy |
| `displayProbeAddress` | IP address where `display-probe.py` listens |
| `diskNames` | Names to show for mount points; others show their folder name |

The Omarchy logo is a trademark, so it is not included. To use it as the menu bar icon, download `omarchy-logo.svg` from [omarchy.org/brand](https://omarchy.org/brand/) into this folder before you build. Otherwise the icon is an "O".

## Licence

[MIT](LICENSE)
