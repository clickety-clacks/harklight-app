"""Use the App E2E driver, with the cold Inbox check and display timing metadata."""
import json
import math
from pathlib import Path
import signal
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "e2e"))
from lib.driver import Driver, serve


class PerformanceDriver(Driver):
    def verb(self, args):
        if len(args) == 4 and args[0] == "perf-display-bounds":
            iteration, started, ended = args[1:]
            start, end = float(started), float(ended)
            if not (iteration in {"0", "1"} and math.isfinite(start) and math.isfinite(end) and start < end):
                return {"status": 1, "stdout": "", "stderr": "Invalid display measurement bounds."}
            with Path(self.log).with_name("display-bounds.jsonl").open("a") as bounds:
                bounds.write(json.dumps({"iteration": int(iteration), "started": start, "ended": end}) + "\n")
            return {"status": 0, "stdout": "", "stderr": ""}
        if args != ["perf-cached-items"]:
            return super().verb(args)
        try:
            container = subprocess.check_output(
                ["xcrun", "simctl", "get_app_container", self.device, "co.clicketyclacks.Harklight", "data"],
                text=True, stderr=subprocess.DEVNULL, timeout=15,
            ).strip()
            support = Path(container) / "Library" / "Application Support" / "ClientAPIv2"
            (saved,) = support.glob("*/server-model-v2.json")
            store = json.loads(saved.read_text())
            items = store["model"]["items"]
            if store.get("cursor") is None:
                raise ValueError("Missing durable cursor.")
            if isinstance(items, dict):
                count = len(items)
            elif isinstance(items, list) and len(items) % 2 == 0:
                # Codable's dictionary representation for non-String keys.
                count = len(items) // 2
            else:
                raise ValueError("Unknown saved item encoding.")
            return {"status": 0, "stdout": json.dumps({"cached_items": count}), "stderr": ""}
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            return {"status": 1, "stdout": "", "stderr": "No readable single-account Inbox cache."}


if __name__ == "__main__":
    stack, tool, agent, log, ready, device = sys.argv[1:]

    def stop(*_):
        sys.exit(0)

    signal.signal(signal.SIGTERM, stop)
    serve(PerformanceDriver(stack, tool, agent, log, device), ready)
