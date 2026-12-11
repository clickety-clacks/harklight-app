// A stand-in for Apple's push service (HTTP/2 over TLS) for one test Server.
// It records each push the Server sends, exactly as sent, and answers as Apple
// does on success. Usage:
//   node apns_sink.mjs CERT KEY CAPTURES READY
// It listens on a free port on 127.0.0.1 (named localhost in its certificate) and writes "https://localhost:PORT"
// to READY once listening.
import http2 from "node:http2";
import fs from "node:fs";
import crypto from "node:crypto";

const [cert, key, captures, ready] = process.argv.slice(2);
const server = http2.createSecureServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key) });
server.on("stream", (stream, headers) => {
  const chunks = [];
  stream.on("data", (c) => chunks.push(c));
  stream.on("end", () => {
    const text = Buffer.concat(chunks).toString("utf8");
    let body = text;
    try { body = JSON.parse(text); } catch {}
    const clean = Object.fromEntries(Object.entries(headers).filter(([k]) => k !== "authorization"));
    fs.appendFileSync(captures, JSON.stringify({ at_ms: Date.now(), path: headers[":path"], headers: clean, body }) + "\n");
    stream.respond({ ":status": 200, "apns-id": crypto.randomUUID() });
    stream.end();
  });
});
// Connection problems go to stderr (the sink's log) so a failed push can be explained.
server.on("tlsClientError", (e) => console.error(`tls_client_error ${e.code || ""} ${e.message}`));
server.on("sessionError", (e) => console.error(`session_error ${e.code || ""} ${e.message}`));
server.on("secureConnection", (s) => console.error(`connection alpn=${s.alpnProtocol}`));
server.listen(0, "127.0.0.1", () => {
  fs.writeFileSync(ready, `https://localhost:${server.address().port}`);
});
