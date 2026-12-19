// A stand-in for the ranking provider a Server's Prioritization page points
// at (HTTP/2 over TLS), so a journey knows every message's score. Usage:
//   node ranker.mjs CERT KEY SCORES READY
// SCORES is JSON: the start of a title to its score from 0 to 1; any other
// message scores 0.3. It listens on a free port on 127.0.0.1 and writes
// "https://localhost:PORT" to READY once listening.
import http2 from "node:http2";
import fs from "node:fs";

const [cert, key, scores, ready] = process.argv.slice(2);
const known = Object.entries(JSON.parse(scores));
const server = http2.createSecureServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key) }, (req, res) => {
  const chunks = [];
  req.on("data", (c) => chunks.push(c));
  req.on("end", () => {
    const request = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    const state = typeof request.state === "string" ? JSON.parse(request.state) : request.state;
    const answers = Object.fromEntries(state.pending_items.map((item, i) => {
      const score = known.find(([title]) => JSON.stringify(item).includes(title))?.[1] ?? 0.3;
      return [`candidate_${i + 1}`, { type: "score", score: 4 * score }]; // the provider's ladder is 0 to 4
    }));
    res.setHeader("content-type", "application/json");
    res.end(JSON.stringify({ answers }));
  });
});
server.listen(0, "127.0.0.1", () => {
  fs.writeFileSync(ready, `https://localhost:${server.address().port}`);
});
