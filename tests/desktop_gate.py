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
        if name=="lsp_ui": env["SIDE2_LSP_MAP"]="cpp="+str(root/"tests/mock_lsp.py")
        proc = subprocess.Popen([daemon, "--socket", sock, "--state-dir", tmp/"state"], env=env,cwd=tmp)
        try:
            for _ in range(200):
                if sock.exists():
                    break
                time.sleep(.01)
            def run(stage, frames, extra=()):
                result = subprocess.run([desktop, "--socket", sock, "--ui", root/"tests"/(name+".lua"),
                                         "--smoke-frames", str(frames), *extra], timeout=15, capture_output=True,
                                        text=True, env=dict(env, SIDE2_STAGE=stage), cwd=root)
                print(result.stdout, result.stderr, flush=True)
                result.check_returncode()
                return result
            if name=="terminal_overlays":
                (tmp/"note.lua").write_text("one\nβ\né界xy tail\n")
                fixture="i=0; while [ $i -lt 100 ]; do echo old; i=$((i+1)); done; printf '\\033]133;A\\007first\\033]133;D;0\\007\\n\\033]133;A\\007note.lua:3:5\\033]133;D;2\\007\\n'; touch ready; read ans"
                subprocess.run([Path(daemon).with_name("side2ctl"),"--socket",sock,"term-new","/bin/sh","-c",fixture],check=True)
                for _ in range(100):
                    if (tmp/"ready").exists(): break
                    time.sleep(.01)
                assert "byte 14 verified" in run("verify",5).stdout
            elif name == "multi_window":
                first = run("open", 3)
                assert first.stdout.count("presented=3\n") == 2 and first.stderr.count("Vulkan:") == 1
                run("close", 7)
                run("single", 3)
            elif name == "shader_effects":
                assert "presented=5" in run("crt",5,["--sample-pixel","24","24"]).stdout
                result = run("verify", 8, ["--sample-pixel", "24", "24"])
                samples = [s[7:] for s in result.stdout.splitlines() if s.startswith("sample=")]
                assert len(samples)==8 and samples[0]!=samples[1] and samples[2]==samples[3], samples
                # Returned BGRA8 sample. Red is uniform u0, green is cursor.x/10
                # and blue comes from the source texture. The new history shader
                # halves the previous red each frame and clears the blue channel.
                b,g,r,a=bytes.fromhex(samples[2])
                assert b==187 and abs(g-179)<=8 and abs(r-77)<=1 and a==255, samples
                for prev, curr in zip(samples[3:7],samples[4:8]):
                    pixel=bytes.fromhex(curr)
                    assert pixel[0]==0 and abs(pixel[2]-bytes.fromhex(prev)[2]/2)<=1, samples
                assert "GLSL:" in result.stderr and "uniform and history verified" in result.stdout
                idle = subprocess.Popen([desktop, "--socket", sock, "--ui", root/"lua/ui/init.lua"], cwd=root, env=env)
                try:
                    time.sleep(.45)
                    def ticks():
                        fields=Path(f"/proc/{idle.pid}/stat").read_text().rsplit(") ",1)[1].split()
                        return int(fields[11])+int(fields[12])
                    before=ticks();time.sleep(.5);used=ticks()-before
                    assert idle.poll() is None and used<=2, used
                    print("static idle CPU ticks/0.5s:",used)
                finally:
                    idle.terminate();idle.wait(timeout=5)
            else:
                result=run("verify", 10 if name=="modal_editor" else 5)
                assert "verified" in result.stdout
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    return 0


if __name__ == "__main__":
    sys.exit(run_gate(*sys.argv[1:]))
