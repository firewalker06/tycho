# frozen_string_literal: true

require "open3"

module RemoteUIReviewQueueFocusTest
  module_function

  def run!
    script = <<~'JS'
      const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
      const listeners = {}, hiddenActions = new Set(), disabledActions = new Set(), inertActions = new Set();
      let queue, routePresent = true;
      const document = { body: { tagName: "BODY", dataset: {}, closest: () => null, matches: () => false }, activeElement: null,
        addEventListener: (name, listener) => { listeners[name] = listener; },
        querySelector: selector => selector.startsWith(".rq[") && routePresent ? root : null,
      };
      document.activeElement = document.body;
      function element(action, extra = {}) {
        const node = { tagName: action === "body" ? "TEXTAREA" : "BUTTON", dataset: { ...extra },
          disabled: disabledActions.has(action),
          getClientRects: () => hiddenActions.has(action) ? [] : [{}],
          closest: selector => selector === ".rq" ? root : selector.includes("inert") && inertActions.has(action) ? {} : null,
          matches: selector => selector === "[data-rq-body]" ? action === "body" : selector === ":disabled" ? node.disabled : false,
          focus: () => { document.activeElement = node; },
          scrollIntoView: () => {},
          click: () => click(action, extra),
        };
        if (action !== "body") node.dataset.rq = action;
        return node;
      }
      function controls() {
        const items = [element("code"), element("discussion"), element("open-draft")];
        if (queue.tab === "code") {
          items.push(element("inline"), element("line"), element("review"));
          if (queue.file === 0) items.push(element("reply", { id: "91" }));
        } else items.push(element("new-discussion"));
        if (queue.draft) items.push(element("body"), element("cancel"), element("post"));
        return items;
      }
      function matchesSelector(node, selector) {
        if (selector.includes("[data-rq-body]")) return node.tagName === "TEXTAREA";
        const action = selector.match(/\[data-rq="([^"]+)"\]/)?.[1];
        const id = selector.match(/\[data-id="([^"]+)"\]/)?.[1];
        return action === node.dataset.rq && (!id || id === node.dataset.id) &&
          (!selector.includes(":not(:disabled)") || !node.disabled);
      }
      const root = { dataset: { rqAgent: "agent", rqPr: "pr" },
        querySelectorAll: selector => controls().filter(node => selector.split(",").some(part => matchesSelector(node, part))),
        querySelector: selector => root.querySelectorAll(selector)[0] || null,
      };
      const diff = { snapshot_id: "snapshot", files: ["first.rb", "second.rb"].map(path => ({ path,
        hunks: [{ lines: [{ kind: "added", new_number: 4, content: "fixture" }] }],
      })) };
      const state = { pullRequestDiffs: { "agent:pr": diff }, pullRequests: { agent: { items: [{ id: "pr" }] } },
        pullRequestDiffUserScrollGeneration: 0 };
      const context = { state, document, CSS: { escape: value => value },
        arrayValue: value => Array.isArray(value) ? value : [],
        pullRequestDiffKey: (agent, id) => agent + ":" + id,
        observeReviewQueueChanges: () => {
          if (document.activeElement !== document.body && document.activeElement.closest?.(".rq") === root) {
            document.activeElement = document.body;
          }
        },
        apiPost: async () => ({ comment: { id: 1001, body: "Fixture post" } }),
      };
      vm.createContext(context);
      vm.runInContext(fs.readFileSync("lib/hq/remote_ui/assets/review_queue.js", "utf8"), context);
      function reset() {
        routePresent = true; hiddenActions.clear(); disabledActions.clear(); inertActions.clear();
        document.activeElement = document.body;
        queue = { file: 0, line: "0:0", tab: "code", revision: 0, commentVersion: 0, draft: null,
          comments: { inline: [{ id: 91, path: "first.rb" }], discussion: [] } };
        context.fixture = queue;
        vm.runInContext('reviewQueues.set("agent:pr", fixture)', context);
      }
      async function click(action, extra = {}) {
        const target = element(action, extra);
        document.activeElement = target;
        await listeners.click({ target: { closest: () => target }, detail: 1, preventDefault() {} });
      }
      async function dismiss(method) {
        if (method === "cancel") await click("cancel");
        else {
          const target = element("body"); document.activeElement = target;
          listeners.keydown({ key: "Escape", target, preventDefault() {}, stopImmediatePropagation() {} });
        }
        assert.equal(queue.draft, null, "dismiss must close the draft");
      }
      function expectAction(action, label) {
        assert.equal(document.activeElement.dataset?.rq, action, label);
        assert.notEqual(document.activeElement.tagName, "BODY", label + " must not lose keyboard position");
      }
      (async () => {
        for (const method of ["cancel", "escape"]) {
          reset(); await click("inline"); await click("discussion");
          await dismiss(method);
          expectAction("discussion", "cross-tab inline " + method);

          reset(); await click("reply", { id: "91" }); await click("file", { index: "1" });
          await dismiss(method);
          expectAction("code", "cross-file reply " + method);

          reset(); await click("inline"); await click("file", { index: "1" });
          await dismiss(method);
          expectAction("code", "cross-file inline must not use another file's inline control");

          reset(); await click("inline"); await dismiss(method);
          expectAction("inline", "same-file inline " + method);
          reset(); await click("reply", { id: "91" }); await dismiss(method);
          expectAction("reply", "same-file reply " + method);
          assert.equal(document.activeElement.dataset.id, "91");
          reset(); await click("discussion"); await click("new-discussion"); await dismiss(method);
          expectAction("new-discussion", "visible discussion action " + method);
        }
        for (const unavailable of [hiddenActions, disabledActions, inertActions]) {
          reset(); await click("inline"); unavailable.add("inline"); await dismiss("cancel");
          expectAction("code", "unavailable original action must use the current tab");
        }
        reset(); await click("inline"); await click("discussion");
        hiddenActions.add("inline"); disabledActions.add("discussion");
        await dismiss("cancel");
        expectAction("open-draft", "unavailable tab must use a visible review-area fallback");

        reset(); await click("inline"); await click("discussion"); queue.draft.body = "Fixture post";
        await click("post");
        assert.equal(queue.draft, null);
        expectAction("discussion", "successful cross-tab post");
        reset(); await click("reply", { id: "91" }); await click("file", { index: "1" }); queue.draft.body = "Fixture reply";
        await click("post");
        assert.equal(queue.draft, null);
        expectAction("code", "successful cross-file reply post");

        reset(); await click("inline"); queue.draft.body = "Fixture retry";
        const post = context.apiPost;
        context.apiPost = async () => { throw new Error("Fixture refused post"); };
        await click("post");
        expectAction("post", "failed post must focus Retry");
        assert.equal(queue.draft.body, "Fixture retry");
        assert.equal(queue.postError, "Fixture refused post");
        context.apiPost = post;
        await click("post");
        expectAction("inline", "successful retry must return to the original action");

        reset(); await click("inline"); routePresent = false;
        const external = { tagName: "INPUT", dataset: {}, closest: () => null, matches: () => false }; document.activeElement = external;
        const found = vm.runInContext('rqFocus({ agentKey: "agent", id: "pr" }, \'[data-rq="inline"]\')', context);
        assert.equal(found, false, "missing route root must report no focus target");
        assert.equal(document.activeElement, external, "focus must not move into another route");
        reset(); await click("inline"); queue.draft.body = "Delayed fixture post";
        let finishPost;
        context.apiPost = () => new Promise(resolve => { finishPost = resolve; });
        const posting = click("post");
        routePresent = false; document.activeElement = external;
        finishPost({ comment: { id: 1002, body: "Delayed fixture post" } });
        await posting;
        assert.equal(document.activeElement, external, "a delayed post must not take focus after route navigation");
        console.log("review draft focus restoration: ok");
      })().catch(error => { console.error(error); process.exitCode = 1; });
    JS
    out, err, status = Open3.capture3("node", "-e", script, chdir: File.expand_path("..", __dir__))
    raise "#{out}\n#{err}" unless status.success?

    puts "remote_ui_review_queue_focus_test: ok"
  end
end

RemoteUIReviewQueueFocusTest.run! if $PROGRAM_NAME == __FILE__
