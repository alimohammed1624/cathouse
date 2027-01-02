"""Run with python3 -I test/test_ui.py. No live services, credentials or browser needed."""
import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import time
import unittest
from http.client import HTTPConnection
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
OLD = "private-old-9wnay3ae7"
NEW = "private-new-4ysnc9fm6"
OTHER = "private-other-6ejaf8cg2"
PRESERVE = "# Heading\nUNKNOWN=keep=me\n\n# ANTHROPIC_API_KEY=example\n"


class FrontDesk(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.app = self.folder / "app"   # a clean copy, without folders that a used one may have
        for part in ("bin", "ui"):
            shutil.copytree(ROOT / part, self.app / part, symlinks=True)
        self.env = self.folder / "settings"
        self.env.write_text(PRESERVE + f"ANTHROPIC_API_KEY={OLD}\nANTHROPIC_API_KEY={OTHER}\n"
                            f"CATHOUSE_CODEX_KEY={OLD}\nCATHOUSE_CODEX_URL=https://example.test/v1")
        self.login = self.folder / "settings.ui-login"
        self.vars = dict(HOME=temp.name, XDG_RUNTIME_DIR=temp.name, CATHOUSE_ENV=str(self.env), CATHOUSE_UI_PORT="0",
                         CATHOUSE_T3_HOME=temp.name, CATHOUSE_T3=str(self.folder / "t3"),
                         PATH=temp.name + ":/usr/bin:/bin")
        # Record arguments. Send fake credentials to stderr on every invocation.
        for command in ("incus", "systemctl", "t3"):
            script = self.folder / command
            script.write_text(f"""#!/bin/sh
echo "$@" >> "$HOME/calls"
echo '{OLD}' >&2
case "$1" in
  list) echo "cathouse-123456789abc,STOPPED,,1.21GiB,/project,false,$(cat "$HOME/uuid" 2>/dev/null || echo uuid-1)" ;;
  --user) echo active ;;
  pair) echo 'http://localhost:3780/pair#example' ;;
  *) exit 1 ;;
esac
""")
            script.chmod(0o700)
        self.proc = subprocess.Popen([self.app / "bin/cathouse-ui"], env=self.vars,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.addCleanup(self.stop)
        for _ in range(150):
            if self.login.exists():
                break
            time.sleep(.02)
        link = urlsplit(self.login.read_text().strip())
        self.host = link.netloc
        self.token = link.fragment
        self.cookie = ""
        data, headers = self.request("/login", {"token": self.token})
        self.cookie = headers["Set-Cookie"].split(";")[0]
        self.route = json.loads(data)["path"]

    def no_keys(self, text):
        for key in (OLD, NEW, OTHER):
            for piece in (key[:10], key[-9:]):
                self.assertNotIn(piece, text)

    def stop(self):
        self.proc.terminate()
        log, _ = self.proc.communicate(timeout=5)
        self.no_keys(log.decode())
        self.assertNotIn(self.token, log.decode())
        if (self.folder / "calls").exists():
            self.no_keys((self.folder / "calls").read_text())

    def request(self, path, data=None, expected=200, **extra):
        conn = HTTPConnection(self.host, timeout=5)
        headers = {"Cookie": self.cookie}
        if data is not None:
            headers.update({"Content-Type": "application/json", "Origin": "http://" + self.host})
        headers.update(extra)
        try:
            conn.request("GET" if data is None else "POST", path,
                         None if data is None else json.dumps(data), headers)
            response = conn.getresponse()
            body = response.read().decode()
            self.no_keys(body + str(response.headers))
            self.assertNotIn(self.token, body + str(response.headers))
            self.assertEqual(response.status, expected, body)
            self.assertEqual(response.headers["Cache-Control"], "no-store")
            return body, response.headers
        finally:
            conn.close()

    def send(self, expected=200, **data):
        if data["action"] in ("model", "limits") and "rev" not in data:   # what an up-to-date page sends
            now = self.status()
            data["rev"] = now["limitsRev"] if data["action"] == "limits" else now["models"][data["provider"]]["rev"]
        return json.loads(self.request(self.route + "action", data, expected)[0])

    def status(self):
        return json.loads(self.request(self.route + "status")[0])

    def test_auth(self):
        self.assertEqual(stat.S_IMODE(self.login.stat().st_mode), 0o600)
        self.assertGreaterEqual(len(self.token), 40)
        for alias in ("ui", "frontdesk"):
            output = subprocess.check_output([self.app / "bin/cathouse", alias], env=self.vars, text=True)
            self.assertIn(self.login.read_text().strip(), output)
            self.no_keys(output)
        _, h = self.request("/login", {"token": self.token})
        self.assertIn("HttpOnly", h["Set-Cookie"])
        self.assertIn("SameSite=Strict", h["Set-Cookie"])
        self.assertIn("Path=" + self.route, h["Set-Cookie"])
        self.request("/login", {"token": OLD}, 403)
        self.request("/login", {"token": self.token}, 403, Origin="null")
        self.request("/login", expected=403, Host="attacker.test")
        for endpoint in ("", "status", "login/claude", "login/codex", "action"):
            self.request(self.route + endpoint, expected=401, Cookie="")
            self.request(self.route + endpoint, expected=403, Origin="https://attacker.test")
            self.request(self.route + endpoint, expected=403, Host="localhost:9999")
        page, _ = self.request(self.route, expected=401, Cookie="", Accept="text/html")
        self.assertIn("cathouse frontdesk", page)
        action = self.route + "action"
        self.request(action, {}, 401, Cookie="desk=bad")
        self.request(action, {}, 403, Origin="")
        self.request(action, {}, 403, Origin="https://attacker.test")
        self.request(action, {}, 400, **{"Content-Type": "text/plain"})
        html, headers = self.request(self.route)
        csp = headers["Content-Security-Policy"]
        self.assertIn("default-src 'none'", csp)
        self.assertIn("frame-ancestors 'none'", csp)
        self.assertNotIn("unsafe-", csp)
        self.assertIn('nonce="' + csp.split("script-src 'nonce-")[1].split("'")[0] + '"', html)
        self.assertEqual(headers["Referrer-Policy"], "no-referrer")

    def test_look(self):
        """Every file the pages ask for is there, also before signing in, and nothing else is."""
        pages = self.request(self.route)[0], self.request("/login")[0], self.request(self.route, expected=401, Cookie="", Accept="text/html")[0]
        css = (ROOT / "ui/nightshift.css").read_text() + (ROOT / "ui/frontdesk.css").read_text()
        files = {name for page in pages for name in re.findall(r'(?:href|src)="(/[\w./-]+)"', page)} | {"/" + name for name in re.findall(r'url\("([^"]+)"\)', css)}
        self.assertGreaterEqual(len(files), 7)
        for name in files:
            conn = HTTPConnection(self.host, timeout=5)
            self.addCleanup(conn.close)
            conn.request("GET", name)
            response = conn.getresponse()
            self.assertEqual((response.status, response.read()), (200, (ROOT / "ui" / name[1:]).read_bytes()), name)
            self.assertIn(response.headers["Content-Type"], ("text/css", "image/svg+xml", "font/woff2"))
        for name in ("/index.html", "/../bin/cathouse", "/fonts", "/fonts/", "/fonts/OFL-DM-Sans.txt"):
            self.request(name, expected=401, Cookie="")
        self.request("/nightshift.css", {}, 401, Cookie="")
        self.request("/nightshift.css", expected=403, Host="attacker.test")

    def test_models_and_atomic_file(self):
        self.model("claude", method="api", address=None, set=True, login=False)
        with self.env.open() as before:
            self.send(action="model", provider="claude", method="plan", key=NEW)
            self.assertIn(OLD, before.read())
        self.assertEqual(stat.S_IMODE(self.env.stat().st_mode), 0o600)
        self.assertEqual(self.env.read_text(), PRESERVE + f"CATHOUSE_CODEX_KEY={OLD}\n"
                         f"CATHOUSE_CODEX_URL=https://example.test/v1\nCLAUDE_CODE_OAUTH_TOKEN={NEW}\n")
        for provider in ("codex", "claude"):
            for method in ("gateway", "api", "plan")[:3 if provider == "claude" else 2]:
                self.send(action="model", provider=provider, method=method,
                          url="https://gateway.example/v1", key=NEW)
                # Claude Code adds /v1 itself, and Codex expects it.
                address = {"gateway": "https://gateway.example" + ("/v1" if provider == "codex" else ""),
                           "api": "https://api.openai.com/v1" if provider == "codex" else None}.get(method)
                self.model(provider, method=method, address=address, set=True, login=False)
        self.send(400, action="model", provider="codex", method="plan")   # not signed in yet
        (self.folder / "codex").mkdir()
        (self.folder / "codex/auth.json").write_text(OLD)
        self.send(action="model", provider="codex", method="plan")
        self.model("codex", method="plan", address=None, set=True, login=True)
        self.assertEqual(self.env.read_text(), PRESERVE + f"CLAUDE_CODE_OAUTH_TOKEN={NEW}\n")
        self.send(action="limits", cpu=3, memory=4, disk=12, running=2, idle=45)
        self.assertIn("CATHOUSE_IDLE=2700\n", self.env.read_text())
        self.assertIn("CATHOUSE_DISK=12GiB\n", self.env.read_text())
        self.assertEqual(self.status()["limits"]["memory"], 4)

    def model(self, provider, **expected):
        actual = self.status()["models"][provider]
        self.assertEqual({k: actual[k] for k in expected}, expected)

    def test_stale_pages(self):
        old = self.status()
        self.send(action="model", provider="codex", method="api", key=NEW)
        self.send(action="limits", cpu=3, memory=4, disk=12, running=2, idle=45)
        saved = self.env.read_bytes()
        self.send(409, action="model", provider="codex", method="gateway", key=OTHER, url="http://localhost:1",
                  rev=old["models"]["codex"]["rev"])
        self.send(409, action="limits", cpu=1, memory=1, disk=1, running=1, idle=1, rev=old["limitsRev"])
        self.assertEqual(self.env.read_bytes(), saved)
        # A container that replaced the one on the page must never be touched.
        (self.folder / "uuid").write_text("uuid-2")
        for cmd in ("checkout", "freshenup", "lightsout"):
            self.send(409, action=cmd, name="cathouse-123456789abc", id=old["sessions"][0]["id"])
        self.send(409, action="checkout", name="cathouse-aaaaaaaaaaaa", id="uuid-2")
        self.assertNotIn("delete", (self.folder / "calls").read_text())

    def test_what_sessions_do(self):
        cli = self.app / "bin/cathouse"   # stands in for the command line, and says how it was called
        about = dict(session="cathouse-123456789abc", id="uuid-1", doing="idle", idleSeconds=5, stopsInSeconds=60, removedInSeconds=None, settled=None, agents=["claude"],
                     chat="<b>Fix it</b>", servers=[dict(port=3000, address="http://localhost:3001")], screen=False)
        stub = "#!/bin/sh\n" + 'echo "$* was=$CATHOUSE_WAS" >>"$HOME/asked"\n' + 'case "$1" in ls) cat "$HOME/about" ;; *) cat "$HOME/refuses" >&2 && exit 1; exit 0 ;; esac\n'
        cli.write_text(stub)
        (self.folder / "about").write_text(json.dumps([about]))
        room = self.status()["sessions"][0]
        self.assertEqual([room[key] for key in ("doing", "idle", "stopsIn", "goesIn", "settled", "agents", "chat")], ["idle", 5, 60, None, None, ["claude"], "<b>Fix it</b>"])
        for other in ("not json", json.dumps([{**about, "id": "another"}]), json.dumps([{"session": "cathouse-123456789abc"}]), "[1]", ""):   # it works without
            (self.folder / "about").write_text(other)
            self.assertNotIn("doing", self.status()["sessions"][0])
        stop = dict(action="lightsout", name="cathouse-123456789abc", id="uuid-1")
        (self.folder / "refuses").write_text("cathouse: that session started working in the meantime. Check it, then try again.\n")
        self.assertIn("started working", self.send(409, **stop, busy=False, state="running")["error"])
        (self.folder / "refuses").unlink()
        self.send(**stop, busy=True, state="running")   # somebody agreed to it
        asked = [line for line in (self.folder / "asked").read_text().splitlines() if line.startswith("lightsout")]
        self.assertEqual([line.rpartition("was=")[2] for line in asked], ["running", ""])

    def test_names(self):
        for folder, expected in (
            ("/work/app", ("app", "/work/app", "/work/app")),
            (f"{self.folder}/code/client-a/web", ("web", "~/code/client-a/web", "~/code/client-a/web")),
            (f"{self.folder}/a/b/c/d/web", ("web", "~/…/d/web", "~/a/b/c/d/web")),
            (f"{self.folder}/worktrees/shop/fix-0123456789abcdef", ("shop/fix", "T3 Code chat", "T3 Code chat")),
        ):
            (self.folder / "incus").write_text(f"#!/bin/sh\necho 'cathouse-123456789abc,RUNNING,,305.79MiB,{folder},false,u'\n")
            room = self.status()["sessions"][0]
            self.assertEqual((room["project"], room["where"], room["path"]), expected)

    def test_gateway_without_key(self):
        save = lambda **data: self.send(action="model", provider="claude", method="gateway", **data)
        saved = lambda: [line for line in self.env.read_text().splitlines() if line.startswith("ANTHROPIC_AUTH_TOKEN=")]
        save(url="http://localhost:1234", key="")
        self.assertEqual(saved(), ["ANTHROPIC_AUTH_TOKEN=none"])
        save(url="http://localhost:1234", key=NEW)
        save(url="http://localhost:1234/v1/", key="")   # the same address keeps its key
        self.assertEqual(saved(), ["ANTHROPIC_AUTH_TOKEN=" + NEW])
        save(url="http://elsewhere.test", key="")       # and another one never gets it
        self.assertEqual(saved(), ["ANTHROPIC_AUTH_TOKEN=none"])

    def test_passing(self):
        self.assertEqual(self.status()["passing"], {"github": True, "variables": True, "updates": True, "desktop": True})
        self.send(action="passing", what="github", on=False)
        self.assertEqual(self.status()["passing"], {"github": False, "variables": True, "updates": True, "desktop": True})
        self.send(400, action="passing", what="PATH", on=False)
        self.send(400, action="passing", what="github", on="no")

    def test_custom_limits(self):
        self.env.write_text(self.env.read_text() + "\nCATHOUSE_MEM=1536MiB\n")
        now = self.status()
        self.assertEqual((now["limits"]["memory"], now["customLimits"]), (None, {"memory": "1536MiB"}))
        self.send(action="limits", cpu=3, memory=None, disk=12, running=2, idle=45)
        self.assertIn("CATHOUSE_MEM=1536MiB\n", self.env.read_text())
        self.send(400, action="limits", cpu=None, memory=None, disk=12, running=2, idle=45)

    def test_login_input(self):
        for data in (dict(provider="pi", step="start"), dict(provider="claude", step="code", code="x\nrm")):
            result = self.request(self.route + "action", {"action": "login", **data}, 400 if data["provider"] == "pi" else 200)
        self.assertEqual(json.loads(result[0]), {"state": "idle"})   # nothing is running, so there's nothing to type into

    def test_validation(self):
        original = self.env.read_bytes()
        for bad in ("", "a\nPATH=/bad", "a\rfoo", "a\0b", "a\\", "a b", [], None):
            self.send(400, action="model", provider="claude", method="api", key=bad)
        for url in ("file:///etc", "https://foo@bar", "http://example\nPATH=x", "https://e/?x=y"):
            self.send(400, action="model", provider="codex", method="gateway", key=NEW, url=url)
        for invalid in (0, -1, 1.5, True, "10", 999999999):
            self.send(400, action="limits", cpu=invalid, memory=4, disk=10, running=2, idle=3)
        for name in ("cathouse-base", "cathouse-123456789abc\n", "bad;exit", "-f", [], None):
            self.send(400, action="checkout", name=name)
        self.send(400, action="exec", name="cathouse-123456789abc")
        # Reading the status is fine. Nothing may have been changed.
        for call in (self.folder / "calls").read_text().splitlines():
            self.assertRegex(call, r"^(list|query|--user is-active) ")
        self.assertEqual(self.env.read_bytes(), original)

    def test_safe_output(self):
        self.assertEqual(self.send(action="pair")["link"], "http://localhost:3780/pair#example")
        (self.folder / "t3").unlink()
        self.assertIsNone(self.status()["t3"])
        self.send(400, action="pair")
        (self.folder / "incus").write_text(f"#!/bin/sh\necho {NEW}; echo {OLD} >&2; exit 1\n")
        self.assertIsNone(self.status()["sessions"])
        self.send(400, action="lightsout", name="cathouse-123456789abc")


if __name__ == "__main__":
    unittest.main()
