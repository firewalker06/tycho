"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const { createHash, randomUUID } = require("node:crypto");
const path = require("node:path");
const { fixture, png } = require("../support/attachment_fixture.cjs");
const [target, source] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && source);
(async () => {
  const original = target === "--reference";
  const vm = await fixture(target, path.resolve(source), { requestTimeout: 45000 });
  try {
    vm.write("report.js", "document.title = 'Interactive local';");
    vm.write("card.html", '<script src="report.js"></script>');
    await vm.start();
    if (!original) {
      const asset = await vm.request("/ui-mermaid.js", { authenticated: false });
      assert.equal(asset.status, 200);
      assert.equal(asset.headers.get("content-encoding"), "gzip");
      const script = Buffer.from(await asset.arrayBuffer());
      assert.equal(createHash("sha256").update(script).digest("hex"),
        "a8a6a6f805b074a8261a2825c86f99c8054acb3b35f50bb7e24a4f9f2c3c3b9f");
    }
    if (!original) {
      for (const directory of ["tmp", ".ssh", "previews/tycho"]) {
        fs.mkdirSync(path.join(vm.workspace, directory), { recursive: true });
      }
      vm.write("tmp/example.png", png);
      vm.write(".ssh/private.png", png);
      vm.write(".env", "fixture");
      vm.write("restricted.txt", "password=synthetic-fixture-value");
      vm.write("previews/tycho/example.png", png);
      const imageKey = await vm.create("Image eligibility", { prompt: "Collect the attachment examples. Check workspace eligibility." });
      const images = await vm.completed(imageKey, 1, 6);
      const rejected = images.attachments.filter(item => item.unavailable);
      assert.deepEqual(rejected.map(item => item.title), ["Excluded image", "Missing image", "Restricted text", "Result file", "Result file"]);
      for (const item of rejected) {
        assert(!item.path && !item.blob_path && !item.description);
        assert.equal((await vm.request("/attachments/" + item.id + "/blob")).status, 404);
      }
      const allowed = images.attachments.find(item => item.title === "Allowed image");
      const image = await vm.request(allowed.blob_path);
      assert.equal(image.status, 200);
      assert.deepEqual(Buffer.from(await image.arrayBuffer()), png);
      const history = "/agents/" + imageKey + "/conversation";
      const summary = (await vm.json(history)).run_summaries[0].metadata.summary_id;
      const route = "/ui/fragments/agents/" + imageKey + "?summary=" + summary;
      for (const offset of [524287, 524288, 524289]) {
        vm.write("restricted.txt", "x".repeat(offset - 1) + "\npassword=synthetic-fixture-value");
        const html = await (await vm.request(route)).text();
        assert(html.includes("Restricted text (unavailable)"), "secret at byte offset " + offset);
        assert(!html.includes("Download Restricted text"));
      }
      for (const run of [1, 2]) {
        if (run === 2) {
          await vm.request("/agents/" + imageKey + "/messages", { method: "POST",
            data: { prompt: "Collect the later attachment.", start: true, client_request_id: randomUUID() } });
          await vm.completed(imageKey, 2, 7);
        }
        const metadata = (await vm.json(history)).run_summaries.find(row => row.metadata.summary_id === summary).metadata;
        assert.doesNotMatch(JSON.stringify(metadata), /tmp\/example|missing\.png|\.ssh|\.env/);
        const fragment = await (await vm.request(route)).text();
        const html = fragment.split('id="task-summary"')[1].split('class="agent-summary-actions"')[0];
        assert.equal(html.split("(unavailable)").length - 1, 5);
        assert.doesNotMatch(html, /\.env|\.ssh|restricted\.txt|synthetic-fixture-value/);
        assert(html.includes("Tycho excludes folders") && html.includes("previews/tycho/"));
        assert(html.includes('data-attachment-download="' + allowed.id + '"'));
        for (const item of rejected) assert(!html.includes(item.id));
      }
      if (process.platform !== "win32" && process.getuid() !== 0) {
        const pathName = path.join(vm.workspace, "previews/tycho/example.png");
        fs.chmodSync(pathName, 0);
        try {
          assert.equal((await vm.request(allowed.blob_path)).status, 404);
          assert(!(await (await vm.request(route)).text()).includes(allowed.id));
        } finally {
          fs.chmodSync(pathName, 0o600);
        }
      }
      vm.write("missing.png", png);
      assert((await (await vm.request(route)).text()).includes("Preview Missing image"));

      for (const mode of [
        "rejected only with drive paths", "mixed", "rejected only", "rejected only with path in title",
        "rejected only with network paths", "rejected only with remote file URIs",
      ]) {
        const key = await vm.create("Image check", { prompt: "Collect the attachment examples. Check outside workspace, " + mode });
        const agent = await vm.completed(key, 1, 0);
        const rejected = agent.attachments.filter(item => item.unavailable);
        const phoneTitle = mode.includes("path in title") ? "Result file" : "Phone preview";
        assert.deepEqual(rejected.map(item => item.title), ["Wide preview", phoneTitle]);
        assert.equal(agent.attachments.length, mode === "mixed" ? 3 : 2);
        for (const file of rejected) {
          assert(!file.path && !file.blob_path);
          assert.equal((await vm.request("/attachments/" + file.id + "/blob")).status, 404);
        }
        const conversation = await vm.json("/agents/" + key + "/conversation");
        const metadata = conversation.run_summaries[0].metadata;
        assert.deepEqual(metadata.attachments.filter(item => item.unavailable), rejected);
        assert.doesNotMatch(JSON.stringify(metadata), /outside[\\/]/);
        const fragment = await vm.request("/ui/fragments/agents/" + key + "?summary=" + metadata.summary_id);
        assert.equal(fragment.status, 200);
        const html = await fragment.text();
        for (const file of rejected) {
          assert(html.includes(file.title + " (unavailable)"));
          assert(!html.includes("/attachment/" + file.id));
          assert(!html.includes("/attachments/" + file.id));
        }
        assert(!html.includes("File is outside this workspace."));
        assert(rejected.every(item => ["missing", "invalid"].includes(item.file_error)));
        assert.doesNotMatch(html, /outside[\\/]/);
      }

      fs.mkdirSync(path.join(vm.root, "outside"));
      vm.write("../outside/wide.png", png);
      const outsideKey = await vm.create("External file", { prompt: "Collect the attachment examples. Check outside workspace, mixed" });
      const mixed = await vm.completed(outsideKey, 1, 3);
      const wide = mixed.attachments.find(item => item.title === "Wide preview");
      const phone = mixed.attachments.find(item => item.title === "Phone preview");
      assert.equal(phone.file_error, "missing");
      assert.equal(wide.path, path.join(vm.root, "outside/wide.png"));
      const detail = "/attachments/" + wide.id;
      const preview = "/ui/fragments/attachments/" + wide.id + "?agent=" + outsideKey;
      for (const endpoint of [detail, wide.blob_path, preview]) {
        assert.equal((await vm.request(endpoint, { authenticated: false })).status, 401);
      }
      assert.equal((await vm.request("/attachments/" + encodeURIComponent(wide.path) + "/blob")).status, 404);
      assert.equal((await vm.json(detail)).attachment.size_bytes, png.length);
      assert((await (await vm.request(preview)).text()).includes(wide.blob_path));
      assert.deepEqual(Buffer.from(await (await vm.request(wide.blob_path)).arrayBuffer()), png);
      const summaryRoute = "/ui/fragments/agents/" + outsideKey + "?summary=" + mixed.current_run_id;
      const summaryHTML = await (await vm.request(summaryRoute)).text();
      assert(summaryHTML.includes("Preview Wide preview") && summaryHTML.includes("Download Wide preview"));
      assert(summaryHTML.includes("Phone preview (unavailable)") && summaryHTML.includes("File not found"));
      fs.unlinkSync(wide.path);
      assert.equal((await vm.request(detail)).status, 404);
      assert.equal((await vm.request(wide.blob_path)).status, 404);
      if (process.platform !== "win32") {
        const link = path.join(vm.root, "outside/phone.png");
        fs.symlinkSync(path.join(vm.workspace, "pixel.png"), link);
        fs.mkdirSync(wide.path);
        const linkKey = await vm.create("Linked file", { prompt: "Collect the attachment examples. Check outside workspace, rejected only" });
        const linked = await vm.completed(linkKey, 1, 2);
        assert.equal(linked.attachments[0].file_error, "wrong_type");
        const blob = linked.attachments[1].blob_path;
        assert.deepEqual(Buffer.from(await (await vm.request(blob)).arrayBuffer()), png);
        fs.unlinkSync(link);
        fs.symlinkSync(path.join(vm.workspace, "data.json"), link);
        await vm.stop();
        await vm.start();
        assert.equal((await vm.request(blob)).status, 404);
        assert.equal((await vm.json("/agents/" + linkKey)).agent.attachments[1].file_error, "changed");
      }
    }
    const key = await vm.create();
    const first = await vm.completed(key);
    const items = Object.fromEntries(first.attachments.map(file => [file.title, file]));
    const html = "/attachments/" + items["HTML card"].id;
    assert.equal((await vm.request(html, { authenticated: false })).status, 401);
    assert.equal((await vm.request(html + "/blob", { authenticated: false })).status, 401);
    const start = (await vm.json(html)).attachment;
    assert(start.preview_assets["report.js"].startsWith("data:application/javascript;base64,"));
    for (const size of [2 * 1024 * 1024, 2 * 1024 * 1024 + 1]) {
      vm.write("report.js", "//" + "x".repeat(size - 2));
      const detail = (await vm.json(html)).attachment;
      assert.equal(Object.hasOwn(detail.preview_assets, "report.js"), size === 2 * 1024 * 1024);
    }
    const text = "/attachments/" + items["Removed source"].id;
    for (const [file, endpoint, limit, isHtml] of [
      ["card.html", html, 5000000, true], ["transient.txt", text, 524288, false],
    ]) {
      for (const size of [limit, limit + 1]) {
        const body = isHtml ? "<html>" + " ".repeat(size - 6) : "x".repeat(size);
        vm.write(file, body);
        const value = (await vm.json(endpoint)).attachment;
        assert.equal(Buffer.byteLength(value.content), limit);
        assert.equal(value.content_truncated, size > limit);
        if (isHtml) assert.equal(Object.hasOwn(value, "preview_assets"), size === limit);
      }
    }
    const downloadSize = 21 * 1024 * 1024;
    vm.write("packet.bin", Buffer.alloc(downloadSize, 3));
    const large = await vm.request(items["Binary sample"].blob_path);
    assert.equal(large.status, 200);
    assert.equal((await large.arrayBuffer()).byteLength, downloadSize);
    fs.unlinkSync(vm.workspace + "/transient.txt");
    const lost = (await vm.request(text)).status;
    assert.equal(lost, 404);
    assert.equal((await vm.request(text + "/blob")).status, 404);
    vm.write("card.html", "<h1>Reattached report</h1>");
    await vm.json(html, 200, { method: "DELETE" });
    assert.equal((await vm.request(html)).status, 404);
    async function send(prompt, attachments) {
      const id = original ? "client-attachment-" + randomUUID() : randomUUID();
      const body = { prompt, start: true, client_request_id: id };
      if (original) Object.assign(body, { response_mode: "receipt", expected_server_id: first.delegation.server_id });
      if (attachments) body.attachments = attachments;
      const response = await vm.request("/agents/" + key + "/messages", { method: "POST", data: body });
      assert([200, 202].includes(response.status), await response.clone().text());
      return { id, body, data: await response.json() };
    }
    await send("Reattach the report.");
    const second = await vm.completed(key, 2, 6);
    const again = second.attachments.find(item => item.title === "HTML card");
    assert(again, JSON.stringify(second.attachments));
    const oldID = (await vm.request(html)).status;
    assert.notEqual(again.id, items["HTML card"].id);
    assert.equal(oldID, 404);
    const proof = Buffer.from("Composer fixture bytes.\n");
    const upload = await send("Inspect composer upload.", [{ filename: "composer-note.txt", mime_type: "text/plain",
      content_base64: proof.toString("base64") }]);
    const done = await vm.completed(key, 3, 6);
    assert.equal(done.summary, "Worker read the exact composer upload.");
    const file = done.attachments.find(item => item.title === "composer-note.txt");
    assert(file?.id);
    const receipt = original ? upload.data : await vm.json("/agents/" + key + "/message-receipts/" + upload.id);
    if (original) assert.equal(receipt.receipt?.client_request_id, upload.id);
    else assert(JSON.stringify(receipt).includes("composer-note.txt"));
    assert(!JSON.stringify(receipt).includes(proof.toString("base64")));
    await vm.stop();
    await vm.start();
    const replay = await vm.request("/agents/" + key + "/messages", { method: "POST", data: upload.body });
    assert(replay.ok, await replay.clone().text());
    const replayed = await replay.json();
    assert.equal(original ? replayed.receipt?.replayed : replayed.replayed, true);
    if (!original) assert.equal(replayed.attachments[0].id, file.id);
    const reloaded = await vm.completed(key, 3, 6);
    assert.equal(reloaded.run_count, 3);
    assert.equal(reloaded.attachments.find(item => item.title === "composer-note.txt").id, file.id);
    assert.deepEqual(Buffer.from(await (await vm.request("/attachments/" + file.id + "/blob")).arrayBuffer()), proof);
    assert((await vm.json("/attachments/" + again.id)).attachment.content.includes("Reattached report"));
    console.log(JSON.stringify({ target, htmlLimit: 5000000, textLimit: 524288, download: downloadSize,
      companionLimit: 2 * 1024 * 1024, lost, reattached: true, newID: true, oldID, auth: 401,
      receipt: true, worker: true, restart: true, replay: true }));
  } finally {
    await vm.stop();
    fs.rmSync(vm.root, { force: true, recursive: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
