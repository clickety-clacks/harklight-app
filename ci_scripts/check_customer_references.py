#!/usr/bin/env python3
"""Check customer references in an archived iOS app and write a private receipt."""

import argparse
import hashlib
import ipaddress
import json
import os
import plistlib
import posixpath
import re
import struct
from html.parser import HTMLParser
from itertools import chain
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import unquote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


URL = re.compile(r"""https?://(?:<[^>\s]+>|\[[0-9a-f:]+\]|[^\s<>`"'\)\]\\])+""", re.I)
RECORD = re.compile(r"\b(?:wi|asg|att|art|dr)_[0-9a-f]{8,}(?:-[0-9a-f]{4,})*\b", re.I)
LOCAL_PATH = re.compile(r"""(?<![\w/])/(?:Users|home|private|Volumes)/[^\s<>"'`]+""")
HOST = re.compile(
    r"(?<![\w.-])(?:[\w-]+(?:\.[\w-]+)*\.ts\.net|localhost|"
    r"(?:\d{1,3}\.){3}\d{1,3})(?![\w.-])", re.I
)
RESOURCE_SUFFIXES = {
    ".avif", ".css", ".gif", ".heic", ".ico", ".jpeg", ".jpg", ".js", ".json", ".m4a",
    ".md", ".mov", ".mp3", ".mp4", ".otf", ".pdf", ".plist", ".png", ".svg", ".ttf",
    ".txt", ".wav", ".webp", ".woff", ".woff2", ".xml",
}
RESOURCE_KEYS = {"file", "filename", "href", "path", "resource", "src", "url"}
NAMESPACE = re.compile(r'<!DOCTYPE\b[^>]*>', re.I)
PRINTABLE = re.compile(rb"[ -~]+")
PRIVATE_NETWORKS = tuple(map(ipaddress.ip_network, (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10"
)))
PRIVATE_NAME_DIGESTS = {
    '2c8c4f00dee0bb25cb5cda2ef243456e7fa9a11dbb37a24b159d3c35177a0393',
    '34831eccb70007e3ed06bb8ba0e2c80e661c440d09fb6513c96cd1fdeb5c57cc',
    '425f582e5c8a6b5a980f2cfe36b5f057b8052c7ba70ff2c9802c8f5ccf2178af',
    '833dc869548f1c4cf789a9fed733def2aae92697070cb31066b883ea6f91d4aa',
    '8b3d8d8d557b66d3a2524117171e1ad4cb6affb18b29f5ef2196755736d649ef',
    'b6ff9914366deb5d4d4a43d7d44c85ec462977d28600694816168ff707ade897',
    'c0d93ea09e20eb4c5ca5b8f26dead01bd67c5599fadc8ceb44ba7e24d48722fc',
    'c6c2307ac025abfed680cb646bc38ca3c3d6e02662a0f2faa143dcff22268a49',
    'c9bc5884fe86a6255d97633cb65e61d4a73f7eca69206fdfdc692d5bc6c6ec67',
    'd2f447346a412ee95872a46a3e2fa1348d08af52ff6ab3edd4dc48ed30c8660a',
    'e5f3fb38acf855bcada5710aad0bb6ef29e18a4a71e646df138d4e0fa88c66c2',
    'fe05771a3d1c86c1f2849cb099d8f5377f65e461ba999dbacf8337cdd501743e',
}
EXAMPLE_DOMAINS = ("example.com", "example.net", "example.org")
TEXT_SUFFIXES = {".txt", ".text", ".md", ".markdown", ".rtf", ".csv"}
HTML_SUFFIXES = {".html", ".htm", ".xhtml"}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def private_host(host):
    host = (host or "").lower().rstrip(".")
    if host == "localhost" or host.endswith(".ts.net"):
        return True
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return False
    return address.is_loopback or any(address in network for network in PRIVATE_NETWORKS)


def rejected_url(url):
    parts = urlsplit(url)
    if parts.scheme not in {"http", "https"} or not parts.hostname:
        return "invalid HTTP URL"
    if parts.username is not None or parts.password is not None:
        return "URL requires embedded credentials"
    if private_host(parts.hostname):
        return "private host"
    if LOCAL_PATH.search(unquote(parts.path)):
        return "absolute local path"
    if RECORD.search(unquote(url)):
        return "internal record ID"
    return None


class PublicRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        reason = rejected_url(newurl)
        if reason:
            raise URLError(f"redirect to {newurl}: {reason}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def resolve_url(url):
    try:
        reason = rejected_url(url)
        if reason:
            return "unresolved", reason
        host = urlsplit(url).hostname.lower().rstrip(".")
        if (
            re.search(r"<[^>]+>|\{[^}]+\}|\$\([^)]+\)", unquote(url))
            or host in {"example", "your-host", "your-server"}
            or host.endswith((".example", ".invalid", ".test"))
            or any(host == domain or host.endswith("." + domain) for domain in EXAMPLE_DOMAINS)
        ):
            return "example", "documentation domain or placeholder"
        request = Request(url, headers={"User-Agent": "curl/8.7.1"})
        with build_opener(PublicRedirects()).open(request, timeout=15) as response:
            return "resolved", f"HTTP {response.status} {response.geturl()}"
    except HTTPError as error:
        # urllib raises for a redirect without a Location, which is a terminal status.
        if 300 <= error.code < 400 and not (error.headers.get("Location") or error.headers.get("URI")):
            return "resolved", f"HTTP {error.code} {error.geturl()}"
        return "unresolved", f"HTTP {error.code} {error.geturl()}"
    except (OSError, ValueError) as error:
        return "unresolved", str(error)


class HTMLReferences(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.passages = []

    def handle_data(self, data):
        self.passages.append((data, "text"))

    def handle_starttag(self, tag, attrs):
        for name, value in attrs:
            if not value:
                continue
            if name == "xmlns" or name.startswith("xmlns:"):
                self.passages.append((value, "namespace"))
            elif name in {"href", "src", "poster", "action", "data"}:
                self.passages.append((value, "resource"))
            elif name == "srcset":
                for candidate in value.split(","):
                    parts = candidate.split()
                    if parts:
                        self.passages.append((parts[0], "resource"))
            else:
                self.passages.append((value, "text"))

    def handle_decl(self, decl):
        self.passages.append((decl, "namespace"))


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for child in value.values():
            yield from strings(child)
    elif isinstance(value, list):
        for child in value:
            yield from strings(child)


def decode_text(data):
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        return data.decode("utf-16")
    return data.decode("utf-8-sig")


def unsigned_slices(data):
    """Yield Mach-O slices with code-signing metadata removed from text scanning."""
    magic = data[:4]
    fat_formats = {b"\xca\xfe\xba\xbe": ">iiIII", b"\xca\xfe\xba\xbf": ">iiQQII"}
    if magic in fat_formats:
        layout = struct.Struct(fat_formats[magic])
        count = struct.unpack_from(">I", data, 4)[0]
        for index in range(count):
            _, _, offset, size, *_ = layout.unpack_from(data, 8 + index * layout.size)
            yield from unsigned_slices(data[offset:offset + size])
        return

    # iOS app executables use little-endian 64-bit Mach-O.
    if magic == b"\xcf\xfa\xed\xfe":
        count = struct.unpack_from("<I", data, 16)[0]
        offset = 32
        for _ in range(count):
            command, size = struct.unpack_from("<II", data, offset)
            if command == 0x1D:  # LC_CODE_SIGNATURE
                signature_offset = struct.unpack_from("<I", data, offset + 8)[0]
                yield data[:signature_offset]
                return
            offset += size
    yield data


def executable_passages(data):
    for binary in unsigned_slices(data):
        for span in PRINTABLE.finditer(binary):
            raw = span.group()
            value = raw.decode("ascii")
            yield value, "executable-text"
            if b"http" not in raw.lower() and b"_" not in raw:
                continue
            for namespace in NAMESPACE.findall(value):
                yield namespace, "namespace"
            remainder = NAMESPACE.sub(" ", value)
            if "http" in remainder.lower() or RECORD.search(remainder):
                yield remainder, "executable"


def json_passages(value, key=""):
    if isinstance(value, str):
        yield value, "json-resource" if key.casefold() in RESOURCE_KEYS else "json"
    elif isinstance(value, dict):
        for child_key, child in value.items():
            yield from json_passages(child, child_key)
    elif isinstance(value, list):
        for child in value:
            yield from json_passages(child)


def passages(path, data, executable):
    suffix = path.suffix.lower()
    if path == executable:
        return executable_passages(data)
    if path.name == "Info.plist" or (
        suffix in {".strings", ".stringsdict"} and any(p.endswith(".lproj") for p in path.parts)
    ):
        if suffix == ".strings" and not data.startswith(b"bplist"):
            value = decode_text(data)
            if not value.lstrip().startswith("<"):
                # OpenStep strings tables remain readable text in some bundles.
                return ((line, "text") for line in value.splitlines())
        namespaces = [] if data.startswith(b"bplist") else NAMESPACE.findall(decode_text(data))
        return ([(value, "namespace") for value in namespaces]
                + [(value, "text") for value in strings(plistlib.loads(data))])
    if suffix == ".json":
        return json_passages(json.loads(data))
    if suffix in HTML_SUFFIXES:
        parser = HTMLReferences()
        parser.feed(decode_text(data))
        parser.close()
        return parser.passages
    if suffix in TEXT_SUFFIXES or re.match(r"^(license|licence|copying|notice)([.-]|$)", path.name, re.I):
        return ((line, "text") for line in decode_text(data).splitlines())
    return None


def relative_resource(passage, mode):
    value = passage.strip()
    if mode not in {"json", "json-resource", "resource"} or value.startswith("//"):
        return None
    parts = urlsplit(value)
    if parts.scheme or not parts.path or LOCAL_PATH.match(value):
        return None
    path = unquote(parts.path)
    if mode == "json" and not (
        path.startswith(("./", "../")) or Path(path).suffix.lower() in RESOURCE_SUFFIXES | HTML_SUFFIXES
    ):
        return None
    return path


def private_name_candidates(passage):
    for token in re.findall(r"[A-Za-z]+", passage):
        if digest(token.lower().encode("ascii")) in PRIVATE_NAME_DIGESTS:
            yield "private-host-name", token


def candidates(passage, mode):
    if mode == "namespace":
        for match in URL.finditer(passage):
            yield "namespace", match.group()
        return
    url_matches = list(URL.finditer(passage))
    for match in url_matches:
        yield "url", match.group().rstrip(".,;:!?")
    for match in RECORD.finditer(passage):
        if not any(url.start() <= match.start() < url.end() for url in url_matches):
            yield "record-id", match.group()
    if mode == "executable":
        return
    outside_urls = URL.sub(" ", passage)
    for match in LOCAL_PATH.finditer(outside_urls):
        yield "local-path", match.group()
    for match in HOST.finditer(outside_urls):
        if private_host(match.group()):
            yield "private-host", match.group()
    if mode in {"resource", "json-resource"} and passage.startswith("//"):
        yield "url", "https:" + passage
    resource = relative_resource(passage, mode)
    if resource:
        yield "bundle-resource", resource


def resolve(kind, value, file, bundle_entries, url_results):
    if kind == "namespace":
        return "namespace", "namespace identifier"
    if kind == "url":
        if value not in url_results:
            url_results[value] = resolve_url(value)
        return url_results[value]
    if kind == "bundle-resource":
        target = posixpath.normpath(posixpath.join(posixpath.dirname(file), value))
        if value.startswith("/"):
            target = posixpath.normpath(value.lstrip("/"))
        if target in bundle_entries:
            return "resolved", target
        return "unresolved", f"missing bundle entry: {target}"
    if kind == "private-host-name":
        return "unresolved", "Internal host name in shipped text"
    return "unresolved", kind


def inventory(root, executable, allowlist, report):
    files = sorted(root.rglob("*"))
    entries = {path.relative_to(root).as_posix() for path in files}
    # A file may repeat the same passage (for example across localization keys).
    seen = set()
    url_results = {}
    for path in files:
        relative = path.relative_to(root)
        file = relative.as_posix()
        entry = {"file": file}
        if path.is_symlink():
            entry.update(sha256=digest(os.fsencode(os.readlink(path))),
                         skip="symbolic link; bundle target inventoried separately")
        elif path.is_file():
            data = path.read_bytes()
            entry["sha256"] = digest(data)
            if relative == executable:
                report["main_executable_sha256"] = entry["sha256"]
            try:
                text = passages(relative, data, executable)
                if text is None:
                    entry["skip"] = "outside customer text scope"
                else:
                    entry["scan"] = ("executable host names, URLs and record IDs, excluding code signature metadata"
                                     if relative == executable else "customer text")
                    for passage, mode in text:
                        if mode == "executable-text":
                            references = private_name_candidates(passage)
                        elif relative == executable:
                            references = candidates(passage, mode)
                        else:
                            references = chain(private_name_candidates(passage), candidates(passage, mode))
                        for kind, value in references:
                            key = (file, passage, kind, value)
                            if key in seen:
                                continue
                            seen.add(key)
                            status, detail = resolve(kind, value, file, entries, url_results)
                            reference = dict(file=file, passage=passage, kind=kind, value=value,
                                             resolution=status, detail=detail)
                            approval = allowlist.get((file, passage))
                            if status == "unresolved" and approval:
                                reference.update(resolution="allowlisted", approval=approval)
                            report["references"].append(reference)
            except (ValueError, OSError, plistlib.InvalidFileException, struct.error) as error:
                report["errors"].append(f"{file}: {error}")
        elif path.is_dir():
            continue
        else:
            entry["skip"] = "non-regular bundle entry"
        report["inventory"].append(entry)


def read_plist(path):
    with path.open("rb") as source:
        return plistlib.load(source)


def app_bundle(path):
    if path.suffix == ".app" and path.is_dir():
        return path
    if path.suffix == ".xcarchive":
        apps = sorted((path / "Products" / "Applications").glob("*.app"))
        if len(apps) == 1 and apps[0].is_dir():
            return apps[0]
    raise ValueError("expected an .app or an .xcarchive containing one app")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", type=Path)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()
    script = Path(__file__).resolve()
    report = {"script_sha256": digest(script.read_bytes()), "bundle_id": None,
              "CFBundleShortVersionString": None, "CFBundleVersion": None, "commit": None,
              "main_executable_sha256": None, "inventory": [], "references": [], "errors": []}
    try:
        approved = json.loads(script.with_name("customer-boundary-allowlist.json").read_bytes())
        allowlist = {}
        for entry in approved["entries"]:
            if not all(entry.get(key) for key in ("file", "passage", "reason", "approved_by")):
                raise ValueError("allowlist entry requires file, passage, reason and approved_by")
            allowlist[(entry["file"], entry["passage"])] = entry
        app = app_bundle(args.package)
        info = read_plist(app / "Info.plist")
        report.update(bundle_id=info["CFBundleIdentifier"],
                      CFBundleShortVersionString=info["CFBundleShortVersionString"],
                      CFBundleVersion=info["CFBundleVersion"])
        provenance = app / "HarklightBuildProvenance.plist"
        try:
            report["commit"] = read_plist(provenance)["HarklightSourceCommit"]
            if not report["commit"]:
                raise ValueError("empty source commit")
        except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
            report["errors"].append(f"{provenance.name}: {error}")
        executable = Path(info["CFBundleExecutable"])
        inventory(app, executable, allowlist, report)
        if not report["main_executable_sha256"]:
            report["errors"].append("main executable is missing from inventory")
    except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException) as error:
        report["errors"].append(str(error))
    report["inventory_sha256"] = digest(json.dumps(report["inventory"], sort_keys=True,
                                                   separators=(",", ":")).encode())
    blocked = report["errors"] or any(
        ref["resolution"] == "unresolved" for ref in report["references"]
    )
    report["outcome"] = "blocked" if blocked else "clean"
    with open(args.receipt, "w", encoding="utf-8", opener=private_receipt) as receipt:
        json.dump(report, receipt, indent=2)
        receipt.write("\n")
    print(f"Check A: {report['outcome']}")
    return 1 if blocked else 0


def private_receipt(path, flags):
    return os.open(path, flags, 0o600)


if __name__ == "__main__":
    raise SystemExit(main())
