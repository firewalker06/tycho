"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomBytes, randomUUID } = require("node:crypto");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs/promises");
const http = require("node:http");
const net = require("node:net");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { createInterface } = require("node:readline");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const command = process.argv.slice(2);
const original = command[0] === "--original";
const legacyMenu = process.env.LIVE_LEGACY_MENU === "1";
const key = "atlas";
const firstPrompt = ["First turn", ...Array.from({ length: 80 }, (_, i) => "Fixture instruction " + (i + 1) + ".")].join("\n");
const token = randomUUID();
const headers = { Authorization: "Bearer " + token };
const fixtureTokens = [token];
const chrome = process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const referenceScripts = {
  "https://cdn.jsdelivr.net/npm/@hotwired/turbo@8.0.23/dist/turbo.es2017-umd.js": "turbo.es2017-umd.js",
  "https://cdn.jsdelivr.net/npm/dompurify@3.4.17/dist/purify.min.js": "purify.min.js",
  "https://cdn.jsdelivr.net/npm/marked@18.0.3/lib/marked.umd.js": "marked.umd.js",
};
const report = {};
const plan = [];
const observations = {};

function sample(name, result, expect = true, op = "eq") {
  plan.push({ check: name, samples: 1, op, expect });
  observations[name] = [result];
  report[name] = result;
  if (op === "eq") assert.equal(result, expect, name);
  else if (op === "ge") assert(result >= expect, name + " was below " + expect);
  else assert(result <= expect, name + " exceeded " + expect);
}

async function until(description, read, timeout = 14000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    if (await read()) return;
    await delay(30);
  }
  throw Error("Timed out waiting for " + description);
}

function handshake(base, origin, ticket) {
  const protocols = ticket ? "tycho-streams, ticket." + ticket : "tycho-streams";
  return new Promise((resolve, reject) => {
    const request = http.get(base + "/live", { headers: {
      Connection: "Upgrade", Upgrade: "websocket", Origin: origin,
      "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": randomBytes(16).toString("base64"),
      "Sec-WebSocket-Protocol": protocols
    }});
    request.on("response", response => { response.resume(); resolve(response.statusCode); });
    request.on("upgrade", (response, socket) => { socket.destroy(); resolve(response.statusCode); });
    request.on("error", reject);
    request.setTimeout(4000, () => request.destroy(Error("Handshake timed out")));
  });
}

async function unknownPost(base, authorization, sendBody = true) {
  const address = new URL(base);
  const socket = net.connect({ host: address.hostname, port: Number(address.port) });
  try {
    const chunks = [];
    socket.on("data", chunk => chunks.push(chunk));
    const ended = once(socket, "end", { signal: AbortSignal.timeout(4000) });
    const started = Date.now();
    socket.setNoDelay(true);
    socket.write(
      "POST /missing HTTP/1.1\r\nHost: " + address.host + "\r\n" +
      "Content-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n" +
      (authorization ? "Authorization: " + headers.Authorization + "\r\n" : "") + "\r\n"
    );
    if (sendBody) {
      await delay(10);
      socket.write("{}");
    }
    await ended;
    const raw = Buffer.concat(chunks).toString();
    const [head, body] = raw.split("\r\n\r\n");
    assert.equal(Number(head.match(/Content-Length: (\d+)/i)?.[1]), Buffer.byteLength(body));
    assert.match(head, /Content-Type: application\/json/i);
    return { status: Number(head.match(/^HTTP\/1.1 (\d+)/)?.[1]), error: JSON.parse(body).error, elapsed: Date.now() - started };
  } finally { socket.destroy(); }
}

async function context(browser, base, phone, fixtureToken = token) {
  const viewport = phone ? { width: 390, height: 844 } : { width: 1440, height: 900 };
  const context = await browser.newContext({
    viewport, isMobile: phone, hasTouch: phone, deviceScaleFactor: 1, colorScheme: "dark",
    reducedMotion: "reduce", timezoneId: "UTC", serviceWorkers: "block"
  });
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const traffic = { frames: 0, tickets: 0, requests: [], catalogReads: [], errors: [], sockets: [], cut: false };
  await context.route("**/*", route => {
    const url = route.request().url();
    if (url.startsWith(base + "/")) return route.continue();
    if (original && Object.hasOwn(referenceScripts, url)) {
      return route.fulfill({ path: join(process.env.LIVE_REFERENCE_ASSETS, referenceScripts[url]), contentType: "application/javascript",
        headers: { "access-control-allow-origin": "*" } });
    }
    return route.abort();
  });
  const socketUrl = base.replace(/^http/, "ws") + "/live";
  const countFrame = data => {
    traffic.received?.(String(data));
    if (String(data).includes('action="tycho_state"')) traffic.frames++;
  };
  if (phone || original) {
    page.on("websocket", socket => {
      if (socket.url() === socketUrl) socket.on("framereceived", frame => countFrame(frame.payload));
    });
  } else {
    // Only the desktop context needs interception to stop and restore its stream.
    await page.routeWebSocket(socketUrl, client => {
      if (traffic.cut) return client.close();
      traffic.sockets.push(client);
      const server = client.connectToServer();
      server.onMessage(data => {
        countFrame(data);
        client.send(data);
      });
    });
  }
  page.on("request", req => {
    if (req.resourceType() !== "fetch") return;
    const path = new URL(req.url()).pathname;
    traffic.requests.push(path);
    if (path === "/ui/fragments/catalog") traffic.catalogReads.push(performance.now());
  });
  page.on("response", res => { if (res.url() === base + "/live/ticket" && res.ok()) traffic.tickets++; });
  page.on("pageerror", error => traffic.errors.push(error.message));
  const open = async hash => {
    await page.goto(base + "/ui" + hash);
    await page.getByLabel("Remote token", { exact: true }).fill(fixtureToken);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await page.getByLabel("Remote token", { exact: true }).waitFor({ state: "hidden" });
    await until("first protected state message", () => traffic.frames > 0);
  };
  return { page, context, traffic, open };
}

async function readingGeometry(scroll, { position, anchor } = {}) {
  return scroll.evaluate(async (pane, { position, anchor, original }) => {
    const inner = original ? pane : pane.querySelector(".task-conversation-scroll");
    if (position !== undefined) {
      pane.scrollTop = original ? pane.scrollHeight - pane.clientHeight - 240 : position;
      if (!original) inner.scrollTop = inner.scrollHeight - inner.clientHeight - 240;
    }
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    if (!original && position !== undefined) {
      // The recent-messages control changes the height of the inner viewport.
      inner.scrollTop = inner.scrollHeight - inner.clientHeight - 240;
      await new Promise(resolve => requestAnimationFrame(resolve));
    }
    const bounds = pane.getBoundingClientRect();
    const innerBounds = inner.getBoundingClientRect();
    const top = Math.max(bounds.top, innerBounds.top);
    const bottom = Math.min(bounds.bottom, innerBounds.bottom);
    const lines = Array.from(inner.querySelectorAll(".task-message-content p, .message-content p"))
      .filter(line => line.textContent.startsWith("Fixture output line "));
    const message = lines.find(line => {
      if (anchor) return line.textContent === anchor;
      const rect = line.getBoundingClientRect();
      return rect.top >= top && rect.bottom <= bottom;
    });
    const rect = message?.getBoundingClientRect();
    return {
      position: pane.scrollTop,
      max: pane.scrollHeight - pane.clientHeight,
      viewport: pane.clientHeight,
      innerPosition: inner.scrollTop,
      innerMax: inner.scrollHeight - inner.clientHeight,
      runningNoticeHeight: pane.querySelector("[data-conversation-state]")?.getBoundingClientRect().height ?? null,
      anchor: message?.textContent ?? null,
      offset: rect ? rect.top - bounds.top : null,
      visible: !!rect && rect.bottom > top && rect.top < bottom,
    };
  }, { position, anchor, original });
}

async function exercise(base, workspace, browser) {
  const desktop = await context(browser, base, false);
  const phone = await context(browser, base, true);
  const page = desktop.page;
  const api = (path, method = "GET", data) => phone.context.request.fetch(base + path, { method, headers, data });
  const submit = async (path, method, data) => {
    const response = await api(path, method, data);
    assert(response.ok(), path + " " + response.status());
    return response.json();
  };
  const ticket = async (origin, authorization) => {
    const response = await phone.context.request.post(base + "/live/ticket", {
      headers: { Origin: origin, ...(authorization ? headers : {}) }
    });
    return response;
  };
  await Promise.all([desktop.open("#now"), phone.open("#agents")]);
  await page.bringToFront();
  const first = await ticket(base, true);
  const { ticket: expiring } = await first.json();
  sample("auth-ticket-status", first.status(), 200);
  sample("auth-ticket-cache", first.headers()["cache-control"], "no-store");
  sample("without-bearer", (await ticket(base, false)).status(), 401);
  sample("ticket-denied-origin", (await ticket("http://localhost:1", true)).status(), 403);
  sample("stream-denied-origin", await handshake(base, "http://localhost:1", expiring), 403);
  sample("stream-missing-ticket", await handshake(base, base), 401);
  sample("stream-accepted", await handshake(base, base, expiring), 101);
  sample("two-browser-streams", desktop.traffic.tickets > 0 && phone.traffic.tickets > 0);
  const deniedPost = await unknownPost(base, false);
  sample("split-post-unauthorized-status", deniedPost.status, 401);
  sample("split-post-unauthorized-body", deniedPost.error, "Unauthorized");
  const unknown = await unknownPost(base, true);
  sample("split-post-not-found-status", unknown.status, 404);
  sample("split-post-not-found-body", unknown.error, "Not found");
  const stalled = await unknownPost(base, true, false);
  sample("stalled-unknown-post-status", stalled.status, 404);
  sample("stalled-unknown-post-bound-ms", stalled.elapsed, 1500, "le");
  sample("ordinary-protected-read-during-stream", (await api("/setup/summary")).status(), 200);
  sample("ordinary-shell-during-stream", (await phone.context.request.get(base + "/ui/")).status(), 200);

  const { agent } = await submit("/agents", "POST", { project_key: key, name: "Live fixture", prompt: firstPrompt, start: false });
  const endpoint = "/agents/" + agent.key;
  const hash = "#agent/" + agent.key;
  await phone.page.getByRole("link", { name: "Live fixture", exact: true }).waitFor();
  await submit(endpoint + "/start", "POST", { client_request_id: randomUUID() });
  const nowRunning = page.getByRole("region", { name: "Running", exact: true });
  const runningAgent = nowRunning.getByRole("button", { name: "Open Live fixture, Running", exact: true });
  await runningAgent.waitFor();
  sample("worker-running-in-other-context", await nowRunning.isVisible());
  await runningAgent.click();
  await page.getByText(/Worker output for First turn/).waitFor();
  const paneSelector = '[data-agent-pane="conversation"] [data-panel-scroll]';
  const conversationScroll = page.locator(paneSelector);
  const phoneScroll = phone.page.locator(paneSelector);
  await phone.page.getByRole("link", { name: "Live fixture", exact: true }).click();
  await phoneScroll.getByText(/Worker output for First turn/).waitFor();
  await page.bringToFront();
  const conversationRead = request => new URL(request.url()).pathname === "/ui/fragments" + endpoint;
  await page.waitForRequest(conversationRead, { timeout: 7000 });
  const runningReadAt = performance.now();
  await page.waitForRequest(conversationRead, { timeout: 7000 });
  const runningInterval = Math.round(performance.now() - runningReadAt);
  sample("running-conversation-interval-min-ms", runningInterval, 4400, "ge");
  sample("running-conversation-interval-max-ms", runningInterval, 6500, "le");
  // The normal workspace fits the outer pane. Give it a scroll range that
  // clamps on completion so this case also checks the inner compensation.
  const scrollFixture = await Promise.all([page, phone.page].map(view => view.addStyleTag({ content: `
    [data-agent-pane="conversation"] [data-panel-payload] { min-height: calc(100% + 110px); }
    [data-agent-result][data-running="true"] [data-agent-pane="conversation"] [data-panel-payload] {
      min-height: calc(100% + 155px);
    }
  ` })));

  async function openConversationMenu(which, width) {
    const trigger = which.locator('summary[aria-label="Conversation actions"]:visible');
    const opener = legacyMenu ? which.locator("#task-conversation-actions summary:visible") : trigger;
    const menu = which.locator("#task-conversation-actions").getByRole("menu", { name: "Conversation actions" });
    await which.bringToFront();
    await opener.waitFor();
    if (!legacyMenu) sample(width + "-conversation-actions-trigger-count", await trigger.count(), 1);
    await opener.click();
    await menu.waitFor();
    return { opener, menu };
  }

  const phoneActions = await openConversationMenu(phone.page, 390);
  const desktopActions = await openConversationMenu(page, 1440);
  const draft = page.locator("#task-composer textarea");
  await draft.fill("Keep this unsent text during refresh");
  await draft.evaluate(input => input.setSelectionRange(5, 10));
  const readingPosition = 140;
  const [before, phoneBefore] = await Promise.all([
    readingGeometry(conversationScroll, { position: readingPosition }),
    readingGeometry(phoneScroll, { position: readingPosition }),
  ]);
  report["conversation-reading-desktop"] = { before };
  report["conversation-reading-phone"] = { before: phoneBefore };
  const liveFrames = desktop.traffic.frames;
  const phoneLiveFrames = phone.traffic.frames;
  await fs.writeFile(join(workspace, "release-first"), "");
  const summary = conversationScroll.getByRole("link", { name: "Open full summary", exact: true }).filter({ visible: true });
  const resultSelector = '[data-agent-result][data-running="false"]';
  const catchUp = page.locator("[data-catch-up]");
  await Promise.all([page.locator(resultSelector).waitFor(), phone.page.locator(resultSelector).waitFor()]);
  await catchUp.waitFor();
  sample("conversation-worker-update-used-stream", desktop.traffic.frames > liveFrames);
  sample("phone-conversation-worker-update-used-stream", phone.traffic.frames > phoneLiveFrames);
  sample("conversation-route", new URL(page.url()).hash === hash);
  sample("conversation-draft", await draft.inputValue(), "Keep this unsent text during refresh");
  sample("conversation-selection", await draft.evaluate(input => input.selectionStart + ":" + input.selectionEnd), "5:10");
  sample("conversation-focus", await draft.evaluate(input => document.activeElement === input));
  sample("1440-conversation-menu-retained", await desktopActions.menu.isVisible());
  sample("390-conversation-menu-retained", await phoneActions.menu.isVisible());
  const [after, phoneAfter] = await Promise.all([
    readingGeometry(conversationScroll, { anchor: before.anchor }),
    readingGeometry(phoneScroll, { anchor: phoneBefore.anchor }),
  ]);
  report["conversation-reading-desktop"].after = after;
  report["conversation-reading-phone"].after = phoneAfter;
  for (const [width, start, end] of [[1440, before, after], [390, phoneBefore, phoneAfter]]) {
    sample(width + "-outer-start-reachable", start.position, 1, "ge");
    sample(width + "-outer-start-css-px", start.position, Math.min(readingPosition, start.max));
    sample(width + "-inner-distance-from-recent-css-px", start.innerMax - start.innerPosition, 240);
    sample(width + "-same-line-visible", end.anchor === start.anchor && end.visible);
    sample(width + "-outer-scroll-clamp-css-px", end.position, Math.min(start.position, end.max));
    sample(width + "-line-offset-change-css-px", Math.abs(end.offset - start.offset), 1, "le");
  }

  async function manualRefresh(which, width, actions, scroll, prior) {
    await which.bringToFront();
    let refresh = actions.menu.getByRole("menuitem", { name: "Refresh conversation", exact: true });
    if (legacyMenu) {
      const shell = which.locator("#shell-more");
      await shell.locator("summary:visible").click();
      refresh = shell.getByRole("button", { name: "Refresh", exact: true });
    }
    const shellResponse = which.waitForResponse(res => new URL(res.url()).pathname === "/setup/summary" && res.ok());
    const conversationResponse = which.waitForResponse(res =>
      new URL(res.url()).pathname === "/ui/fragments" + endpoint && res.ok());
    await refresh.click();
    const responses = await Promise.all([shellResponse, conversationResponse]);
    await Promise.all(responses.map(response => response.finished()));
    sample(width + "-manual-refresh-status", responses.map(response => response.status()).join("/"), "200/200");
    if (!legacyMenu) sample(width + "-manual-refresh-focus", await actions.opener.evaluate(el => document.activeElement === el));
    const manualPosition = await readingGeometry(scroll, { anchor: prior.anchor });
    sample(width + "-manual-same-line-visible", manualPosition.visible);
    sample(width + "-manual-line-offset-change-css-px", Math.abs(manualPosition.offset - prior.offset), 1, "le");
    return manualPosition;
  }

  report["conversation-reading-phone"].manual = await manualRefresh(phone.page, 390, phoneActions, phoneScroll, phoneAfter);
  report["conversation-reading-desktop"].manual = await manualRefresh(page, 1440, desktopActions, conversationScroll, after);
  sample("manual-draft", await draft.inputValue(), "Keep this unsent text during refresh");
  await Promise.all(scrollFixture.map(style => style.evaluate(element => element.remove())));
  await catchUp.click();
  await summary.waitFor({ state: "visible" });
  await summary.click();
  const firstSummaryHash = new URL(page.url()).hash;
  await page.locator("#task-result").getByText("Saved First turn.", { exact: true }).waitFor();
  await submit(endpoint + "/messages", "POST", { prompt: "Second turn", client_request_id: randomUUID(), start: true });
  await page.getByRole("link", { name: "Next summary" }).waitFor();
  sample("immutable-summary-route", new URL(page.url()).hash === firstSummaryHash);
  sample("immutable-summary-text", (await page.locator("#task-result").innerText()).trim(), "Saved First turn.");
  await page.getByRole("link", { name: "Next summary" }).click();
  await page.locator("#task-result").getByText("Saved Second turn.", { exact: true }).waitFor();
  sample("next-summary", await page.locator("#task-result").getByText("Saved Second turn.", { exact: true }).isVisible());

  async function navigate(which, route) {
    await which.page.evaluate(hash => { location.hash = hash; }, route);
    await which.page.waitForURL(url => url.hash === route);
  }
  await navigate(desktop, "#project/atlas");
  await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
  await submit("/projects/atlas", "PATCH", { name: "Renamed Atlas" });
  await page.getByRole("heading", { name: "Renamed Atlas", exact: true }).waitFor();
  sample("project-live-update", new URL(page.url()).hash === "#project/atlas");

  await navigate(desktop, "#schedules");
  await submit("/schedules", "POST", { key: "check", name: "Fixture schedule", project_key: key,
    cron: "0 9 * * *", timezone: "UTC", message: "Check the fixture." });
  const schedule = page.locator(".schedule-row");
  await schedule.getByText("Fixture schedule", { exact: true }).waitFor();
  const action = schedule.locator("summary");
  await action.focus();
  await action.press("Enter");
  const firstScheduleItem = schedule.getByRole("menuitem").first();
  await until("schedule menu open with its first item focused",
    () => firstScheduleItem.evaluate(el => document.activeElement === el));
  await submit("/schedules/check", "PATCH", { name: "Changed schedule" });
  await schedule.getByText("Changed schedule", { exact: true }).waitFor();
  sample("schedule-menu-stays-open", await action.evaluate(el => el.parentElement.open));
  sample("schedule-focus", await firstScheduleItem.evaluate(el => el === document.activeElement));
  sample("schedule-route", new URL(page.url()).hash, "#schedules");

  const editSchedule = { name: "Edit schedule", exact: true };
  await schedule.getByRole("menuitem", editSchedule).or(schedule.getByRole("link", editSchedule)).click();
  const scheduleDraft = page.locator("#schedule-form input[name=name]");
  await scheduleDraft.fill("Keep the unsent schedule name");
  await scheduleDraft.evaluate(input => input.setSelectionRange(5, 13));
  const beforeFormWrite = desktop.traffic.frames;
  await submit("/schedules/check", "PATCH", { name: "Name saved in the other context" });
  await until("schedule state while editing", () => desktop.traffic.frames > beforeFormWrite);
  sample("schedule-form-draft", await scheduleDraft.inputValue(), "Keep the unsent schedule name");
  sample("schedule-form-focus", await scheduleDraft.evaluate(el => el === document.activeElement));
  sample("schedule-form-selection", await scheduleDraft.evaluate(el => el.selectionStart + ":" + el.selectionEnd), "5:13");
  sample("schedule-form-route", new URL(page.url()).hash, "#schedule/check/edit");

  await navigate(phone, "#now");
  await phone.page.bringToFront();
  await phone.page.getByRole("heading", { name: "Needs attention" }).waitFor();
  const touch = phone.page.waitForResponse(res => new URL(res.url()).pathname === "/setup/summary" && res.ok());
  const cdp = await phone.context.newCDPSession(phone.page);
  for (const offset of [0, 20, 45, 75, 105]) {
    await cdp.send("Input.dispatchTouchEvent", {
      type: offset ? "touchMove" : "touchStart", touchPoints: [{ x: 175, y: 160 + offset }]
    });
  }
  await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
  sample("phone-pull-refresh", (await touch).status(), 200);
  sample("phone-pull-route", new URL(phone.page.url()).hash, "#now");

  await navigate(desktop, "#agents");
  await page.bringToFront();
  const filter = page.locator("#filter");
  await filter.fill("Live");
  await page.getByRole("link", { name: "Live fixture", exact: true }).waitFor();
  const beforeDisconnect = desktop.traffic.frames;
  desktop.traffic.cut = true;
  desktop.traffic.sockets.at(-1).close();
  const startFallback = Date.now();
  await submit("/agents", "POST", { project_key: key, name: "Live fallback", prompt: "Wait", start: false });
  await page.getByRole("link", { name: "Live fallback", exact: true }).waitFor({ timeout: 14000 });
  sample("fallback-ms", Date.now() - startFallback, 14000, "le");
  sample("fallback-without-frames", desktop.traffic.frames, beforeDisconnect);
  sample("fallback-filter-focus", await filter.evaluate(el => document.activeElement === el && el.value === "Live"));
  const nextFallbackRead = desktop.traffic.catalogReads.length;
  const firstPoll = desktop.traffic.catalogReads.at(-1);
  await until("three fallback catalog reads while reconnect attempts fail",
    () => desktop.traffic.catalogReads.length >= nextFallbackRead + 2);
  const [secondPoll, thirdPoll] = desktop.traffic.catalogReads.slice(nextFallbackRead);
  sample("fallback-first-poll-interval-ms", Math.round(secondPoll - firstPoll), 3900, "le");
  sample("fallback-second-poll-interval-ms", Math.round(thirdPoll - secondPoll), 3900, "le");

  await page.evaluate(() => {
    Object.defineProperty(document, "hidden", { configurable: true, value: true });
    document.dispatchEvent(new Event("visibilitychange"));
  });
  await delay(200);
  const background = desktop.traffic.requests.filter(path => path === "/ui/fragments/catalog" || path === "/setup/summary").length;
  await submit("/agents", "POST", { project_key: key, name: "Live catch-up", prompt: "Wait", start: false });
  await delay(3400);
  sample("background-poll-requests", desktop.traffic.requests.filter(path => path === "/ui/fragments/catalog" || path === "/setup/summary").length - background, 0);
  await page.evaluate(() => {
    delete document.hidden;
    document.dispatchEvent(new Event("visibilitychange"));
  });
  await page.getByRole("link", { name: "Live catch-up", exact: true }).waitFor();
  sample("catch-up-filter", await filter.inputValue(), "Live");
  desktop.traffic.cut = false;
  await page.evaluate(() => window.dispatchEvent(new Event("online")));
  await until("reattached stream", () => desktop.traffic.frames > beforeDisconnect);
  sample("reconnected", desktop.traffic.frames > beforeDisconnect);

  let release;
  let haveOldReply;
  const oldCaptured = new Promise(resolve => { haveOldReply = resolve; });
  const holdOld = new Promise(resolve => { release = resolve; });
  let keepOld = true;
  await page.route(url => url.pathname === "/ui/fragments/catalog", async route => {
    if (!keepOld) return route.fallback();
    keepOld = false;
    const response = await route.fetch();
    haveOldReply(response);
    await holdOld;
    await route.fulfill({ response }).catch(() => {}); // An invalidated read may already be cancelled.
  });
  await filter.fill("Live new");
  try {
    const staleReply = await Promise.race([oldCaptured, delay(8000, null, { ref: false })]);
    assert(staleReply?.ok(), "Captured the previous catalog reply");
    const oldRows = (await staleReply.json()).html;
    assert(!oldRows.includes("Live newest"), "Captured before the write");
    await submit("/agents", "POST", { project_key: key, name: "Live newest", prompt: "Wait", start: false });
    await page.getByRole("link", { name: "Live newest", exact: true }).waitFor();
  } finally { release(); }
  await delay(400);
  sample("late-response-rejected", await page.getByRole("link", { name: "Live newest", exact: true }).isVisible());
  sample("stale-read-route", new URL(page.url()).hash, "#agents");

  await navigate(desktop, hash);
  await page.getByRole("link", { name: "Open full summary", exact: true }).first().waitFor();
  await delay(2000); // Let the read acknowledgement and its state message settle.
  const agentReads = () => desktop.traffic.requests.filter(path => path === "/ui/fragments" + endpoint).length;
  const initialReads = agentReads();
  await delay(5400);
  sample("settled-live-conversation-fragment-reads", agentReads() - initialReads, 0);
  await checkUnchangedHistory();

  // Count every response or stream message that carries the old history, whatever its endpoint or transport.
  async function checkUnchangedHistory() {
    const marker = "Worker output for First turn."; // Later turns do not repeat this line.
    const current = async () => (await submit(endpoint, "GET")).agent;
    const { key: agentKey, state_revision: revision } = await current();
    const pending = new Set();
    let downloads = [], checks = [], unread = [], changedAt = Date.now();
    const revisions = value => {
      if (!value || typeof value !== "object") return [];
      const nested = Object.values(value).flatMap(revisions);
      return value.key === agentKey && value.state_revision !== undefined ? [value.state_revision, ...nested] : nested;
    };
    const inspect = (source, body, ok) => {
      if (body.includes(marker)) downloads.push(source);
      else if (ok) {
        try { checks.push(...revisions(JSON.parse(body))); } catch {} // Not a JSON state reply.
      }
    };
    const start = request => {
      pending.add(request);
      changedAt = Date.now();
    };
    const settle = request => {
      pending.delete(request);
      changedAt = Date.now();
    };
    const finish = async request => {
      try {
        const response = await request.response();
        inspect(new URL(request.url()).pathname, await response.text(), response.ok());
      } catch (error) {
        unread.push(error.message); // A reload can discard a body before it is read.
      } finally { settle(request); }
    };
    page.on("request", start);
    page.on("requestfinished", finish);
    page.on("requestfailed", settle); // A newer read can cancel this one.
    desktop.traffic.received = data => inspect("stream", data, true);
    const quiet = (time = 500) => until("page reads to settle", () => pending.size === 0 && Date.now() - changedAt > time);

    await page.reload();
    await page.getByRole("link", { name: "Open full summary", exact: true }).first().waitFor();
    await quiet(2000);
    sample("initial-history-downloads", downloads.length, 1, "ge"); // The counter recognizes a real download.
    downloads = [];
    checks = [];
    unread = [];
    const unsent = "Keep this draft while the history is unchanged";
    await draft.fill(unsent);
    for (let count = 1; count <= 3; count++) {
      await page.evaluate(() => {
        for (const hidden of [true, false]) {
          Object.defineProperty(document, "hidden", { configurable: true, value: hidden });
          document.dispatchEvent(new Event("visibilitychange"));
        }
        delete document.hidden;
      });
      await until("successful background check " + count, () => checks.length >= count);
      await quiet();
    }
    sample("unchanged-revision-background-checks", checks.filter(value => value === revision).length, 3, "ge");
    sample("unchanged-revision-other-revisions", checks.filter(value => value !== revision).length, 0);
    sample("unchanged-revision-history-downloads", downloads.length, 0);
    sample("unchanged-revision-unread-responses", unread.length, 0);

    for (const [label, change] of [
      ["other-agent", count => submit("/agents", "POST", {
        project_key: key, name: "Other agent " + count, prompt: "Wait", start: false
      })],
      ["schedule", count => submit("/schedules/check", "PATCH", { name: "Schedule update " + count })]
    ]) {
      downloads = [];
      unread = [];
      for (let count = 1; count <= 3; count++) {
        const frames = desktop.traffic.frames;
        await change(count);
        await until(label + " live update " + count, () => desktop.traffic.frames > frames);
        await quiet();
        assert.equal((await current()).state_revision, revision, label + " must keep the open conversation revision");
      }
      sample(label + "-unchanged-history-downloads", downloads.length, 0);
      sample(label + "-unread-responses", unread.length, 0);
    }
    await page.locator("#task-messages").getByText(marker, { exact: true }).waitFor({ state: "attached" });

    assert.equal((await current()).state_revision, revision, "The open conversation must keep its revision");

    downloads = [];
    await submit(endpoint + "/messages", "POST", { prompt: "Third turn", client_request_id: randomUUID(), start: true });
    const message = page.locator('[data-agent-pane="conversation"]').getByText("Third turn", { exact: true });
    await message.first().waitFor({ state: "attached" });
    await until("third result at a new revision", async () => {
      const agent = await current();
      return !agent.running && agent.state_revision !== revision;
    });
    await page.locator('[data-agent-result][data-running="false"]').waitFor();
    await quiet();
    report["advanced-revision-history-downloads"] = downloads.length; // An incremental update may need none.
    sample("advanced-revision-message-count", await message.count(), 1);
    const { conversation } = await submit(endpoint + "/conversation", "GET");
    sample("advanced-revision-saved-message-count",
      conversation.filter(block => block.role === "user" && block.content === "Third turn").length, 1);
    sample("advanced-revision-draft", await draft.inputValue(), unsent);
    page.off("request", start);
    page.off("requestfinished", finish);
    page.off("requestfailed", settle);
    desktop.traffic.received = null;
  }

  const expireAt = Number(expiring.split(".")[0]);
  await delay(Math.max(0, (expireAt + 1) * 1000 - Date.now() + 25));
  sample("stream-expired-ticket", await handshake(base, base, expiring), 401);
  sample("browser-errors", desktop.traffic.errors.length + phone.traffic.errors.length, 0);
}

// Count active reads in the page. Playwright can report a new read before the cancellation of the read it replaces.
function trackReads() {
  const active = {}, peaks = window.readPeaks = {};
  const load = window.fetch;
  window.fetch = async (input, init) => {
    const id = (init?.method || "GET") + " " + new URL(input.url || input, location.href).pathname;
    let open = true;
    const settle = () => {
      if (open) active[id]--;
      open = false;
    };
    active[id] = (active[id] || 0) + 1;
    peaks[id] = Math.max(peaks[id] || 0, active[id]);
    init?.signal?.addEventListener("abort", settle);
    try {
      const response = await load(input, init);
      response.clone().arrayBuffer().then(settle, settle);
      return response;
    } catch (error) {
      settle();
      throw error;
    }
  };
}

// Hold one automatic read of the selected agent while another refresh asks for the same resource.
async function heldReads(base, browser) {
  const view = await context(browser, base, false);
  const { page } = view;
  const submit = async (path, method, data) => {
    const response = await view.context.request.fetch(base + path, { method, headers, data });
    assert(response.ok(), path + " " + response.status());
    return response.json();
  };
  const create = async name =>
    (await submit("/agents", "POST", { project_key: key, name, prompt: "Wait", start: false })).agent;
  const selected = await create("Held read fixture");
  const other = await create("Independent fixture");
  const endpoint = "/agents/" + selected.key;

  // Every page read in start order. A read is loaded after its whole successful response has arrived.
  const reads = [], active = new Map();
  let changedAt = Date.now();
  const name = request => request.method() + " " + new URL(request.url()).pathname;
  page.on("request", request => {
    if (request.resourceType() !== "fetch") return;
    const read = { id: name(request), ok: false, loaded: false };
    reads.push(read);
    active.set(request, read);
    changedAt = Date.now();
  });
  page.on("response", response => {
    const read = active.get(response.request());
    if (read) read.ok = response.ok();
  });
  const settle = (request, complete) => {
    const read = active.get(request);
    if (!read) return;
    active.delete(request);
    read.loaded = complete && read.ok;
    changedAt = Date.now();
  };
  page.on("requestfinished", request => settle(request, true));
  page.on("requestfailed", request => settle(request, false));
  const quiet = (label, open, time) => until(label, () => active.size === open && Date.now() - changedAt > time);

  const title = value => page.getByRole("heading", { name: value, exact: true }).filter({ visible: true }).first();
  await view.context.addInitScript(trackReads);
  await view.open("#agent/" + selected.key);
  await title("Held read fixture").waitFor();

  const foreground = () => page.evaluate(() => {
    for (const hidden of [true, false]) {
      Object.defineProperty(document, "hidden", { configurable: true, value: hidden });
      document.dispatchEvent(new Event("visibilitychange"));
    }
    delete document.hidden;
  });
  let edit = 0;
  const change = () => submit("/agents/" + other.key, "PATCH", { name: "Independent fixture " + ++edit });
  // A foreground check waits for the held read. A stream update cancels it and starts a replacement.
  for (const [label, path, trigger, expected] of [
    ["foreground", endpoint, foreground, 1], ["stream", "/ui/fragments" + endpoint, change, 2],
  ]) {
    await quiet("initial reads to finish", 0, 1500);
    const read = "GET " + path;
    const release = Promise.withResolvers();
    // A one-time page route can clash with the context route when Playwright removes it.
    await view.context.route(url => url.pathname === path, async route => {
      await release.promise;
      await route.continue().catch(() => {}); // A newer read may have cancelled this one.
    }, { times: 1 });
    await page.evaluate(id => { window.readPeaks[id] = 0; }, read);
    const before = reads.length;
    const started = () => reads.slice(before).filter(({ id }) => id === read).length;
    try {
      await Promise.all([page.waitForRequest(request => name(request) === read), trigger()]);
      await quiet("other reads of the first " + label + " refresh", 1, 300);
      const second = reads.length;
      await trigger();
      await until("project read after the second " + label + " refresh",
        () => reads.slice(second).some(({ id, loaded }) => id === "GET /projects" && loaded));
      await until("expected " + label + " agent reads", () => started() >= expected);
      await delay(300);
      report["held-" + label] = { read, starts: started() };
    } finally {
      release.resolve(); // A failure above must not leave the reply held.
    }
    const renamed = "Update after " + label;
    await submit(endpoint, "PATCH", { name: renamed });
    await title(renamed).waitFor();
    sample("held-" + label + "-peak-reads", await page.evaluate(id => window.readPeaks[id], read), 1);
    sample("held-" + label + "-later-update", await title(renamed).isVisible());
  }
  sample("held-read-browser-errors", view.traffic.errors.length, 0);
  await view.context.close();
}

async function installWorker(codex) {
  await fs.writeFile(codex, `#!/usr/bin/env ruby
require "json"
$stdout.sync = true
exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
input = STDIN.read
prompt = ["First turn", "Second turn", "Third turn"].find { |turn| input.include?(turn) }
abort "Wrong fixture command" unless ARGV[0] == "exec" && prompt
abort "Wrong fixture session" if prompt != "First turn" && (ARGV[1] != "resume" || ARGV[-3] != "live-fixture")
puts JSON.generate(type: "thread.started", thread_id: "live-fixture")
output = (["Worker output for #{prompt}."] + Array.new(100) { |index| "Fixture output line #{index + 1}." }).join("\\n\\n")
puts JSON.generate(type: "item.completed", item: { type: "agent_message", id: "fixture-output", text: output })
deadline = Time.now + 40
until File.exist?("release-first")
  abort "Fixture release timed out" if Time.now > deadline
  sleep 0.03
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(status: "success", summary: "Saved #{prompt}."))
`, { mode: 0o700 });
}

async function exerciseOriginal(codex) {
  assert(process.env.LIVE_REFERENCE_ASSETS, "Provide the pinned browser scripts with LIVE_REFERENCE_ASSETS.");
  const { run } = require("./original_access.cjs");
  await run(command, async (browser, fixture) => fixture(true, async ({ base, token, workspace }) => {
    fixtureTokens.push(token);
    const headers = { Authorization: "Bearer " + token };
    const response = await fetch(base + "/agents", { method: "POST",
      headers: { ...headers, "Content-Type": "application/json" },
      body: JSON.stringify({ project_key: key, name: "Live fixture", prompt: firstPrompt, agent: "codex", start: true }),
    });
    assert.equal(response.status, 201);
    const { agent } = await response.json();
    const hash = "#agent/" + encodeURIComponent(agent.key);
    await until("reference worker output in Conversation", async () => {
      const result = await fetch(base + "/agents/" + encodeURIComponent(agent.key) + "/conversation", { headers });
      assert.equal(result.status, 200);
      const { conversation } = await result.json();
      return conversation.some(block => block.content?.includes("Fixture output line 10."));
    });
    const windows = [];
    for (const [name, phone] of [["desktop", false], ["phone", true]]) {
      const view = await context(browser, base, phone, token);
      const pane = view.page.locator("[data-agent-conversation-scroll]");
      await view.open(hash);
      await pane.getByText("Fixture output line 10.", { exact: true }).waitFor();
      const baseline = await readingGeometry(pane, { position: 140 });
      assert(baseline.anchor && baseline.visible, name + " has a visible fixture line");
      report["conversation-reading-" + name] = { before: baseline };
      windows.push({ name, ...view, pane, baseline, frames: view.traffic.frames });
    }
    await fs.writeFile(join(workspace, "release-first"), "");
    for (const { name, page, pane, baseline, frames, traffic } of windows) {
      await page.bringToFront();
      await page.locator("[data-load-pending-conversation]:visible, [data-open-agent-summary-id]:visible").first().waitFor();
      const after = await readingGeometry(pane, { anchor: baseline.anchor });
      report["conversation-reading-" + name].after = after;
      sample(name + "-reference-stream-advanced", traffic.frames > frames);
      sample(name + "-reference-route-retained", new URL(page.url()).hash === hash);
      sample(name + "-reference-distance-from-recent-css-px", baseline.max - baseline.position, 240);
      sample(name + "-reference-line-visible", after.visible);
      sample(name + "-reference-line-offset-change", Math.abs(after.offset - baseline.offset), 1, "le");
    }
  }, 1, codex));
}

(async () => {
  assert(command.length > 0, "Pass the server executable and arguments");
  const root = await fs.mkdtemp(join(tmpdir(), "tnext-live-"));
  const workspace = join(root, "atlas");
  const codex = join(root, "codex");
  let child, stopped, browser;
  try {
    if (original) {
      await installWorker(codex);
      await exerciseOriginal(codex);
      return;
    }
    await fs.mkdir(workspace, { mode: 0o700 });
    writeCatalog(join(root, "catalog.json"), JSON.stringify({ projects: [{ key, name: "Atlas", path: workspace }] }));
    await fs.writeFile(join(root, "remote-token"), token, { mode: 0o600 });
    await installWorker(codex);
    child = spawn(command[0], command.slice(1), { cwd: root, env: {
      PATH: process.env.PATH, HOME: root, TMPDIR: root, TNEXT_STATE_DIR: root,
      TNEXT_PORT: "0", TNEXT_CODEX: codex
    }, stdio: ["ignore", "pipe", "inherit"] });
    stopped = once(child, "close");
    const lines = createInterface({ input: child.stdout });
    const [line] = await Promise.race([
      once(lines, "line", { signal: AbortSignal.timeout(10000) }),
      stopped.then(([code]) => { throw Error("Host exited at startup " + code); })
    ]);
    const base = line.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0];
    assert(base, "Shipped host must report a loopback address");
    lines.close();
    child.stdout.resume();
    browser = await chromium.launch({ executablePath: chrome, env: { PATH: process.env.PATH, HOME: root, TMPDIR: root } });
    console.log("Chrome " + browser.version() + " / desktop 1440x900 / phone 390x844");
    await exercise(base, workspace, browser);
    await heldReads(base, browser);
  } finally {
    console.log(JSON.stringify(report, null, 2));
    if (process.env.LIVE_EVIDENCE) {
      await fs.mkdir(process.env.LIVE_EVIDENCE, { recursive: true });
      await fs.writeFile(join(process.env.LIVE_EVIDENCE, "plan.json"), JSON.stringify(plan, null, 2));
      await fs.writeFile(join(process.env.LIVE_EVIDENCE, "observations.json"), JSON.stringify(observations, null, 2));
    }
    await browser?.close();
    if (child) { child.kill(); await stopped; }
    await fs.rm(root, { recursive: true, force: true });
  }
})().catch(error => {
  const message = fixtureTokens.reduce((output, value) => output.replaceAll(value, "[fixture token redacted]"),
    String(error.stack || error));
  console.error(message);
  process.exitCode = 1;
});
