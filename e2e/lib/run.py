"""The app repository's e2e entry point (harklight-e2e contract C2).

Runs one suite, chosen by HARKLIGHT_E2E_SUITE:

  app-lib     the app's networking and data library (NativeRelay) on this Mac,
              through `swift test`, against the Server in stack.json
  ios-iphone  the app on an iPhone simulator, through XCUITest
  ios-ipad    the app on an iPad simulator, through XCUITest

Each journey is listed once in e2e/journeys.json with its C3 areas and the
test that runs it. result.json is written before anything runs, with every
selected journey `not_run`, and rewritten as each one finishes. A journey
that skips with a message starting "does not apply:" (a feature the builds
under test predate) writes no row; its reason goes in result.json's `note`.
"""
import argparse
import datetime
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
AREAS = ["enroll", "send", "answer", "chat", "feed", "files", "inbox", "fyi-progress", "focus-priority",
         "push", "shared-groups", "mcp", "hosted-account", "hosted-billing", "hosted-onboarding",
         "upgrade", "install", "tightbeam"]
HOSTED_SUITES = ("hosted-ios-iphone", "hosted-ios-ipad")
HOSTED_INPUTS = ("ORIGIN", "EMAIL", "MAIL", "AGENT", "REVISION")
SUITES = ("app-lib", "ios-iphone", "ios-ipad", *HOSTED_SUITES)


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def git_commit():
    try:
        return subprocess.run(["git", "-C", str(REPO), "rev-parse", "HEAD"], capture_output=True, text=True,
                              check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None


class Usage(Exception):
    pass


def parse(argv):
    p = argparse.ArgumentParser(prog="e2e/run", add_help=True)
    p.add_argument("--stack", required=True)
    p.add_argument("--select", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--suite", help="by hand only; the runner sets HARKLIGHT_E2E_SUITE")
    try:
        a = p.parse_args(argv)
    except SystemExit:
        raise Usage("bad options")
    a.suite = os.environ.get("HARKLIGHT_E2E_SUITE") or a.suite or "app-lib"
    if a.suite not in SUITES:
        raise Usage(f"unknown suite {a.suite}; expected one of {', '.join(SUITES)}")
    if a.select == "all":
        a.areas = "all"
    else:
        a.areas = [x.strip() for x in a.select.split(",") if x.strip()]
        unknown = [x for x in a.areas if x not in AREAS]
        if unknown or not a.areas:
            raise Usage(f"unknown areas: {', '.join(unknown) or '(none)'}")
    a.stack = os.path.abspath(a.stack)
    a.out = os.path.abspath(a.out)
    return a


class Report:
    def __init__(self, a, journeys, stack):
        self.path = pathlib.Path(a.out) / "result.json"
        servers = {name: {"version": s.get("version", ""), "package_sha256": s.get("package_sha256"),
                          "source_commit": s.get("source_commit")}
                   for name, s in (stack.get("servers") or {}).items()}
        main = (stack.get("servers") or {}).get("main", {})
        self.data = {
            "schema": 1,
            "suite": a.suite,
            "suite_commit": git_commit(),
            "select": a.areas,
            "versions": {k: v for k, v in {"server": main.get("version"), "app": git_commit()}.items() if v},
            "servers": servers,
            "started_at": now(),
            "finished_at": None,
            "operations": [{"name": j["name"], "areas": j["areas"], "status": "not_run", "detail": "not reached",
                            "duration_ms": None, "evidence": None, "stands_in": j.get("stands_in", [])}
                           for j in journeys],
            "passed": False,
        }
        if a.suite in HOSTED_SUITES and os.environ.get("HARKLIGHT_HOSTED_FIXTURE_REVISION"):
            self.data["versions"]["hosted"] = os.environ["HARKLIGHT_HOSTED_FIXTURE_REVISION"]
        self.left_out = {}
        self.save()

    def row(self, index, **fields):
        self.data["operations"][index].update(fields)
        self.save()

    def leave_out(self, index, reason):
        self.left_out[index] = reason

    def finish(self):
        ops = self.data["operations"]
        if self.left_out:
            self.data["note"] = "; ".join(f"{ops[i]['name']}: does not apply: {reason}"
                                          for i, reason in sorted(self.left_out.items()))
            ops[:] = [o for i, o in enumerate(ops) if i not in self.left_out]
        self.data["passed"] = all(o["status"] == "pass" for o in ops)
        self.data["finished_at"] = now()
        self.save()
        return self.data["passed"]

    def save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.data, indent=2) + "\n")
        tmp.replace(self.path)


def agent_version(agent):
    if not agent:
        return None
    try:
        out = subprocess.run([agent, "--version"], capture_output=True, text=True, timeout=30).stdout
    except OSError:
        return None
    m = re.search(r"(\d+\.\d+\.\d+\S*)", out)
    return m.group(1) if m else None


def first_failure(text):
    for pattern in (r"error: .*", r"XCTAssert\w*.*failed.*", r"failed - .*", r"Timed out.*", r"skipped.*"):
        m = re.search(pattern, text)
        if m:
            return m.group(0)[:500]
    return "failed; see the evidence log"


def log_tail(path, lines=200):
    try:
        return "\n".join(pathlib.Path(path).read_text(errors="replace").splitlines()[-lines:])
    except OSError:
        return ""


def run_logged(argv, log, env=None, cwd=None, timeout=None):
    log.parent.mkdir(parents=True, exist_ok=True)
    with open(log, "w") as f:
        f.write("$ " + " ".join(argv) + "\n")
        f.flush()
        try:
            return subprocess.run(argv, stdout=f, stderr=subprocess.STDOUT, env=env, cwd=cwd, timeout=timeout).returncode
        except subprocess.TimeoutExpired:
            f.write(f"\n[e2e/run] timed out after {timeout}s\n")
            return 124


# ---------------------------------------------------------------- app-lib
def run_app_lib(a, journeys, report, env):
    package = REPO / "NativeRelay"
    out = pathlib.Path(a.out)
    build_log = out / "evidence" / "build" / "swift-build.log"
    code = run_logged(["swift", "build", "--build-tests", "--package-path", str(package)], build_log, env=env)
    if code != 0:
        detail = "build failed: " + first_failure(log_tail(build_log))
        for i, _ in enumerate(journeys):
            report.row(i, status="not_run", detail=detail, evidence="evidence/build/")
        return
    for i, j in enumerate(journeys):
        # One folder per journey: several journeys share an id (AL-03, AL-05).
        slug = j["name"].split(" ", 1)[0] + "-" + j["test"].rsplit("/", 1)[-1]
        evidence = out / "evidence" / slug
        evidence.mkdir(parents=True, exist_ok=True)
        log = evidence / "swift-test.log"
        test_env = dict(env, HARKLIGHT_E2E_EVIDENCE=str(evidence))
        start = time.monotonic()
        code = run_logged(["swift", "test", "--skip-build", "--package-path", str(package),
                           "--filter", "^" + re.escape(j["test"]) + "$"], log, env=test_env,
                          timeout=j.get("timeout_s", 1200))
        ms = int((time.monotonic() - start) * 1000)
        text = log_tail(log, 400)
        ran = re.search(r"Executed [1-9]\d* tests?", text)
        skipped = re.search(r"Test Case .* skipped", text) or re.search(r"with [1-9]\d* tests? skipped", text)
        if code == 0 and skipped:
            reason = re.search(r"skipped[^\n]*?[-:] (.*)", text)
            not_applicable = reason and re.match(r"does not apply: ?(.*)", reason.group(1))
            if not_applicable:
                report.leave_out(i, not_applicable.group(1)[:300] or "see the log")
                continue
            report.row(i, status="not_run", detail="skipped: " + (reason.group(1)[:300] if reason else "see the log"),
                       duration_ms=ms, evidence=f"evidence/{slug}/")
        elif code == 0 and ran:
            report.row(i, status="pass", detail="", duration_ms=ms, evidence=f"evidence/{slug}/")
        elif code == 0 and not ran:
            report.row(i, status="not_run", detail="the test was not found", duration_ms=ms,
                       evidence=f"evidence/{slug}/")
        else:
            report.row(i, status="fail", detail=first_failure(text), duration_ms=ms, evidence=f"evidence/{slug}/")


# ---------------------------------------------------------------- simulator
APP_BUNDLE = "co.clicketyclacks.Harklight"


def build_previous_app(commit, device, logs):
    """Builds the app at `commit` for this simulator, unsigned, in a separate
    worktree. Returns the .app path, or "" if it could not be built (the
    upgrade journey then reports why)."""
    tree = pathlib.Path(tempfile.mkdtemp(prefix="previous-app-"))
    src = tree / "src"
    # (log name, command, folder, must succeed). The fetch may fail when the
    # commit is already here; older commits may have no TLS fixture script.
    steps = [("fetch", ["git", "fetch", "--no-tags", "origin", commit], REPO, False),
             ("worktree", ["git", "worktree", "add", "--detach", str(src), commit], REPO, True),
             ("tls", [str(src / "Scripts" / "prepare-test-tls.sh")], src, False),
             ("xcodegen", ["xcodegen", "generate"], src, True),
             ("build", ["xcodebuild", "-project", "Harklight.xcodeproj", "-scheme", "Harklight",
                        "-configuration", "Debug", "-destination", f"id={device}", "-derivedDataPath", str(tree / "dd"),
                        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "build"], src, True)]
    for name, argv, cwd, required in steps:
        if name == "tls" and not pathlib.Path(argv[0]).exists():
            continue
        if run_logged(argv, logs / f"previous-app-{name}.log", cwd=str(cwd)) != 0 and required:
            return ""
    apps = sorted((tree / "dd" / "Build" / "Products").glob("*-iphonesimulator/*.app"))
    return str(apps[0]) if apps else ""


SCHEME = "HarklightE2E"


# The Duo has its own legs; it is picked only when requested by name.
DUO_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"


def pick_simulator(family):
    """The newest available iOS 27+ device type of the family, on its newest runtime.

    For iPhones, the newest is the first type simctl lists for the runtime,
    and the iPhone Duo is skipped unless requested, so the iPhone suite runs
    on a standard iPhone. Other families keep the type's identifier order.
    """
    runtimes = json.loads(subprocess.run(["xcrun", "simctl", "list", "runtimes", "-j"],
                                         capture_output=True, text=True, check=True).stdout)["runtimes"]
    choices = []
    requested_type = os.environ.get("HARKLIGHT_E2E_SIMULATOR_TYPE")
    for runtime in runtimes:
        identifier = runtime["identifier"]
        version = re.search(r"iOS-(\d+)-(\d+)", identifier)
        if not runtime.get("isAvailable") or not version or int(version.group(1)) < 27:
            continue
        devices = runtime.get("supportedDeviceTypes", [])
        for order, device in enumerate(devices):
            if device.get("productFamily") != family:
                continue
            if requested_type and device["identifier"] != requested_type:
                continue
            if not requested_type and device["identifier"] == DUO_TYPE:
                continue
            rank = -order if family == "iPhone" else device["identifier"]
            choices.append(((int(version.group(1)), int(version.group(2))), rank, identifier, device["identifier"]))
    if not choices:
        raise RuntimeError(f"no available iOS 27 or newer {family} simulator matching the requested type" if requested_type else f"no available iOS 27 or newer {family} simulator")
    choices.sort()
    _, _, runtime, kind = choices[-1]
    return runtime, kind


def register_simulator(device):
    """Let the runner clean up this device if cancellation interrupts our finally block."""
    registry = os.environ.get("MAC_TEST_SIMULATOR_REGISTRY")
    if registry:
        with open(registry, "a", encoding="ascii") as devices:
            devices.write(device + "\n")


def run_simulator(a, journeys, report, env):
    out = pathlib.Path(a.out)
    logs = out / "evidence" / "build"
    logs.mkdir(parents=True, exist_ok=True)
    family = "iPad" if a.suite.endswith("-ipad") else "iPhone"
    stack = json.loads(pathlib.Path(a.stack).read_text())
    ca_file = stack["servers"]["main"]["ca_file"]
    device = driver = None

    def all_rows(status, detail, evidence="evidence/build/"):
        # Only rows not reached yet; a finished journey keeps its result.
        for i, _ in enumerate(journeys):
            if report.data["operations"][i]["detail"] == "not reached":
                report.row(i, status=status, detail=detail, evidence=evidence)

    hosted = a.suite in HOSTED_SUITES
    if hosted:
        missing = [f"HARKLIGHT_HOSTED_FIXTURE_{name}" for name in HOSTED_INPUTS
                   if not env.get(f"HARKLIGHT_HOSTED_FIXTURE_{name}")]
        if missing:
            return all_rows("not_run", "missing Hosted fixture inputs: " + ", ".join(missing))
    try:
        runtime, kind = pick_simulator(family)
        device = subprocess.run(["xcrun", "simctl", "create", f"E2E-{a.suite}-{os.getpid()}", kind, runtime],
                                capture_output=True, text=True, check=True).stdout.strip()
        register_simulator(device)
        subprocess.run(["xcrun", "simctl", "boot", device], check=True)
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, capture_output=True)
        # Trust the fixture CAs only in this disposable simulator.
        hosted_ca = stack.get("hosted", {}).get("site_ca_file") if hosted else None
        certificates = list(dict.fromkeys(filter(None, (ca_file, hosted_ca))))
        for certificate in certificates:
            subprocess.run(["xcrun", "simctl", "keychain", device, "add-root-cert", certificate], check=True)
        # The project lists the app's public test TLS fixtures; they are made
        # locally (never committed), as Scripts/verify.sh does.
        run_logged([str(REPO / "Scripts" / "prepare-test-tls.sh")], logs / "prepare-test-tls.log", cwd=str(REPO))
        if subprocess.run(["which", "xcodegen"], capture_output=True).returncode == 0:
            run_logged(["xcodegen", "generate"], logs / "xcodegen.log", cwd=str(REPO))
        derived = REPO / "DerivedData-e2e"
        common = ["xcodebuild", "-project", str(REPO / "Harklight.xcodeproj"), "-scheme", SCHEME,
                  "-destination", f"id={device}", "-derivedDataPath", str(derived),
                  "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-"]
        if run_logged(common + ["build-for-testing"], logs / "xcodebuild.log", env=env, cwd=str(REPO)) != 0:
            return all_rows("not_run", "build failed: " + first_failure(log_tail(logs / "xcodebuild.log", 400)))

        # Cell C (app upgrade): the previous release's app, built here from its commit.
        previous = os.environ.get("HARKLIGHT_E2E_PREVIOUS_APP_COMMIT", "")
        env["HARKLIGHT_E2E_CANDIDATE_APP"] = str(derived / "Build" / "Products" / "Debug-iphonesimulator" / "Harklight.app")
        if previous and any("upgrade" in j["areas"] for j in journeys):
            built = build_previous_app(previous, device, logs)
            if built:
                env["HARKLIGHT_E2E_PREVIOUS_APP"] = built

        ready = out / "evidence" / "driver.url"
        ready.unlink(missing_ok=True)
        driver_out = out / "evidence" / "driver.out"
        with open(driver_out, "w") as f:
            driver = subprocess.Popen([sys.executable, str(REPO / "e2e" / "lib" / "driver.py"), a.stack,
                                       env["HARKLIGHT_E2E_STACK_TOOL"], env["HARKLIGHT_E2E_AGENT"],
                                       str(out / "evidence" / "driver.log"), str(ready), device], env=env,
                                      stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        deadline = time.monotonic() + 30
        while not ready.exists() and driver.poll() is None and time.monotonic() < deadline:
            time.sleep(0.2)
        if not ready.exists():
            why = f"exit {driver.poll()}" if driver.poll() is not None else "no address after 30 s"
            return all_rows("not_run", f"the local driver did not start ({why}): "
                            + (log_tail(driver_out, 3).replace("\n", " | ")[-500:] or "no output"))
        url = ready.read_text().strip()

        for i, j in enumerate(journeys):
            slug = j["name"].split(" ", 1)[0] + "-" + j["test"].rsplit("/", 1)[-1]
            evidence = out / "evidence" / slug
            evidence.mkdir(parents=True, exist_ok=True)
            # Each journey starts from a fresh install, as a new phone would.
            # Uninstalling keeps the simulator keychain, where the default
            # account store lives, so clear it and trust the fixture CAs again.
            subprocess.run(["xcrun", "simctl", "uninstall", device, APP_BUNDLE], capture_output=True)
            subprocess.run(["xcrun", "simctl", "keychain", device, "reset"], check=True)
            for certificate in certificates:
                subprocess.run(["xcrun", "simctl", "keychain", device, "add-root-cert", certificate], check=True)
            test_env = dict(env, TEST_RUNNER_HARKLIGHT_E2E_DRIVER=url,
                            TEST_RUNNER_HARKLIGHT_E2E_RUN=f"{os.getpid()}-{slug}",
                            TEST_RUNNER_HARKLIGHT_E2E_REQUIRE_UNSEEN=env.get("HARKLIGHT_E2E_REQUIRE_UNSEEN", ""))
            # What a cell C upgrade journey needs to know (the driver does the work).
            for name in ("HARKLIGHT_E2E_UPGRADE_SERVER_PACKAGE", "HARKLIGHT_E2E_PREVIOUS_APP_COMMIT",
                         "HARKLIGHT_E2E_PREVIOUS_APP", "HARKLIGHT_E2E_CELL"):
                if env.get(name):
                    test_env["TEST_RUNNER_" + name] = env[name]
            if hosted:
                for name in (*HOSTED_INPUTS, "ACCOUNT"):
                    key = f"HARKLIGHT_HOSTED_FIXTURE_{name}"
                    if env.get(key):
                        test_env[f"TEST_RUNNER_{key}"] = env[key]
            start = time.monotonic()
            code = run_logged(common + ["-only-testing:" + j["test"], "-collect-test-diagnostics", "never",
                                        "-resultBundlePath", str(evidence / "result.xcresult"),
                                        "test-without-building"],
                              evidence / "xcodebuild.log", env=test_env, cwd=str(REPO),
                              timeout=j.get("timeout_s", 1800))
            ms = int((time.monotonic() - start) * 1000)
            text = log_tail(evidence / "xcodebuild.log", 600)
            passed = re.search(r"Test [Cc]ase .* passed", text)
            skipped = re.search(r"Test [Cc]ase .* skipped", text)
            if code == 0 and skipped:
                reason = re.search(r"Test skipped - (.*)", text)
                report.row(i, status="not_run", detail="skipped: " + (reason.group(1)[:300] if reason else "see the log"),
                           duration_ms=ms, evidence=f"evidence/{slug}/")
            elif code == 0 and passed:
                partial = re.search(r"^E2E assertions: (does not apply: .+)$", text, re.MULTILINE)
                report.row(i, status="pass", detail=partial.group(1) if partial else "",
                           duration_ms=ms, evidence=f"evidence/{slug}/")
            else:
                report.row(i, status="fail", detail=first_failure(text), duration_ms=ms, evidence=f"evidence/{slug}/")
    except (RuntimeError, subprocess.CalledProcessError, OSError) as e:
        all_rows("not_run", f"simulator setup failed: {e}")
    finally:
        if driver:
            driver.terminate()
        if device:
            subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True)
            subprocess.run(["xcrun", "simctl", "delete", device], capture_output=True)


def main(argv):
    try:
        a = parse(argv)
    except Usage as e:
        print(f"e2e/run: {e}", file=sys.stderr)
        return 2
    manifest = json.loads((REPO / "e2e" / "journeys.json").read_text())
    every = manifest["suites"].get(a.suite, [])
    # Upgrade journeys belong to version cell C, which selects `upgrade`; `all` leaves them out.
    journeys = [j for j in every if (a.areas == "all" and "upgrade" not in j["areas"])
                or (a.areas != "all" and set(j["areas"]) & set(a.areas))]
    # A cell C leg is given one input: a Server upgrade or an app update. The other upgrade journey
    # has nothing to run against, so it is left out rather than reported as not run.
    needs = {"testServerUpgrade": "HARKLIGHT_E2E_UPGRADE_SERVER_PACKAGE",
             "testAppUpgrade": "HARKLIGHT_E2E_PREVIOUS_APP_COMMIT"}
    journeys = [j for j in journeys if not any(
        key in j["test"] and not os.environ.get(var) for key, var in needs.items())]
    try:
        stack = json.loads(pathlib.Path(a.stack).read_text())
    except (OSError, ValueError) as e:
        print(f"e2e/run: cannot read the stack: {e}", file=sys.stderr)
        stack = {}
    report = Report(a, journeys, stack)
    agent = os.environ.get("HARKLIGHT_E2E_AGENT")
    if (v := agent_version(agent)):
        report.data["versions"]["agent"] = v
        report.save()
    env = dict(os.environ, HARKLIGHT_E2E_STACK_JSON=a.stack)
    if journeys and stack:
        missing = [k for k in ("HARKLIGHT_E2E_STACK_TOOL", "HARKLIGHT_E2E_AGENT") if not os.environ.get(k)]
        if missing:
            for i, _ in enumerate(journeys):
                report.row(i, detail="missing " + ", ".join(missing))
        elif a.suite == "app-lib":
            run_app_lib(a, journeys, report, env)
        else:
            run_simulator(a, journeys, report, env)
    elif journeys:
        for i, _ in enumerate(journeys):
            report.row(i, detail="no readable stack.json")
    passed = report.finish()
    for o in report.data["operations"]:
        print(f"{o['status']:7} {o['name']}" + (f"  ({o['detail']})" if o.get("detail") else ""))
    if report.data.get("note"):
        print(f"note    {report.data['note']}")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
