"use strict";

const assert = require("node:assert/strict");
const { createHash, randomUUID } = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawn } = require("node:child_process");
const { setTimeout: delay } = require("node:timers/promises");
const { crc32, deflateSync } = require("node:zlib");

const [mode, executable] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(mode) && executable, "Use --ruby RUBY_PATH or --binary BINARY_PATH");
const state = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-backdrop-http-"));
const token = randomUUID();
fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
const child = spawn(path.resolve(executable), mode === "--ruby" ? [path.join(__dirname, "../../app/server.rb")] : [], {
  cwd: state, env: { PATH: "/usr/bin:/bin", HOME: state, TYCHO_STATE_DIR: state, TYCHO_PORT: "0" },
  stdio: ["ignore", "pipe", "inherit"],
});
const exited = new Promise(resolve => child.once("close", resolve));

function chunk(type, data = Buffer.alloc(0)) {
  const size = Buffer.alloc(4), crc = Buffer.alloc(4);
  const body = Buffer.concat([Buffer.from(type), data]);
  size.writeUInt32BE(data.length);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([size, body, crc]);
}

function png({ width = 128, height = 64, pixel = 87, rawSize, level, metadata = true } = {}) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8;
  header[9] = 2;
  const row = 1 + width * 3;
  const image = Buffer.alloc(rawSize || row * height, pixel);
  for (let offset = 0; offset < image.length; offset += row) image[offset] = 0;
  const ancillary = metadata ? chunk("tEXt", Buffer.from("Comment\0Fixture strip on upload")) : Buffer.alloc(0);
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", header), ancillary,
    chunk("IDAT", deflateSync(image, { level })), chunk("IEND")]);
}

async function ready() {
  let output = "";
  child.stdout.on("data", chunk => { output += chunk; });
  const deadline = Date.now() + 10000;
  while (Date.now() < deadline && child.exitCode === null) {
    const found = output.match(/http:\/\/127\.0\.0\.1:\d+/);
    if (found) return found[0];
    await delay(50);
  }
  throw Error("Fixture did not report its listening port.");
}

async function main() {
  const base = await ready();
  const bearer = { Authorization: "Bearer " + token };
  const hash = bytes => createHash("sha256").update(bytes).digest("hex");
  const get = (route, init) => fetch(base + route, { ...init, signal: AbortSignal.timeout(8000) });
  const list = async () => {
    const reply = await get("/appearance/images", { headers: bearer });
    assert.equal(reply.status, 200);
    return reply.json();
  };
  const create = (id, bytes, name = "Synthetic swatch") => get("/appearance/images/" + id, {
    method: "PUT", headers: { ...bearer, "Content-Type": "application/json" }, body: JSON.stringify({ name, data: bytes.toString("base64") })
  });

  const shellReply = await get("/ui/");
  const version = shellReply.headers.get("x-tycho-asset-version");
  assert.match(version, /^[a-f0-9]{16}$/);
  const html = await shellReply.text();
  assert(html.indexOf("hq.remote.appearance") < html.indexOf('href="/ui.css'));
  assert(html.indexOf("hq.remote.startup-message") < html.indexOf('src="/ui.js'));
  assert.match(html, /<section id="boot"[^>]+role="status"/);
  for (const alias of ["/", "/ui"]) {
    const reply = await get(alias);
    assert.equal(reply.status, 200);
    assert.equal(reply.headers.get("x-tycho-asset-version"), version);
    assert.equal(await reply.text(), html);
  }
  const settings = await get("/ui/fragments/settings", { headers: bearer });
  assert.equal(settings.status, 200);
  const fragment = await settings.text();
  for (const id of ["appearance-preference", "theme-dark", "theme-light", "theme-image-library", "startup-message"]) {
    assert(fragment.includes('id="' + id + '"'), id);
  }
  const photo = await get("/theme-photos/cyberspace.webp");
  assert.equal(photo.headers.get("content-type"), "image/webp");
  assert.equal(photo.headers.get("x-tycho-asset-version"), version);
  assert.equal(Buffer.from(await photo.arrayBuffer()).length, 104474);
  const stylesheet = await get("/ui.css?v=" + version);
  assert.equal(stylesheet.headers.get("x-tycho-asset-version"), version);
  assert.match(await stylesheet.text(), /prefers-reduced-motion/);
  console.log("Public first-asset path passed", { version, artworkBytes: 104474 });

  assert.equal((await get("/appearance/images")).status, 401);
  assert.deepEqual(await list(), { images: [] });
  const input = png();
  const published = await create("swatch", input);
  assert.equal(published.status, 200, await published.clone().text());
  const { image } = await published.json();
  assert.deepEqual([image.id, image.name, image.mime, image.width, image.height],
    ["swatch", "Synthetic swatch", "image/png", 128, 64]);
  const route = "/appearance/images/swatch/blob";
  const response = await get(route, { headers: bearer });
  const asset = Buffer.from(await response.arrayBuffer());
  assert.equal(response.status, 200);
  assert.equal(asset.length, image.bytes);
  assert.equal(hash(asset), image.version);
  assert.equal(response.headers.get("etag"), '"' + image.version + '"');
  assert(!asset.includes(Buffer.from("tEXt")));
  assert.equal((await get(route)).status, 401);
  assert.deepEqual(await list(), { images: [image] });
  const head = await get(route, { headers: bearer, method: "HEAD" });
  assert.equal(head.status, 200);
  assert.equal(head.headers.get("content-length"), String(asset.length));
  assert.equal(head.headers.get("etag"), '"' + image.version + '"');
  assert.equal((await head.arrayBuffer()).byteLength, 0);

  const replacement = await create("swatch", png({ pixel: 23 }), "Replacement");
  assert.equal(replacement.status, 200, await replacement.clone().text());
  const { image: updated } = await replacement.json();
  assert.deepEqual([updated.id, updated.name], [image.id, "Replacement"]);
  assert.notEqual(updated.version, image.version);
  const replacedAsset = await get(route, { headers: bearer });
  assert.equal(replacedAsset.status, 200);
  assert.equal(hash(Buffer.from(await replacedAsset.arrayBuffer())), updated.version);
  assert.deepEqual(await list(), { images: [updated] });
  assert.equal((await get("/appearance/images/swatch", { method: "DELETE" })).status, 401);
  assert.deepEqual(await (await get("/appearance/images/swatch", { method: "DELETE", headers: bearer })).json(), { removed: "swatch" });
  assert.equal((await get(route, { headers: bearer })).status, 404);
  assert.equal((await get("/appearance/images/swatch", { method: "DELETE", headers: bearer })).status, 200);
  assert.deepEqual(await list(), { images: [] });

  // A nonempty directory blocks rename on both Windows and Unix.
  const blocked = path.join(state, "backdrop_images", "blocked-" + image.version + ".png");
  fs.mkdirSync(blocked);
  const marker = path.join(blocked, "keep");
  const oldBytes = Buffer.from([0, 1, 128, 255, 13]);
  fs.writeFileSync(marker, oldBytes);
  const failedPublish = await create("blocked", input);
  assert.equal(failedPublish.status, 500, await failedPublish.clone().text());
  assert.deepEqual(fs.readFileSync(marker), oldBytes);
  assert(!fs.readdirSync(path.dirname(blocked)).some(name => name.endsWith(".tmp")));

  fs.rmSync(blocked, { recursive: true });
  const recoveredPublish = await create("blocked", input);
  assert.equal(recoveredPublish.status, 200, await recoveredPublish.clone().text());
  const { image: recovered } = await recoveredPublish.json();
  assert.equal(recovered.id, "blocked");
  const recoveredBlob = await get("/appearance/images/blocked/blob", { headers: bearer });
  assert.equal(recoveredBlob.status, 200);
  assert.equal(hash(Buffer.from(await recoveredBlob.arrayBuffer())), recovered.version);
  assert.equal((await get("/appearance/images/blocked", { method: "DELETE", headers: bearer })).status, 200);
  console.log("Failed publication preserved the target bytes and the next write succeeded");

  assert.equal((await create("stored", png({ level: 0 }))).status, 200);
  assert.equal((await create("beyond-scanlines", png({ width: 2, height: 2, rawSize: 16 * 1024 * 1024 }))).status, 422);
  const badCrc = Buffer.from(input);
  badCrc[29] ^= 1;
  assert.equal((await create("bad-crc", badCrc)).status, 422);
  assert.equal((await create("oversize-dimensions", png({ width: 4097, height: 1 }))).status, 422);
  assert.equal((await create("trailing-data", Buffer.concat([input, Buffer.from("trailing")]))).status, 422);
  assert.equal((await create("bad-name", input, "Control\nName")).status, 422);
  console.log("Protected API passed list, PNG publish/read/replace, ETag/hash, HEAD, metadata stripping, scanline bound, malformed input and idempotent removal");
}

main().catch(error => { console.error(error); process.exitCode = 1; }).finally(async () => {
  child.kill("SIGTERM");
  await exited;
  fs.rmSync(state, { recursive: true, force: true });
});
