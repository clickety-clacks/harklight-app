"""A local remote control for the simulator journeys.

XCUITest code runs inside the simulator and cannot start processes, so the
journeys ask this small HTTP service on the Mac to act for them: run a stack
fixture verb (enroll, owner, person, seed, stop, start) or run an enrolled
identity's real Agent. It adds nothing of its own: every effect is the
fixture's or the Agent's, against the real Server in stack.json.

It listens on 127.0.0.1 only and lives for one leg, started and stopped by
e2e/run. Every request and its outcome are written to the leg's evidence.

  GET  /stack              stack.json as it is now
  POST /verb   {"args": ["owner", "invite"]}            fixture verb (--root added)
  POST /agent  {"identity": "bot", "args": ["send", ...]}  that identity's Agent
  POST /app-capabilities {"person": "owner"}   Seen features read by the enrolled app
  POST /invite {"person": "owner", "server": "main"}   a one-use invitation; returns its JSON
"""
import http.server
import json
import os
from pathlib import Path
import re
import socketserver
import subprocess
import sys
import threading
import time


class Driver:
    def __init__(self, stack_file, tool, agent, log, device):
        self.stack_file = stack_file
        self.tool = tool
        self.agent = agent
        self.log = log
        self.device = device
        self.lock = threading.Lock()

    def stack(self):
        with open(self.stack_file) as f:
            return json.load(f)

    def record(self, line):
        with self.lock, open(self.log, "a") as f:
            f.write(time.strftime("%H:%M:%S ") + line + "\n")

    def run(self, argv, env=None, timeout=300):
        try:
            p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout,
                               env=dict(os.environ, **(env or {})), stdin=subprocess.DEVNULL)
            out = {"status": p.returncode, "stdout": p.stdout, "stderr": p.stderr}
        except subprocess.TimeoutExpired:
            out = {"status": 124, "stdout": "", "stderr": f"timed out after {timeout}s"}
        # The evidence is uploaded; a one-use sign-in code never goes into it.
        logged = re.sub(r"(One-time code: )\S+", r"\1<redacted>", out["stdout"][-1500:] + out["stderr"][-1500:])
        self.record(f"{' '.join(argv[:4])} -> {out['status']}\n{logged}")
        return out

    def verb(self, args):
        root = self.stack()["root"]
        if args[:1] == ["enroll"] and args[1:2] != ["person"] and "--agent" not in args:
            args = [*args, "--agent", self.agent]  # identities use the Agent under test
        return self.run([self.tool, args[0], "--root", root, *args[1:]])

    def invite(self, person=None, server=None):
        import tempfile
        folder = tempfile.mkdtemp(prefix="invite-")
        path = os.path.join(folder, "invitation.json")
        args = (["owner"] + (["--server", server] if server else []) + (["--person", person] if person else [])
                + ["invite", "--output", path])
        out = self.verb(args)
        if out["status"] == 0 and os.path.exists(path):
            with open(path) as f:
                out["invitation"] = json.load(f)
            os.unlink(path)
        return out

    def app_capabilities(self, person):
        person_id = self.stack()["servers"]["main"]["people"][person]["person_id"]
        container = subprocess.run(
            ["xcrun", "simctl", "get_app_container", self.device, "co.clicketyclacks.Harklight", "data"],
            capture_output=True, text=True, check=True, timeout=15,
        ).stdout.strip()
        # Read only the app's saved, authenticated GET /v2/me response. The UI
        # client negotiated this document itself, on its enrolled identity.
        for path in Path(container).joinpath("Library", "Application Support", "ClientAPIv2").glob("*/me-v2.json"):
            me = json.loads(path.read_text())
            if me.get("principal", {}).get("person_id") != person_id:
                continue
            api = me["api"]["version"]
            features = me["features"]
            if not isinstance(api, str) or not api or not isinstance(features, dict):
                raise ValueError("invalid API version or features in the app's saved /v2/me")
            if any(type(features[name]) is not bool for name in ("seen", "unseen") if name in features):
                raise ValueError("invalid Seen capability in the app's saved /v2/me")
            return {"api": api, "seen": features.get("seen", False), "unseen": features.get("unseen", False)}
        raise ValueError("no saved /v2/me for the enrolled test person")

    def identity(self, name):
        for srv in self.stack()["servers"].values():
            for person in srv["people"].values():
                if name in person["identities"]:
                    return person["identities"][name]
        raise KeyError(name)

    def agent_run(self, name, args):
        ident = self.identity(name)
        return self.run([ident.get("agent") or self.agent, *args], env=ident["env"])


def serve(driver, ready_file):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def reply(self, code, body):
            data = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path == "/stack":
                return self.reply(200, driver.stack())
            self.reply(404, {"error": "not found"})

        def do_POST(self):
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
                if self.path == "/verb":
                    return self.reply(200, driver.verb([str(a) for a in body["args"]]))
                if self.path == "/agent":
                    return self.reply(200, driver.agent_run(body["identity"], [str(a) for a in body["args"]]))
                if self.path == "/app-capabilities":
                    return self.reply(200, driver.app_capabilities(body["person"]))
                if self.path == "/invite":
                    return self.reply(200, driver.invite(body.get("person"), body.get("server")))
                self.reply(404, {"error": "not found"})
            except (KeyError, ValueError, TypeError, subprocess.SubprocessError, OSError) as e:
                self.reply(400, {"error": repr(e)})

    class Server(http.server.ThreadingHTTPServer):
        # HTTPServer.server_bind looks up the host's full name, which can stall
        # for a long time on a CI Mac; nothing here needs the name.
        def server_bind(self):
            socketserver.TCPServer.server_bind(self)
            self.server_name, self.server_port = self.server_address[:2]

    server = Server(("127.0.0.1", 0), Handler)
    with open(ready_file, "w") as f:
        f.write(f"http://127.0.0.1:{server.server_address[1]}\n")
    server.serve_forever()


if __name__ == "__main__":
    stack_file, tool, agent, log, ready, device = sys.argv[1:7]
    driver = Driver(stack_file, tool, agent, log, device)

    serve(driver, ready)
