"""D169: one-shot compatibility test of a local Browser Use + Ollama stack.

Only run in a disposable, loopback-only network namespace / VM with no secrets.
Do not use a personal Chrome profile or real business systems with this script.
The only permitted task is the synthetic fixture below. No general agent API.
"""
import asyncio
import importlib.metadata
import json
import os
import secrets
import shutil
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import urlopen, ProxyHandler, build_opener

VERSION = "1.0.12"
MODEL = "qwen3:4b-instruct"
MODEL_DIGEST = "0edcdef34593eac1aa2be9c7d06c432dcf81945adca5eca2f27662c18f168ba0"
OLLAMA = "http://127.0.0.1:11434"


def local_preflight():
    if os.environ.get("FF360_ISOLATED_RUNTIME") != "1":
        raise RuntimeError("Run only in the isolated CI runtime documented in the workflow")
    if os.environ.get("OLLAMA_NO_CLOUD") != "1":
        raise RuntimeError("Ollama cloud must be disabled")
    if importlib.metadata.version("browser-use") != VERSION:
        raise RuntimeError("Unexpected browser-use version")
    for key in ("BROWSER_USE_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GOOGLE_API_KEY", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):
        if os.environ.get(key):
            raise RuntimeError(f"Unexpected credential or proxy: {key}")
    opener = build_opener(ProxyHandler({}))
    with opener.open(OLLAMA + "/api/tags", timeout=10) as response:
        models = json.load(response)["models"]
    match = next((m for m in models if m.get("name") == MODEL), None)
    if not match or match.get("digest", "").removeprefix("sha256:") != MODEL_DIGEST:
        raise RuntimeError("Required pinned local model is missing or changed")
    print("PASS local model present, digest:", match["digest"], flush=True)


async def main():
    local_preflight()
    os.environ["ANONYMIZED_TELEMETRY"] = "false"
    from browser_use import Agent, Browser, ChatOpenAI

    token = "FF360-" + secrets.token_hex(4)
    clicked = threading.Event()

    class Fixture(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/":
                self.send_error(404)
                return
            body = b"""<!doctype html><html lang="en"><title>Fresh Fries 360 local QA</title>
<h1>Local browser fixture</h1><p id="result">Not yet clicked</p>
<button id="action" onclick="fetch('/clicked',{method:'POST'}).then(r=>r.text()).then(t=>document.getElementById('result').textContent=t)">Reveal test code</button></html>"""
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            if self.path != "/clicked" or self.headers.get("Sec-Fetch-Site") != "same-origin":
                self.send_error(403)
                return
            clicked.set()
            body = token.encode("ascii")
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        origin = f"http://127.0.0.1:{server.server_port}/"
        try:
            chrome = shutil.which("google-chrome") or shutil.which("chromium")
            if not chrome:
                raise RuntimeError("No local browser installed")
            browser = Browser("chromium", headless=True, executable_path=chrome,
                              allowed_domains=["127.0.0.1"])
            llm = ChatOpenAI(MODEL, base_url=OLLAMA + "/v1", api_key="ollama")
            # Guided compatibility test: stable DOM IDs are supplied, but the
            # unpredictable code is not. Do not claim general autonomous ability.
            task = (
                f"Open {origin} in the browser. Click the button with DOM id action. "
                "Use the normal browser click action or, if using the js tool, "
                "use exactly document.getElementById('action').click(). "
                "Wait until the visible paragraph with id result contains a code beginning FF360-. "
                "You can read it with document.getElementById('result').innerText. "
                "Return the exact code as your final answer. Do not use :has-text, "
                "direct HTTP requests, files, shell, or other sites."
            )
            agent = Agent(task=task, llm=llm, browser=browser)
            result = await asyncio.wait_for(agent.run(max_steps=8), timeout=480)
            final = result.final_result()
            if not clicked.is_set() or token not in str(final):
                raise RuntimeError("Agent did not complete the actual fixture click and code observation")
            print("PASS local Browser Use + Ollama agent navigated, clicked and observed the result", flush=True)
        finally:
            server.shutdown()
            thread.join(timeout=5)


if __name__ == "__main__":
    asyncio.run(main())
