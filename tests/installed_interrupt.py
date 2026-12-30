"""Verify that the installed CLI exposes recovery evidence before Ctrl-C."""
import json
from pathlib import Path
import selectors
import signal
import subprocess
import sys


with subprocess.Popen([sys.argv[1], "recipe", "study", "--request", sys.argv[2], "--json"],
                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as process:
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(process.stderr, selectors.EVENT_READ)
            assert selector.select(120), "no study progress"
            row = json.loads(process.stderr.readline())
        process.send_signal(signal.SIGINT)
        output, error = process.communicate(timeout=30)
        assert process.returncode == 1 and not output and "cancelled" in error, error
        assert row["completed"] == ["shield.warm"] and row["lastCheckpoint"]
        assert row["artifact"].startswith("study-")
        assert (Path(row["output"]) / "v00.png").read_bytes().startswith(b"\x89PNG")
    finally:
        if process.poll() is None:
            process.kill()
