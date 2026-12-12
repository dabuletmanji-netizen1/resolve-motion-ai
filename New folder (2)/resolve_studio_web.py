import json
import os
import subprocess
import threading
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parent
PAGE = ROOT / "index.html"
MCP_SERVER = ROOT / "resolve_studio_mcp.ps1"
PORT = 8765
POWERSHELL = os.path.join(
    os.environ.get("SystemRoot", r"C:\Windows"),
    "System32",
    "WindowsPowerShell",
    "v1.0",
    "powershell.exe",
)
ALLOWED_TOOLS = {
    "get_resolve_status",
    "create_srt",
    "create_fusion_title",
    "generate_voiceover",
    "resolve_import_media",
    "resolve_create_timeline",
    "resolve_attach_fusion_title",
}
MAX_BODY_SIZE = 1024 * 1024


class LocalAppHandler(BaseHTTPRequestHandler):
    server_version = "ResolveStudio/1.0"

    def log_message(self, format_string, *args):
        print("%s - %s" % (self.address_string(), format_string % args))

    def end_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'self'; style-src 'self' 'unsafe-inline'; "
            "script-src 'self' 'unsafe-inline'; object-src 'none'; "
            "base-uri 'none'; form-action 'self'",
        )
        super().end_headers()

    def send_json(self, status_code, value):
        payload = json.dumps(value, ensure_ascii=False).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        request_path = urlparse(self.path).path
        if request_path == "/api/health":
            self.send_json(200, {"ok": True, "mode": "local"})
            return
        if request_path not in ("/", "/index.html"):
            self.send_json(404, {"ok": False, "error": "Not found."})
            return
        try:
            page = PAGE.read_bytes()
        except OSError as error:
            self.send_json(500, {"ok": False, "error": str(error)})
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(page)))
        self.end_headers()
        self.wfile.write(page)

    def do_POST(self):
        request_path = urlparse(self.path).path
        if request_path != "/api/tools":
            self.send_json(404, {"ok": False, "error": "Not found."})
            return

        expected_origin = "http://127.0.0.1:%s" % PORT
        origin = self.headers.get("Origin")
        if origin != expected_origin:
            self.send_json(403, {"ok": False, "error": "Requests must come from the local app."})
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_json(400, {"ok": False, "error": "Invalid request length."})
            return
        if length < 1 or length > MAX_BODY_SIZE:
            self.send_json(413, {"ok": False, "error": "Request must be between 1 byte and 1 MB."})
            return

        try:
            request = json.loads(self.rfile.read(length).decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self.send_json(400, {"ok": False, "error": "Request body must be valid UTF-8 JSON."})
            return

        tool_name = request.get("name") if isinstance(request, dict) else None
        arguments = request.get("arguments", {}) if isinstance(request, dict) else {}
        if tool_name not in ALLOWED_TOOLS:
            self.send_json(400, {"ok": False, "error": "Unknown Resolve Studio tool."})
            return
        if not isinstance(arguments, dict):
            self.send_json(400, {"ok": False, "error": "Tool arguments must be a JSON object."})
            return

        try:
            result = call_mcp_tool(tool_name, arguments)
        except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
            self.send_json(502, {"ok": False, "error": "Could not run the local MCP server: %s" % error})
            return

        if result.get("isError"):
            content = result.get("content", [])
            message = content[0].get("text", "The operation failed.") if content else "The operation failed."
            self.send_json(400, {"ok": False, "error": message})
            return

        content = result.get("content", [])
        message = content[0].get("text", "") if content else ""
        response = {"ok": True, "text": message}
        if tool_name == "get_resolve_status":
            try:
                response["status"] = json.loads(message)
            except json.JSONDecodeError:
                response["status"] = {"connected": False, "connectionError": "Unexpected status response."}
        self.send_json(200, response)


def call_mcp_tool(name, arguments):
    if not os.path.isfile(POWERSHELL):
        raise OSError("Windows PowerShell was not found.")
    if not MCP_SERVER.is_file():
        raise OSError("The MCP server script was not found.")

    request = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {"name": name, "arguments": arguments},
    }
    command = [
        POWERSHELL,
        "-NoLogo",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        str(MCP_SERVER),
    ]
    completed = subprocess.run(
        command,
        input=json.dumps(request, ensure_ascii=False) + "\n",
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
        check=False,
    )
    if completed.returncode != 0:
        detail = completed.stderr.strip() or "PowerShell exited with code %s." % completed.returncode
        raise subprocess.SubprocessError(detail)
    if not completed.stdout.strip():
        detail = completed.stderr.strip() or "The MCP server returned no response."
        raise subprocess.SubprocessError(detail)
    response = json.loads(completed.stdout.splitlines()[0])
    if "error" in response:
        raise subprocess.SubprocessError(response["error"].get("message", "MCP request failed."))
    return response.get("result", {})


def main():
    if not PAGE.is_file():
        raise SystemExit("index.html was not found next to this server.")
    if not os.path.isfile(POWERSHELL):
        raise SystemExit("Windows PowerShell was not found at %s." % POWERSHELL)
    server = ThreadingHTTPServer(("127.0.0.1", PORT), LocalAppHandler)
    print("Resolve Studio is running at http://127.0.0.1:%s/" % PORT)
    print("Only this PC can connect. Press Ctrl+C to stop the server.")
    threading.Timer(0.5, lambda: webbrowser.open("http://127.0.0.1:%s/" % PORT)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping Resolve Studio.")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
