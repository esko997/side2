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
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", SIDE2_ROOT=str(root), SIDE2_GATE_DIR=str(tmp), SIDE2_NO_HOLDERS="1", SIDE2_NO_USER_CONFIG="1")
        if name=="lsp_ui": env["SIDE2_LSP_MAP"]="cpp="+str(root/"tests/mock_lsp.py")
        if name=="shader_effects": env["SIDE2_SCALE"]="1.0"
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
            if name=="mcp_ui":
                from mcp_test_client import Bridge
                ctl=Path(daemon).with_name("side2ctl");bridge=Bridge(ctl,sock)
                try:
                    bridge.initialize();path=tmp/"note.txt";path.write_text("one\ntwo\n")
                    bid=int(subprocess.check_output([ctl,"--socket",sock,"buf-open",path]))
                    assert not bridge.tool("side2_annotate",buffer_id=bid,line=1,text="Review this line")["isError"]
                    for stage in ("answer","click","cancel"):
                        seq=bridge.ask()
                        assert "choice verified" in run(stage,5).stdout
                        response=bridge.reply(seq)["structuredContent"]
                        assert response["status"]==("cancelled" if stage=="cancel" else "answered")
                        if stage!="cancel": assert response["option_index"]==1
                    from concurrent.futures import ThreadPoolExecutor
                    dest=tmp/"destination.txt";dest.write_text("zero\nαβeta\n")
                    with ThreadPoolExecutor(max_workers=1) as executor:
                        desktop_run=executor.submit(run,"navigate",8)
                        for _ in range(400):
                            if (tmp/"nav-ready").exists(): break
                            time.sleep(.005)
                        assert (tmp/"nav-ready").exists()
                        assert not bridge.tool("side2_navigate",path=str(dest),line=2,col=1,end_byte=9)["isError"]
                        (tmp/"nav-sent").touch()
                        assert "navigation verified" in desktop_run.result().stdout
                    selected=bridge.tool("side2_read_buffer")["structuredContent"]
                    assert selected["path"]==str(dest) and selected["text"]=="αβ",selected
                finally: bridge.close()
            elif name=="terminal_overlays":
                (tmp/"note.lua").write_text("one\nβ\né界xy tail\n")
                fixture="i=0; while [ $i -lt 100 ]; do echo old; i=$((i+1)); done; printf '\\033]133;A\\007first\\033]133;D;0\\007\\n\\033]133;A\\007note.lua:3:5\\033]133;D;2\\007\\n'; touch ready; read ans"
                subprocess.run([Path(daemon).with_name("side2ctl"),"--socket",sock,"term-new","/bin/sh","-c",fixture],check=True)
                for _ in range(100):
                    if (tmp/"ready").exists(): break
                    time.sleep(.01)
                for i in (2, 3):
                    (tmp / f"pane{i}.lua").touch()
                    subprocess.run([Path(daemon).with_name("side2ctl"), "--socket", sock, "term-new",
                                    "/bin/sh", "-c", f"echo pane{i}.lua:1; touch ready{i}; read answer"], check=True)
                    for _ in range(100):
                        if (tmp / f"ready{i}").exists(): break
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
            elif name == "multi_host":
                ctl = Path(daemon).with_name("side2ctl")
                remote_sock = tmp / "remote/s"
                remote_state = tmp / "remote_state"
                remote_proc = subprocess.Popen([daemon, "--socket", remote_sock, "--state-dir", remote_state], env=env, cwd=tmp)
                try:
                    for _ in range(200):
                        if remote_sock.exists():
                            break
                        time.sleep(.01)
                    subprocess.run([ctl, "--socket", remote_sock, "space", "new", "remote-box", "--cwd", str(tmp)], check=True)
                    from concurrent.futures import ThreadPoolExecutor
                    def run_mh():
                        res = subprocess.run(
                            [desktop, "--socket", sock, "--ui", root / "tests/multi_host.lua", "--smoke-frames", "240"],
                            timeout=20, capture_output=True, text=True,
                            env={**{k: v for k, v in env.items() if k != "SIDE2_NO_USER_CONFIG"},
                                 "HOME": str(tmp), "XDG_CONFIG_HOME": str(tmp / "config"),
                                 "SIDE2_REMOTE_SOCK": str(remote_sock), "SIDE2_CTL": str(ctl)},
                            cwd=root,
                        )
                        print(res.stdout, res.stderr, flush=True)
                        res.check_returncode()
                        return res
                    with ThreadPoolExecutor(max_workers=1) as ex:
                        fut = ex.submit(run_mh)
                        # Wait for client to request killing the remote daemon
                        for _ in range(400):
                            if (tmp / "kill-remote").exists() or fut.done():
                                break
                            time.sleep(.01)
                        assert (tmp / "kill-remote").exists(), "client never reached remote connected stage"
                        remote_proc.terminate()
                        remote_proc.wait(timeout=5)
                        # Wait for client to observe disconnect and fall back to local
                        for _ in range(400):
                            if (tmp / "revive-remote").exists() or fut.done():
                                break
                            time.sleep(.01)
                        assert (tmp / "revive-remote").exists(), "client never observed disconnect fallback"
                        # Restart remote daemon so auto-reconnect succeeds
                        remote_proc = subprocess.Popen([daemon, "--socket", remote_sock, "--state-dir", remote_state], env=env, cwd=tmp)
                        for _ in range(200):
                            if remote_sock.exists():
                                break
                            time.sleep(.01)
                        assert "multi_host bridge, disconnect fallback, auto-reconnect and resume flags verified" in fut.result().stdout
                finally:
                    if remote_proc.poll() is None:
                        remote_proc.terminate()
                        remote_proc.wait(timeout=5)
            else:
                frames = 60 if name == "harness_view" else (10 if name in ("modal_editor", "vim_grammar", "pane_navigation", "pane_actions", "hints_and_views") else 5)
                result=run("verify", frames)
                assert "verified" in result.stdout
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    return 0


if __name__ == "__main__":
    sys.exit(run_gate(*sys.argv[1:]))
