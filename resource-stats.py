"""Runs on a monitored machine over SSH and prints one JSON line of resource use every 2 seconds.

It ends by itself when the app closes the connection.
"""
import json
import os
import re
import subprocess
import time

CGROUPS = "/sys/fs/cgroup"
CORES = os.cpu_count()
containers = {}


def read(path):
    with open(path) as file:
        return file.read()


def cpu_times():
    user, nice, system, idle, iowait, irq, softirq, steal = map(int, read("/proc/stat").split()[1:9])
    busy = user + nice + system + irq + softirq + steal
    return busy, busy + idle + iowait


def sensor(*names):
    """The folder of the first hardware sensor with one of these names."""
    for entry in os.listdir("/sys/class/hwmon"):
        folder = f"/sys/class/hwmon/{entry}"
        if read(f"{folder}/name").strip() in names:
            return folder
    return None


def temperature(folder):
    return int(read(f"{folder}/temp1_input")) / 1000


def cpu_temperature():
    folder = sensor("coretemp", "k10temp")  # Intel, AMD
    return temperature(folder) if folder else None


def memory():
    values = {}
    for line in read("/proc/meminfo").splitlines():
        key, value = line.split(":")
        values[key] = int(value.split()[0]) * 1024
    return {"used": values["MemTotal"] - values["MemAvailable"], "total": values["MemTotal"]}


def gpu():
    return nvidia_gpu() or amd_gpu()


def amd_gpu():
    folder = sensor("amdgpu")
    try:
        return folder and {"percent": int(read(f"{folder}/device/gpu_busy_percent")), "temperature": temperature(folder)}
    except (OSError, ValueError):
        return None


def nvidia_gpu():
    try:
        output = subprocess.run(
            ["nvidia-smi", "--query-gpu=utilization.gpu,temperature.gpu", "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=3, check=True).stdout
        used, degrees = map(float, output.splitlines()[0].split(","))
        return {"percent": used, "temperature": degrees}
    except (OSError, ValueError, IndexError, subprocess.SubprocessError):
        return None


def network_bytes():
    for line in read("/proc/net/route").splitlines()[1:]:
        interface, destination = line.split()[:2]
        if destination == "00000000":
            folder = f"/sys/class/net/{interface}/statistics"
            return int(read(f"{folder}/rx_bytes")), int(read(f"{folder}/tx_bytes"))
    return 0, 0


def disks():
    mounts = {}
    for line in read("/proc/mounts").splitlines():
        device, mount = line.split()[:2]
        # A disk can be mounted several times; "/" is the one to name.
        if device.startswith("/dev/") and mount not in ("/boot", "/efi") and (device not in mounts or mount == "/"):
            mounts[device] = mount
    result = []
    for mount in mounts.values():
        try:
            space = os.statvfs(mount)
        except OSError:
            continue  # This user may not look at it, or the disk is gone.
        used = (space.f_blocks - space.f_bfree) * space.f_frsize
        result.append({"mount": mount, "used": used, "free": space.f_bavail * space.f_frsize})
    return result


def container_name(identifier):
    if identifier not in containers:
        containers[identifier] = identifier[:12]
        try:
            output = subprocess.run(["docker", "ps", "--no-trunc", "--format", "{{.ID}} {{.Names}}"],
                                    capture_output=True, text=True, timeout=5, check=True).stdout
            for line in output.splitlines():
                key, name = line.split(maxsplit=1)
                containers[key] = re.sub(r"-\d+$", "", name)
        except (OSError, subprocess.SubprocessError):
            pass
    return containers[identifier]


def service_name(folder):
    name = folder.rsplit(".", 1)[0].replace("\\x2d", "-")
    if name.startswith("docker-"):
        return container_name(name[len("docker-"):])
    if name.startswith("session-"):
        return "Login sessions"
    name = re.sub(r"^app-(Hyprland-)?", "", name)
    return re.sub(r"[-@][0-9a-f]{5,}$", "", name)


def services():
    """CPU time in microseconds and memory in bytes of every service and container."""
    result = {}
    for path, folders, _ in os.walk(CGROUPS):
        for folder in list(folders):
            if not folder.endswith((".service", ".scope")) or folder.startswith("user@"):
                continue
            folders.remove(folder)
            try:
                cpu = int(read(f"{path}/{folder}/cpu.stat").split()[1])
                anonymous = int(read(f"{path}/{folder}/memory.stat").split()[1])
            except (OSError, ValueError, IndexError):
                continue  # It stopped while it was being read.
            entry = result.setdefault(service_name(folder), [0, 0])
            entry[0] += cpu
            entry[1] += anonymous
    return result


def busiest(before, after, seconds):
    rows = []
    for name, (cpu, used) in after.items():
        if name in before:
            percent = max(0, cpu - before[name][0]) / (seconds * 1_000_000 * CORES) * 100
            rows.append({"name": name, "cpu": percent, "memory": used})
    return sorted(rows, key=lambda row: row["cpu"], reverse=True)[:4]


def main():
    previous = (time.monotonic(), cpu_times(), network_bytes(), services())
    time.sleep(0.5)
    while True:
        current = (time.monotonic(), cpu_times(), network_bytes(), services())
        seconds = current[0] - previous[0]
        busy, total = (now - then for now, then in zip(current[1], previous[1]))
        down, up = (max(0, now - then) / seconds for now, then in zip(current[2], previous[2]))
        print(json.dumps({
            "cpu": {"percent": 100 * busy / max(total, 1), "temperature": cpu_temperature()},
            "memory": memory(),
            "gpu": gpu(),
            "network": {"down": down, "up": up},
            "disks": disks(),
            "busiest": busiest(previous[3], current[3], seconds),
        }), flush=True)
        previous = current
        time.sleep(2)


try:
    main()
except (BrokenPipeError, KeyboardInterrupt):
    os._exit(0)
