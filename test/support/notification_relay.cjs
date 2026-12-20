"use strict";

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { createPublicKey, randomUUID, verify } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const https = require("node:https");
const path = require("node:path");

// Minimal local implementation of Firefox's WebSocket Push transport. Firefox
// decrypts the original request bytes with its own native subscription key.
async function localProvider(root, WebSocketServer, reference = false) {
  const key = path.join(root, "relay-key.pem");
  const cert = path.join(root, "ca-cert.pem");
  const caKey = path.join(root, "ca-key.pem");
  const relayCert = path.join(root, "relay-cert.pem");
  const request = path.join(root, "relay.csr");
  const extensions = path.join(root, "relay.ext");
  const openssl = args => execFileSync("openssl", args, { stdio: "ignore" });
  openssl(["req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
    "-subj", "/CN=Tycho test CA", "-addext", "basicConstraints=critical,CA:TRUE",
    "-addext", "keyUsage=critical,keyCertSign", "-keyout", caKey, "-out", cert]);
  openssl(["req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
    "-keyout", key, "-out", request]);
  fs.writeFileSync(extensions, [
    "basicConstraints=critical,CA:FALSE", "keyUsage=critical,digitalSignature,keyEncipherment",
    "extendedKeyUsage=serverAuth", "subjectAltName=DNS:localhost,IP:127.0.0.1"
  ].join("\n"));
  openssl(["x509", "-req", "-in", request, "-CA", cert, "-CAkey", caKey,
    "-CAcreateserial", "-days", "1", "-extfile", extensions, "-out", relayCert]);
  const channels = new Map();
  const activity = [];
  const accepted = [];
  const acknowledgements = [];
  let unregisters = 0;
  let nextStatus = 201;
  let failure;
  const server = https.createServer({ key: fs.readFileSync(key), cert: fs.readFileSync(relayCert) }, async (req, res) => {
    try {
      assert.equal(req.method, "POST");
      const channelID = req.url.split("/").at(-1);
      const channel = channels.get(channelID);
      assert(channel, "Only fixture subscriptions are accepted");
      assert.equal(req.headers["content-encoding"], "aes128gcm");
      const auth = req.headers.authorization.match(/^vapid t=([^,]+), ?k=([^,]+)$/i);
      assert(auth, "Expected VAPID authorization");
      const [, token, publicKey] = auth;
      assert.equal(publicKey.replace(/=+$/, ""), channel.key.replace(/=+$/, ""));
      const [header, claims, signature] = token.split(".");
      assert.equal(JSON.parse(Buffer.from(header, "base64url")).alg, "ES256");
      const claim = JSON.parse(Buffer.from(claims, "base64url"));
      // The original Web Push gem omits a non-default port from its audience.
      assert.equal(claim.aud, reference ? "https://127.0.0.1" : origin,
        "VAPID audience must match the expected fixture provider");
      assert(claim.exp > Date.now() / 1000 && claim.exp <= Date.now() / 1000 + 86400);
      const point = Buffer.from(publicKey, "base64url");
      const jwk = { kty: "EC", crv: "P-256", x: point.subarray(1, 33).toString("base64url"),
        y: point.subarray(33).toString("base64url") };
      assert(verify("sha256", Buffer.from(header + "." + claims),
        { key: createPublicKey({ key: jwk, format: "jwk" }), dsaEncoding: "ieee-p1363" },
        Buffer.from(signature, "base64url")), "Expected a valid VAPID signature");

      const chunks = [];
      for await (const data of req) chunks.push(data);
      const ciphertext = Buffer.concat(chunks);
      assert(ciphertext.length > 103 && ciphertext[20] === 65);
      assert(!ciphertext.includes(Buffer.from("notification")));
      const status = nextStatus;
      nextStatus = 201;
      res.writeHead(status).end();
      if (status !== 201) return;
      const version = String(accepted.length + 1);
      accepted.push({ channelID, urgency: req.headers.urgency, ttl: Number(req.headers.ttl), version });
      channel.ws.send(JSON.stringify({ messageType: "notification", channelID, version,
        headers: { encoding: "aes128gcm" }, data: ciphertext.toString("base64url") }));
    } catch (error) {
      failure = error;
      res.writeHead(400).end();
    }
  });
  const sockets = new WebSocketServer({ server, path: "/socket" });
  server.on("tlsClientError", error => activity.push(error.code || "tls error"));
  sockets.on("connection", ws => {
    activity.push("connected");
    ws.on("message", data => {
      const msg = JSON.parse(data);
      const { messageType, channelID } = msg;
      if (messageType) activity.push(messageType);
      if (messageType === "hello") {
        ws.send(JSON.stringify({ messageType, uaid: msg.uaid || randomUUID().replaceAll("-", ""), use_webpush: true }));
      } else if (messageType === "register") {
        channels.set(channelID, { ws, key: msg.key });
        ws.send(JSON.stringify({ messageType, channelID, status: 200, pushEndpoint: origin + "/push/" + channelID }));
      } else if (messageType === "unregister") {
        channels.delete(channelID);
        unregisters += 1;
        ws.send(JSON.stringify({ messageType, channelID, status: 200 }));
      } else if (messageType === "ack") {
        acknowledgements.push(...msg.updates);
      } else if (!messageType) {
        ws.send("{}");
      }
    });
  });
  await once(server.listen(0, "127.0.0.1"), "listening");
  const origin = "https://127.0.0.1:" + server.address().port;
  return {
    origin, cert, accepted, acknowledgements, activity,
    get unregisters() { return unregisters; },
    check() { if (failure) throw failure; },
    failNext(status) { nextStatus = status; },
    close() {
      for (const ws of sockets.clients) ws.terminate();
      return new Promise(resolve => server.close(resolve));
    }
  };
}

module.exports = { localProvider };
