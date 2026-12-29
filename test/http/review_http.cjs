"use strict";

const { documentKeys } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture, pull, issue } = require("../support/review_fixture.cjs");

async function checkSwitchDuringRefresh(vm, api, htmlRoute, pr, refresh, id) {
  const list = await vm.json(api);
  const { pull_request_id: second } = await vm.json(api, 201, {
    method: "POST", data: { url: vm.secondPullUrl, catalog_revision: list.catalog_revision },
  });
  await vm.json(api + "/" + second + "/refresh", 200, refresh);
  const started = vm.requests.length;
  const gate = Promise.withResolvers();
  vm.control.pausePatch = gate.promise;
  const pending = vm.request(pr + "/refresh", refresh);
  pending.catch(() => {});
  try {
    const deadline = Date.now() + 2500;
    while (!vm.requests.slice(started).some(item => item.route === pull && item.diff)) {
      assert(Date.now() < deadline, "The first refresh never reached the provider");
      await delay(20);
    }
    const fragment = htmlRoute.replace("pr=" + id, "pr=" + second);
    const response = await Promise.race([
      vm.request(fragment),
      delay(2500).then(() => { throw Error("The second PR could not load during the first refresh"); }),
    ]);
    assert.equal(response.status, 200);
    const html = await response.text();
    assert.match(html, /data-pr="[^"]+"[^>]*data-file="second\.js"/s);
    assert.match(html, /Second review fixture/);
    assert.match(html, /const fixture = 1;/);
    assert.doesNotMatch(html, /fixture_two/);
  } finally {
    vm.control.pausePatch = null;
    gate.resolve();
    assert.equal((await pending).status, 200);
  }
  const current = await vm.json(api);
  await vm.json(api + "/" + second, 200, { method: "DELETE", data: { catalog_revision: current.catalog_revision } });
}

(async () => {
  const [target = "--ruby", product = "app/server.rb"] = process.argv.slice(2);
  const original = target === "--reference";
  const vm = await fixture(target, path.resolve(product));
  try {
    await vm.start();
    const source = (await vm.json("/setup/summary")).setup.github;
    assert.equal(source.enabled, true);
    assert.equal(source.source, "gh");
    const key = await vm.create("Review HTTP fixture"), outsider = await vm.create("Other review agent");
    const api = "/agents/" + key + "/pull-requests";
    await vm.json(api, 401, { authenticated: false });
    const list = await vm.json(api);
    assert.equal(list.pull_requests.length, 0);
    const add = (url, catalog_revision) => ({ method: "POST", data: { url, catalog_revision } });
    await vm.json(api, 400, add("https://example.invalid/example/fixture/pull/12", list.catalog_revision));
    await vm.json(api, 409, add(vm.pullUrl));
    const { catalog_revision, pull_request_id: id } = await vm.json(api, 201, add(vm.pullUrl + "/files", list.catalog_revision));
    const refresh = { method: "POST", data: {} };
    await vm.json("/agents/" + outsider + "/pull-requests/" + id + "/refresh", 404, refresh);
    assert.equal(vm.requests.length, 0);
    await vm.json(api, 409, add(vm.pullUrl, list.catalog_revision));
    const pr = api + "/" + id;
    const htmlRoute = "/ui/fragments/agents/" + key + "/review?pr=" + id;
    if (!original) {
      const denied = await vm.request(htmlRoute, { authenticated: false });
      assert.equal(denied.status, 401);
      assert((await (await vm.request(htmlRoute)).text()).includes("Diff not fetched"));
    }
    vm.control.fail = "metadata";
    assert.equal((await vm.json(api + "/metadata/refresh", 200, refresh)).failed.length, 1);
    vm.control.fail = "";
    assert.equal((await vm.json(api + "/metadata/refresh", 200, refresh)).pull_requests[0].title, "Review fixture");
    await vm.json(pr + "/diff", 404);
    vm.control.fail = "patch";
    await vm.json(pr + "/refresh", 502, refresh);
    vm.control.fail = "";
    const { diff } = await vm.json(pr + "/refresh", 200, refresh);
    assert.equal(diff.base_sha, vm.baseCommit);
    assert.equal(diff.head_sha, vm.headOne);
    assert(vm.requests.some(item => item.route === pull && item.diff));
    if (!original && diff.patch) assert.equal(diff.patch, vm.patch(vm.headOne));
    if (!original && diff.files) {
      const full = await vm.request(htmlRoute + "&file=large.txt&snapshot=" + diff.snapshot_id);
      assert.equal(full.status, 200);
      const html = await full.text();
      assert.match(html, /data-full="true"/);
      assert.match(html, /fixture line 420/);
      assert.equal(html.split("data-review-row").length - 1, 421);
      const unavailable = await vm.request(htmlRoute + "&file=large.txt&snapshot=000000000000000000000000");
      assert.match(await unavailable.text(), /Diff snapshot unavailable/);
      const first = diff.files.find(file => file.path === "first.rb");
      const edit = first.hunks[0].lines.findIndex(line => line.kind === "added");
      const selection = { snapshot_id: diff.snapshot_id, path: "first.rb", hunk_index: 0, line_index: edit };
      const line = first.hunks[0].lines[edit];
      assert.equal(vm.git("show", vm.headOne + ":first.rb").split("\n")[line.new_number - 1], line.content);
      const before = vm.requests.length;
      const context = await vm.json(pr + "/draft-context", 200, {
        method: "POST", data: { kind: "code", ...selection }
      });
      assert(context.context.text.includes(diff.snapshot_id));
      assert(context.context.text.includes(line.content));
      assert.equal(vm.requests.length, before);
      vm.inline.push({ id: 91, path: "first.rb", line: 2, side: "RIGHT",
        body: "Fixture thread", user: { login: "fixture-author" } });
      await vm.json(pr + "/comments");
      const prior = vm.requests.length;
      await vm.json(pr + "/draft-context", 200, { method: "POST", data: { kind: "inline", comment_id: 91 } });
      assert.equal(vm.requests.length, prior);
      await vm.json(pr + "/comments", 409, { method: "POST", data: { kind: "reply", reply_to: 90, body: "Unknown thread" } });
      const requested = { method: "POST", data: { kind: "inline", ...selection, client_request_id: randomUUID(), body: "HTTP inline" } };
      const replies = await Promise.all([vm.json(pr + "/comments", 201, requested), vm.json(pr + "/comments", 201, requested)]);
      assert.equal(replies[0].comment.id, replies[1].comment.id);
      assert.deepEqual(vm.posts[0], { route: pull + "/comments", payload: {
        body: "HTTP inline", path: "first.rb", side: "RIGHT", line: 2, commit_id: vm.headOne
      } });
      vm.control.lost = true;
      const discussion = { method: "POST", data: { kind: "discussion", body: "HTTP discussion", client_request_id: randomUUID() } };
      const reconciled = await vm.json(pr + "/comments", 201, discussion);
      assert.deepEqual(vm.posts[1], { route: issue, payload: { body: "HTTP discussion" } });
      await vm.stop();
      await vm.start();
      assert.equal((await vm.json(pr + "/comments", 201, discussion)).comment.id, reconciled.comment.id);
      const moved = vm.workspace + "-moved";
      fs.renameSync(vm.workspace, moved);
      try {
        const html = await (await vm.request(htmlRoute)).text();
        assert.match(html, /Workspace unavailable/);
        assert(html.includes(vm.workspace));
        assert.match(html, /data-review-queue/);
        const fresh = { method: "POST", data: { ...discussion.data, client_request_id: randomUUID() } };
        const blocked = await vm.json(pr + "/comments", 409, fresh);
        assert(blocked.error.includes(vm.workspace));
        assert.equal((await vm.json(pr + "/comments", 201, discussion)).comment.id, reconciled.comment.id);
        assert.equal(vm.posts.length, 2);
      } finally {
        fs.renameSync(moved, vm.workspace);
      }
      assert.doesNotMatch(await (await vm.request(htmlRoute)).text(), /Workspace unavailable/);
      assert.equal(vm.posts.length, 2);
      const mode = fs.statSync(vm.workspace).mode;
      const retry = { method: "POST", data: { ...discussion.data, client_request_id: randomUUID() } };
      try {
        fs.chmodSync(vm.workspace, 0);
        assert.match(await (await vm.request(htmlRoute)).text(), /Workspace unavailable/);
        await vm.json(pr + "/comments", 409, retry);
        assert.equal((await vm.json(pr + "/comments-restore", 200, discussion)).comment.id, reconciled.comment.id);
        assert.equal(vm.posts.length, 2);
      } finally {
        fs.chmodSync(vm.workspace, mode);
      }
      assert.doesNotMatch(await (await vm.request(htmlRoute)).text(), /Workspace unavailable/);
      await vm.json(pr + "/comments", 201, retry);
      assert.equal(vm.posts.length, 3);
    }
    vm.control.head = vm.headTwo;
    const stale = (await vm.json(api + "/metadata/refresh", 200, refresh)).pull_requests[0].snapshot;
    assert.equal(stale.fresh, false);
    assert.equal(stale.snapshot_id, diff.snapshot_id);
    assert.equal((await vm.json(pr + "/diff")).diff.head_sha, vm.headOne);
    const newDiff = (await vm.json(pr + "/refresh", 200, refresh)).diff;
    assert.equal(newDiff.head_sha, vm.headTwo);
    assert.notEqual(newDiff.snapshot_id, diff.snapshot_id);
    await vm.stop();
    await vm.start();
    assert.equal((await vm.json(pr + "/diff")).diff.snapshot_id, newDiff.snapshot_id);
    if (!original) {
      const historical = (await vm.json(pr + "/diff?snapshot=" + diff.snapshot_id)).diff;
      assert.equal(historical.head_sha, vm.headOne);
      assert(documentKeys(vm.state, "review").some(key => key.endsWith(diff.snapshot_id)));
      await checkSwitchDuringRefresh(vm, api, htmlRoute, pr, refresh, id);
    }
    const current = await vm.json(api);
    assert.notEqual(current.catalog_revision, catalog_revision);
    await vm.json(pr, 200, { method: "DELETE", data: { catalog_revision: current.catalog_revision } });
    assert.equal((await vm.json(api)).pull_requests.length, 0);
    await vm.json(pr + "/diff", 404);
    const attached = await vm.create("Attached PR fixture", true);
    await vm.completed(attached);
    const attachedPath = "/agents/" + attached + "/pull-requests";
    const detected = await vm.json(attachedPath);
    assert.equal(detected.pull_requests[0].id, id);
    assert.equal(detected.pull_requests[0].url, vm.pullUrl);
    await vm.json(attachedPath + "/" + id, 200, { method: "DELETE", data: { catalog_revision: detected.catalog_revision } });
    assert.deepEqual((await vm.json(attachedPath)).pull_requests, []);
    await vm.stop();
    vm.auth(false);
    await vm.start();
    assert.equal((await vm.json("/setup/summary")).setup.github.enabled, false);
    const finalReads = vm.requests.length;
    await vm.json(api, 424);
    if (!original) assert.match(await (await vm.request(htmlRoute)).text(), /GitHub review unavailable/);
    assert.equal(vm.requests.length, finalReads);
    assert.equal(vm.posts.length, original || !diff.files ? 0 : 3);
    assert.deepEqual(vm.bad, []);
    console.log(JSON.stringify({ target, baseCommit: vm.baseCommit, firstHead: vm.headOne, secondHead: vm.headTwo,
      metadataFailure: true, diffFailure: true, stale: true, durableRevision: true, privateResolution: true,
      absentHostAuth: true, removed: true, linkedAttachmentDetected: true, providerRequests: vm.requests.length, providerWrites: vm.posts.length }));
  } catch (error) {
    console.error(vm.diagnostics());
    throw error;
  } finally {
    await vm.dispose();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
