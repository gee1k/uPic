#!/usr/bin/env python3
"""Loopback-only upload fixture for UPicEngineTests. Never contacts a cloud provider.

Start with --ready-file PATH; writes {"origin": "http://127.0.0.1:PORT"} once bound.
PUT/POST /upload verify bytes; /drop closes after receipt; /redirect points at
/credential-sink; /hold waits for POST /release. GET /events exposes test observations.
All captured credentials are synthetic test inputs and remain in this process.
Optional --read-delay SECONDS throttles 8 KiB reads for native progress acceptance;
the default remains immediate and the body limit remains 16 MiB.
"""
import argparse
import hashlib
import json
import socket
import socketserver
import threading
import time
from email.parser import BytesParser
from email.policy import default
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, read_delay=0):
        super().__init__(("127.0.0.1", 0), Handler)
        self.events = []
        self.events_lock = threading.Lock()
        self.release = threading.Event()
        self.read_delay = read_delay

    def server_bind(self):
        # Skip HTTPServer.server_bind()'s socket.getfqdn("127.0.0.1") reverse DNS lookup,
        # which can stall for 10-35s on macOS CI runners.
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def address_string(self):
        return self.client_address[0]

    def log_message(self, *_):
        pass

    def send_json(self, value, status=200, headers=None):
        data = json.dumps(value, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass
        self.close_connection = True

    def do_GET(self):
        if self.path == "/events":
            with self.server.events_lock:
                events = list(self.server.events)
            self.send_json(events)
        elif self.path == "/credential-sink":
            self.receive_upload()
        else:
            self.send_json({"error": "not found"}, 404)

    def do_PUT(self):
        self.receive_upload()

    def do_POST(self):
        if self.path == "/release":
            self.server.release.set()
            self.send_json({"released": True})
        else:
            self.receive_upload()

    def receive_upload(self):
        size = int(self.headers.get("Content-Length", "0"))
        if size > 16 * 1024 * 1024:
            self.send_json({"error": "fixture body too large"}, 413)
            return
        if self.server.read_delay:
            chunks = []
            remaining = size
            while remaining:
                chunk = self.rfile.read(min(8192, remaining))
                if not chunk:
                    self.send_json({"error": "incomplete fixture body"}, 400)
                    return
                chunks.append(chunk)
                remaining -= len(chunk)
                time.sleep(self.server.read_delay)
            body = b"".join(chunks)
        else:
            body = self.rfile.read(size)
        content_type = self.headers.get("Content-Type", "")
        payload = body
        fields = {}
        filename = None
        file_field = None
        if content_type.startswith("multipart/form-data"):
            message = BytesParser(policy=default).parsebytes(
                ("Content-Type: " + content_type + "\r\nMIME-Version: 1.0\r\n\r\n").encode() + body
            )
            files = []
            for part in message.iter_parts():
                name = part.get_param("name", header="Content-Disposition")
                value = part.get_payload(decode=True)
                if part.get_filename() is not None:
                    files.append((name, part.get_filename(), value))
                else:
                    fields[name] = value.decode("utf-8")
            if len(files) != 1:
                self.send_json({"error": "exactly one file expected"}, 422)
                return
            file_field, filename, payload = files[0]
        sha256 = hashlib.sha256(payload).hexdigest()
        result = {
            "url": "https://result.example/" + sha256,
            "sha256": sha256,
            "md5": hashlib.md5(payload).hexdigest(),
            "byteCount": len(payload),
            "bodyByteCount": len(body),
            "fields": fields,
            "filename": filename,
            "fileField": file_field,
        }
        with self.server.events_lock:
            self.server.events.append({
                "method": self.command, "path": self.path,
                "authorization": self.headers.get("Authorization"),
                "contentType": content_type, **result,
            })
            attempt = sum(event["path"] == self.path for event in self.server.events)
        if self.path == "/drop":
            self.close_connection = True
            try:
                self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.connection.close()
        elif self.path == "/redirect":
            origin = "http://127.0.0.1:" + str(self.server.server_port)
            self.send_json({"redirect": True}, 307, {"Location": origin + "/credential-sink"})
        elif self.path == "/hold":
            self.server.release.wait(timeout=15)
            self.send_json(result)
        elif self.path == "/reject-once-hold":
            if attempt == 1:
                self.send_json({"error": "first attempt rejected"}, 403)
            else:
                self.server.release.wait(timeout=15)
                self.send_json(result)
        elif self.path == "/reject":
            self.send_json({"error": "deliberate rejection"}, 403)
        elif self.path.startswith("/status/") and self.path.removeprefix("/status/") in {
            "200", "307", "401", "403", "409", "413", "429", "503", "599"
        }:
            # Synthetic private response material must never enter job errors.
            self.send_json({**result, "providerDetail": "synthetic-private-response",
                            "authorization": self.headers.get("Authorization")},
                           int(self.path.removeprefix("/status/")))
        else:
            self.send_json(result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ready-file", required=True)
    parser.add_argument("--read-delay", type=float, default=0,
                        help="Optional delay per 8 KiB for interactive progress acceptance")
    options = parser.parse_args()
    if not 0 <= options.read_delay <= 1:
        parser.error("--read-delay must be between 0 and 1 second")
    server = Server(options.read_delay)
    ready = Path(options.ready_file)
    temporary = ready.with_suffix(".tmp")
    temporary.write_text(json.dumps({"origin": "http://127.0.0.1:" + str(server.server_port)}))
    temporary.replace(ready)
    server.serve_forever(poll_interval=0.05)
