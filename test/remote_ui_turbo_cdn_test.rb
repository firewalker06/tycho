# frozen_string_literal: true

require "open3"

script = <<~'JS'
  const assert = require("node:assert/strict");
  const fs = require("node:fs");
  const vm = require("node:vm");
  const app = fs.readFileSync("lib/hq/remote_ui/assets/app.js", "utf8");
  const fn = name => app.match(new RegExp(`^(?:async )?function ${name}\\([^]*?^}`, "m"))[0];
  const scripts = [];
  const history = {
    state: { fixture: 1 },
    scrollRestoration: "auto",
    replaceState(value) { this.state = value; },
  };
  const window = {};
  let block = true;
  let tickets = 0;
  let retries = 0;
  class Script extends EventTarget {
    dataset = {};
    remove() { scripts.splice(scripts.indexOf(this), 1); }
  }
  const document = {
    scripts,
    createElement: () => new Script(),
    head: { appendChild: script => {
      scripts.push(script);
      assert.equal(script.src, "https://cdn.jsdelivr.net/npm/@hotwired/turbo@8.0.23/dist/turbo.es2017-umd.js");
      assert.equal(script.crossOrigin, "anonymous");
      assert.match(script.integrity, /^sha384-/);
      if (block) {
        script.dispatchEvent(new Event("error"));
        return;
      }
      history.state = { turbo: { restorationIndex: 0 } };
      history.scrollRestoration = "manual";
      window.Turbo = {
        session: { started: true, stop() { this.started = false; } },
        config: { drive: { enabled: true } },
        setFormMode(mode) { this.formMode = mode; },
        StreamActions: {},
      };
      script.dispatchEvent(new Event("load"));
    } },
  };
  const context = {
    URL, window, history, document, location: { href: "http://localhost/#agents" },
    WebSocket: class { addEventListener() {} },
    setTimeout() {},
    retryLiveStream() { retries++; },
    brokerPost: async () => {
      tickets++;
      assert.equal(window.Turbo.session.started, false);
      assert.equal(window.Turbo.config.drive.enabled, false);
      assert.equal(window.Turbo.formMode, "off");
      assert.equal(history.state.fixture, 1);
      assert.equal(history.scrollRestoration, "auto");
      return { ticket: "fixture" };
    },
  };
  vm.createContext(context);
  vm.runInContext([
    app.match(/^const TURBO_SCRIPT_URL = .*;$/m)[0],
    app.match(/^const TURBO_SCRIPT_INTEGRITY = .*;$/m)[0],
    "let liveSocket = null, liveConnecting = false, livePageActive = true, liveTurbo = null, liveHandshakeTimer, liveReady = false;",
    fn("loadExternalScript"), fn("loadLiveTurbo"), fn("connectLiveStream"),
  ].join("\n"), context);
  (async () => {
    await context.connectLiveStream();
    assert.equal(scripts.length, 0, "a failed script must be removable so the next attempt can load it");
    assert.equal(tickets, 0);
    assert.equal(retries, 1);
    assert.equal(vm.runInContext("liveReady", context), false, "HTTP fallback remains eligible");

    block = false;
    await context.connectLiveStream();
    assert.equal(tickets, 1);
    assert.equal(typeof window.Turbo.StreamActions.tycho_state, "function");
    vm.runInContext("liveSocket = null", context);
    await context.connectLiveStream();
    assert.equal(tickets, 2);
    assert.equal(scripts.length, 1, "reconnect reuses the initialized renderer");
  })().catch(error => { console.error(error); process.exitCode = 1; });
JS
out, err, status = Open3.capture3("node", "-e", script)
raise "Turbo CDN loading regression failed: #{out}#{err}" unless status.success?

puts "remote_ui_turbo_cdn_test: ok"
