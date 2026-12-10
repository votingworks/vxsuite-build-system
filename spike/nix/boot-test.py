"""Boots a built image in QEMU (OVMF + swtpm), logs in on the serial console and runs checks.

usage: boot-test.py <image.raw> <workdir> [boots]
Needs qemu, OVMF, swtpm on PATH / in env (see boot-test.sh).
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

image, work = sys.argv[1], sys.argv[2]
boots = int(sys.argv[3]) if len(sys.argv) > 3 else 2
os.makedirs(work, exist_ok=True)
disk = os.path.join(work, "disk.raw")
shutil.copy(image, disk)
os.chmod(disk, 0o644)
subprocess.run(["truncate", "-s", os.environ.get("DISK_GROW", "+2G"), disk], check=True)
if os.environ.get("CORRUPT"):
    # "start:end:step": flip one byte every step bytes in [start, end)
    start, end, step = map(int, os.environ["CORRUPT"].split(":"))
    with open(disk, "r+b") as f:
        for off in range(start, end, step):
            f.seek(off)
            b = f.read(1)
            f.seek(off)
            f.write(bytes([b[0] ^ 0xFF]))
ovmf = os.environ["OVMF_FD"]
vars_ = os.path.join(work, "OVMF_VARS.fd")
shutil.copy(os.environ["OVMF_VARS"], vars_)
os.chmod(vars_, 0o644)
secure_boot = bool(os.environ.get("SECURE_BOOT"))
tpmdir = os.path.join(work, "tpm")
os.makedirs(tpmdir, exist_ok=True)

SB_CHECKS = [
    "od -An -tu1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c",
    "bootctl status 2>/dev/null | grep -iE 'secure boot|measured|stub'",
    "journalctl -k -b --no-pager -o cat | grep -iE 'secure ?boot|lockdown' | head -5",
    "cat /sys/kernel/security/lockdown",
    "systemd-analyze pcrs 7 11 2>/dev/null",
    "cat /proc/cmdline",
    "systemctl is-system-running",
    "findmnt -no SOURCE,FSTYPE /var; cryptsetup status var | head -3",
    "dmsetup status usr",
    "/vx/code/vxsuite/libs/auth/src/intermediate-scripts/compute-system-hash",
    "echo integrity > /sys/kernel/security/lockdown; cat /sys/kernel/security/lockdown; "
    "modprobe exfat; echo modprobe-rc=$?; journalctl -k -b --no-pager -o cat | tail -2",
]

CHECKS = [
    "lsblk -o NAME,SIZE,PARTLABEL,FSTYPE; journalctl -b --no-pager -o cat -u systemd-repart | tail -3",
    "ls /run/current-system/firmware | head -3; systemctl is-active sshd usbguard",
    "findmnt -no SOURCE,FSTYPE,OPTIONS /",
    "findmnt -no SOURCE,FSTYPE,OPTIONS /nix/store",
    "dmsetup status usr",
    "findmnt -no SOURCE,FSTYPE /var",
    "cryptsetup status var | head -4",
    "cat /proc/cmdline",
    "systemctl is-system-running",
    "systemctl --failed --no-legend",
    "touch /nix/store/x 2>&1; echo touch-rc=$?",
    "ls /var/marker 2>&1; date > /var/marker; cat /var/marker",
    "systemctl is-active vx-scan-backend 2>&1",
    "journalctl -u vx-scan-backend -b --no-pager -o cat | tail -n 12",
    "ss -ltnp | grep node",
    "vx-playwright-smoke 2>&1 | tail -3",
    "coredumpctl info --no-pager 2>/dev/null | grep -A6 'Stack trace of thread' | head -8",
    "ls /var/lib/vx/data/module-scan; systemctl show vx-scan-backend -p User -p StateDirectory -p ProtectSystem",
    # FIPS
    "systemctl is-active vx-fips-install; readlink -f /etc/ssl/openssl.cnf; grep install-status /vx/config/fipsmodule.cnf",
    "openssl version; openssl list -providers | grep -A3 fips",
    "echo hi | openssl dgst -sha256; echo hi | openssl dgst -md5 2>&1 | head -1",
    "ln -sf /vx/code/vxsuite/libs/auth/config/openssl.vx-tpm.cnf /vx/config/openssl.cnf; "
    "openssl list -providers | grep name; "
    "openssl genpkey -provider tpm2 -provider default -algorithm EC -pkeyopt group:P-256 -out /tmp/tpm.pem && head -1 /tmp/tpm.pem; "
    "openssl pkey -provider tpm2 -provider default -in /tmp/tpm.pem -pubout | head -2; "
    "ln -sf /etc/ssl/openssl.default.cnf /vx/config/openssl.cnf",
    # Kiosk. QEMU has no HDMI audio, so accept VxScan's switch to the HDMI profile.
    "real=$(readlink -f /vx/code/app-scripts); mkdir -p /run/vm-shim; cp $real/paplay.sh /run/vm-shim/; "
    "printf '#!/bin/sh\\ncase $1 in set-card-profile) exit 0;; esac\\nexec %s/pactl.sh \"$@\"\\n' $real > /run/vm-shim/pactl.sh; "
    "chmod 555 /run/vm-shim/pactl.sh; ln -sfn /run/vm-shim /vx/code/app-scripts; "
    "systemctl restart vx-scan-backend; sleep 30; systemctl is-active vx-scan-backend; pkill -u vx-ui -x kiosk-browser; sleep 25",
    "systemctl is-active vx-scan-frontend vx-kiosk",
    "ps -u vx-ui -o pid,args --no-headers | cut -c1-150 | grep -v sd-pam | head -6",
    "ss -ltnp | grep -E ':300[0-9]'",
    "sudo -u vx-services sudo -n /vx/code/app-scripts/pactl.sh list short sinks 2>&1 | head -3",
    "curl -s localhost:3000/ | head -c 300; echo; curl -s -o /dev/null -w '%{http_code}\\n' localhost:3000/api/getMachineConfig",
    "journalctl -b -t votingworksapp --no-pager -o cat | grep -v gl_ | cut -c1-300 | tail -15",
    "journalctl -u vx-scan-backend --since -2min --no-pager -o cat | grep -v 'scanner-state\\|cpu-metric' | cut -c1-400 | tail -8",
    "curl -s -XPOST -H 'Content-Type: application/json' -d '{}' localhost:3000/api/getMachineConfig | head -c 300; echo",
    "journalctl -u vx-kiosk -b --no-pager -o cat | tail -8",
]

if os.environ.get("CHECK_SET") == "sb":
    CHECKS = SB_CHECKS


def screendump(qmp_path, out):
    q = socket.socket(socket.AF_UNIX)
    q.connect(qmp_path)
    f = q.makefile("rw")
    f.readline()
    for cmd in ({"execute": "qmp_capabilities"},
                {"execute": "screendump", "arguments": {"filename": out, "format": "png"}}):
        f.write(json.dumps(cmd) + "\n")
        f.flush()
        print("qmp:", f.readline().strip())
    q.close()


def boot(n):
    sockdir = tempfile.mkdtemp(dir=os.environ.get("XDG_RUNTIME_DIR"))
    sock_path = os.path.join(sockdir, "serial.sock")
    tpm_sock = os.path.join(sockdir, "swtpm.sock")
    qmp_path = os.path.join(sockdir, "qmp.sock")
    for p in (sock_path, tpm_sock):
        if os.path.exists(p):
            os.unlink(p)
    swtpm = subprocess.Popen(
        ["swtpm", "socket", "--tpmstate", f"dir={tpmdir}", "--tpm2",
         "--ctrl", f"type=unixio,path={tpm_sock}"])
    while not os.path.exists(tpm_sock):
        if swtpm.poll() is not None:
            raise RuntimeError("swtpm exited")
        time.sleep(0.1)
    if os.environ.get("DISK_IF") == "nvme":
        disk_args = ["-drive", f"file={disk},format=raw,if=none,id=d0", "-device", "nvme,drive=d0,serial=vxnvme"]
    else:
        disk_args = ["-drive", f"file={disk},format=raw,if=virtio"]
    qemu = subprocess.Popen([
        "qemu-system-x86_64", "-enable-kvm", "-machine", "q35,smm=on" if secure_boot else "q35", "-cpu", os.environ.get("QEMU_CPU", "qemu64"), "-m", "4096", "-smp", "2",
        *(["-global", "driver=cfi.pflash01,property=secure,value=on"] if secure_boot else []),
        "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={ovmf}",
        "-drive", f"if=pflash,format=raw,unit=1,file={vars_}",
        *disk_args,
        "-chardev", f"socket,id=chrtpm,path={tpm_sock}",
        "-tpmdev", "emulator,id=tpm0,chardev=chrtpm", "-device", "tpm-tis,tpmdev=tpm0",
        "-nic", "none", "-display", "none", "-vga", "std",
        "-audiodev", "none,id=snd0", "-device", "ich9-intel-hda", "-device", "hda-output,audiodev=snd0",
        "-qmp", f"unix:{qmp_path},server=on,wait=off",
        "-serial", f"unix:{sock_path},server=on,wait=off",
    ])
    while not os.path.exists(sock_path):
        time.sleep(0.1)
    s = socket.socket(socket.AF_UNIX)
    s.connect(sock_path)
    s.settimeout(1)
    log = open(os.path.join(work, f"console-{n}.log"), "wb")
    buf = b""

    def wait_for(pat, timeout):
        nonlocal buf
        end = time.time() + timeout
        while time.time() < end:
            try:
                d = s.recv(65536)
                if not d:
                    break
                log.write(d)
                log.flush()
                buf += d
            except socket.timeout:
                pass
            if pat in buf:
                i = buf.index(pat) + len(pat)
                out, buf = buf[:i], buf[i:]
                return out
        raise TimeoutError(f"boot {n}: waiting for {pat!r}")

    t0 = time.time()
    reject = os.environ.get("EXPECT_REJECT")
    if reject:
        try:
            out = wait_for(reject.encode(), 120)
            print(f"boot {n}: firmware refused the image as expected after {time.time() - t0:.0f}s:")
            print(out.decode(errors="replace").strip()[-400:])
        finally:
            qemu.kill()
            swtpm.terminate()
        return
    wait_for(b"login: ", 300)
    print(f"boot {n}: login prompt after {time.time() - t0:.0f}s")
    s.sendall(b"root\n")
    wait_for(b"Password: ", 30)
    s.sendall(b"insecure\n")
    time.sleep(5)
    s.sendall(b"export PS1='READY''# '; stty -echo\n")
    wait_for(b"READY# ", 30)
    for c in CHECKS:
        s.sendall(c.encode() + b"\n")
        out = wait_for(b"READY# ", 120).decode(errors="replace").replace("READY# ", "")
        print(f"$ {c}\n{out.strip()}")
    screendump(qmp_path, os.path.join(work, f"screen-{n}.png"))
    s.sendall(b"systemctl poweroff\n")
    try:
        qemu.wait(timeout=120)
    except subprocess.TimeoutExpired:
        print(f"boot {n}: poweroff timed out, killing qemu")
        qemu.kill()
    swtpm.terminate()


for n in range(1, boots + 1):
    boot(n)
