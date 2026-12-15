#!/usr/bin/env python3
"""VxDev launcher: a local web UI for building and running a VxSuite app at any ref.

Runs `vxdev-run <ref> <app>` (checkout, toolchain, install, build, dev servers), streams its
output, and opens the app (in kiosk-browser for machine apps) once http://localhost:3000 answers.
"""
import json
import os
import re
import shutil
import signal
import subprocess
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent
REPO = Path(os.environ.get("VXSUITE_DIR", Path.home() / "code" / "vxsuite"))
PORT = int(os.environ.get("VXDEV_LAUNCHER_PORT", "4567"))
BIN = Path(os.environ.get("VXDEV_BIN", "/opt/vxdev/bin"))
APP_URL = "http://localhost:3000"
BRANDING = [Path("/usr/share/vxdev"), HERE.parent / "branding"]
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07|\r")

APPS = {
    "admin": ("VxAdmin", "Election manager"),
    "central-scan": ("VxCentralScan", "Central batch scanner"),
    "scan": ("VxScan", "Precinct scanner"),
    "mark": ("VxMark", "Ballot-marking device"),
    "mark-scan": ("VxMarkScan", "BMD with limited-dexterity casting"),
    "pollbook": ("VxPollBook", "Electronic poll book"),
    "print": ("VxPrint", "Ballot printing"),
    "hub": ("VxHub", "Ballot design (web app)"),
    "design": ("VxDesign", "Ballot design (web app)"),
}
STEPS = ["checkout", "toolchain", "install", "build", "start", "ready"]
# Web apps open in a normal browser window; the rest run in kiosk-browser as on hardware.
BROWSER_APPS = {"hub", "design"}
DESKPRO_DRIVER = Path("/opt/inotec/scamaxusb3/lib/libinoapi.so")
MOCKS = {
    "CARDS": "Smart cards",
    "USB_DRIVE": "USB drive",
    "PRINTER": "Printer",
    "PDI_SCANNER": "Precinct scanner (PDI)",
    "CENTRAL_SCANNER": "Central scanner",
    "PAPER_HANDLER": "Paper handler",
    "BARCODE_READER": "Barcode reader",
    "ACCESSIBLE_CONTROLLER": "Accessible controller",
    "XKEYS": "X-keys",
}


def git(*args):
    r = subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else ""


def spawn(cmd):
    """Starts a GUI program detached from the launcher."""
    subprocess.Popen(cmd, start_new_session=True, stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def close_app():
    subprocess.run(["pkill", "-x", "kiosk-browser"], capture_output=True)
    for _ in range(20):
        if subprocess.run(["pgrep", "-x", "kiosk-browser"], capture_output=True).returncode != 0:
            return
        time.sleep(0.25)
    subprocess.run(["pkill", "-KILL", "-x", "kiosk-browser"], capture_output=True)


def open_app():
    """Opens the app: web apps in Chromium, the rest full screen in kiosk-browser, logging its output."""
    if JOB.app in BROWSER_APPS:
        spawn(["chromium", "--new-window", "--password-store=basic", "--no-first-run",
               "--no-default-browser-check", APP_URL])
        return
    if not shutil.which("kiosk-browser"):
        JOB.log("[kiosk-browser isn't installed; run vxdev-setup-kiosk-browser]")
        return
    close_app()
    env = {**os.environ, "KIOSK_BROWSER_URL": APP_URL, "KIOSK_BROWSER_ALLOW_DEVTOOLS": "true"}
    proc = subprocess.Popen(["kiosk-browser"], env=env, start_new_session=True, text=True,
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, errors="replace")

    def read():
        for line in proc.stdout:
            line = ANSI.sub("", line.rstrip("\n"))
            if line.strip():
                JOB.log("[kiosk-browser] " + line)

    threading.Thread(target=read, daemon=True).start()


class Job:
    def __init__(self):
        self.lock = threading.Lock()
        self.lines = []
        self.seq = 0
        self.proc = None
        self.status = "idle"  # idle | running | ready | failed | stopped
        self.step = ""
        self.ref = self.app = None
        self.started = self.ended = None
        self.exit_code = None
        self.open_when_ready = True

    def log(self, text):
        with self.lock:
            self.seq += 1
            self.lines.append((self.seq, text))
            if len(self.lines) > 8000:
                del self.lines[:2000]

    def to_json(self):
        return {"status": self.status, "step": self.step, "ref": self.ref, "app": self.app,
                "started": self.started, "ended": self.ended, "exitCode": self.exit_code,
                "seq": self.seq, "appUrl": APP_URL}

    def start(self, ref, app, stash, open_when_ready, mocks, deskpro=False):
        self.stop(quiet=True)
        with self.lock:
            self.lines, self.status, self.step = [], "running", "checkout"
            self.ref, self.app, self.exit_code = ref, app, None
            self.started, self.ended = time.time(), None
            self.open_when_ready = open_when_ready
        env = dict(os.environ, NO_COLOR="1", FORCE_COLOR="0", BROWSER="none",
                   VXDEV_STASH="1" if stash else "0", VXSUITE_DIR=str(REPO),
                   PATH=f"{BIN}:{os.environ.get('PATH', '')}")
        deskpro = deskpro and app == "central-scan"
        mocked = [m for m in MOCKS if m in mocks and not (deskpro and m == "CENTRAL_SCANNER")]
        env.update({f"REACT_APP_VX_USE_MOCK_{m}": "TRUE" for m in mocked})
        if mocked:
            self.log("# mock hardware: " + ", ".join(m.lower() for m in mocked))
        if deskpro:
            env["REACT_APP_VX_USE_DESKPRO_CENTRAL_SCANNER"] = "TRUE"
            self.log("# scanner: DeskPro (REACT_APP_VX_USE_DESKPRO_CENTRAL_SCANNER=TRUE)")
            if not DESKPRO_DRIVER.exists():
                self.log(f"# warning: no DeskPro driver at {DESKPRO_DRIVER}; run vxdev-install-deskpro-driver")
        self.log(f"$ vxdev-run {ref} {app}")
        self.proc = subprocess.Popen([str(BIN / "vxdev-run"), ref, app], cwd=REPO, env=env,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     stdin=subprocess.DEVNULL, start_new_session=True)
        proc = self.proc
        threading.Thread(target=self._read, args=(proc,), daemon=True).start()
        threading.Thread(target=self._watch_ready, args=(proc,), daemon=True).start()

    def _read(self, proc):
        for raw in proc.stdout:
            line = ANSI.sub("", raw.decode(errors="replace").rstrip("\n"))
            if line.startswith("::step::"):
                with self.lock:
                    if self.proc is proc and self.status == "running":
                        self.step = line[8:].strip()
                continue
            self.log(line)
        code = proc.wait()
        with self.lock:
            if self.proc is not proc:
                return
            self.exit_code, self.ended = code, time.time()
            if self.status in ("running", "ready"):
                self.status = "failed" if code not in (0, -signal.SIGTERM) else "stopped"
        self.log(f"[exited with code {code}]")

    def _watch_ready(self, proc):
        while proc.poll() is None:
            with self.lock:
                if self.proc is not proc or self.status != "running":
                    return
                starting = self.step == "start"
            if starting:
                try:
                    with urllib.request.urlopen(APP_URL, timeout=3) as r:
                        if r.status < 500:
                            with self.lock:
                                self.status, self.step = "ready", "ready"
                            self.log(f"[{APP_URL} is up]")
                            if self.open_when_ready:
                                open_app()
                            return
                except Exception:
                    pass
            time.sleep(2)

    def stop(self, quiet=False):
        proc = self.proc
        if proc is None or proc.poll() is not None:
            return
        with self.lock:
            self.status = "stopped"
        if not quiet:
            self.log("[stopping]")
        try:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=15)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        close_app()
        kill_dev = REPO / "script" / "kill-dev"
        if kill_dev.exists():
            subprocess.run([str(kill_dev)], cwd=REPO, capture_output=True, timeout=30)
        with self.lock:
            self.ended = time.time()


JOB = Job()
VIRTUALIZED = False


def repo_state():
    if not (REPO / ".git").exists():
        return {"exists": False, "path": str(REPO)}
    apps = []
    for app_id, (name, desc) in APPS.items():
        if (REPO / "apps" / app_id / "frontend" / "package.json").exists():
            apps.append({"id": app_id, "name": name, "description": desc})
    for d in sorted((REPO / "apps").glob("*/frontend/package.json")):
        app_id = d.parent.parent.name
        if app_id not in APPS:
            apps.append({"id": app_id, "name": "Vx" + app_id.title().replace("-", ""), "description": ""})
    nvmrc = REPO / ".nvmrc"
    pm = ""
    try:
        pm = json.loads((REPO / "package.json").read_text()).get("packageManager", "")
    except Exception:
        pass
    return {
        "exists": True,
        "path": str(REPO),
        "branch": git("symbolic-ref", "--quiet", "--short", "HEAD"),
        "describe": git("describe", "--tags", "--always"),
        "sha": git("rev-parse", "--short", "HEAD"),
        "subject": git("log", "-1", "--format=%s"),
        "date": git("log", "-1", "--format=%cr"),
        "dirty": bool(git("status", "--porcelain")),
        "upstream": upstream(),
        "apps": apps,
        "node": nvmrc.read_text().strip() if nvmrc.exists() else "",
        "packageManager": pm,
    }


def upstream():
    """Returns how the current branch compares with its origin counterpart, as of the last fetch."""
    branch = git("symbolic-ref", "--quiet", "--short", "HEAD")
    if not branch or not git("rev-parse", "--verify", "--quiet", f"refs/remotes/origin/{branch}"):
        return None
    counts = git("rev-list", "--left-right", "--count", f"HEAD...origin/{branch}").split()
    if len(counts) != 2:
        return None
    return {"ref": f"origin/{branch}", "ahead": int(counts[0]), "behind": int(counts[1])}


def resolve(ref):
    """Returns the commit `vxdev-checkout` would check out for a ref, as of the last fetch."""
    if re.fullmatch(r"(pr/|#)\d+", ref):
        return {"kind": "pr"}
    if git("rev-parse", "--verify", "--quiet", f"refs/remotes/origin/{ref}"):
        kind, rev = "branch", f"refs/remotes/origin/{ref}"
    elif git("rev-parse", "--verify", "--quiet", f"refs/tags/{ref}"):
        kind, rev = "tag", f"refs/tags/{ref}^{{commit}}"
    elif git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}"):
        kind, rev = "commit", f"{ref}^{{commit}}"
    else:
        return {"kind": "unknown"}
    sha, subject, date = (git("log", "-1", "--format=%h%x09%s%x09%cr", rev, "--").split("\t") + ["", ""])[:3]
    head = git("rev-parse", "HEAD")
    full = git("rev-parse", rev)
    info = {"kind": kind, "sha": sha, "subject": subject, "date": date, "isHead": full == head}
    if not info["isHead"]:
        counts = git("rev-list", "--left-right", "--count", f"HEAD...{full}").split()
        if len(counts) == 2:
            info["ahead"], info["behind"] = int(counts[1]), int(counts[0])
    return info


def refs():
    fmt = "%(refname:lstrip=3)\t%(committerdate:relative)\t%(subject)"
    branches = []
    for line in git("for-each-ref", "--sort=-committerdate", "--count=300", f"--format={fmt}",
                    "refs/remotes/origin").splitlines():
        name, when, subject = (line.split("\t") + ["", ""])[:3]
        if name and name != "HEAD":
            branches.append({"name": name, "when": when, "subject": subject})
    tags = []
    for line in git("for-each-ref", "--sort=-creatordate", "--count=150",
                    "--format=%(refname:lstrip=2)\t%(creatordate:relative)", "refs/tags").splitlines():
        name, when = (line.split("\t") + [""])[:2]
        tags.append({"name": name, "when": when})
    return {"branches": branches, "tags": tags}


def virtualized():
    return subprocess.run(["systemd-detect-virt", "-q"]).returncode == 0


def release():
    info = {}
    try:
        for line in Path("/etc/vxdev-release").read_text().splitlines():
            k, _, v = line.partition("=")
            info[k] = v
    except OSError:
        pass
    return info


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def static(self, name, ctype, dirs):
        for d in dirs:
            p = d / name
            if p.exists():
                return self.send(200, p.read_bytes(), ctype)
        self.send(404, {"error": "not found"})

    def do_GET(self):
        u = urlparse(self.path)
        if u.path == "/":
            return self.static("index.html", "text/html; charset=utf-8", [HERE])
        if u.path in ("/wordmark.svg", "/icon.svg"):
            name = {"/wordmark.svg": "votingworks-wordmark-white.svg", "/icon.svg": "vxdev-icon.svg"}[u.path]
            return self.static(name, "image/svg+xml", BRANDING)
        if u.path == "/api/ping":
            return self.send(200, {"ok": True})
        if u.path == "/api/state":
            return self.send(200, {"repo": repo_state(), "job": JOB.to_json(), "release": release(), "virtualized": VIRTUALIZED,
                                   "deskproDriver": DESKPRO_DRIVER.exists(),
                                   "steps": STEPS, "mocks": MOCKS})
        if u.path == "/api/refs":
            return self.send(200, refs())
        if u.path == "/api/resolve":
            ref = parse_qs(u.query).get("ref", [""])[0].strip()
            if not ref or not re.fullmatch(r"[\w./#@^~+-]+", ref) or ref.startswith("-"):
                return self.send(200, {"kind": "unknown"})
            return self.send(200, resolve(ref))
        if u.path == "/api/log":
            since = int(parse_qs(u.query).get("since", ["0"])[0])
            with JOB.lock:
                lines = [t for s, t in JOB.lines if s > since]
                seq = JOB.seq
            return self.send(200, {"lines": lines[-4000:], "seq": seq})
        self.send(404, {"error": "not found"})

    def do_POST(self):
        u = urlparse(self.path)
        n = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(n) or b"{}")
        except json.JSONDecodeError:
            return self.send(400, {"error": "bad json"})
        if u.path == "/api/launch":
            ref, app = str(body.get("ref", "")).strip(), str(body.get("app", "")).strip()
            if not ref or not re.fullmatch(r"[\w./#@^~+-]+", ref) or ref.startswith("-"):
                return self.send(400, {"error": "Enter a branch, tag, commit or pr/N."})
            if not re.fullmatch(r"[a-z][a-z0-9-]*", app):
                return self.send(400, {"error": "Pick an app."})
            mocks = body.get("mocks", True)
            if isinstance(mocks, bool):
                mocks = list(MOCKS) if mocks else []
            elif not (isinstance(mocks, list) and all(m in MOCKS for m in mocks)):
                return self.send(400, {"error": "Unknown mock hardware."})
            JOB.start(ref, app, bool(body.get("stash")), bool(body.get("open", True)), set(mocks),
                      bool(body.get("deskpro")))
            return self.send(200, JOB.to_json())
        if u.path == "/api/stop":
            JOB.stop()
            return self.send(200, JOB.to_json())
        if u.path == "/api/fetch":
            r = subprocess.run(["git", "-C", str(REPO), "fetch", "--prune", "--tags", "--force", "origin"],
                               capture_output=True, text=True, timeout=300)
            return self.send(200 if r.returncode == 0 else 500, {"ok": r.returncode == 0, "output": r.stderr[-2000:]})
        if u.path == "/api/open":
            target = body.get("target")
            if target == "app":
                open_app()
            elif target == "code":
                spawn(["code", str(REPO)])
            elif target == "terminal":
                spawn(["kitty", "--directory", str(REPO)])
            elif target == "files":
                spawn(["thunar", str(REPO)])
            else:
                return self.send(400, {"error": "unknown target"})
            return self.send(200, {"ok": True})
        self.send(404, {"error": "not found"})


def main():
    global VIRTUALIZED
    VIRTUALIZED = virtualized()
    if shutil.which("git") is None:
        raise SystemExit("git is required")
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"VxDev launcher on http://127.0.0.1:{PORT}/ for {REPO}", flush=True)
    try:
        server.serve_forever()
    finally:
        JOB.stop(quiet=True)


if __name__ == "__main__":
    main()
