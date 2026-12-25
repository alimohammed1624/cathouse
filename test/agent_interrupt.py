"""T3 has no interrupt CLI. Exercise Pi RPC and OpenCode's HTTP API through the installed wrappers."""
import base64
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

agent, room, cwd, shared, model = sys.argv[1:]
binary = Path.home() / ".local/share/cathouse/bin"
name = subprocess.check_output([binary / "cathouse", "name", room], text=True).strip()
os.environ.update(T3CODE_THREAD_ID=room, CLAUDE_CODE_OAUTH_TOKEN="must-not-escape",
                  OPENCODE_PASSWORD=secrets.token_hex(16))
# T3 sends Pi image bytes, but sends its local attachment URI to OpenCode.
image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
prompt = 'NEED_IMAGE\nRUN: test -z "$CLAUDE_CODE_OAUTH_TOKEN$CODEX_HOME" && exec sleep 12345'


def wait(running):
    for _ in range(200):
        status = subprocess.call(["incus", "exec", name, "--", "pgrep", "-fx", "sleep 12345"],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if status == (0 if running else 1):
            return
        time.sleep(.1)
    raise RuntimeError("sleep did not start" if running else "sleep survived interruption")


if agent == "pi":
    cmd = [binary / "pi", "--mode", "rpc", "--model", model]
    assert subprocess.run(cmd, cwd=shared, stdin=subprocess.DEVNULL).returncode != 0
    print("refused")
    with subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True) as pi:
        print(json.dumps(dict(type="prompt", message=prompt, images=[dict(type="image", data=image, mimeType="image/png")])), file=pi.stdin, flush=True)
        wait(True)
        print('{"type":"abort"}', file=pi.stdin, flush=True)
        wait(False)
else:
    def request(path, body, auth=True):
        token = base64.b64encode(("opencode:" + os.environ["OPENCODE_PASSWORD"]).encode()).decode()
        req = Request(url + "/api/session" + path, data=json.dumps(body).encode(),
                      headers={"Authorization": "Basic " + token if auth else "", "Content-Type": "application/json"})
        with urlopen(req, timeout=40) as reply:
            return json.loads(reply.read() or b"{}")

    proc = subprocess.Popen([binary / "opencode", "serve", "--port=0"], stdout=subprocess.PIPE, text=True)
    try:
        url = proc.stdout.readline().strip().split()[-1]
        for auth, code in ((False, 401), (True, 502)):
            try:
                request("", dict(location=dict(directory=shared)), auth)
                raise AssertionError("unsafe request accepted")
            except HTTPError as e:
                assert e.code == code, e
        print("refused")
        provider, ident = model.split("/", 1)
        created = request("", dict(location=dict(directory=cwd), model=dict(providerID=provider, id=ident)))
        session = "/" + created["data"]["id"]
        attachments = Path(os.environ["CATHOUSE_T3_HOME"]) / "userdata/attachments"
        with tempfile.NamedTemporaryFile(dir=attachments, suffix=".png") as f:
            f.write(base64.b64decode(image))
            f.flush()
            request(session + "/prompt", dict(text=prompt, files=[dict(uri=Path(f.name).as_uri(), name="test.png")]))
            wait(True)
        request(session + "/interrupt", {})
        wait(False)
    finally:
        proc.terminate()
        proc.wait(timeout=5)
print("stopped")
