/* Review state stays scoped to agent, PR, and immutable diff snapshot. */
const reviewQueues = new Map();

function reviewQueueState(agentKey, item, diff) {
  const key = pullRequestDiffKey(agentKey, item.id);
  let q = reviewQueues.get(key);
  if (q && q.snapshot !== diff.snapshot_id) {
    q.snapshot = diff.snapshot_id;
    q.reviewed.clear();
    q.file = 0;
    q.line = null;
    q.revision++;
  }
  if (!q) {
    q = { snapshot: diff.snapshot_id, file: 0, line: null, reviewed: new Set(), tab: "code",
      comments: null, loading: false, error: "", draft: null, postError: "", posting: false,
      notices: new Map(), revision: 0, commentVersion: 0 };
    reviewQueues.set(key, q);
  }
  // Rendering follows the app's visible/focused polling lifecycle; no extra timer.
  if ((!q.comments || Date.now() - (q.lastCommentRead || 0) >= 30_000) && !q.loading && !q.error) {
    q.loading = true;
    queueMicrotask(() => loadReviewComments(agentKey, item.id, q));
  }
  return q;
}

function reviewQueueChanged(q) {
  q.revision++;
  render();
}

async function loadReviewComments(agentKey, id, q) {
  q.loading = true;
  q.lastCommentRead = Date.now();
  q.error = "";
  const version = q.commentVersion;
  let reload = false;
  try {
    const response = await apiGet(`/agents/${encodeURIComponent(agentKey)}/pull-requests/${encodeURIComponent(id)}/comments`);
    if (version === q.commentVersion) {
      q.comments = { inline: arrayValue(response.inline), discussion: arrayValue(response.discussion), possibly_truncated: response.possibly_truncated };
    } else reload = true;
  } catch (error) { q.error = error.message; }
  finally { q.loading = false; reviewQueueChanged(q); if (reload) void loadReviewComments(agentKey, id, q); }
}

function reviewSyntax(source, language) {
  if (language && codeHighlighterReady(language)) return highlightedCodeHtml(source, language);
  // Tokenize source before escaping; no source text enters HTML as markup.
  return String(source).split(/("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|`[^`]*`|\b(?:class|def|end|return|unless|const|let|export|function|async|await|if|else|import|from|true|false|nil|null|new)\b|#[^\n]*|\/\/[^\n]*)/g)
    .map(token => {
      const kind = /^["'`]/.test(token) ? "string" : /^(#|\/\/)/.test(token) ? "comment" :
        /^(class|def|end|return|unless|const|let|export|function|async|await|if|else|import|from|true|false|nil|null|new)$/.test(token) ? "keyword" : "";
      return kind ? `<span class="rq-${kind}">${escapeHtml(token)}</span>` : escapeHtml(token);
    }).join("");
}

function reviewLines(file) {
  return arrayValue(file?.hunks).flatMap((h, hi) => arrayValue(h.lines).map((line, li) => ({ ...line, hi, li })))
    .filter(line => ["added", "removed", "context"].includes(line.kind));
}

function reviewLineId(line) { return line ? `${line.hi}:${line.li}` : ""; }

function reviewLineCoordinates(line) {
  return [
    line.old_number != null ? `Old line ${line.old_number}` : "",
    line.new_number != null ? `New line ${line.new_number}` : "",
  ].filter(Boolean).join(" · ");
}

function reviewFileLabel(path, paths) {
  const parts = path.split("/");
  const basename = parts.pop();
  const matches = paths.filter(other => other !== path && other.split("/").pop() === basename);
  if (!matches.length) return basename;
  for (let depth = 1; depth <= parts.length; depth++) {
    const suffix = parts.slice(-depth).join("/");
    if (matches.every(other => other.split("/").slice(0, -1).slice(-depth).join("/") !== suffix)) {
      return `${basename} · ${suffix}`;
    }
  }
  return `${basename} · ${parts.join("/") || "Repository root"}`;
}

const REVIEW_INLINE_ROW_LIMIT = 300;

function reviewSourceRowCount(file) {
  let count = 0;
  for (const hunk of arrayValue(file?.hunks)) {
    for (const line of arrayValue(hunk.lines)) {
      if (["added", "removed", "context"].includes(line.kind)) count++;
    }
  }
  return count;
}

function renderReviewQueue(agent, item, diff, options = {}) {
  const q = reviewQueueState(agent.key, item, diff), files = arrayValue(diff.files);
  if (!options.fullDiff && q.fullDiffActive) {
    q.fullDiffActive = false;
    const saved = q.fullDiffReturn;
    if (saved) {
      Object.assign(q, { file: saved.file, line: saved.line, tab: saved.tab });
      requestAnimationFrame(() => {
        const route = parseRoute();
        if (route.key !== agent.key || route.diffFile != null) return;
        restoreViewState({ ...saved.view, controls: Object.fromEntries(Object.entries(saved.view.controls).filter(([key]) => !key.includes("rq-draft:"))) });
        rqFocus({ agentKey: agent.key, id: item.id }, '[data-rq="full-diff"]', [], true);
      });
    }
  }
  const file = files[q.file];
  const paths = files.map(f => f.path);
  const fileLabel = path => reviewFileLabel(path, paths);
  const deferred = !options.fullDiff && reviewSourceRowCount(file) > REVIEW_INLINE_ROW_LIMIT;
  const language = codeLanguageForAttachment({ title: file?.path || "" });
  q.languages ||= new Set();
  if (!deferred && language && !q.languages.has(language)) {
    q.languages.add(language);
    queueMicrotask(() => ensureCodeHighlighterLoaded(language).then(loaded => {
      if (loaded) reviewQueueChanged(q);
    }));
  }
  const lines = deferred ? [] : reviewLines(file);
  if (!deferred && !lines.some(line => reviewLineId(line) === q.line)) q.line = reviewLineId(lines[0]) || null;
  const selected = lines.find(line => reviewLineId(line) === q.line);
  const inline = q.comments?.inline || [], discussion = q.comments?.discussion || [];
  const roots = inline.filter(t => !t.in_reply_to_id);
  const threads = roots.filter(t => t.path === file?.path);
  const attrs = `data-rq-agent="${escapeAttr(agent.key)}" data-rq-pr="${escapeAttr(item.id)}"`;
  const button = (action, label, more = "") => {
    const identity = more.match(/data-(?:line|id|index)="([^"]*)"/)?.[1] || "";
    return `<button type="button" class="ui-button${["inline", "reply", "new-discussion", "post"].includes(action) ? " rq-github" : ["code-ref", "thread-ref", "open-draft"].includes(action) ? " rq-tycho" : ""}" data-rq="${action}" data-preserve-focus data-state-key="rq:${escapeAttr(agent.key)}:${escapeAttr(item.id)}:${action}:${escapeAttr(identity)}" ${more}>${label}</button>`;
  };
  const threadCount = count => q.comments ? `${count} ${count === 1 ? "thread" : "threads"}` : "";
  const countSuffix = count => q.comments ? ` (${count})` : "";
  const notice = key => `<span class="rq-notice" data-rq-notice="${escapeAttr(key)}" role="status">${escapeHtml(q.notices.get(key) || "")}</span>`;
  const draft = q.draft ? `<section class="rq-compose" aria-label="GitHub comment draft">
    <details class="rq-draft-anchor" data-state-key="rq-anchor:${escapeAttr(q.draft.key)}"><summary>GitHub comment · ${escapeHtml(q.draft.shortLabel)}</summary><p>${escapeHtml(q.draft.label)}</p></details>
    <label>GitHub comment<textarea data-rq-body data-state-key="rq-draft:${escapeAttr(q.draft.key)}" aria-label="GitHub comment" rows="3" ${q.posting ? "readonly" : ""}>${escapeHtml(q.draft.body)}</textarea></label>
    <div class="rq-actions rq-post-actions">${q.postError ? `<p role="alert" class="error-message">${escapeHtml(q.postError)}${q.draft.body.trim() ? " Check GitHub before you retry." : ""}</p>` : ""}
    ${button("post", q.posting ? "Posting…" : q.postError && q.draft.body.trim() ? "Retry post" : "Post to GitHub", `aria-disabled="${q.posting}"`)}
    ${button("cancel", "Cancel", q.posting ? "disabled" : "")}</div></section>` : "";
  const inlineDraftHere = !deferred && q.tab === "code" && q.draft?.path === file?.path;
  const draftAt = (kind, id) => q.draft?.kind === kind && (kind !== "reply" || Number(id) === q.draft.reply_to) ? draft : "";
  const navigation = files.map((f, i) => `<button type="button" class="rq-file ui-button" data-rq="file" data-index="${i}" data-preserve-focus data-state-key="rq-file:${escapeAttr(agent.key)}:${escapeAttr(item.id)}:${i}" aria-current="${q.file === i ? "true" : "false"}"><strong>${q.reviewed.has(i) ? "✓ " : ""}${escapeHtml(f.path)}</strong><small>${[diffFileMeta(f), threadCount(roots.filter(t => t.path === f.path).length)].filter(Boolean).map(escapeHtml).join(" · ")}</small></button>`).join("");
  const thread = (t, isInline) => {
    const replies = isInline ? inline.filter(r => r.in_reply_to_id === t.id) : [];
    const author = c => c.user?.login || "GitHub user";
    const entry = c => `<div class="rq-comment"><details class="rq-metadata" data-state-key="rq-metadata:${Number(c.id)}">
      <summary><strong>${escapeHtml(author(c))}</strong>${isInline ? ` · Line ${Number(t.line || t.original_line) || "outdated"}` : ""}</summary>
      <small>${escapeHtml(author(c))}${c.created_at ? ` · ${escapeHtml(c.created_at)}` : ""}${isInline ? ` · ${escapeHtml(t.path)}` : ""}</small>
      </details><p>${escapeHtml(c.body || "")}</p></div>`;
    const key = `${isInline ? "inline" : "discussion"}:${Number(t.id)}`;
    return `<article class="rq-thread" id="rq-thread-${Number(t.id)}" tabindex="-1">${entry(t)}${replies.map(entry).join("")}<div class="rq-actions">${isInline ? button("reply", "Reply on GitHub", `data-id="${Number(t.id)}"`) : ""}${button("thread-ref", "Add to Tycho Conversation", `data-id="${Number(t.id)}" data-kind="${isInline ? "inline" : "discussion"}"`)}${notice(key)}</div>${inlineDraftHere ? draftAt("reply", t.id) : ""}</article>`;
  };
  const heading = file ? `<div class="rq-file-heading"><span class="rq-step" aria-hidden="true">${String(q.file + 1).padStart(2, "0")}</span><div>
    <details class="rq-file-path" data-state-key="rq-path:${escapeAttr(item.id)}:${q.file}">
    <summary><strong>${escapeHtml(fileLabel(file.path))}</strong></summary><small>${escapeHtml(file.path)}</small></details>
    <small>File ${q.file + 1} of ${files.length}${q.comments ? ` · ${threadCount(threads.length)}` : ""}</small></div></div>` : "";
  const threadActions = [];
  const code = file ? `
    ${deferred ? `<div class="rq-deferred"><p>This file has more than 300 rows. Open the full diff to review the code.</p>${button("full-diff", "Open full diff")}</div>` : `<div class="rq-code" data-preserve-scroll data-state-key="rq-code:${escapeAttr(agent.key)}:${escapeAttr(item.id)}:${q.file}" aria-label="Syntax highlighted changes">
    ${arrayValue(file.hunks).map((h, hi) => `<div class="rq-hunk"><code>${escapeHtml(h.header || "@@")}</code></div>${arrayValue(h.lines).map((line, li) => {
      const selectable = ["added", "removed", "context"].includes(line.kind);
      const matches = threads.filter(t => t.line != null && t.line === (t.side === "LEFT" ? line.old_number : line.new_number) && (t.side === "LEFT" ? line.kind !== "added" : line.kind !== "removed"));
      const displayNumber = line.kind === "removed" ? line.old_number : line.new_number;
      const coordinates = reviewLineCoordinates(line);
      const threadId = matches.length ? Number(matches[0].id) : null;
      const count = threadCount(matches.length);
      const description = threadId ? [coordinates, count, "Right Arrow moves to the thread action"].filter(Boolean).join(" · ") : coordinates;
      const number = selectable ? button("line",
        `<span class="rq-number-old" aria-hidden="true">${escapeHtml(line.old_number ?? "")}</span><span class="rq-number-new" aria-hidden="true">${escapeHtml(line.new_number ?? "")}</span>`,
        `data-line="${hi}:${li}" aria-label="Select line ${escapeAttr(displayNumber ?? "")}" ${coordinates ? `title="${escapeAttr(coordinates)}"` : ""} ${description ? `aria-description="${escapeAttr(description)}"` : ""} ${threadId ? `data-thread-id="${threadId}" aria-keyshortcuts="ArrowRight"` : ""} aria-pressed="${q.line === hi + ":" + li}"`) : "";
      let marker = "";
      if (threadId) {
        const lineLabel = line.kind === "removed" ? "Old" : line.kind === "added" ? "New" : "Line";
        const numberLabel = escapeAttr(displayNumber ?? "");
        const accessibleLine = lineLabel === "Line" ? "line" : `${lineLabel.toLowerCase()} line`;
        marker = button("thread", '<span class="rq-thread-dot" aria-hidden="true">●</span>',
          `data-id="${threadId}" aria-label="Open ${count} on line ${numberLabel}"`);
        threadActions.push(button("thread-line", `<span>${lineLabel} ${numberLabel}</span> <small>${count}</small>`,
          `data-id="${threadId}" aria-label="Open ${count} on ${accessibleLine} ${numberLabel}" aria-current="${q.line === hi + ":" + li}"`));
      }
      return `<div class="rq-line ${escapeAttr(line.kind)}${threadId ? " has-thread" : ""}">
        <div class="rq-gutter">${number}</div>${marker}<code><span class="rq-change-sign">${line.kind === "added" ? "+" : line.kind === "removed" ? "-" : " "} </span><span class="rq-source-text">${reviewSyntax(line.content || "", language)}</span></code>
        ${threadId ? `<span class="rq-thread-indicator" aria-hidden="true" data-count="${matches.length}"></span>` : ""}
        </div>`;
    }).join("")}`).join("")}
    ${!lines.length ? '<p class="rq-empty">No selectable text. This file can still be marked reviewed.</p>' : ""}</div>
    <div class="rq-actions rq-line-actions"><span class="rq-selection">${selected ? `<span class="rq-selection-number">Selected line ${selected.new_number || selected.old_number}</span><span class="rq-selection-coordinates">${escapeHtml(reviewLineCoordinates(selected))}</span>` : "No line selected"}</span>${threadActions.length ? `<div class="rq-thread-actions" role="group" aria-label="Threads by line">${threadActions.join("")}</div>` : ""}${button("code-ref", "Add code to Tycho Conversation", selected ? "" : "disabled")}${button("inline", "Comment on selected line", selected ? "" : "disabled")}${notice("code")}</div>
    ${inlineDraftHere ? draftAt("inline") : ""}`}
    <div class="rq-actions">${button("review", q.reviewed.has(q.file) ? "Reviewed" : "Mark reviewed & advance", q.reviewed.has(q.file) ? "disabled" : "")}${q.reviewed.has(q.file) ? button("unreview", "Mark unreviewed") : ""}${button("previous", "← Previous file", q.file ? "" : "disabled")}${button("next", "Next file →", q.file < files.length - 1 ? "" : "disabled")}</div>
    <div class="rq-actions"><strong>${q.comments ? `${threads.length} inline threads` : "Inline threads"}</strong>${button("thread-prev", "← Previous thread", threads.length ? "" : "disabled")}${button("thread-next", "Next thread →", threads.length ? "" : "disabled")}</div>${threads.map(t => thread(t, true)).join("")}
    ${!threads.length && q.comments && !q.loading ? '<p class="rq-empty">No inline threads in this file.</p>' : ""}` : '<p class="rq-empty">No changed files.</p>';
  return `<section class="rq" ${attrs} ${options.fullDiff ? "data-rq-full-diff" : "data-pr-diff-viewer"} data-agent-key="${escapeAttr(agent.key)}" data-pull-request-id="${escapeAttr(item.id)}" aria-label="Review">
    <div class="rq-progress" role="status">${q.reviewed.size}/${files.length} files reviewed${files.length && q.reviewed.size === files.length ? " · Review complete" : ""}</div>
    <div class="rq-layout"><nav class="rq-rail" aria-label="Review files">${navigation}</nav><div class="rq-main">
    <label class="rq-mobile-file"><span>Changed file</span><select data-rq-select data-state-key="rq-select:${escapeAttr(agent.key)}:${escapeAttr(item.id)}:${q.file}" aria-label="Changed file">${files.map((f,i) => `<option value="${i}" ${q.file === i ? "selected" : ""}>${escapeHtml(fileLabel(f.path))}</option>`).join("")}</select></label>
    ${heading}
    <div class="rq-actions rq-view-actions" role="group" aria-label="Review view">${button("code", `Code & threads${countSuffix(roots.length)}`, `aria-pressed="${q.tab === "code"}"`)}${button("discussion", `PR discussion${countSuffix(discussion.length)}`, `aria-pressed="${q.tab === "discussion"}"`)}${button("reload", `${iconSvg("rotateCcw")}<span>${q.loading ? "Loading comments…" : q.error ? "Retry comments" : "Reload comments"}</span>`, `aria-disabled="${q.loading}"`)}
    ${q.loading ? '<span class="sr-only" role="status">Loading GitHub comments…</span>' : ""}${q.error ? `<p role="alert" class="error-message">${escapeHtml(q.error)}</p>` : ""}</div>
    ${q.comments?.possibly_truncated ? '<p role="status">Only the first 1,000 comments per source are shown. Open GitHub for the full discussion.</p>' : ""}
    ${draft && !(inlineDraftHere && (q.draft.kind === "inline" || threads.some(t => t.id === q.draft.reply_to))) && !(q.tab === "discussion" && q.draft.kind === "discussion") ? draft : ""}
    ${q.tab === "code" ? code : `<div class="rq-actions"><strong>GitHub PR discussion</strong>${button("new-discussion", "New GitHub comment")}</div>${draftAt("discussion")}${discussion.map(t => thread(t, false)).join("")}${!discussion.length && q.comments && !q.loading ? '<p class="rq-empty">No top-level comments.</p>' : ""}`}
    <aside class="rq-private"><strong>Tycho Conversation · private draft</strong><p>Code and thread references stay in Tycho.</p><div class="rq-actions">${button("open-draft", "Open draft")}</div></aside>
    </div></div></section>`;
}

document.addEventListener("scroll", event => {
  const code = event.target;
  if (!(code instanceof HTMLElement) || !code.matches(".rq-code")) return;
  code.style.setProperty("--rq-scroll-left", `${code.scrollLeft}px`);
}, { capture: true, passive: true });

function rqContext(element) {
  const root = element.closest(".rq");
  if (!root) return null;
  const agentKey = root.dataset.rqAgent, id = root.dataset.rqPr;
  const q = reviewQueues.get(pullRequestDiffKey(agentKey, id));
  const diff = root.dataset.rqFullDiff !== undefined ? q?.fullDiffSnapshot : state.pullRequestDiffs[pullRequestDiffKey(agentKey, id)];
  return q && diff ? { root, agentKey, id, q, diff } : null;
}

function rqFocus(c, selector, fallbackSelectors = [], preventScroll = false) {
  const root = document.querySelector(`.rq[data-rq-agent="${CSS.escape(c.agentKey)}"][data-rq-pr="${CSS.escape(c.id)}"]`);
  if (!root) return false;
  for (const candidate of [selector, ...fallbackSelectors].filter(Boolean)) {
    for (const element of root.querySelectorAll(candidate)) {
      if (element.disabled || element.closest("[inert]") || !element.getClientRects().length) continue;
      // Cancel legacy scroll replay only when this action has a usable focus target.
      state.pullRequestDiffUserScrollGeneration++;
      element.focus({ preventScroll: true });
      if (document.activeElement !== element) continue;
      if (!preventScroll) {
        const scrollTarget = element.dataset.rq === "post" ? element.closest(".rq-post-actions") || element : element;
        scrollTarget.scrollIntoView({ block: "nearest", inline: "nearest", behavior: "instant" });
      }
      return true;
    }
  }
  return false;
}

function rqRestoreDraftFocus(c, draft) {
  const currentPath = c.diff.files[c.q.file]?.path;
  const sameFile = Boolean(draft?.path && draft.path === currentPath);
  const original = draft?.kind === "discussion" ? '[data-rq="new-discussion"]' :
    sameFile && draft?.kind === "inline" ? '[data-rq="inline"]' :
    sameFile && draft?.kind === "reply" ? `[data-rq="reply"][data-id="${draft.reply_to}"]` : "";
  return rqFocus(c, original, [
    `[data-rq="${c.q.tab === "discussion" ? "discussion" : "code"}"]`,
    '[data-rq="review"], [data-rq="unreview"]',
    '[data-rq="open-draft"]',
  ]);
}

function rqChangeFile(c, index, fromPicker = false) {
  if (index < 0 || index >= c.diff.files.length) return;
  c.q.file = index;
  c.q.line = null;
  c.q.thread = -1;
  if (c.root.dataset.rqFullDiff !== undefined) {
    navigate({ ...parseRoute(), diffFile: c.diff.files[index].path });
    return;
  }
  reviewQueueChanged(c.q);
  const root = document.querySelector(`.rq[data-rq-agent="${CSS.escape(c.agentKey)}"][data-rq-pr="${CSS.escape(c.id)}"]`);
  const picker = root?.querySelector("[data-rq-select]");
  const pane = picker?.closest(".side-conversation-review-active .side-conversation-body");
  if (pane && picker.getClientRects().length) {
    rqFocus(c, "[data-rq-select]", [], true);
    pane.scrollTop = 0;
  } else {
    rqFocus(c, fromPicker ? "[data-rq-select]" : "", ['[data-rq="line"], [data-rq="review"]']);
  }
}

function rqAddReference(c, reference) {
  // Use the existing Conversation draft store, including drafts outside this route.
  const existing = document.querySelector(`#composer[data-agent-key="${CSS.escape(c.agentKey)}"]`);
  const form = existing || document.createElement("form");
  if (!existing) {
    form.id = "composer"; form.dataset.agentKey = c.agentKey;
    form.innerHTML = '<textarea id="prompt-input" name="prompt"></textarea>';
  }
  const input = form.querySelector("#prompt-input");
  const key = formDraftStorageKey(form), controlKey = elementStateKey(input, 0);
  let saved;
  try { saved = JSON.parse(safeLocalStorageGet(key) || "{}"); } catch (_) { saved = {}; }
  const current = existing ? input.value : saved.controls?.[controlKey]?.value || state.composerRecoveryDrafts.get(c.agentKey) || "";
  const value = current + (current ? "\n\n" : "") + reference;
  input.value = value;
  saved.controls ||= {};
  saved.controls[controlKey] = { type: "textarea", checked: false, value };
  safeLocalStorageSet(key, JSON.stringify(saved));
  state.composerRecoveryDrafts.set(c.agentKey, value);
  noteComposerDraftRevision(form);

}

function rqAnnounceReference(c, key, message) {
  c.q.notices.set(key, message);
  const notice = c.root.querySelector(`[data-rq-notice="${CSS.escape(key)}"]`);
  if (notice) {
    notice.textContent = message;
    notice.scrollIntoView({ block: "nearest", behavior: "instant" });
  }
}

document.addEventListener("input", event => {
  if (!event.target.matches("[data-rq-body]")) return;
  const c = rqContext(event.target);
  if (c?.q.draft && !c.q.posting) c.q.draft.body = event.target.value;
});
document.addEventListener("change", event => {
  if (event.target.matches("[data-rq-select]")) {
    const c = rqContext(event.target);
    if (c) rqChangeFile(c, Number(event.target.value), true);
  }
});
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && event.target.matches("[data-rq-body]")) {
    const c = rqContext(event.target);
    if (c && !c.q.posting) {
      event.preventDefault();
      event.stopImmediatePropagation();
      c.root.querySelector('[data-rq="cancel"]')?.click();
    }
    return;
  }
  const target = event.target.closest("[data-rq]");
  if (!target) return;
  const c = rqContext(target);
  if (!c) return;
  if (event.key === "ArrowRight" && !event.altKey && !event.metaKey && !event.ctrlKey && !event.shiftKey &&
      target.dataset.rq === "line" && target.dataset.threadId) {
    const id = CSS.escape(target.dataset.threadId);
    if (rqFocus(c, `[data-rq="thread-line"][data-id="${id}"]`, [`[data-rq="thread"][data-id="${id}"]`])) {
      event.preventDefault(); event.stopImmediatePropagation();
    }
    return;
  }
  if (["ArrowDown", "ArrowUp"].includes(event.key) && ["line", "file"].includes(target.dataset.rq)) {
    event.preventDefault(); event.stopImmediatePropagation();
    const controls = [...c.root.querySelectorAll(`[data-rq="${target.dataset.rq}"]`)];
    controls[(controls.indexOf(target) + (event.key === "ArrowDown" ? 1 : controls.length - 1)) % controls.length]?.focus({ preventScroll: false });
  }
});
document.addEventListener("click", async event => {
  const back = event.target.closest("[data-rq-return]");
  if (back?.dataset.rqReturn) {
    returnFromReviewDiffPage(back.dataset.rqReturn, back.dataset.rqReturnPr);
    return;
  }
  const target = event.target.closest("[data-rq]");
  if (!target || target.disabled) return;
  const c = rqContext(target);
  if (!c) return;
  event.preventDefault();
  const { q, diff, agentKey, id } = c, action = target.dataset.rq;
  if (event.detail > 1 && ["review", "next", "previous", "code-ref", "thread-ref"].includes(action)) return;
  const file = diff.files[q.file];
  if (action === "full-diff") {
    q.fullDiffSnapshot = diff;
    q.fullDiffReturn = { route: parseRoute(), view: captureViewState(), file: q.file, line: q.line, tab: q.tab };
    navigate({ type: "agentPullRequests", key: agentKey, pullRequestId: id, diffFile: file.path, diffSnapshot: diff.snapshot_id });
    return;
  }
  const line = ["code-ref", "inline"].includes(action) ? reviewLines(file).find(l => reviewLineId(l) === q.line) : null;
  const item = state.pullRequests[agentKey]?.items.find(i => i.id === id);
  if (action === "file") return rqChangeFile(c, Number(target.dataset.index));
  if (action === "next" || action === "previous") return rqChangeFile(c, q.file + (action === "next" ? 1 : -1));
  if (action === "review") {
    if (q.reviewed.has(q.file)) return;
    q.reviewed.add(q.file);
    const next = [...diff.files.keys()].find(i => i > q.file && !q.reviewed.has(i)) ??
      [...diff.files.keys()].find(i => !q.reviewed.has(i));
    if (next !== undefined) return rqChangeFile(c, next);
    reviewQueueChanged(q); rqFocus(c, '[data-rq="unreview"]'); return;
  }
  if (action === "unreview") { q.reviewed.delete(q.file); reviewQueueChanged(q); rqFocus(c, '[data-rq="review"]'); return; }
  if (action === "line") { q.line = target.dataset.line; reviewQueueChanged(q); rqFocus(c, `[data-rq="line"][data-line="${q.line}"]`); return; }
  if (action === "code" || action === "discussion") { q.tab = action; reviewQueueChanged(q); rqFocus(c, `[data-rq="${action}"]`); return; }
  if (action === "reload") {
    if (q.loading) return;
    target.focus({ preventScroll: true });
    void loadReviewComments(agentKey, id, q);
    reviewQueueChanged(q);
    return;
  }
  if (["thread", "thread-line", "thread-next", "thread-prev"].includes(action)) {
    const threads = (q.comments?.inline || []).filter(t => !t.in_reply_to_id && t.path === file.path);
    if (!threads.length) return;
    if (action === "thread" || action === "thread-line") q.thread = threads.findIndex(t => t.id === Number(target.dataset.id));
    else if (!Number.isInteger(q.thread) || q.thread < 0 || q.thread >= threads.length) {
      q.thread = action === "thread-prev" ? threads.length - 1 : 0;
    } else {
      q.thread = (q.thread + (action === "thread-next" ? 1 : -1) + threads.length) % threads.length;
    }
    const el = c.root.querySelector(`#rq-thread-${threads[q.thread]?.id}`);
    el?.focus({ preventScroll: true }); el?.scrollIntoView({ block: "nearest", behavior: "instant" }); return;
  }
  if (action === "code-ref" && line) {
    const context = { id: `rq-${Date.now()}`, pull_request_id: id, snapshot_id: diff.snapshot_id,
      repository: diff.repository, number: diff.number, comment: "Review this code", lines: [pullRequestDiffLine(diff, file.path, line.hi, line.li)] };
    const pending = pendingPullRequestContextsFor(agentKey);
    if (!pending.some(p => pullRequestContextFingerprint(p) === pullRequestContextFingerprint(context))) pending.push(context);
    rqAnnounceReference(c, "code", "Code reference added to the Tycho draft.");
    return;
  }
  if (action === "thread-ref") {
    const source = target.dataset.kind === "inline" ? q.comments.inline : q.comments.discussion;
    const comment = source.find(t => t.id === Number(target.dataset.id));
    if (comment && item) {
      rqAddReference(c, `GitHub ${target.dataset.kind === "inline" ? "thread" : "discussion"} reference: [${item.repository}#${item.number} · comment ${comment.id}](${item.url}#${target.dataset.kind === "inline" ? "discussion_r" : "issuecomment-"}${comment.id})\n${comment.body || ""}`);
      rqAnnounceReference(c, `${target.dataset.kind}:${comment.id}`, "Reference added to the Tycho draft.");
    }
    return;
  }
  if (action === "open-draft") {
    navigate({ type: "agent", key: agentKey });
    requestAnimationFrame(() => document.querySelector("#prompt-input")?.focus({ preventScroll: true }));
    return;
  }
  if (["inline", "new-discussion", "reply"].includes(action)) {
    if (q.draft) {
      reviewQueueChanged(q); rqFocus(c, "[data-rq-body]"); return;
    }
    const kind = action === "inline" ? "inline" : action === "reply" ? "reply" : "discussion";
    if (kind === "inline" && !line) return;
    q.draft = { key: `draft-${Date.now()}`, kind, body: "", returnAction: action, returnId: target.dataset.id,
      snapshot_id: diff.snapshot_id, path: file?.path, hunk_index: line?.hi, line_index: line?.li,
      reply_to: Number(target.dataset.id),
      shortLabel: kind === "inline" ? `${reviewFileLabel(file.path, diff.files.map(f => f.path))}:${line.new_number || line.old_number}` : kind === "reply" ? `Reply to thread ${target.dataset.id}` : "PR discussion",
      label: kind === "inline" ? `GitHub inline · ${file.path}:${line.new_number || line.old_number}` : kind === "reply" ? `GitHub reply · thread ${target.dataset.id}` : "GitHub top-level PR comment" };
    q.postError = ""; reviewQueueChanged(q); rqFocus(c, "[data-rq-body]"); return;
  }
  if (action === "cancel" && !q.posting) {
    const draft = q.draft; q.draft = null; q.postError = ""; reviewQueueChanged(q);
    rqRestoreDraftFocus(c, draft);
    return;
  }
  if (action === "post" && q.draft && !q.posting) {
    if (!q.draft.body.trim()) { q.postError = "Write a comment."; reviewQueueChanged(q); rqFocus(c, "[data-rq-body]"); return; }
    target.focus({ preventScroll: true });
    q.posting = true; q.postError = ""; reviewQueueChanged(q);
    const draft = { ...q.draft };
    const focusOwned = () => Boolean((rqContext(document.activeElement)?.q === q &&
      (document.activeElement.matches("[data-rq-body]") || document.activeElement.dataset.rq === "post")) ||
      (document.activeElement === document.body && document.querySelector(`.rq[data-rq-agent="${CSS.escape(agentKey)}"][data-rq-pr="${CSS.escape(id)}"]`)));
    try {
      const response = await apiPost(`/agents/${encodeURIComponent(agentKey)}/pull-requests/${encodeURIComponent(id)}/comments`, draft);
      if (!response.comment?.id) throw new Error("GitHub did not confirm the post.");
      q.commentVersion++;
      q.comments ||= { inline: [], discussion: [] };
      const comments = draft.kind === "discussion" ? q.comments.discussion : q.comments.inline;
      if (!comments.some(comment => comment.id === response.comment.id)) comments.push(response.comment);
      q.draft = null;
    } catch (error) { q.postError = error.message; }
    finally {
      const restoreFocus = focusOwned();
      q.posting = false; reviewQueueChanged(q);
      if (restoreFocus) {
        if (q.draft) rqFocus(c, '[data-rq="post"]');
        else rqRestoreDraftFocus(c, draft);
      }
    }
  }
});

// A separate route keeps large source rows out of every Review panel.
function renderReviewDiffPage(route) {
  const agent = findAgent(route.key);
  if (!agent) return renderAgent(route.key);
  const key = pullRequestDiffKey(route.key, route.pullRequestId);
  const q = reviewQueues.get(key);
  const current = state.pullRequestDiffs[key];
  const diff = q?.fullDiffSnapshot?.snapshot_id === route.diffSnapshot ? q.fullDiffSnapshot : current;
  const catalog = state.pullRequests[route.key];
  const item = catalog?.items?.find(item => item.id === route.pullRequestId);
  setHeader("Full diff", route.diffFile, "A");
  setAgentSettings(agent);
  setHeaderMore("", "Conversation actions");
  const back = `<div class="rq-actions"><button class="ui-button" type="button" data-rq-return="${escapeAttr(route.key)}" data-rq-return-pr="${escapeAttr(route.pullRequestId)}">Back to Review</button></div>`;
  const error = catalog?.error || diff?.error;
  if (error) {
    replaceView(back + emptyState("Diff unavailable", error));
    return;
  }
  if (!catalog || catalog.loading) {
    replaceView(back + tychoLoadingState("Loading diff"));
    return;
  }
  if (!item) {
    replaceView(back + emptyState("Pull request unavailable", "This pull request is no longer attached. Return to Review to choose or attach a pull request."));
    return;
  }
  const fetching = isPullRequestDiffFetching(route.key, route.pullRequestId);
  if (diff?.loading || (!diff?.snapshot_id && (fetching || (!diff && item.snapshot)))) {
    replaceView(back + tychoLoadingState("Loading diff"));
    return;
  }
  if (!diff?.snapshot_id) {
    replaceView(back + emptyState("Diff snapshot unavailable", "This pull request has no saved diff. Return to Review and select Fetch diff."));
    return;
  }
  const index = arrayValue(diff.files).findIndex(file => file.path === route.diffFile);
  if (diff.snapshot_id !== route.diffSnapshot || index < 0) {
    replaceView(back + emptyState("Diff revision unavailable", "Return to Review to open the current revision."));
    return;
  }
  const queue = reviewQueueState(agent.key, item, diff);
  queue.fullDiffSnapshot = diff;
  queue.fullDiffActive = true;
  queue.file = index;
  replaceView(`<section class="rq-full-page">${back}<p class="rq-revision">Revision ${escapeHtml(diff.head_sha || diff.snapshot_id)}</p>${renderReviewQueue(agent, item, diff, { fullDiff: true })}</section>`);
}

function returnFromReviewDiffPage(agentKey, pullRequestId) {
  const q = reviewQueues.get(pullRequestDiffKey(agentKey, pullRequestId));
  navigate(q?.fullDiffReturn?.route || { type: "agentPullRequests", key: agentKey, pullRequestId });
}
