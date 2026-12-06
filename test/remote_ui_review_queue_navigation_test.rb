# frozen_string_literal: true

require "open3"

module RemoteUIReviewQueueNavigationTest
  module_function

  def run!
    script = <<~'JS'
      const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
      const listeners = {};
      let focused = null, scrolled = null;
      const root = {
        dataset: { rqAgent: "agent", rqPr: "pr" },
        querySelector: selector => {
          const node = {
            dataset: {},
            focus: () => { focused = selector; context.document.activeElement = node; },
            scrollIntoView: () => { scrolled = selector; },
            getClientRects: () => [{}], closest: () => null,
          };
          return node;
        },
        querySelectorAll: selector => [root.querySelector(selector)],
      };
      const state = {
        pullRequestDiffs: { "agent:pr": { files: [{ path: "first.rb" }, { path: "second.rb" }] } },
        pullRequests: { agent: { items: [{ id: "pr" }] } },
        pullRequestDiffUserScrollGeneration: 0,
      };
      const context = { state, CSS: { escape: value => value }, document: {
        addEventListener: (name, listener) => { listeners[name] = listener; },
        querySelector: () => root,
      }, pullRequestDiffKey: (agent, id) => agent + ":" + id,
        arrayValue: value => Array.isArray(value) ? value : [], observeReviewQueueChanges: () => {} };
      vm.createContext(context);
      vm.runInContext(fs.readFileSync("lib/hq/remote_ui/assets/review_queue.js", "utf8"), context);
      async function click(action, extra = {}, detail = 1) {
        const control = { dataset: { rq: action, ...extra }, closest: () => root };
        await listeners.click({ target: { closest: () => control }, detail, preventDefault() {} });
      }
      function reset(count, initial) {
        focused = scrolled = null;
        context.fixture = { file: 0, thread: initial, revision: 0,
          comments: { inline: Array.from({ length: count }, (_, i) => ({ id: 91 + i, path: "first.rb" })).concat([
            { id: 200, path: "first.rb", in_reply_to_id: 91 }, { id: 300, path: "second.rb" },
          ]) } };
        vm.runInContext('reviewQueues.set("agent:pr", fixture)', context);
      }
      async function expect(action, id) {
        await click(action);
        assert.equal(focused, "#rq-thread-" + id, action + " must focus the expected root");
        assert.equal(scrolled, focused, "scroll and focus must use the same thread");
      }
      (async () => {
        for (const initial of [undefined, -1]) {
          reset(2, initial);
          await expect("thread-prev", 92);
          await expect("thread-prev", 91);
          await expect("thread-prev", 92);
          await expect("thread-next", 91);
          reset(3, initial);
          await expect("thread-next", 91);
          await expect("thread-next", 92);
          await expect("thread-prev", 91);
          await expect("thread-prev", 93);
          await expect("thread-next", 91);
          await click("thread", { id: "92" }, 2);
          assert.equal(focused, "#rq-thread-92", "a second tap on the adjacent marker must select its own thread");
          await expect("thread-next", 93);
          await expect("thread-prev", 92);
        }
        reset(1);
        await expect("thread-prev", 91);
        await expect("thread-next", 91);
        reset(0);
        await click("thread-prev"); await click("thread-next");
        assert.equal(focused, null, "empty files must not focus a reply or another file's root");
        reset(3);
        await expect("thread-next", 91);
        await click("file", { index: "1" }); await click("file", { index: "0" });
        await expect("thread-prev", 93);
        console.log("review initial and subsequent thread navigation: ok");
      })().catch(error => { console.error(error); process.exitCode = 1; });
    JS
    out, err, status = Open3.capture3("node", "-e", script, chdir: File.expand_path("..", __dir__))
    raise "#{out}\n#{err}" unless status.success?

    puts "remote_ui_review_queue_navigation_test: ok"
  end
end

RemoteUIReviewQueueNavigationTest.run! if $PROGRAM_NAME == __FILE__
