"""T3 has no interrupt CLI. Send the same JSON-RPC method to the installed adapter."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time

room, cwd, model, shared = sys.argv[1:]
binary = Path.home() / ".local/share/cathouse/bin"
name = subprocess.check_output([binary / "cathouse", "name", room], text=True).strip()
os.environ["CODEX_HOME"] = os.environ["CATHOUSE_T3_HOME"] + "/codex"
os.environ["CATHOUSE_CODEX_KEY"] = "mock"
proc = subprocess.Popen([binary / "codex", "app-server"], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, text=True)


def request(method, refuse=False, **params):
    print(json.dumps(dict(id=1, method=method, params=params)), file=proc.stdin, flush=True)
    for line in proc.stdout:
        reply = json.loads(line)
        if reply.get("id") == 1:
            if refuse:
                assert "error" in reply, "unsafe thread started"
                print("refused")
                return
            assert "result" in reply, reply
            return reply["result"]
    raise RuntimeError("server exited")


def running():
    return subprocess.run(["incus", "exec", name, "--", "pgrep", "-fx", "sleep 12345"],
                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL).returncode


try:
    request("initialize", clientInfo=dict(name="test", version="1"), capabilities=dict(experimentalApi=True))
    print('{"method":"initialized"}', file=proc.stdin, flush=True)
    config = {"shell_environment_policy.set.T3CODE_THREAD_ID": room}
    request("thread/start", refuse=True, cwd=shared, model=model, config=config)
    thread = request("thread/start", cwd=cwd, model=model, approvalPolicy="never", sandbox="workspace-write",
                     config=config)["thread"]["id"]
    turn = request("turn/start", threadId=thread, input=[dict(type="text", text="RUN: exec sleep 12345")])
    for _ in range(900):
        if running() == 0:
            break
        time.sleep(.1)
    else:
        raise RuntimeError("sleep did not start")
    request("turn/interrupt", threadId=thread, turnId=turn["turn"]["id"])
    for _ in range(150):
        if running() == 1:
            print("stopped")
            break
        time.sleep(.1)
    else:
        raise RuntimeError("sleep survived interruption")
finally:
    proc.stdin.close()
    proc.wait(timeout=5)
