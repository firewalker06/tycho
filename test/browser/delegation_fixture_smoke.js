const assert = require("node:assert/strict");
const path = require("node:path");
const fs = require("node:fs");

// Two agent pairs exercise the real API/native-start path. No saved agent
// archive, live harness, or injected STARTED event is used.
module.exports = async function ({ browser, baseUrl, agentKey, metadataFixture, captureDir }) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  const frames = [];
  page.on("websocket", socket => socket.on("framereceived", frame => frames.push(String(frame.payload))));
  try {
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}`, { waitUntil: "networkidle" });
    await page.locator(".delegation-callback-result .markdown-viewer").waitFor();
    const evidence = await page.evaluate(async ({ idleParentKey, childKey, parentKey }) => {
      const conversation = async key => (await (await fetch(`/agents/${encodeURIComponent(key)}/conversation`)).json()).conversation;
      const idle = await conversation(idleParentKey);
      const active = await conversation(parentKey);
      const callback = document.querySelector(".message-list > .delegation-callback-event");
      const started = [...document.querySelectorAll(".delegation-started-event .delegation-event-header")]
        .find(header => header.querySelector(".delegation-event-brand")?.textContent === "STARTED");
      const list = document.querySelector(".message-list");
      const children = [...list.children];
      return {
        idleEvents: idle.map(block => block.metadata?.event).filter(Boolean),
        activeEvents: active.map(block => block.metadata?.event).filter(Boolean),
        startedChild: active.find(block => block.metadata?.event === "agent_started")?.metadata.agent_reference.agent_key,
        expectedChild: childKey,
        startedHeader: started?.innerText || "",
        firstHeader: document.querySelector(".delegation-event-header")?.innerText || "",
        startedIndex: children.indexOf(started?.closest(".delegation-started-event")),
        callbackIndex: children.indexOf(callback),
        callbackLabel: callback?.querySelector(".delegation-event-brand")?.textContent,
        result: callback?.querySelector(".delegation-callback-result")?.innerText || "",
        rightDelta: Math.abs(callback.getBoundingClientRect().right - list.getBoundingClientRect().right),
      };
    }, { idleParentKey: metadataFixture.idle_parent_key, childKey: metadataFixture.child_key, parentKey: agentKey });
    assert(evidence.idleEvents.includes("agent_message_sent"), "idle parent must retain its accepted send");
    assert(!evidence.idleEvents.includes("agent_started"), "idle parent must not claim an active-run start");
    assert(evidence.activeEvents.includes("agent_started"), "running parent must retain its child's native start");
    assert.equal(evidence.startedChild, evidence.expectedChild);
    assert(evidence.firstHeader.startsWith("SENT"), "fixture must retain the send before STARTED");
    assert(evidence.startedHeader.includes("STARTED"));
    assert(!evidence.startedHeader.includes("Started agent") && !evidence.startedHeader.includes("TYCHO"));
    assert(evidence.startedIndex >= 0 && evidence.callbackIndex > evidence.startedIndex);
    assert.equal(evidence.callbackLabel, "DELEGATED AGENT");
    assert(evidence.result.includes("Completed the focused review") && evidence.result.includes("Preserved safe Markdown rendering."));
    assert(evidence.rightDelta <= 1, "callback must keep user-message alignment");
    console.log("delegation start evidence: " + JSON.stringify(evidence));

    // A real store update must refresh the selected agent without replacing its draft.
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(metadataFixture.idle_parent_key)}`, { waitUntil: "networkidle" });
    await page.waitForFunction(() => liveReady === true);
    const composer = page.locator("#composer textarea");
    await composer.fill("Unsent fixture draft");
    await composer.focus();
    const response = await page.evaluate(async key => {
      const result = await fetch(`/agents/${encodeURIComponent(key)}`, {
        method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name: "Renamed fixture parent" }),
      });
      return { status: result.status, agent: (await result.json()).agent };
    }, metadataFixture.idle_parent_key);
    assert.equal(response.status, 200);
    assert.equal(response.agent.name, "Renamed fixture parent");
    await page.locator("#screen-title").getByText("Renamed fixture parent", { exact: true }).waitFor({ timeout: 15000 });
    assert(frames.some(frame => frame.includes("Renamed fixture parent")), "the rename must arrive in a WebSocket frame");
    const scheduleOnly = await page.evaluate(() => {
      const originalFlyout = renderLinkedAgentsFlyout, originalToggle = renderLinkedAgentsToggle;
      let renders = 0;
      try {
        renderLinkedAgentsFlyout = (...args) => { renders++; return originalFlyout(...args); };
        renderLinkedAgentsToggle = (...args) => { renders++; return originalToggle(...args); };
        applyLiveState({ daemon: state.scheduleDaemon });
        return renders;
      } finally {
        renderLinkedAgentsFlyout = originalFlyout;
        renderLinkedAgentsToggle = originalToggle;
      }
    });
    assert.equal(scheduleOnly, 0, "schedule-only snapshots must not render linked controls");
    assert.equal(await composer.inputValue(), "Unsent fixture draft");
    assert(await composer.evaluate(element => element === document.activeElement), "rename must keep composer focus");
    await page.locator("[data-toggle-linked-agents]").click();
    const childResponse = await page.evaluate(async key => {
      const result = await fetch(`/agents/${encodeURIComponent(key)}`, {
        method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name: "Renamed fixture child" }),
      });
      return { status: result.status, agent: (await result.json()).agent };
    }, metadataFixture.idle_child_key);
    assert.equal(childResponse.status, 200);
    await page.locator("[data-linked-agents-flyout]").getByText("Renamed fixture child", { exact: true }).waitFor({ timeout: 15000 });
    assert.equal(await page.locator("[data-toggle-linked-agents]").getAttribute("aria-expanded"), "true");
    assert.equal(await composer.inputValue(), "Unsent fixture draft");
    await page.locator("[data-linked-agents-flyout] [data-open-agent]").first().focus();
    // Targeted A, a regular preserved-editor render to B, then targeted A.
    const sequence = await page.evaluate(({ ownerKey, childKey }) => {
      const child = findAgent(childKey);
      const editor = document.querySelector("#composer");
      child.name = "Regular render child";
      render({ preserveLiveEditor: true, preservePollContent: true });
      const sameEditor = editor === document.querySelector("#composer");
      const regular = document.querySelector("[data-linked-agents-flyout]").innerText;
      child.name = "Renamed fixture child";
      syncFocusedLinkedAgents(findAgent(ownerKey));
      return { sameEditor, regular, targeted: document.querySelector("[data-linked-agents-flyout]").innerText };
    }, { ownerKey: metadataFixture.idle_parent_key, childKey: metadataFixture.idle_child_key });
    assert(sequence.sameEditor && sequence.regular.includes("Regular render child"), "regular render must preserve the editor and show B");
    assert(sequence.targeted.includes("Renamed fixture child"), "targeted sync must restore A after regular render");
    assert(await page.locator("[data-linked-agents-flyout] [data-open-agent]").first().evaluate(element => element === document.activeElement), "linked row focus must survive both sync paths");
    assert.equal(await page.locator("[data-toggle-linked-agents]").getAttribute("aria-expanded"), "true");
    assert.equal(await composer.inputValue(), "Unsent fixture draft");
    await page.evaluate(() => { window.linkedFixtureNode = document.querySelector("[data-linked-agents-flyout]"); });
    const unrelated = await page.evaluate(async key => {
      const response = await fetch(`/agents/${encodeURIComponent(key)}`, {
        method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name: "Unrelated fixture change" }),
      });
      return response.status;
    }, metadataFixture.idle_grandchild_key);
    assert.equal(unrelated, 200);
    await page.waitForFunction(key => findAgent(key)?.name === "Unrelated fixture change", metadataFixture.idle_grandchild_key, { timeout: 15000 });
    assert(await page.evaluate(() => window.linkedFixtureNode === document.querySelector("[data-linked-agents-flyout]")), "unrelated catalog updates must retain the linked controls");
    if (captureDir) {
      fs.mkdirSync(captureDir, { recursive: true });
      await page.screenshot({ path: path.join(captureDir, "delegation-live-desktop.png") });
    }

    await page.setViewportSize({ width: 390, height: 844 });
    for (const align of ["start", "center"]) {
      const box = await page.evaluate(align => {
        const callback = document.querySelector(".message-list > .delegation-callback-event");
        const pane = document.querySelector("[data-agent-conversation-scroll]");
        callback.scrollIntoView({ block: align });
        if (align === "start") pane.scrollTop = Math.max(0, pane.scrollTop - 12);
        const rect = callback.getBoundingClientRect();
        const header = document.querySelector(".app-header").getBoundingClientRect();
        const dock = document.querySelector("[data-agent-dock]").getBoundingClientRect();
        return { align, left: rect.left, right: rect.right, top: rect.top, bottom: rect.bottom,
          viewportWidth: innerWidth, headerBottom: header.bottom, dockTop: dock.top,
          documentScroll: document.scrollingElement.scrollTop, paneScroll: pane.scrollTop,
          paneOverflow: getComputedStyle(pane).overflowY };
      }, align);
      console.log("delegation mobile evidence: " + JSON.stringify(box));
      // Start alignment reproduces the old setup error. The real clearance
      // contract is unchanged after placing the card in the visible viewport.
      if (align === "center") {
        assert(box.left > 0 && box.right <= box.viewportWidth, "callback must fit mobile width");
        assert(box.top >= box.headerBottom && box.bottom <= box.dockTop, "callback must clear header and composer");
      }
    }
    // The middle agent has both a parent and a child. Its header must update
    // over the HTTP fallback as well, without discarding a mobile draft.
    const fallback = await browser.newPage({ viewport: { width: 390, height: 844 } });
    try {
      await fallback.addInitScript(() => { window.WebSocket = undefined; });
      await fallback.goto(`${baseUrl}/ui#agent/${encodeURIComponent(metadataFixture.idle_child_key)}`, { waitUntil: "networkidle" });
      const draft = fallback.locator("#composer textarea");
      await draft.fill("Mobile fixture draft");
      await draft.focus();
      const result = await fallback.evaluate(async key => {
        const response = await fetch(`/agents/${encodeURIComponent(key)}`, {
          method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name: "Fallback fixture child" }),
        });
        return { status: response.status, agent: (await response.json()).agent };
      }, metadataFixture.idle_child_key);
      assert.equal(result.status, 200);
      assert.equal(result.agent.name, "Fallback fixture child");
      await fallback.locator("#screen-title").getByText("Fallback fixture child", { exact: true }).waitFor({ timeout: 35000 });
      assert.equal(await draft.inputValue(), "Mobile fixture draft");
      assert(await draft.evaluate(element => element === document.activeElement), "fallback must retain focus");
      await fallback.locator("[data-toggle-linked-agents]").click();
      const grandchildUpdate = await fallback.evaluate(async key => {
        const response = await fetch(`/agents/${encodeURIComponent(key)}`, {
          method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ name: "Polling fixture grandchild" }),
        });
        return response.status;
      }, metadataFixture.idle_grandchild_key);
      assert.equal(grandchildUpdate, 200);
      await fallback.locator("[data-linked-agents-flyout]").getByText("Polling fixture grandchild", { exact: true }).waitFor({ timeout: 35000 });
      assert.equal(await fallback.locator("[data-toggle-linked-agents]").getAttribute("aria-expanded"), "true");
      assert.equal(await draft.inputValue(), "Mobile fixture draft");
      if (captureDir) await fallback.screenshot({ path: path.join(captureDir, "delegation-live-mobile.png") });
      const before = await fallback.evaluate(async key => (await (await fetch(`/agents/${encodeURIComponent(key)}`)).json()).agent, metadataFixture.idle_child_key);
      assert.equal(before.delegation.parent.agent_key, metadataFixture.idle_parent_key);
      assert(before.delegation.children.some(child => child.agent_key === metadataFixture.idle_grandchild_key));
      await fallback.getByText("More actions", { exact: true }).click();
      await fallback.locator("[data-edit-agent]").first().click();
      await fallback.locator("#agent-name").fill("Edited middle fixture");
      await fallback.locator("#agent-form button[type=submit]").click();
      await fallback.getByText("Edited middle fixture", { exact: true }).first().waitFor();
      const saved = await fallback.evaluate(async key => (await (await fetch(`/agents/${encodeURIComponent(key)}`)).json()).agent, metadataFixture.idle_child_key);
      assert.equal(saved.name, "Edited middle fixture");
      assert.equal(saved.delegation.parent.agent_key, metadataFixture.idle_parent_key);
      assert(saved.delegation.children.some(child => child.agent_key === metadataFixture.idle_grandchild_key));
      await fallback.getByText("More actions", { exact: true }).click();
      await fallback.locator("[data-archive-agent]").first().click();
      await fallback.locator("[data-clone-agent]").click();
      await fallback.locator("#agent-name").fill("Cloned middle fixture");
      const cloneResult = fallback.waitForResponse(response => response.url().includes(`/agents/${metadataFixture.idle_child_key}/clone`) && response.request().method() === "POST");
      await fallback.locator("#agent-form button[type=submit]").click();
      const clone = await cloneResult;
      assert.equal(clone.status(), 201);
      const cloned = await clone.json();
      assert.equal(cloned.agent.name, "Cloned middle fixture");
      const cloneDetail = await fallback.evaluate(async key => (await (await fetch(`/agents/${encodeURIComponent(key)}`)).json()).agent, cloned.agent.key);
      assert.equal(cloneDetail.delegation.parent, null);
      assert.deepEqual(cloneDetail.delegation.children, []);
      console.log("nested fixture edit and clone: passed");
    } finally {
      await fallback.close();
    }
    console.log("delegation_fixture_smoke: ok");
    if (process.env.TYCHO_REMOTE_UI_GROUP_GEOMETRY_PROBE === "1") {
      await page.goto(`${baseUrl}/ui#agents`, { waitUntil: "networkidle" });
      const geometry = await page.evaluate(() => {
        state.agentSort = "project_asc";
        state.filters.agents = "";
        render();
        return [...document.querySelectorAll(".agent-ledger .agent-row")].map(row => ({
          height: row.getBoundingClientRect().height,
          borderBottom: getComputedStyle(row).borderBottomWidth,
        }));
      });
      console.log("grouped row geometry evidence: " + JSON.stringify(geometry));
      assert(geometry.length > 1, "geometry probe needs at least two synthetic rows");
      assert(geometry.every(row => row.height <= 58.5), "Grouped Agents rows exceed the existing 58.5 px contract");
    }
  } finally {
    await page.close();
  }
};
