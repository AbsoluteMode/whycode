"""Exercise cache invalidation with a disposable compiler and executable."""
from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import subprocess
import tempfile
from unittest.mock import patch

import FocusedBoard


def check():
    Path("Makefile").write_text("fixture")
    source = Path("Input.swift")
    source.write_text("before")
    tool = Path("compiler").absolute()
    tool.write_text("""#!/bin/sh
echo build >> count
if [ -f fail ]; then exit 1; fi
while [ "$1" != -o ]; do shift; done
echo '#!/bin/sh' > "$2"
echo 'echo "$1" >> calls' >> "$2"
chmod +x "$2"
""")
    tool.chmod(0o700)
    sdk = "1"

    def xcrun(argv, **kwargs):
        return str(tool) if argv[1] == "--find" else sdk

    def run(flag="-Onone"):
        FocusedBoard.run("wires", [flag], [str(source)])

    with patch.object(subprocess, "check_output", xcrun):
        run()
        run()
        assert Path("count").read_text().splitlines() == ["build"]
        sdk = "2"
        run()
        run("-O")
        stat = source.stat()
        source.write_text("change")
        os.utime(source, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        run("-O")
        Path(".build/focused/BoardInteractionTests").write_text("damaged")
        run("-O")
        assert len(Path("count").read_text().splitlines()) == 5
        Path("fail").touch()
        try:
            run()
            raise AssertionError("Expected compilation failure")
        except subprocess.CalledProcessError:
            pass
        assert Path("calls").read_text().splitlines() == ["--wires"] * 6
        Path("fail").unlink()
        run()
        assert len(Path("count").read_text().splitlines()) == 7


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as root:
        os.chdir(root)
        with redirect_stdout(io.StringIO()):
            check()
    print("Focused board cache passed: reuse, SDK, flags, source, binary and failed build")
