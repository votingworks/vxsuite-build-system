"""Smoke test for a VxDev image: boots it headless (changes discarded), waits for the desktop
and launcher, launches an app through the launcher's API, and saves screenshots.

usage: test.py <image.qcow2> <workdir> [ref] [app]      (defaults: main scan)
Needs qemu-system-x86_64 on PATH (see test.sh).
"""
import base64
import json
import os
import socket
import subprocess
import sys
import tempfile
import time

image, work = sys.argv[1], sys.argv[2]
ref = sys.argv[3] if len(sys.argv) > 3 else "main"
app = sys.argv[4] if len(sys.argv) > 4 else "scan"
os.makedirs(work, exist_ok=True)
sockdir = tempfile.mkdtemp(dir=os.environ.get("XDG_RUNTIME_DIR"))
qmp_path, qga_path = os.path.join(sockdir, "qmp.sock"), os.path.join(sockdir, "qga.sock")

qemu = subprocess.Popen([
    "qemu-system-x86_64", "-enable-kvm", "-machine", "q35", "-cpu", "host", "-smp", "6", "-m", "8G",
    "-drive", f"file={image},if=virtio,snapshot={'off' if os.environ.get('VXDEV_TEST_PERSIST') else 'on'}",
    *(["-drive", f"if=pflash,format=raw,readonly=on,file={os.environ['VXDEV_TEST_OVMF']}"]
      if os.environ.get("VXDEV_TEST_OVMF") else []),
    "-nic", "user,model=virtio-net-pci", "-display", "none", "-device", "virtio-vga",
    "-audiodev", "none,id=snd0", "-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0",
    "-qmp", f"unix:{qmp_path},server=on,wait=off",
    "-device", "virtio-serial", "-chardev", f"socket,path={qga_path},server=on,wait=off,id=qga0",
    "-device", "virtserialport,chardev=qga0,name=org.qemu.guest_agent.0",
    "-serial", f"file:{os.path.join(work, 'serial.log')}",
])


class Channel:
    def __init__(self, path, qmp):
        while not os.path.exists(path):
            time.sleep(0.2)
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(path)
        self.f = self.s.makefile("rw")
        if qmp:
            self.f.readline()
            self.call("qmp_capabilities")

    def call(self, cmd, timeout=30, **args):
        self.s.settimeout(timeout)
        self.f.write(json.dumps({"execute": cmd, **({"arguments": args} if args else {})}) + "\n")
        self.f.flush()
        while True:
            msg = json.loads(self.f.readline())
            if "return" in msg or "error" in msg:
                if "error" in msg:
                    raise RuntimeError(f"{cmd}: {msg['error']}")
                return msg["return"]


qmp = Channel(qmp_path, qmp=True)


def screenshot(name):
    path = os.path.join(work, name)
    qmp.call("screendump", filename=path, format="png")
    print(f"screenshot: {path}", flush=True)


def connect_agent(deadline):
    while time.time() < deadline:
        try:
            ch = Channel(qga_path, qmp=False)
            ch.call("guest-sync", timeout=5, id=4242)
            return ch
        except (OSError, RuntimeError, ValueError, socket.timeout):
            time.sleep(3)
    raise TimeoutError("guest agent never answered")


def sh(cmd, timeout=120):
    r = qga.call("guest-exec", path="/bin/sh", arg=["-c", cmd], **{"capture-output": True})
    end = time.time() + timeout
    while time.time() < end:
        st = qga.call("guest-exec-status", pid=r["pid"])
        if st.get("exited"):
            out = base64.b64decode(st.get("out-data", "")).decode(errors="replace")
            err = base64.b64decode(st.get("err-data", "")).decode(errors="replace")
            return st.get("exitcode"), out + err
        time.sleep(1)
    raise TimeoutError(cmd)


def launcher(path, body=None):
    data = "" if body is None else f"-X POST -H 'Content-Type: application/json' -d '{json.dumps(body)}'"
    code, out = sh(f"curl -sf {data} http://127.0.0.1:4567{path}")
    return json.loads(out) if code == 0 else None


try:
    t0 = time.time()
    qga = connect_agent(t0 + 300)
    print(f"guest agent up after {time.time() - t0:.0f}s", flush=True)
    for c in ["cat /etc/vxdev-release", "systemctl is-system-running",
              "runuser -l vx -c 'cd ~/code/vxsuite && git log -1 --oneline && vx-toolchain env'",
              "runuser -l vx -c 'eval \"$(vx-toolchain env)\"; node --version; pnpm --version; rustc --version; code --version | head -1'",
              "systemctl --failed --no-legend",
              "runuser -l vx -c 'nix --version; nix run nixpkgs#hello'",
              "stat -c '%A %U %n' /home/vx/.config /home/vx/.config/xfce4",
              "loginctl list-sessions --no-legend",
              "df -h / | tail -1; journalctl -b -u vxdev-growroot --no-pager -o cat | tail -3",
              "nmcli -t -f DEVICE,TYPE,STATE device; id vx; ls /etc/udev/rules.d",
              "dpkg-query -W kiosk-browser postgresql-16 code",
              "runuser -l vx -c 'git -C ~/code/vxsuite-complete-system log -1 --oneline; git -C ~/code/kiosk-browser log -1 --oneline'"]:
        print(f"$ {c}\n{sh(c)[1].strip()}", flush=True)

    state = None
    while time.time() < t0 + 300 and state is None:
        time.sleep(5)
        state = launcher("/api/state")
    if state is None:
        raise TimeoutError("launcher API never came up")
    print(f"launcher up after {time.time() - t0:.0f}s; repo at {state['repo'].get('describe')}", flush=True)
    time.sleep(15)
    screenshot("1-desktop.png")
    print(sh("pgrep -u vx -a chromium | cut -c1-160 | head -3")[1], flush=True)

    print(f"launching {app} at {ref}", flush=True)
    if os.environ.get("VXDEV_TEST_PRE"):
        print(sh(os.environ["VXDEV_TEST_PRE"], timeout=600)[1], flush=True)
    deskpro = bool(os.environ.get("VXDEV_TEST_DESKPRO"))
    if deskpro:
        print(sh("ls -la /opt/inotec/scamaxusb3 /opt/inotec/scamaxusb3/lib; runuser -l vx -c 'eval \"$(vx-toolchain env)\" && cd ~/code/vxsuite/libs/deskpro-scanner && pnpm diag probe'", timeout=600)[1], flush=True)
    launcher("/api/launch", {"ref": ref, "app": app, "open": True, "deskpro": deskpro})
    last_step = None
    while True:
        time.sleep(10)
        job = launcher("/api/state")["job"]
        if job["step"] != last_step:
            print(f"  {time.time() - t0:.0f}s step={job['step']} status={job['status']}", flush=True)
            last_step = job["step"]
            screenshot(f"2-step-{job['step']}.png")
        if job["status"] in ("ready", "failed", "stopped"):
            break
        if time.time() - t0 > 3600:
            raise TimeoutError("app never became ready")
    log = launcher("/api/log?since=0")
    with open(os.path.join(work, "launcher.log"), "w") as f:
        f.write("\n".join(log["lines"]))
    print("\n".join(log["lines"][-25:]))
    print(f"result: {job['status']}", flush=True)
    if job["status"] == "ready":
        time.sleep(25)
        screenshot("3-app.png")
        print(sh("curl -s -o /dev/null -w '%{http_code}\\n' http://localhost:3000/")[1].strip(), flush=True)
        print("kiosk-browser:", sh("pgrep -u vx -a kiosk-browser | head -1 | cut -c1-160")[1].strip(), flush=True)
    launcher("/api/stop", {})
finally:
    try:
        qmp.call("quit")
    except Exception:
        qemu.kill()
    qemu.wait()
