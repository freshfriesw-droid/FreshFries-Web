"""D169: verify the free MCP transport, not application acceptance.

Run on a trusted local machine with Python 3, Node 20+ and Chrome:
    python scripts/ff360-playwright-mcp-smoke.py
Uses a pinned Microsoft MCP package and an ephemeral loopback-only fixture.
No external site, account, model API, credential or operational data is used.
The origin restriction is a guardrail, not an isolation/security boundary.
Do not enable additional MCP tools or attach a real browser profile in CI.
"""
import json
import os
import queue
import signal
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "0.0.86"
HTML = b"""<!doctype html><html lang="en"><title>FF360 MCP fixture</title>
<h1>FF360 MCP fixture</h1><p id="state">fixture-clean</p>
<button id="action">Run fixture action</button>
<script>
const state=document.getElementById('state');
if(document.cookie.includes('ff360_fixture=1')) state.textContent='fixture-used';
document.getElementById('action').onclick=()=>{
 document.cookie='ff360_fixture=1; SameSite=Strict; path=/';
 state.textContent='fixture-clicked';
};
</script></html>"""


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(HTML)))
        self.end_headers()
        self.wfile.write(HTML)

    def log_message(self, *_):
        pass


def smoke():
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        origin = f"http://127.0.0.1:{server.server_port}"
        # Never pass cloud or application credentials to the subprocess.
        env = {k: v for k, v in os.environ.items() if k in
               {"PATH", "HOME", "USER", "TMPDIR", "TEMP", "TMP", "LANG",
                "LC_ALL", "XDG_CACHE_HOME", "SYSTEMROOT", "APPDATA",
                "LOCALAPPDATA", "USERPROFILE", "COMSPEC", "PATHEXT"}}
        env["NPM_CONFIG_AUDIT"] = "false"
        env["NPM_CONFIG_FUND"] = "false"
        proc = None
        try:
            proc = subprocess.Popen(
                ["npx", "--yes", f"@playwright/mcp@{VERSION}", "--headless",
                 "--browser", "chrome", "--isolated", "--no-webmcp",
                 "--allowed-origins", origin, "--block-service-workers"],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                text=True, encoding="utf-8", bufsize=1,
                env=env, start_new_session=True,
            )
            responses = queue.Queue()

            def read():
                for line in proc.stdout:
                    try:
                        responses.put(json.loads(line))
                    except json.JSONDecodeError:
                        responses.put(RuntimeError("Invalid MCP JSON output"))
                responses.put(RuntimeError("MCP process closed"))

            threading.Thread(target=read, daemon=True).start()
            seq = 0

            def send(message):
                proc.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
                proc.stdin.flush()

            def request(method, params=None, timeout=60):
                nonlocal seq
                seq += 1
                request_id = seq
                send({"id": request_id, "method": method, "params": params or {}})
                deadline = time.monotonic() + timeout
                while True:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        raise TimeoutError(method)
                    response = responses.get(timeout=remaining)
                    if isinstance(response, Exception):
                        raise response
                    if response.get("id") != request_id or "method" in response:
                        if "method" in response and "id" in response:
                            send({"id": response["id"], "error": {"code": -32601, "message": "Unsupported client request"}})
                        continue
                    if "error" in response:
                        raise RuntimeError(f"{method}: {response['error']}")
                    return response["result"]

            def tool(name, args=None):
                result = request("tools/call", {"name": name, "arguments": args or {}})
                if result.get("isError"):
                    raise RuntimeError(f"{name}: {result}")
                return "\n".join(c.get("text", "") for c in result.get("content", []) if c.get("type") == "text")

            initialized = request("initialize", {
                "protocolVersion": "2024-11-05", "capabilities": {},
                "clientInfo": {"name": "ff360-fixture", "version": "1.0.0"},
            }, timeout=180)
            assert initialized.get("protocolVersion"), "Missing negotiated protocol"
            send({"method": "notifications/initialized"})
            catalog = {t["name"]: t for t in request("tools/list")["tools"]}
            assert {"browser_navigate", "browser_snapshot", "browser_click", "browser_close"} <= set(catalog)
            print("PASS MCP initialization and browser tool discovery", flush=True)

            tool("browser_navigate", {"url": origin + "/"})
            snapshot = tool("browser_snapshot")
            assert "FF360 MCP fixture" in snapshot and "fixture-clean" in snapshot, snapshot
            props = catalog["browser_click"]["inputSchema"]["properties"]
            assert "target" in props, "Unexpected pinned click contract"
            tool("browser_click", {"target": "#action", "element": "Run fixture action"})
            snapshot = tool("browser_snapshot")
            assert "fixture-clicked" in snapshot, snapshot
            print("PASS local browser navigation and actual click", flush=True)

            tool("browser_close")
            tool("browser_navigate", {"url": origin + "/"})
            snapshot = tool("browser_snapshot")
            assert "fixture-clean" in snapshot and "fixture-used" not in snapshot, snapshot
            tool("browser_close")
            print("PASS isolated session reset; no external site or account used", flush=True)
        finally:
            if proc is not None:
                if proc.poll() is None:
                    try:
                        os.killpg(proc.pid, signal.SIGTERM)
                        proc.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        os.killpg(proc.pid, signal.SIGKILL)
                        proc.wait()
                    except ProcessLookupError:
                        pass
                proc.stdin.close()
                proc.stdout.close()
            server.shutdown()
            thread.join(timeout=5)


if __name__ == "__main__":
    smoke()
