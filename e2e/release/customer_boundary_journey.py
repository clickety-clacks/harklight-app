#!/usr/bin/env python3
"""Release owner's customer-boundary Check A journey, on fixture Apple archives.

Builds small .xcarchive fixtures shaped like the shipped app, then does what the
release owner and Xcode Cloud do:

1. Runs ci_scripts/check_customer_references.py on a clean archive: it passes
   with a private receipt that identifies the build.
2. Runs it on an archive that ships an internal record ID, a local path, a
   private host, a private-host link, a dead public link and a missing bundle
   file: it blocks, and the receipt names each one.
3. Approves one blocked passage in the allowlist: that archive then passes,
   with the approval in the receipt.
4. Runs ci_scripts/ci_post_xcodebuild.sh as Xcode Cloud does: a blocked archive
   fails the "Public testflight" archive action, only warns in other
   workflows, and pull request builds and non-archive actions skip the check.
5. Checks whole host tokens in release notes and compiled strings, including
   case-insensitive matches and a longer word that contains the token.

Public links are fetched anonymously, so the journey needs internet access.
Usage: python3 e2e/release/customer_boundary_journey.py
"""

import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[2]
CI_SCRIPTS = REPO / "ci_scripts"
CHECKER = CI_SCRIPTS / "check_customer_references.py"
HOOK = CI_SCRIPTS / "ci_post_xcodebuild.sh"

PUBLIC_LINK = "https://github.com/clickety-clacks/harklight-app"
DEAD_LINK = PUBLIC_LINK + "/blob/main/check-a-journey-no-such-file"
RECORD_ID = "wi_0123abcd4567ef89"
LOCAL_PATH = "/Users/releaser/Builds/Harklight/derived.log"
PRIVATE_HOST = "relay.example-tailnet.ts.net"
PRIVATE_LINK = "http://100.64.12.34:8080/status"
MISSING_FILE = "images/missing.png"

failures = []


def check(condition, message):
    print(("  ok   " if condition else "  FAIL ") + message)
    if not condition:
        failures.append(message)


def make_archive(root, extra_strings=(), extra_html=""):
    app = root / "Harklight.xcarchive" / "Products" / "Applications" / "Harklight.app"
    (app / "images").mkdir(parents=True)
    (app / "en.lproj").mkdir()
    with open(app / "Info.plist", "wb") as f:
        plistlib.dump({
            "CFBundleIdentifier": "net.harklight.journey",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "412",
            "CFBundleExecutable": "Harklight",
            "CFBundleDisplayName": "Harklight",
        }, f)
    with open(app / "HarklightBuildProvenance.plist", "wb") as f:
        plistlib.dump({"HarklightSourceCommit": "0" * 40}, f)
    # Stand-in executable: printable strings the way a linked binary carries them.
    (app / "Harklight").write_bytes(
        b"\x00\x01binary\x00" + PUBLIC_LINK.encode() + b"\x00\x02tail\x00")
    (app / "images" / "logo.png").write_bytes(b"\x89PNG\r\n\x1a\nfixture")
    strings = {
        "about.title": "About Harklight",
        "about.source": f"Source code: {PUBLIC_LINK}",
        "about.sample": "Point your agent at https://your-server.example.com/",
    }
    for index, value in enumerate(extra_strings):
        strings[f"leak.{index}"] = value
    with open(app / "en.lproj" / "Localizable.strings", "wb") as f:
        plistlib.dump(strings, f)
    (app / "about.html").write_text(
        "<!DOCTYPE html><html><body><h1>Harklight</h1>"
        '<img src="images/logo.png" alt="logo">'
        f'<p><a href="{PUBLIC_LINK}">Source</a></p>{extra_html}</body></html>\n',
        encoding="utf-8")
    (app / "manifest.json").write_text(
        json.dumps({"icon": {"file": "images/logo.png"}, "label": "Harklight"}),
        encoding="utf-8")
    return root / "Harklight.xcarchive"


def run_checker(checker, archive, receipt):
    result = subprocess.run([sys.executable, "-I", str(checker), str(archive),
                             "--receipt", str(receipt)],
                            capture_output=True, text=True, timeout=300)
    return result, json.loads(receipt.read_text(encoding="utf-8"))


def unresolved(report):
    return {(ref["kind"], ref["value"]) for ref in report["references"]
            if ref["resolution"] == "unresolved"}


def run_hook(hook, env_overrides):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CI_")}
    env.update(env_overrides)
    return subprocess.run(["sh", str(hook)], capture_output=True, text=True,
                          env=env, timeout=300)


def check_host_tokens(work):
    spec = importlib.util.spec_from_file_location("check_customer_references", CHECKER)
    checker = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(checker)
    token = "fixturehostalpha"
    checker.PRIVATE_NAME_DIGESTS.add(hashlib.sha256(token.encode("ascii")).hexdigest())
    cases = (
        ("whole token", token, 1),
        ("substring", f"prefix{token}suffix", 0),
        ("uppercase token", token.upper(), 1),
    )
    for label, value, expected in cases:
        archive = make_archive(work / label)
        app = checker.app_bundle(archive)
        (app / "ReleaseNotes.json").write_text(
            json.dumps({"notes": f"Connected to {value}"}), encoding="utf-8")
        with (app / "Harklight").open("ab") as binary:
            binary.write(f"Connected to {value}".encode("ascii") + b"\x00")
        receipt = work / f"{label}.json"
        with patch.object(sys, "argv", [str(CHECKER), str(archive), "--receipt", str(receipt)]):
            result = checker.main()
        report = json.loads(receipt.read_text(encoding="utf-8"))
        outcome = "blocked" if expected else "clean"
        check(result == expected and report["outcome"] == outcome and not report["errors"],
              f"{label}: exit status and receipt are {outcome}")
        findings = {(ref["file"], ref["value"], ref["detail"]) for ref in report["references"]
                    if ref["resolution"] == "unresolved"}
        wanted = {(file, value, "Internal host name in shipped text")
                  for file in ("ReleaseNotes.json", "Harklight")} if expected else set()
        check(findings == wanted, f"{label}: findings match release notes and executable expectations")


def main():
    work = Path(tempfile.mkdtemp(prefix="check-a-journey-"))
    try:
        leaks = (
            f"Tracked as {RECORD_ID}",
            f"Log written to {LOCAL_PATH}",
            f"Connect to {PRIVATE_HOST} to continue",
            f"Status page: {PRIVATE_LINK}",
            f"Read more at {DEAD_LINK}",
        )
        clean = make_archive(work / "clean")
        blocked = make_archive(work / "blocked", extra_strings=leaks,
                               extra_html=f'<img src="{MISSING_FILE}">')

        print("1. A clean archive passes with a private receipt")
        receipt = work / "clean-receipt.json"
        result, report = run_checker(CHECKER, clean, receipt)
        check(result.returncode == 0, f"checker exits 0 (got {result.returncode}: {result.stderr.strip()})")
        check("Check A: clean" in result.stdout, "prints 'Check A: clean'")
        check(report["outcome"] == "clean", f"receipt outcome is clean (errors: {report['errors']}, "
              f"unresolved: {sorted(unresolved(report))})")
        check(stat.S_IMODE(receipt.stat().st_mode) == 0o600, "receipt is owner-only")
        check(report["bundle_id"] == "net.harklight.journey"
              and report["CFBundleShortVersionString"] == "1.2.3"
              and report["CFBundleVersion"] == "412", "receipt names the bundle and versions")
        check(report["commit"] == "0" * 40, "receipt names the source commit")
        check(bool(report["main_executable_sha256"]) and bool(report["inventory_sha256"]),
              "receipt fingerprints the executable and inventory")
        resolved = {(r["kind"], r["value"]) for r in report["references"]
                    if r["resolution"] == "resolved"}
        check(("url", PUBLIC_LINK) in resolved, "public link resolves anonymously")
        check(("bundle-resource", "images/logo.png") in resolved,
              "HTML and JSON file references resolve inside the package")
        check(any(r["resolution"] == "example" for r in report["references"]),
              "documentation placeholder link is not treated as a block")

        print("2. An archive with internal references is blocked")
        receipt = work / "blocked-receipt.json"
        result, report = run_checker(CHECKER, blocked, receipt)
        found = unresolved(report)
        check(result.returncode == 1, f"checker exits 1 (got {result.returncode})")
        check("Check A: blocked" in result.stdout, "prints 'Check A: blocked'")
        check(report["outcome"] == "blocked", "receipt outcome is blocked")
        for expected in (("record-id", RECORD_ID), ("local-path", LOCAL_PATH),
                         ("private-host", PRIVATE_HOST), ("url", PRIVATE_LINK),
                         ("url", DEAD_LINK), ("bundle-resource", MISSING_FILE)):
            check(expected in found, f"receipt blocks {expected[0]} {expected[1]}")
        check(("url", PUBLIC_LINK) not in found, "the working public link is not blocked")

        print("3. An approved allowlist entry lets that passage ship")
        approved_dir = work / "approved-scripts"
        approved_dir.mkdir()
        shutil.copy2(CHECKER, approved_dir / CHECKER.name)
        (approved_dir / "customer-boundary-allowlist.json").write_text(json.dumps({"entries": [{
            "file": "en.lproj/Localizable.strings", "passage": leaks[0],
            "reason": "journey fixture", "approved_by": "release owner"}]}), encoding="utf-8")
        one_leak = make_archive(work / "one-leak", extra_strings=leaks[:1])
        result, report = run_checker(approved_dir / CHECKER.name, one_leak, work / "approved.json")
        check(result.returncode == 0 and report["outcome"] == "clean",
              f"approved passage passes (got {result.returncode}, {sorted(unresolved(report))})")
        check(any(r["resolution"] == "allowlisted" and r["value"] == RECORD_ID
                  and r["approval"]["approved_by"] == "release owner"
                  for r in report["references"]), "receipt records the approval")
        result, _ = run_checker(CHECKER, one_leak, work / "unapproved.json")
        check(result.returncode == 1, "the shipped empty allowlist still blocks it")

        print("4. The Xcode Cloud hook fails only the public TestFlight archive")
        public = {"CI_XCODEBUILD_ACTION": "archive", "CI_WORKFLOW": "Public testflight"}
        result = run_hook(HOOK, {**public, "CI_ARCHIVE_PATH": str(blocked)})
        check(result.returncode != 0, f"blocked archive fails Public testflight (got {result.returncode})")
        check('"outcome": "blocked"' in result.stdout, "hook prints the receipt to the build log")
        result = run_hook(HOOK, {**public, "CI_ARCHIVE_PATH": str(clean)})
        check(result.returncode == 0, f"clean archive passes Public testflight (got {result.returncode})")
        check('"outcome": "clean"' in result.stdout, "hook prints the clean receipt")
        result = run_hook(HOOK, {**public, "CI_ARCHIVE_PATH": str(work / "absent.xcarchive")})
        check(result.returncode != 0, "a missing archive fails Public testflight")
        result = run_hook(HOOK, {"CI_XCODEBUILD_ACTION": "archive", "CI_WORKFLOW": "Internal testflight",
                                 "CI_ARCHIVE_PATH": str(blocked)})
        check(result.returncode == 0 and "warning: Customer-boundary Check A did not pass" in result.stderr,
              f"other archive workflows only warn (got {result.returncode})")
        result = run_hook(HOOK, {**public, "CI_PULL_REQUEST_NUMBER": "7", "CI_ARCHIVE_PATH": str(blocked)})
        check(result.returncode == 0 and "Check A" not in result.stdout, "pull request builds skip the check")
        result = run_hook(HOOK, {"CI_XCODEBUILD_ACTION": "build", "CI_WORKFLOW": "Public testflight",
                                 "CI_ARCHIVE_PATH": str(blocked)})
        check(result.returncode == 0 and "Check A" not in result.stdout, "non-archive actions skip the check")
        print("5. Whole host tokens are matched case-insensitively")
        check_host_tokens(work)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    if failures:
        print(f"\n{len(failures)} check(s) failed")
        return 1
    print("\nCustomer-boundary Check A journey passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
