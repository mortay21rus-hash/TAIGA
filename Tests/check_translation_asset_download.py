"""Verify native download recovery and the final file's integrity over loopback."""

from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import socket
import subprocess
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from time import sleep


BODY = bytes(range(256)) * 4096
CHUNK = 64 * 1024
DRIVER = r'''
import CryptoKit
import Foundation
import os

enum InvalidAsset: Error { case checksum }

@main struct TranslationDownloadCheck {
 static func main() async throws {
  let arguments = CommandLine.arguments
  let origin = URL(string: arguments[1])!
  let root = URL(fileURLWithPath: arguments[2], isDirectory: true)
  let bytes = Int(arguments[3])!
  let checksum = arguments[4]
  var receipt: [String: Any] = [:]
  for name in ["recover", "broken", "invalid", "redirect"] {
   let target = root.appending(path: name + ".zst")
   let updates = OSAllocatedUnfairLock(initialState: [TranslationAssetProgress]())
   var failure: String?
   do {
    _ = try await TranslationAssetDownload.download(from: origin.appending(path: name), bytes: bytes, progress: { event in
     updates.withLock { $0.append(event) }
    }) { temporary in
     let data = try Data(contentsOf: temporary)
     let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
     guard data.count == bytes && digest == checksum else { throw InvalidAsset.checksum }
     try data.write(to: target, options: .atomic)
     return target
    }
   } catch is InvalidAsset { failure = "checksum" }
   catch let error as NSError { failure = "\(error.domain) \(error.code)" }
   receipt[name] = ["committed": FileManager.default.fileExists(atPath: target.path),
                    "failure": failure as Any,
                    "updates": updates.withLock { $0.map { [$0.attempt, $0.bytes] } }]
  }
  print(String(decoding: try JSONSerialization.data(withJSONObject: receipt), as: UTF8.self))
 }
}
'''


class ModelServer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    lock = Lock()
    requests = {}

    def log_message(self, *_):
        pass

    def do_GET(self):
        byte_range = self.headers.get("Range")
        match = re.fullmatch(r"bytes=(\d+)-(\d*)", byte_range or "")
        first = int(match[1]) if match else 0
        last = int(match[2]) if match and match[2] else len(BODY) - 1
        with self.lock:
            attempts = self.requests.setdefault(self.path, [])
            attempts.append(first)
            attempt = len(attempts)
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/other-origin-path")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        assert 0 <= first <= last < len(BODY)
        self.send_response(206 if match else 200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(last - first + 1))
        self.send_header("ETag", '"taiga-owned-test-model"')
        self.send_header("Accept-Ranges", "bytes")
        if match:
            self.send_header("Content-Range", f"bytes {first}-{last}/{len(BODY)}")
        self.end_headers()
        interrupted = self.path == "/broken" or (self.path == "/recover" and attempt == 1)
        end = min(last + 1, first + 6 * CHUNK) if interrupted else last + 1
        body = b"x" + BODY[1:] if self.path == "/invalid" else BODY
        try:
            for start in range(first, end, CHUNK):
                self.wfile.write(body[start:min(start + CHUNK, end)])
                if interrupted:
                    sleep(.065)
            if interrupted:
                self.connection.shutdown(socket.SHUT_WR)
                self.close_connection = True
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True


def main():
    source = Path(__file__).resolve().parents[1] / "Sources/TranslationAssetDownload.swift"
    with TemporaryDirectory(prefix="taiga-language-download-") as directory:
        root = Path(directory)
        driver = root / "Check.swift"
        driver.write_text(DRIVER)
        executable = root / "check"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                        str(source), str(driver), "-o", str(executable)], check=True)
        with ThreadingHTTPServer(("127.0.0.1", 0), ModelServer) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                result = subprocess.run([str(executable), f"http://127.0.0.1:{server.server_port}/", directory,
                                         str(len(BODY)), sha256(BODY).hexdigest()], check=True, timeout=20,
                                        capture_output=True, text=True)
            finally:
                server.shutdown()
        receipt = json.loads(result.stdout)
        assert receipt["recover"]["committed"] and (root / "recover.zst").read_bytes() == BODY, receipt
        assert len(ModelServer.requests["/recover"]) == 2, ModelServer.requests
        for case, result in receipt.items():
            events = result["updates"]
            assert events == sorted(events) and all(0 <= count <= len(BODY) for _, count in events), events
            if case != "recover":
                assert not result["committed"], result
        assert any(attempt == 1 and 0 < count < len(BODY) for attempt, count in receipt["recover"]["updates"])
        assert any(attempt == 2 for attempt, _ in receipt["recover"]["updates"])
        assert len(ModelServer.requests["/broken"]) == 2 and receipt["broken"]["failure"].endswith("-1005"), receipt
        assert ModelServer.requests["/invalid"] == [0] and receipt["invalid"]["failure"] == "checksum", receipt
        assert ModelServer.requests["/redirect"] == [0] and "/other-origin-path" not in ModelServer.requests
        print(f'PASS language download recovered with verified bytes. Retry offset {ModelServer.requests["/recover"][1]}.')
        print("PASS repeated interruption, invalid hash and redirect committed no files.")


if __name__ == "__main__":
    main()
