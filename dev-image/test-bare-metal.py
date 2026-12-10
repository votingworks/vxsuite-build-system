"""Bare-metal install test: writes an image to a simulated 40G USB stick, boots it with UEFI
Secure Boot, runs vxdev-install-to-disk onto a blank NVMe disk, then boots that disk alone with
UEFI (fresh NVRAM, so the fallback boot path is used) and with legacy BIOS.

usage: test-bare-metal.py <image.qcow2> <workdir> <OVMFFull FV dir>
"""
import base64
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

image, work, fv = sys.argv[1:4]
os.makedirs(work, exist_ok=True)
usb, nvme = os.path.join(work, "usb.raw"), os.path.join(work, "nvme.qcow2")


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
            if "error" in msg:
                raise RuntimeError(f"{cmd}: {msg['error']}")
            if "return" in msg:
                return msg["return"]


class Machine:
    def __init__(self, name, disks, firmware):
        self.name = name
        sock = tempfile.mkdtemp(dir=os.environ.get("XDG_RUNTIME_DIR"))
        self.qmp_path, self.qga_path = f"{sock}/qmp", f"{sock}/qga"
        args = ["qemu-system-x86_64", "-enable-kvm", "-cpu", "host", "-smp", "4", "-m", "6G",
                "-display", "none", "-device", "virtio-vga", "-nic", "user,model=e1000e",
                "-serial", f"file:{work}/{name}.serial.log",
                "-qmp", f"unix:{self.qmp_path},server=on,wait=off",
                "-device", "virtio-serial",
                "-chardev", f"socket,path={self.qga_path},server=on,wait=off,id=qga0",
                "-device", "virtserialport,chardev=qga0,name=org.qemu.guest_agent.0",
                "-device", "qemu-xhci"]
        if firmware == "uefi-sb":
            vars_path = f"{work}/{name}.vars.fd"
            shutil.copyfile(f"{fv}/OVMF_VARS.ms.fd", vars_path)
            os.chmod(vars_path, 0o644)
            args += ["-machine", "q35,smm=on", "-global", "driver=cfi.pflash01,property=secure,value=on",
                     "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={fv}/OVMF_CODE.ms.fd",
                     "-drive", f"if=pflash,format=raw,unit=1,file={vars_path}"]
        else:
            args += ["-machine", "q35"]
        for i, (kind, path, fmt) in enumerate(disks):
            args += ["-drive", f"if=none,id=d{i},file={path},format={fmt}"]
            args += ["-device", "usb-storage,drive=d%d,bootindex=%d" % (i, i) if kind == "usb"
                     else "nvme,drive=d%d,serial=vxdevnvme,bootindex=%d" % (i, i)]
        self.proc = subprocess.Popen(args)
        self.qmp = Channel(self.qmp_path, qmp=True)
        self.t0 = time.time()
        self.qga = None

    def wait_agent(self, timeout=420):
        while time.time() < self.t0 + timeout:
            if self.proc.poll() is not None:
                raise RuntimeError(f"{self.name}: QEMU exited")
            try:
                ch = Channel(self.qga_path, qmp=False)
                ch.call("guest-sync", timeout=5, id=1)
                self.qga = ch
                print(f"[{self.name}] guest agent up after {time.time() - self.t0:.0f}s", flush=True)
                return
            except (OSError, RuntimeError, ValueError, socket.timeout):
                time.sleep(3)
        raise TimeoutError(f"{self.name}: guest agent never answered")

    def sh(self, cmd, timeout=180):
        r = self.qga.call("guest-exec", path="/bin/sh", arg=["-c", cmd], **{"capture-output": True})
        end = time.time() + timeout
        while time.time() < end:
            st = self.qga.call("guest-exec-status", pid=r["pid"])
            if st.get("exited"):
                out = base64.b64decode(st.get("out-data", "")).decode(errors="replace")
                out += base64.b64decode(st.get("err-data", "")).decode(errors="replace")
                print(f"[{self.name}] $ {cmd}\n{out.strip()}\n[exit {st.get('exitcode')}]", flush=True)
                return st.get("exitcode"), out
            time.sleep(2)
        raise TimeoutError(cmd)

    def screenshot(self, name):
        self.qmp.call("screendump", filename=f"{work}/{name}", format="png")

    def stop(self):
        try:
            self.qmp.call("system_powerdown")
            self.proc.wait(timeout=120)
        except Exception:
            self.proc.kill()
            self.proc.wait()


CHECKS = ("systemctl is-system-running; systemctl --failed --no-legend; findmnt -no SOURCE,SIZE /; "
          "lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS; nmcli -t -f DEVICE,STATE device; "
          "od -An -tx1 -j4 /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null || echo no-efi; "
          "loginctl list-sessions --no-legend")

subprocess.run(["qemu-img", "convert", "-O", "raw", image, usb], check=True)
os.truncate(usb, 40 << 30)
subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", nvme, "60G"], check=True)

m = Machine("usb", [("usb", usb, "raw"), ("nvme", nvme, "qcow2")], "uefi-sb")
try:
    m.wait_agent()
    time.sleep(20)
    m.sh(CHECKS)
    m.screenshot("usb-desktop.png")
    code, _ = m.sh("vxdev-install-to-disk /dev/nvme0n1 --yes 2>&1 | grep -v '^ ' | tail -40", timeout=3600)
finally:
    m.stop()

for fw in ("uefi-sb", "bios"):
    m = Machine(f"nvme-{fw}", [("nvme", nvme, "qcow2")], fw)
    try:
        m.wait_agent()
        time.sleep(20)
        m.sh(CHECKS)
        m.screenshot(f"nvme-{fw}-desktop.png")
    finally:
        m.stop()
