"""macOS integration test. Use an isolated pair of signed apps, never the installed one."""
import json
import os
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

repo = Path(__file__).resolve().parents[1]
identifier = "local.whycode.restart." + uuid.uuid4().hex
marker = "a" * 40 + "-" + str(uuid.uuid4())


def worker(root):
    """Use the real file-based worker transport, with a disposable child instead of Codex."""
    with (root / "starts").open("a") as log:
        print(os.getpid(), file=log)
    for _ in range(300):
        if (root / "release").exists():
            break
        time.sleep(0.1)
    else:
        raise TimeoutError("no release")
    report = {"goal": "Delivered once", "done": ["Changed file"], "checks": [{"criterion": "Updated", "result": "Passed"}],
              "scenario": ["Read file"], "artifacts": []}
    print(json.dumps({"type": "item.completed", "item": {"type": "agent_message", "phase": "final_answer", "text": json.dumps(report)}}))
    print(json.dumps({"type": "turn.completed"}))
    (root / "worker-done").write_text(str(os.getppid()))


def compile_pair(root):
    sources = root / "Sources"
    shutil.copytree(repo / "Sources", sources)
    shutil.copy(repo / "Tests/RestartProcesses.swift", sources)
    shutil.copy(__file__, root / "worker.py")
    installed = root / "whycode.app"
    support = 'FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]'
    for path in sources.glob("*.swift"):
        text = path.read_text().replace(support, f'URL(fileURLWithPath: "{root}/Support")')
        text = text.replace("/Applications/whycode.app", str(installed).removeprefix("/private")).replace("com.rootwise.whycode.next", identifier)
        if path.name == "OrchestratorRun.swift":
            tool = json.dumps([sys.executable, "-I", str(root / "worker.py"), "--worker"])
            text = "\n".join("    @ObservationIgnored var tool = " + tool if "var tool = " in line else line
                             for line in text.splitlines())
            assert tool in text and "AppBuild.supportDirectory" in text
        if path.name == "AppBuild.swift":
            text = text.replace('try $0.stage(after: $1, installing: $2)', f'_, _, _ in (URL(fileURLWithPath: "{root}/stage/whycode.app"), "{marker}")')
            assert 'try $0.stage' not in text and f'"{marker}"' in text
            assert str(installed).removeprefix("/private") in text and identifier in text and "Support" in text
        if path.name == "whycode.swift":
            text = text.replace("projects = Projects()", "projects = RestartProbe.projects()")
            text = text.replace("updates.activate =", "DispatchQueue.main.asyncAfter(deadline: .now()+0.5) { RestartProbe.start(desk) }\n            updates.activate =")
            assert 'RestartProbe.start(desk)' in text and 'RestartProbe.projects()' in text
        if path.name in ("Harnesses.swift", "HarnessLimits.swift", "OpenRouter.swift"):
            # Neither launch should probe installed harnesses or accounts.
            text = "\n".join(line + ' if Bundle.main.bundleIdentifier == "' + identifier + '" { return }'
                             if 'func refresh(' in line and line.endswith('{') else line for line in text.splitlines())
        path.write_text(text)
    binary = installed / 'Contents/MacOS/whycode'
    binary.parent.mkdir(parents=True)
    subprocess.run(["xcrun", "swiftc", "-j", "5", "-parse-as-library", "-target", platform.machine()+"-apple-macosx15.0",
                    *sorted(sources.glob("*.swift")), "-o", binary], cwd=root, check=True)
    candidate = root / 'stage/whycode.app'
    shutil.copytree(installed, candidate)
    info = plistlib.loads((repo / "Info.plist").read_bytes())
    info.update(CFBundleIdentifier=identifier, CFBundleName="Restart test", CFBundleDisplayName="Restart test")
    for app in [installed, candidate]:
        if app == candidate:
            info["whycodeBuild"] = marker
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    return installed


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def check(root):
    (root / "project").mkdir()
    installed = compile_pair(root)
    subprocess.run(["open", "-n", "-g", installed], check=True)
    def wait(predicate, label):
        start = time.monotonic()
        while not predicate():
            if (root / "failure").exists():
                raise RuntimeError((root / "failure").read_text())
            if time.monotonic() - start > 20 or (root / "lost").exists():
                for file in (root / "Support").rglob("*.json"):
                    print(file.name, file.read_text()[:600])
                raise RuntimeError(f'{label} failed, files: {[p.name for p in root.iterdir()]}')
            time.sleep(0.1)
    wait(lambda: (root / "connected").exists() and (root / "quit-vetoed").exists(), "handover")
    old, new = [int((root / key).read_text()) for key in ["original", "connected"]]
    child = int((root / "starts").read_text())
    assert old != new and alive(old) and alive(new) and alive(child)
    frame, = (root / 'Support').rglob("frame.json")
    data = json.loads(frame.read_text())
    assert data["pid"] == old and data["busy"]
    print(f"Connected {old} -> {new}, serial {data['serial']}, live worker, quit vetoed", flush=True)
    (root / "release").touch()
    wait(lambda: (root / "received").exists() and not alive(old) and not alive(new), "completion and exit")
    assert int((root / 'worker-done').read_text()) == old and int((root / 'received').read_text()) == new
    assert not alive(child) and len((root / "starts").read_text().splitlines()) == 1 and not frame.exists()
    assert all((root / f"exited-{pid}").exists() for pid in (old, new))
    workflow, = (root / 'Support').rglob("workflow.json")
    assert "Delivered once" in workflow.read_text() and "Interrupted" not in workflow.read_text()
    print("Final result received, persisted once, both apps exited")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--worker"]:
        worker(Path(__file__).parent)
    else:
        with tempfile.TemporaryDirectory(prefix="whycode-restart-") as dirname:
            check(Path(dirname).resolve())
