"""One private, validated executable for the focused UI scenarios."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs(flags, sources):
    def xcrun(*args):
        return subprocess.check_output(["xcrun", *args], text=True, stderr=subprocess.STDOUT).strip()

    sdk = os.environ.get("SDKROOT") or xcrun("--sdk", "macosx", "--show-sdk-path")
    command = [xcrun("--find", "swiftc"), "-sdk", sdk, *flags, *sources]
    # Include path names and contents, even when a checkout preserves modification times.
    files = [Path(p) for p in [*sources, "Makefile", __file__]]
    stamp = [command, xcrun("swiftc", "--version"), xcrun("--sdk", sdk, "--show-sdk-build-version"),
             [(str(path), digest(path)) for path in files]]
    return command, hashlib.sha256(json.dumps(stamp).encode()).hexdigest()


def run(scenario, flags, sources):
    start = time.monotonic()
    cache = Path(".build/focused")
    cache.mkdir(parents=True, exist_ok=True)
    binary, receipt = cache / "BoardInteractionTests", cache / "receipt"
    # Hold the lock through launch so concurrent make invocations with other flags cannot
    # substitute another binary. A failed/interrupted build never earns a receipt.
    with (cache / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        command, key = inputs(flags, sources)
        hit = (binary.is_file() and not binary.is_symlink() and os.access(binary, os.X_OK)
               and receipt.is_file() and receipt.read_text() == key + digest(binary))
        if not hit:
            with tempfile.TemporaryDirectory(dir=cache) as tmp:
                candidate = Path(tmp) / binary.name
                subprocess.run([*command, "-o", candidate], check=True)
                if inputs(flags, sources)[1] != key:
                    sys.exit("Inputs changed during compilation. Run the check again.")
                candidate.replace(binary)
                stamp = Path(tmp) / receipt.name
                stamp.write_text(key + digest(binary))
                stamp.replace(receipt)
        ready = time.monotonic()
        print(f"Board {'reuse' if hit else 'build'} {ready-start:.3f}s", flush=True)
        try:
            subprocess.run([binary, "--" + scenario], check=True)
        finally:
            print(f"Board {scenario} {time.monotonic()-ready:.3f}s")


if __name__ == "__main__":
    separator = sys.argv.index("--")
    run(sys.argv[1], sys.argv[2:separator], sys.argv[separator+1:])
