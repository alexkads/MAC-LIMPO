#!/usr/bin/env python3
"""Run real fresh-install and background-upgrade flows in an isolated destination.

Requires macOS and the real Swift toolchain. The baseline is downloaded from
GitHub. Only the current-version source archive is served from the worktree,
so uncommitted changes are included without publishing a release. All builds,
signing, copying, launches and replacement steps use the production scripts.
An existing running MAC-LIMPO is temporarily quit and reopened in finally.
Evidence is retained under build/install-e2e/. No cleaning actions are invoked.
"""
import argparse
import functools
import hashlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tarfile
import threading
import time
from datetime import datetime

ROOT = Path(__file__).resolve().parents[1]


def run(args, *, log=None, env=None, check=True):
    if log:
        with open(log, "w") as output:
            return subprocess.run(args, cwd=ROOT, env=env, stdout=output, stderr=subprocess.STDOUT, check=check)
    return subprocess.run(args, cwd=ROOT, env=env, capture_output=True, text=True, check=check)


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def wait_for(predicate, timeout=45):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        time.sleep(0.5)
    raise TimeoutError("Condition did not become true")


def alive(pid):
    return run(["/bin/kill", "-0", str(pid)], check=False).returncode == 0


def processes():
    output = run(["/bin/ps", "-axo", "pid=,comm="]).stdout
    entries = []
    for line in output.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[1].endswith("/MAC-LIMPO.app/Contents/MacOS/MAC-LIMPO"):
            entries.append((int(parts[0]), parts[1]))
    return entries


def bundle_version(app):
    with open(app / "Contents/Info.plist", "rb") as file:
        return plistlib.load(file)["CFBundleShortVersionString"]


def verify_bundle(app, expected):
    require(bundle_version(app) == expected, "Wrong bundle version")
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)])
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["LSUIElement"] is True, "Menu bar application flag missing")
    require((app / "Contents/Resources/pt-BR.lproj/Localizable.strings").is_file(), "Portuguese resources missing")
    require(os.access(app / "Contents/MacOS/MAC-LIMPO", os.X_OK), "Binary not executable")
    attrs = run(["/usr/bin/xattr", "-lr", str(app)]).stdout
    require("com.apple.quarantine:" not in attrs, "Installed bundle still quarantined")


def launch(app, screenshot, manifest_url):
    args = ["/usr/bin/open", "-n", "--env", "MACLIMPO_UPDATE_URL=" + manifest_url,
            "--env", "MACLIMPO_SNAPSHOT_POPOVER=" + str(screenshot),
            "--env", "MACLIMPO_SNAPSHOT_DELAY=15", str(app), "--args", "--welcome"]
    run(args)
    binary = str(app / "Contents/MacOS/MAC-LIMPO")
    pid = wait_for(lambda: next((pid for pid, path in processes() if path == binary), None))
    wait_for(screenshot.is_file, timeout=75)
    require(alive(pid), "App exited before its first render")
    return pid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="1.3.31")
    options = parser.parse_args()
    version = (ROOT / "VERSION").read_text().strip()
    require(options.baseline != version, "Baseline must differ from current version")
    evidence = ROOT / "build/install-e2e" / datetime.now().strftime("%Y%m%d-%H%M%S")
    evidence.mkdir(parents=True)
    report = {"baseline": options.baseline, "current": version, "evidence": str(evidence), "scenarios": {}}
    (ROOT / "build/install-e2e/latest.txt").write_text(str(evidence) + "\n")
    print("Evidence:", evidence, flush=True)
    fixture = evidence / "fixture"
    fixture.mkdir()
    archive = fixture / "source.tar.gz"
    paths = run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"]).stdout.split("\0")
    with tarfile.open(archive, "w:gz") as tar:
        for path in paths:
            if path and (ROOT / path).is_file():
                tar.add(ROOT / path, arcname="MAC-LIMPO-worktree/" + path, recursive=False)
    report["source_archive_sha256"] = hashlib.sha256(archive.read_bytes()).hexdigest()
    report["source_transport"] = "baseline: real GitHub archive; current: local HTTP worktree snapshot"
    manifest = {"version": options.baseline, "notes": {"en": {"title": "Installation test", "changes": []}}}
    (fixture / "updates.json").write_text(json.dumps(manifest))

    class Handler(http.server.SimpleHTTPRequestHandler):
        def log_message(self, message, *args):
            with open(evidence / "http.log", "a") as output:
                output.write((message % args) + "\n")

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(fixture)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = "http://127.0.0.1:" + str(server.server_port)
    shim = evidence / "transport"
    shim.mkdir()
    curl = shim / "curl"
    # The installer remains byte-for-byte unchanged. Redirect just this one
    # archive URL; curl itself and the rest of the network are real.
    curl.write_text("#!/usr/bin/python3\nimport os,sys\nargs=sys.argv[1:]\n" +
                    "expected=" + repr("https://codeload.github.com/alexkads/MAC-LIMPO/tar.gz/v" + version) + "\n" +
                    "args=[" + repr(origin + "/source.tar.gz") + " if a==expected else a for a in args]\n" +
                    "os.execv('/usr/bin/curl',['/usr/bin/curl']+args)\n")
    curl.chmod(0o755)
    env = dict(os.environ, PATH=str(shim) + ":" + os.environ["PATH"],
               MACLIMPO_HOME=str(evidence / "cache"), IDENTITY="-")
    destination = evidence / "Applications with spaces"
    app = destination / "MAC-LIMPO.app"
    original = processes()
    report["original_processes"] = original
    test_pids = set()
    try:
        require(not app.exists() and not (evidence / "cache").exists(), "Fresh scenario must start empty")
        print("Fresh install: downloading and building baseline v" + options.baseline, flush=True)
        run(["/bin/sh", "docs/install.sh", "--version", "v" + options.baseline,
             "--dest", str(destination), "--no-open"], log=evidence / "fresh-install.log", env=env)
        shutil.copy2(evidence / "cache/build.log", evidence / "fresh-build.log")
        verify_bundle(app, options.baseline)
        fresh_pid = launch(app, evidence / "fresh-app.png", origin + "/updates.json")
        test_pids.add(fresh_pid)
        report["scenarios"]["fresh"] = {"passed": True, "version": bundle_version(app), "pid": fresh_pid,
                                                 "signature_verified": True, "rendered": True}
        print("Fresh install PASS; app rendered, pid", fresh_pid, flush=True)
        old_binary = hashlib.sha256((app / "Contents/MacOS/MAC-LIMPO").read_bytes()).hexdigest()
        obsolete = app / "Contents/Resources/e2e-obsolete-marker.txt"
        obsolete.write_text("must disappear on upgrade")
        # Re-sign the test fixture after adding a deliberately obsolete resource.
        run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(app)])
        cache_marker = evidence / "cache/source/.build/e2e-cache-marker.txt"
        cache_marker.write_text("compiler cache must survive source synchronization")
        require(alive(fresh_pid), "Old app is not running before upgrade")
        print("Background upgrade: building current worktree v" + version, flush=True)
        run(["/bin/sh", "docs/install.sh", "--version", "v" + version,
             "--dest", str(destination), "--in-background"], log=evidence / "upgrade.log", env=env)
        shutil.copy2(evidence / "cache/build.log", evidence / "upgrade-build.log")
        verify_bundle(app, version)
        require(alive(fresh_pid), "Background upgrade killed the old process")
        require(not obsolete.exists(), "Obsolete resource survived replacement")
        require(cache_marker.is_file(), "Compiler cache was lost")
        require(not (destination / ".MAC-LIMPO.app.new").exists(), "Staging bundle was left behind")
        require(not (destination / ".MAC-LIMPO.app.old").exists(), "Previous bundle was left behind")
        new_binary = hashlib.sha256((app / "Contents/MacOS/MAC-LIMPO").read_bytes()).hexdigest()
        require(old_binary != new_binary, "Executable did not change across versions")
        os.kill(fresh_pid, signal.SIGTERM)
        wait_for(lambda: not alive(fresh_pid))
        reopened_pid = launch(app, evidence / "upgraded-app.png", origin + "/updates.json")
        test_pids.add(reopened_pid)
        require(reopened_pid != fresh_pid, "New bundle was not relaunched")
        report["scenarios"]["upgrade"] = {"passed": True, "from": options.baseline, "to": version,
            "old_pid_survived_swap": fresh_pid, "reopened_pid": reopened_pid,
            "old_binary_sha256": old_binary, "new_binary_sha256": new_binary,
            "obsolete_resources_removed": True, "compiler_cache_preserved": True,
            "signature_verified": True, "rendered": True}
        print("Upgrade PASS; new app rendered, pid", reopened_pid, flush=True)
        # Also exercise the installer's own default `open ... --welcome` branch
        # with the current source, in another empty destination. Forward to the
        # real Launch Services command, adding only test-observation variables.
        latest_destination = evidence / "Fresh current Applications"
        latest_app = latest_destination / "MAC-LIMPO.app"
        screenshot = evidence / "fresh-current-app.png"
        launch_args = evidence / "installer-open-arguments.json"
        open_shim = shim / "open"
        open_shim.write_text("#!/usr/bin/python3\nimport os,sys,json\n" +
            "json.dump(sys.argv[1:],open(" + repr(str(launch_args)) + ", 'w'))\n" +
            "args=['/usr/bin/open','--env'," + repr("MACLIMPO_UPDATE_URL=" + origin + "/updates.json") +
            ",'--env'," + repr("MACLIMPO_SNAPSHOT_POPOVER=" + str(screenshot)) +
            ",'--env','MACLIMPO_SNAPSHOT_DELAY=15']+sys.argv[1:]\n" +
            "os.execv('/usr/bin/open',args)\n")
        open_shim.chmod(0o755)
        print("Fresh current install: testing installer-triggered launch", flush=True)
        run(["/bin/sh", "docs/install.sh", "--version", "v" + version,
             "--dest", str(latest_destination)], log=evidence / "fresh-current-install.log", env=env)
        latest_binary = str(latest_app / "Contents/MacOS/MAC-LIMPO")
        latest_pid = wait_for(lambda: next((pid for pid, path in processes() if path == latest_binary), None))
        test_pids.add(latest_pid)
        wait_for(screenshot.is_file, timeout=75)
        require(alive(latest_pid), "Current app exited after installer's launch")
        verify_bundle(latest_app, version)
        require(json.loads(launch_args.read_text()) == [str(latest_app), "--args", "--welcome"],
                "Installer did not launch with the welcome argument")
        report["scenarios"]["fresh_current"] = {"passed": True, "version": version,
            "pid": latest_pid, "installer_triggered_launch": True, "rendered": True,
            "signature_verified": True, "empty_destination": True}
        print("Fresh current install PASS; installer launched app, pid", latest_pid, flush=True)
        report["passed"] = True
    except BaseException as error:
        report["passed"] = False
        report["error"] = repr(error)
        raise
    finally:
        for pid in test_pids:
            if alive(pid):
                os.kill(pid, signal.SIGTERM)
        for _, binary in original:
            original_app = str(Path(binary).parents[2])
            if Path(original_app).exists() and not any(path == binary for _, path in processes()):
                run(["/usr/bin/open", original_app], check=False)
        server.shutdown()
        (evidence / "report.json").write_text(json.dumps(report, indent=2) + "\n")
        print("Report:", evidence / "report.json", flush=True)


if __name__ == "__main__":
    main()
