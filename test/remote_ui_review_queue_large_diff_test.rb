# frozen_string_literal: true

require "open3"

module RemoteUIReviewQueueLargeDiffTest
  module_function

  def run!
    script = <<~'JS'
      const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
      global.window = {};
      require("./lib/hq/remote_ui/assets/app_helpers.js");
      const helpers = window.TychoRemoteHelpers;
      const route = { type: "agentPullRequests", key: "server:agent", pullRequestId: "example/pr",
        diffFile: "lib/a file?#%.ts", diffSnapshot: "immutable-revision" };
      assert.deepEqual(helpers.parseRoute(helpers.routeHash(route)), route);
      assert.notEqual(helpers.routeStateKey(route), helpers.routeStateKey({ ...route, diffFile: undefined }));
      assert.notEqual(helpers.routeStateKey(route), helpers.routeStateKey({ ...route, diffSnapshot: "new-revision" }));
      const pending = [];
      const context = { document: { addEventListener() {} }, queueMicrotask: fn => pending.push(fn),
        arrayValue: value => Array.isArray(value) ? value : [], pullRequestDiffKey: (a, p) => a + ":" + p,
        codeLanguageForAttachment: () => "typescript", codeHighlighterReady: () => false,
        escapeHtml: value => String(value), escapeAttr: value => String(value),
        diffFileMeta: () => "modified", iconSvg: () => "", syntaxCalls: 0,
      };
      vm.createContext(context);
      vm.runInContext(fs.readFileSync("lib/hq/remote_ui/assets/review_queue.js", "utf8"), context);
      vm.runInContext(`
        const originalSyntax = reviewSyntax;
        reviewSyntax = (...args) => { syntaxCalls++; return originalSyntax(...args); };
      `, context);
      function fixture(count) {
        pending.length = 0; context.syntaxCalls = 0;
        const rows = Array.from({ length: count }, (_, i) => ({ kind: ["context", "added", "removed"][i % 3],
          old_number: i + 1, new_number: i + 11, content: "const fixture = true;" }));
        const file = { path: "fixture.ts", hunks: [
          { header: "@@ first @@", lines: rows.slice(0, 150) },
          { header: "@@ second @@", lines: [...rows.slice(150), { kind: "meta", content: "No newline" }] },
        ] };
        context.diff = { snapshot_id: "revision", files: [file] };
        vm.runInContext(`reviewQueues.set("agent:pr", { snapshot: "revision", file: 0, line: null, tab: "code",
          reviewed: new Set(), comments: { inline: [], discussion: [] }, lastCommentRead: Date.now(),
          notices: new Map(), languages: new Set() });`, context);
        return rows;
      }
      const render = full => vm.runInContext(`renderReviewQueue({ key: "agent" }, { id: "pr" }, diff, { fullDiff: ${full} })`, context);
      fixture(300);
      let html = render(false);
      assert.equal((html.match(/class="rq-line /g) || []).length, 301, "300 source rows plus metadata stay inline");
      assert.equal(context.syntaxCalls, 301);
      assert.equal(pending.length, 1, "Small file may load its syntax module");
      assert.ok(!html.includes('data-rq="full-diff"'));
      const rows = fixture(301);
      for (const row of rows) Object.defineProperty(row, "content", { get() { throw new Error("Deferred source was read"); } });
      html = render(false);
      assert.ok(html.includes('data-rq="full-diff"'));
      assert.ok(!html.includes('class="rq-line '));
      assert.ok(!html.includes('class="rq-hunk"'));
      assert.equal(context.syntaxCalls, 0, "Large inline files must not highlight any source");
      assert.equal(pending.length, 0, "Large inline files must not load syntax modules");
      fixture(301);
      html = render(true);
      assert.ok(html.includes("data-rq-full-diff"));
      assert.equal((html.match(/class="rq-line /g) || []).length, 302);
      assert.equal(context.syntaxCalls, 302, "Only the dedicated page renders the complete file");
    JS
    out, err, status = Open3.capture3("node", "-e", script)
    raise "Review large diff checks failed:\n#{out}\n#{err}" unless status.success?

    puts "remote_ui_review_queue_large_diff_test: ok"
  end
end

RemoteUIReviewQueueLargeDiffTest.run! if $PROGRAM_NAME == __FILE__
