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
  POST /app-capabilities {"person": "owner"}   features read by the enrolled app
  POST /importance-trace {"person": "owner"}   that person's importance trace, read by
       the package's operator command; returns {"rows": [...]}
  POST /tool   {"argv": ["harklight-agent", "--version"]}  only the Agent under test
  POST /invite {"person": "owner", "server": "main"}   a one-use invitation; returns its JSON
  POST /server {"name": "s", "env": ["K=V"], "trust": true}   another Server in
       the same root started with those settings; with trust, this simulator
       trusts its CA
  POST /sign-in-code {"server": "s", "person": "owner"}   a one-time sign-in code; returns {"code": ...}
  POST /push-server {"name": "push"}   another Server in the same root whose
       pushes to Apple go to a local stand-in (e2e/lib/apns_sink.mjs); returns
       {"server": name, "captures": path}
  POST /ranking-server {"name": "r", "person": "p", "scores": {"Title": 0.9}}   another
       Server in the same root, with that person, ranked by a local stand-in
       (e2e/lib/ranker.mjs)
  POST /push-captures {"server": "push"}   what that Server sent to "Apple", one JSON per line
  POST /install-app {"which": "previous" | "candidate"}   installs that app build over
       the installed one (cell C app upgrade; built by e2e/run)
  POST /simulator-push {"payload": {...}}   delivers that payload to the app on
       this leg's simulator (xcrun simctl push), as Apple would
  POST /simulator-files {"photo": "path.png", "file": {"name": "n.txt", "text": "..."}}
       puts the picture in this simulator's Photos library (xcrun simctl addmedia)
       and the file in its Files app, On My iPhone/iPad, for a journey to pick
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
        self.push_sinks = {}
        self.stand_ins = []
        self.servers = {}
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

    def server_with(self, person):
        return next(s for s in self.stack()["servers"].values() if person in s["people"])

    def app_capabilities(self, person):
        person_id = self.server_with(person)["people"][person]["person_id"]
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
            if any(type(features[name]) is not bool for name in ("seen", "unseen", "importance_feedback", "progress_plan_current_steps", "message_files") if name in features):
                raise ValueError("invalid capability in the app's saved /v2/me")
            return {"api": api, "seen": features.get("seen", False), "unseen": features.get("unseen", False),
                    "importance_feedback": features.get("importance_feedback", False),
                    "progress_plan_current_steps": features.get("progress_plan_current_steps") is True,
                    "message_files": features.get("message_files") is True}
        raise ValueError("no saved /v2/me for the enrolled test person")

    def importance_trace(self, person):
        server = self.server_with(person)
        out = self.run([server["package_dir"] + "/bin/harklight", "operator", "importance-trace",
                        "--store", server["state_dir"] + "/relay.sqlite3",
                        "--person", server["people"][person]["person_id"]])
        if out["status"] == 0:
            out["rows"] = [json.loads(line) for line in out["stdout"].splitlines() if line.startswith("{")]
        return out

    def app_chat_state(self, person, item_id):
        """Read this fixture person's actual app model and feed cursor together.

        Return only the requested synthetic item's entry identities/revisions,
        completion and agent-reply metadata; never copy account credentials.
        """
        person_id = self.stack()["servers"]["main"]["people"][person]["person_id"]
        container = subprocess.run(
            ["xcrun", "simctl", "get_app_container", self.device, "co.clicketyclacks.Harklight", "data"],
            capture_output=True, text=True, check=True, timeout=15,
        ).stdout.strip()

        def exact_map(pairs):
            # Swift dictionaries keyed by ExactText encode as alternating keys
            # and values; ExactText itself has a single rawValue property.
            return {pairs[i]["rawValue"]: pairs[i + 1] for i in range(0, len(pairs), 2)}

        matches = []
        for path in Path(container).joinpath("Library", "Application Support", "ClientAPIv2").glob("*/me-v2.json"):
            me = json.loads(path.read_text())
            if me.get("principal", {}).get("person_id") == person_id:
                matches.append(path.parent / "server-model-v2.json")
        if len(matches) != 1:
            raise ValueError("expected one enrolled app model for the fixture person")
        saved = json.loads(matches[0].read_text())
        model = saved["model"]
        item = exact_map(model["items"])[item_id]
        entries = exact_map(exact_map(model["entries"]).get(item_id, []))
        chat = item["chat"]
        return {"cursor": saved["cursor"],
                "loaded": item_id in [key["rawValue"] for key in model["loadedEntryItems"]],
                "has_origin_reply": chat.get("replyGroup") is not None or chat.get("replyRankKey") is not None,
                "entries": [{"id": entry["entryID"]["rawValue"], "rev": entry["rev"],
                             "position": entry["position"]}
                            for entry in sorted(entries.values(), key=lambda entry: entry["position"])]}

    def add_server(self, name, env=(), trust=False, people=None):
        """Another Server named `name` in this stack, started with `env`
        start-up settings. With `trust`, this simulator trusts its CA, as a
        person adds a self-hosted Server's certificate to their phone."""
        if name in self.servers:
            return self.servers[name]
        package = os.environ.get("HARKLIGHT_E2E_SERVER_PACKAGE", "")
        args = ["up", "--server", name, "--server-package", package]
        if people:
            args += ["--people", people]
        for setting in env:
            args += ["--env", setting]
        out = self.verb(args)
        if out["status"] != 0:
            return {"error": f"stack up --server {name} failed: {out['stderr'][-500:]}"}
        if trust:
            ca = self.stack()["servers"][name]["ca_file"]
            out = self.run(["xcrun", "simctl", "keychain", self.device, "add-root-cert", ca])
            if out["status"] != 0:
                return {"error": f"simctl keychain add-root-cert failed: {out['stderr'][-300:]}"}
        self.servers[name] = {"server": name}
        return self.servers[name]

    @staticmethod
    def openssl():
        return next((p for p in ("/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/opt/openssl@3/bin/openssl")
                     if os.path.exists(p)), "openssl")

    def test_certificate(self, folder):
        """A test authority and a localhost certificate it signs: the Server's TLS
        client rejects a self-signed certificate presented as the peer itself."""
        openssl = self.openssl()
        cert, key, ca, ca_key, csr, ext = (os.path.join(folder, f) for f in (
            "cert.pem", "key.pem", "ca.pem", "ca-key.pem", "req.csr", "leaf.ext"))
        with open(ext, "w") as f:
            f.write("basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n"
                    "extendedKeyUsage=serverAuth\nsubjectAltName=DNS:localhost,IP:127.0.0.1\n")
        ec = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes"]
        for argv in ([openssl, "req", "-x509", *ec, "-keyout", ca_key, "-out", ca, "-days", "2",
                      "-subj", "/CN=Harklight e2e test authority",
                      "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign"],
                     [openssl, "req", "-new", *ec, "-keyout", key, "-out", csr, "-subj", "/CN=localhost"],
                     [openssl, "x509", "-req", "-in", csr, "-CA", ca, "-CAkey", ca_key, "-CAcreateserial",
                      "-out", cert, "-days", "2", "-extfile", ext]):
            out = self.run(argv)
            if out["status"] != 0:
                raise OSError(f"{argv[1]} failed: {out['stderr'][-300:]}")
        return ca, cert, key

    def stand_in(self, script, folder, cert, key, argument, log):
        """Starts a Node stand-in from this folder; returns its process and address."""
        ready = os.path.join(folder, "ready")
        process = subprocess.Popen(["node", os.path.join(os.path.dirname(__file__), script), cert, key, argument, ready],
                                   stdout=subprocess.DEVNULL, stderr=open(os.path.join(folder, log), "w"))
        self.stand_ins.append(process)
        deadline = time.monotonic() + 30
        while not os.path.exists(ready) and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.2)
        if not os.path.exists(ready):
            raise OSError(f"{script} did not start")
        with open(ready) as f:
            return process, f.read().strip()

    def ranking_server(self, name, person, scores):
        """A Server named `name`, with `person` on it, whose ranking provider is
        a stand-in that gives each message the score `scores` names for its title."""
        import tempfile
        folder = tempfile.mkdtemp(prefix=f"ranker-{name}-")
        ca, cert, key = self.test_certificate(folder)
        _, url = self.stand_in("ranker.mjs", folder, cert, key, json.dumps(scores), log="ranker.log")
        key_file, link, jar = (os.path.join(folder, f) for f in ("provider.key", "link", "jar"))
        with open(key_file, "w") as f:
            f.write("synthetic\n")
        started = self.add_server(name, [f"ATTENTION_SERVER_JEV_KEY_PATH={key_file}",
                                         f"ERL_FLAGS=-public_key cacerts_path '\"{ca}\"'"], people=person)
        if "error" in started:
            return started
        # The person's own Prioritization page, signed in as a browser.
        out = self.verb(["owner", "--server", name, "--person", person, "browser-sign-in", "--output", link])
        if out["status"] != 0:
            return {"error": f"browser-sign-in failed: {out['stderr'][-300:]}"}
        with open(link) as f:
            address, secret = f.read().strip().split("#", 1)
        origin = address.removesuffix("/sign-in")
        curl = ["curl", "--silent", "--show-error", "--fail", "--output", os.devnull, "-H", f"Origin: {origin}",
                "--cacert", self.stack()["servers"][name]["ca_file"], "--cookie", jar, "--cookie-jar", jar]
        for argv in ([*curl, "-H", "Content-Type: text/plain", "--data-raw", secret, address],
                     [*curl, "--data-urlencode", "algorithm_id=jev-set", "--data-urlencode", "model=synthetic",
                      "--data-urlencode", f"endpoint={url}/v1/systemone", f"{origin}/prioritization"]):
            out = self.run(argv)
            if out["status"] != 0:
                return {"error": f"setting the ranking provider failed: {out['stderr'][-300:]}"}
        return started

    def push_server(self, name):
        """Starts the Apple stand-in and a Server named `name` that pushes to it."""
        import tempfile
        if name in self.push_sinks:
            return self.push_sinks[name]["result"]
        folder = tempfile.mkdtemp(prefix=f"apns-{name}-")
        ca, cert, key = self.test_certificate(folder)
        apns_key, captures = os.path.join(folder, "apns.p8"), os.path.join(folder, "captures.jsonl")
        out = self.run([self.openssl(), "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-out", apns_key])
        if out["status"] != 0:
            return {"error": f"genpkey failed: {out['stderr'][-300:]}"}
        sink, url = self.stand_in("apns_sink.mjs", folder, cert, key, captures, log="sink.log")
        started = self.add_server(name, [f"ATTENTION_SERVER_TEST_APNS_URL={url}",
                                         f"ATTENTION_SERVER_TEST_APNS_CA_FILE={ca}",
                                         f"ATTENTION_SERVER_APNS_KEY_PATH={apns_key}",
                                         "ATTENTION_SERVER_APNS_KEY_ID=E2ETESTKEY",
                                         "ATTENTION_SERVER_APNS_TEAM_ID=E2ETESTTEA"])
        if "error" in started:
            sink.terminate()
            return started
        result = {"server": name, "captures": captures}
        self.push_sinks[name] = {"process": sink, "result": result}
        return result

    def sign_in_code(self, server=None, person=None):
        """A one-time sign-in code from `person` on `server`."""
        import tempfile
        path = os.path.join(tempfile.mkdtemp(prefix="code-"), "code")
        out = self.verb(["owner"] + (["--server", server] if server else []) + (["--person", person] if person else [])
                        + ["sign-in-code", "--output", path])
        if out["status"] == 0 and os.path.exists(path):
            with open(path) as f:
                out["code"] = f.read().strip()
            os.unlink(path)
        return out

    def simulator_push(self, payload):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump(payload, f)
        bundle = os.environ.get("HARKLIGHT_E2E_APP_BUNDLE_ID", "co.clicketyclacks.Harklight")
        return self.run(["xcrun", "simctl", "push", self.device, bundle, f.name])

    def simulator_files(self, photo=None, file=None):
        """Puts a picture in Photos and a file in Files on this leg's simulator, as a person's own would be."""
        out = {"status": 0, "stdout": "", "stderr": ""}
        if photo:
            out = self.run(["xcrun", "simctl", "addmedia", self.device, photo])
            if out["status"] != 0:
                return out
        if file:
            groups = self.run(["xcrun", "simctl", "get_app_container", self.device, "com.apple.DocumentsApp", "groups"])
            local = next((line.split(None, 1)[1].strip() for line in groups["stdout"].splitlines()
                          if line.startswith("group.com.apple.FileProvider.LocalStorage")), None)
            if not local:
                return {"status": 1, "stdout": "", "stderr": "no Files local storage on this simulator: " + groups["stderr"][-300:]}
            folder = Path(local, "File Provider Storage")
            folder.mkdir(parents=True, exist_ok=True)
            Path(folder, os.path.basename(str(file["name"]))).write_text(str(file["text"]))
            self.record(f"simulator-files: {file['name']} in Files")
        return out

    def install_app(self, which):
        """Installs the previous release's app or the candidate over whatever is installed."""
        path = os.environ.get({"previous": "HARKLIGHT_E2E_PREVIOUS_APP",
                               "candidate": "HARKLIGHT_E2E_CANDIDATE_APP"}[which], "")
        if not path or not os.path.isdir(path):
            return {"status": 1, "stdout": "", "stderr": f"no {which} app was built (see logs/previous-app-*.log)"}
        return self.run(["xcrun", "simctl", "install", self.device, path])

    def identity(self, name):
        stack = self.stack()
        if name == os.environ.get("HARKLIGHT_HOSTED_FIXTURE_AGENT"):
            return stack["hosted"]["identities"][name]
        for srv in stack["servers"].values():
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
                if self.path == "/importance-trace":
                    return self.reply(200, driver.importance_trace(body["person"]))
                if self.path == "/app-chat-state":
                    return self.reply(200, driver.app_chat_state(body["person"], body["item_id"]))
                if self.path == "/invite":
                    return self.reply(200, driver.invite(body.get("person"), body.get("server")))
                if self.path == "/server":
                    return self.reply(200, driver.add_server(str(body["name"]), [str(e) for e in body.get("env", [])],
                                                             bool(body.get("trust", False))))
                if self.path == "/sign-in-code":
                    return self.reply(200, driver.sign_in_code(body.get("server"), body.get("person")))
                if self.path == "/push-server":
                    return self.reply(200, driver.push_server(str(body.get("name", "push"))))
                if self.path == "/ranking-server":
                    return self.reply(200, driver.ranking_server(str(body["name"]), str(body["person"]), body["scores"]))
                if self.path == "/push-captures":
                    sink = driver.push_sinks.get(str(body.get("server", "push")))
                    lines = []
                    if sink and os.path.exists(sink["result"]["captures"]):
                        with open(sink["result"]["captures"]) as f:
                            lines = [json.loads(line) for line in f if line.strip()]
                    # For a journey's failure report: which push events the Server
                    # logged (event names and counts only, never values).
                    events = {}
                    server = driver.stack()["servers"].get(str(body.get("server", "push")), {})
                    log = server.get("log", "")
                    if log and os.path.exists(log):
                        with open(log, errors="replace") as f:
                            for line in f:
                                if "push" in line or "apns" in line:
                                    for event in re.findall(r"event=([A-Za-z0-9_.:-]+)", line):
                                        # Codes only (operation, phase, cause, outcome), never values.
                                        codes = " ".join(f"{k}={v}" for k, v in re.findall(
                                            r"\b(operation|phase|cause|outcome|reason|status)=([A-Za-z0-9_.:-]+)", line))
                                        key = f"{event} {codes}".strip()
                                        events[key] = events.get(key, 0) + 1
                    if sink:
                        sink_log = os.path.join(os.path.dirname(sink["result"]["captures"]), "sink.log")
                        if os.path.exists(sink_log):
                            with open(sink_log, errors="replace") as f:
                                events["stand-in log"] = f.read()[-600:]
                    return self.reply(200, {"captures": lines, "push_events": events})
                if self.path == "/install-app":
                    return self.reply(200, driver.install_app(str(body["which"])))
                if self.path == "/simulator-files":
                    return self.reply(200, driver.simulator_files(body.get("photo"), body.get("file")))
                if self.path == "/simulator-push":
                    return self.reply(200, driver.simulator_push(body["payload"]))
                if self.path == "/tool" and body["argv"][:1] == ["harklight-agent"]:
                    return self.reply(200, driver.run([driver.agent, *map(str, body["argv"][1:])]))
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
    import signal
    stack_file, tool, agent, log, ready, device = sys.argv[1:7]
    driver = Driver(stack_file, tool, agent, log, device)

    def stop(*_):
        # Servers a journey added stop with the stack; the stand-ins stop with the driver.
        for process in driver.stand_ins:
            process.terminate()
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    serve(driver, ready)
