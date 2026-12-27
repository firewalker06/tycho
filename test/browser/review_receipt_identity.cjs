"use strict";

const assert = require("node:assert/strict");
const { createHash, randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { deleteDocument, readDocument, writeDocument } = require("../support/local_state.cjs");
const { fixture, pull, issue } = require("../support/review_fixture.cjs");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby APP or --binary HOST");

(async () => {
  const vm = await fixture(target, path.resolve(product));
  const results = [];
  const providerPosts = () => vm.requests.filter(item => item.method === "POST").length;
  try {
    await vm.start();
    fs.writeFileSync(path.join(vm.workspace, "first.rb"), "class Example\n  inserted_one\n  inserted_two\n  fixture_one\nend\n");
    vm.git("add", "first.rb");
    vm.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Move the original line");
    const moved = vm.git("rev-parse", "HEAD").trim();
    const agent = await vm.create("Receipt identity fixture");
    const base = "/agents/" + agent + "/pull-requests";
    const listing = await vm.json(base);
    const { pull_request_id: pr } = await vm.json(base, 201, {
      method: "POST", data: { url: vm.pullUrl, catalog_revision: listing.catalog_revision }
    });
    const api = base + "/" + pr;
    const second = await vm.json(base, 201, { method: "POST", data: {
      url: vm.secondPullUrl, catalog_revision: (await vm.json(base)).catalog_revision
    } });
    const write = (route, data) => vm.request(api + route, { method: "POST", data });
    const refresh = async head => {
      vm.control.head = head;
      return (await vm.json(api + "/refresh", 200, { method: "POST", data: {} })).diff;
    };
    const simulateOlderReceipt = request => {
      const key = createHash("sha256").update(agent).digest("hex") + "-" + pr + "-post-" + request.client_request_id;
      const receipt = readDocument(vm.state, "review", key);
      receipt.target.line = 2;
      delete receipt.target.original_line;
      delete receipt.target.original_commit_id;
      writeDocument(vm.state, "review", key, receipt);
    };

    const cases = [
      ["other-revision", changes => [{ ...changes, commit_id: moved, original_commit_id: moved }], 502],
      ["reply", changes => [{ ...changes, in_reply_to_id: 91 }], 502],
      ["other-original-line", changes => [{ ...changes, original_line: 3 }], 502],
      ["missing-original-fields", changes => [{ id: changes.id, user: changes.user, body: changes.body,
        path: changes.path, side: changes.side, line: changes.line, commit_id: changes.commit_id }], 502],
      ["two-matches", changes => [changes, { ...changes, id: changes.id + 1 }], 502],
      ["moved-original-line", changes => [{ ...changes, line: 4, commit_id: moved }], 200],
      ["older-receipt", changes => [{ ...changes, line: 4, commit_id: moved }], 200],
      ["older-wrong-revision", changes => [{ ...changes, commit_id: moved, original_commit_id: moved }], 502],
      ["older-missing-snapshot", changes => [changes], 502]
    ];
    for (const [name, returnedComments, expected] of cases) {
      vm.inline.length = 0;
      const snapshot = await refresh(vm.headOne);
      const file = snapshot.files.find(item => item.path === "first.rb");
      const lineIndex = file.hunks[0].lines.findIndex(line => line.new_number === 2);
      assert(lineIndex >= 0);
      const draft = { kind: "inline", snapshot_id: snapshot.snapshot_id, path: file.path, hunk_index: 0,
        line_index: lineIndex, body: "Synthetic " + name, client_request_id: randomUUID() };
      const before = providerPosts();
      vm.control.lost = true;
      vm.control.hidePostedInline = true;
      assert.equal((await write("/comments", draft)).status, 502);
      assert.equal(providerPosts(), before + 1);
      const delivered = vm.inline[0];
      assert.equal(delivered.line, 2);
      assert.equal(delivered.commit_id, vm.headOne);
      vm.inline.length = 0;
      const observed = returnedComments({ ...delivered, original_commit_id: vm.headOne, original_line: 2 });
      vm.inline.push(...observed);
      vm.control.hidePostedInline = false;
      const changed = await refresh(moved);
      assert.notEqual(changed.snapshot_id, snapshot.snapshot_id);
      assert.equal(vm.git("show", moved + ":first.rb").split("\n")[3].trim(), "fixture_one");
      if (name.startsWith("older-")) {
        simulateOlderReceipt(draft);
        if (name === "older-missing-snapshot") {
          const key = createHash("sha256").update(agent).digest("hex");
          deleteDocument(vm.state, "review", key + "-" + pr + "-" + snapshot.snapshot_id);
        }
      }
      const response = await write("/comments-confirmation", draft);
      const body = await response.json();
      const repeat = await write("/comments-confirmation", draft);
      assert.equal(repeat.status, response.status);
      assert.equal(providerPosts(), before + 1, "Confirmation must not send a provider POST");
      const sameId = response.status !== 200 || body.comment.id === delivered.id && observed.length === 1;
      results.push({ name, expected, status: response.status, originalCommit: vm.headOne, activeCommit: moved,
        originalLine: 2, observed: observed.map(({ id, original_commit_id, original_line, commit_id, line, in_reply_to_id }) =>
          ({ id, original_commit_id, original_line, commit_id, line, in_reply_to_id })),
        confirmed: body.comment?.id, attemptedProviderPosts: providerPosts() - before, passed: response.status === expected && sameId });
    }

    const before = providerPosts();
    vm.control.lost = true;
    vm.control.hidePostedInline = true;
    const snapshot = await refresh(vm.headOne);
    const inline = { kind: "inline", body: "Restored inline", client_request_id: randomUUID(),
      snapshot_id: snapshot.snapshot_id, path: "first.rb", hunk_index: 0, line_index: 1 };
    assert.deepEqual(await (await write("/comments-restore", inline)).json(), { draft: true });
    assert.equal((await write("/comments-restore", { ...inline, ambiguous: true })).status, 409);
    assert.equal(providerPosts(), before);
    assert.equal((await write("/comments", inline)).status, 502);
    await vm.stop();
    await vm.start();
    const movedWorkspace = vm.workspace + "-moved";
    fs.renameSync(vm.workspace, movedWorkspace);
    try {
      const gate = Promise.withResolvers();
      const start = vm.requests.length;
      vm.control.pauseInline = gate.promise;
      const pending = write("/comments-restore", inline);
      pending.catch(() => {});
      try {
        const deadline = Date.now() + 5000;
        while (!vm.requests.slice(start).some(item => item.route === pull + "/comments")) {
          assert(Date.now() < deadline, "Receipt check did not reach GitHub");
          await delay(20);
        }
        const other = await Promise.race([
          vm.json(base + "/" + second.pull_request_id + "/comments"),
          delay(2500).then(() => { throw Error("The receipt check blocked the second PR"); })
        ]);
        assert.equal(other.inline[0].id, 134);
      } finally {
        gate.resolve();
        vm.control.pauseInline = null;
      }
      assert.equal((await pending).status, 502);
      assert.equal((await write("/comments", inline)).status, 502);
      assert.equal(providerPosts(), before + 1);
      vm.control.hidePostedInline = false;
      const confirmed = await (await write("/comments-restore", inline)).json();
      assert.equal(confirmed.comment.id, vm.inline.at(-1).id);
      vm.inline.length = 0;
      const reads = vm.requests.length;
      assert.deepEqual(await (await write("/comments-restore", inline)).json(), confirmed);
      assert.deepEqual(await (await write("/comments", inline)).json(), confirmed);
      assert.equal(vm.requests.length, reads);
      assert.equal((await write("/comments-restore", { ...inline, body: "Changed body" })).status, 409);
      assert.equal((await write("/comments", { ...inline, body: "Changed body" })).status, 409);
      assert.equal(providerPosts(), before + 1);
    } finally {
      fs.renameSync(movedWorkspace, vm.workspace);
    }

    for (const kind of ["inline","reply","discussion"]) {
      vm.inline.length = 0;
      vm.discussion.length = 0;
      const snapshot = await refresh(vm.headOne);
      const lineIndex = snapshot.files.find(item => item.path === "first.rb").hunks[0].lines.findIndex(line => line.new_number === 2);
      const root = { id: 91, path: "first.rb", line: 2, side: "RIGHT", body: "Fixture root", user: { login: "author" } };
      vm.inline.push(root);
      const selection = kind === "inline" ? { snapshot_id: snapshot.snapshot_id, path: "first.rb", hunk_index: 0, line_index: lineIndex } :
        kind === "reply" ? { reply_to: 91 } : {};
      const draft = { kind, body: "Stored " + kind, client_request_id: randomUUID(), ...selection };
      const before = providerPosts();
      const original = await vm.json(api + "/comments", 201, { method: "POST", data: draft });
      vm.inline.length = vm.discussion.length = 0;
      await refresh(moved);
      if (kind === "inline") {
        simulateOlderReceipt(draft);
      }
      const result = await vm.json(api + "/comments-confirmation", 200, { method: "POST", data: draft });
      assert.deepEqual(result.comment, original.comment);
      assert.equal(providerPosts(), before + 1);
      assert.equal(vm.posts.at(-1).route, kind === "inline" ? pull + "/comments" : kind === "reply" ?
        pull + "/comments/91/replies" : issue);
      results.push({ name: "stored-" + kind, status: 200, confirmed: result.comment.id, attemptedProviderPosts: 1, passed: true });
    }
  } finally {
    await vm.dispose();
    for (const row of results) console.log(JSON.stringify({ ...row, fixtureRemoved: !fs.existsSync(path.dirname(vm.state)) }));
  }
  assert(results.every(row => row.passed), "Each confirmation must prove the submitted target");
})().catch(error => { console.error(error); process.exitCode = 1; });
