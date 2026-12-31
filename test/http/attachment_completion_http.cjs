"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const { createHash, randomUUID } = require("node:crypto");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { readAgent, writeAgent } = require("../support/local_state.cjs");
const { fixture, png } = require("../support/attachment_fixture.cjs");
const [target, source] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && source);

async function checkFileCorrection(vm) {
  const input = path.join(vm.workspace, "unreadable.json");
  const restricted = process.platform !== "win32" && process.getuid() !== 0;
  if (restricted) {
    vm.write("unreadable.json", "private fixture data");
    fs.chmodSync(input, 0);
  } else {
    fs.mkdirSync(input);
  }
  const log = path.join(vm.workspace, "corrections.jsonl");
  const requests = () => fs.readFileSync(log, "utf8").split("\n").filter(Boolean).map(line => JSON.parse(line));
  const create = mode => vm.create("Attachment correction", {
    prompt: "Collect the attachment examples. Check file correction, " + mode,
  });
  vm.write("hold-correction", "");
  try {
    const key = await create("fix files");
    const endpoint = "/agents/" + key;
    for (let i = 0; i < 100 && !fs.existsSync(log); i++) await delay(100);
    assert(fs.existsSync(log), "Agent did not receive file correction feedback");
    const [feedback] = requests();
    assert.equal(feedback.correction_attempt, 1);
    assert.deepEqual(feedback.errors.map(error => [error.path, error.reason]), [
      ["$.attachments[1].path", "missing"],
      ["$.summary_sections[1].attachment.path", restricted ? "permission" : "wrong_type"],
    ]);
    assert.match(feedback.errors[0].message, /create.*correct/i);
    assert.match(feedback.errors[1].message, restricted ? /permission to read/i : /regular file/i);
    assert.match(feedback.instruction, /keep.*valid attachments/i);
    assert.doesNotMatch(JSON.stringify(feedback), /absent\.md|unreadable\.json|private fixture data/);
    const pending = (await vm.json(endpoint)).agent;
    assert(pending.running && !pending.finished_at && !pending.attachment_fallback);
    assert.deepEqual(pending.attachments, []);
    assert.deepEqual((await vm.json(endpoint + "/conversation")).run_summaries, []);
    vm.write("release-correction", "");
    const done = await vm.completed(key, 1, 3);
    assert.equal(done.run_count, 1);
    assert.equal(done.summary, "Collected the requested files.");
    assert.equal(requests().length, 1);
    for (const item of done.attachments) {
      const file = { "Field notes": "reports/notes.md", Report: "later.md", Data: "data.json" }[item.title];
      assert.equal(item.path, path.join(vm.workspace, file));
      assert.deepEqual(Buffer.from(await (await vm.request(item.blob_path)).arrayBuffer()), fs.readFileSync(item.path));
    }
    const history = await vm.json(endpoint + "/conversation");
    assert.equal(history.run_summaries.length, 1);
    assert.equal(history.conversation.filter(row => row.kind === "validation_retry").length, 1);
    assert.doesNotMatch(JSON.stringify(history), /absent\.md|unreadable\.json|private fixture data/);
    for (const [mode, attempts] of [["unfixed files", 2], ["failed retry", 1], ["without session", 0]]) {
      vm.write("corrections.jsonl", "");
      const fallback = await vm.completed(await create(mode), 1, 3);
      assert.equal(requests().length, attempts);
      assert.equal(fallback.status, "succeeded");
      assert.equal(fallback.summary, done.summary);
      assert.equal(fallback.run_count, 1);
      assert.deepEqual(fallback.attachments.map(item => item.file_error),
        [undefined, "missing", restricted ? "permission" : "wrong_type"]);
      assert.equal((await vm.request(fallback.attachments[0].blob_path)).status, 200);
      const archived = await vm.json("/agents/" + fallback.key + "/conversation");
      assert.equal(archived.run_summaries.length, 1);
      const notices = archived.conversation.filter(row => row.kind === "validation_retry");
      assert.deepEqual(notices.map(row => row.metadata.will_retry), [...Array(attempts).fill(true), false]);
    }
    // These corrections all exit normally. Only the last can replace the original.
    for (const mode of ["report failure, empty result", "report failure", "drop notes", "drop inline",
      "replace notes", "omit missing"]) {
      vm.write("corrections.jsonl", "");
      const key = await create("preserve downloads, " + mode);
      const result = await vm.completed(key, 1, 0);
      assert.equal(requests().length, 1, mode);
      assert.equal(result.status, "succeeded", mode);
      assert.equal(result.summary, done.summary, mode);
      assert.equal(result.run_count, 1, mode);
      const archived = await vm.json("/agents/" + key + "/conversation");
      assert.equal(archived.run_summaries.length, 1, mode);
      const files = result.attachments;
      const accepted = mode === "omit missing";
      assert.equal(files.length, accepted ? 2 : 3, mode);
      if (!accepted) assert.equal(files.find(item => item.title === "Report").file_error, "missing", mode);
      for (const [title, file] of [["Field notes", "reports/notes.md"], ["Data", "data.json"]]) {
        const item = files.find(entry => entry.title === title);
        assert(item?.blob_path, mode + " lost " + title);
        const response = await vm.request(item.blob_path);
        assert.equal(response.status, 200, mode);
        assert.deepEqual(Buffer.from(await response.arrayBuffer()), fs.readFileSync(path.join(vm.workspace, file)), mode);
      }
    }
    if (restricted) assert.equal(fs.statSync(input).mode & 0o777, 0);
  } finally {
    vm.write("release-correction", "");
    fs.rmSync(input, { recursive: true, force: true });
  }
}

async function checkRecoveredFiles(vm) {
  const key = await vm.create("Old result");
  await vm.completed(key);
  await vm.stop();
  const saved = path.join(vm.root, "state", "agent-runs", key + ".json");
  const record = JSON.parse(readAgent(saved));
  const link = path.join(vm.root, "outside/legacy.txt");
  const retarget = name => {
    fs.rmSync(link, { force: true });
    fs.symlinkSync(path.join(vm.root, "outside", name), link);
  };
  vm.write("../outside/first.txt", "First file");
  vm.write("../outside/second.txt", "Second file");
  retarget("first.txt");
  const file = { type: "file", title: "Recovered", path: link };
  // Results saved before target validation have no digest in either location.
  record.result_details = {
    attachments: [file],
    summary_sections: [{ type: "attachment", attachment: file }],
  };
  writeAgent(saved, JSON.stringify(record));
  await vm.start();
  const agent = "/agents/" + key;
  const summary = "/ui/fragments/agents/" + key + "?summary=" + record.current_run_id;
  const entries = async () => (await vm.json(agent)).agent.attachments;
  const [first] = await entries();
  assert.equal(await (await vm.request(first.blob_path)).text(), "First file");
  assert((await (await vm.request(summary)).text()).includes(first.id));

  retarget("second.txt");
  await vm.stop();
  await vm.start();
  assert.equal((await vm.request(first.blob_path)).status, 404);
  const changed = await entries();
  assert.equal(changed.length, 1);
  assert.equal(changed[0].file_error, "changed");
  assert(!changed[0].blob_path);
  const html = await (await vm.request(summary)).text();
  assert(html.includes("Recovered (unavailable)") && !html.includes("Download Recovered"));

  retarget("first.txt");
  assert.equal((await entries())[0].id, first.id);
  await vm.json("/attachments/" + first.id, 200, { method: "DELETE" });
  retarget("second.txt");
  await vm.stop();
  await vm.start();
  assert.deepEqual(await entries(), []);
  assert.equal((await vm.request(first.blob_path)).status, 404);
  assert(!(await (await vm.request(summary)).text()).includes("Download Recovered"));
}

async function checkLinkedHTML(vm) {
  const card = path.join(vm.workspace, "card.html");
  const original = fs.readFileSync(card);
  fs.unlinkSync(card);
  vm.write("../outside/page.html", '<h1>External page</h1><script src="report.js"></script>');
  fs.symlinkSync("../outside/page.html", card);
  try {
    const key = await vm.create("Linked HTML");
    const agent = await vm.completed(key);
    const item = agent.attachments.find(file => file.title === "HTML card");
    const detail = (await vm.json("/attachments/" + item.id)).attachment;
    assert(detail.content.includes("External page"));
    assert.deepEqual(detail.preview_assets, {});
    const preview = await (await vm.request("/ui/fragments/attachments/" + item.id)).text();
    assert(preview.includes("External page") && !preview.includes("data:application/javascript;base64,"));
  } finally {
    fs.unlinkSync(card);
    fs.writeFileSync(card, original);
  }
}

(async () => {
  const original = target === "--reference";
  const vm = await fixture(target, path.resolve(source), { requestTimeout: 45000 });
  try {
    vm.write("report.js", "document.title = 'Interactive local';");
    vm.write("card.html", '<script src="report.js"></script>');
    await vm.start();
    if (!original) {
      await checkFileCorrection(vm);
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
        await checkRecoveredFiles(vm);
        await checkLinkedHTML(vm);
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
