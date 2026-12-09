"""Run a Lua-driven desktop gate against a private real daemon and GPU."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def run_gate(name, desktop, daemon, root):
    root = Path(root).resolve()
    if not (os.getenv("DISPLAY") or os.getenv("WAYLAND_DISPLAY")):
        return 77
    with tempfile.TemporaryDirectory(dir=".", prefix=".side2-gpu-") as tmp:
        tmp = Path(tmp).resolve()
        sock = tmp / "run/s"
        env = dict(os.environ, SIDE2_ROOT=str(root), SIDE2_GATE_DIR=str(tmp))
        proc = subprocess.Popen([daemon, "--socket", sock, "--state-dir", tmp/"state"], env=env)
        try:
            for _ in range(200):
                if sock.exists():
                    break
                time.sleep(.01)
            def run(stage, frames):
                result = subprocess.run([desktop, "--socket", sock, "--ui", root/"tests"/(name+".lua"),
                                         "--smoke-frames", str(frames)], timeout=15, capture_output=True,
                                        text=True, env=dict(env, SIDE2_STAGE=stage), cwd=root)
                print(result.stdout, result.stderr, flush=True)
                result.check_returncode()
                return result
            if name == "multi_window":
                first = run("open", 3)
                assert first.stdout.count("presented=3\n") == 2 and first.stderr.count("Vulkan:") == 1
                run("close", 7)
                run("single", 3)
            else:
                run("verify", 5)
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    return 0


if __name__ == "__main__":
    sys.exit(run_gate(*sys.argv[1:]))
