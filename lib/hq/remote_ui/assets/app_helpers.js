(function initTychoRemoteHelpers(global) {
  const AGENT_SIMPLE_ROUTES = Object.freeze([
    { type: "agentForm", mode: "edit", segment: "edit", statePrefix: "agent-form:edit" },
    { type: "agentForm", mode: "clone", segment: "clone", statePrefix: "agent-form:clone" },
    { type: "agentArchive", segment: "archive", statePrefix: "agent-archive" },
    { type: "agentLoop", segment: "loop", statePrefix: "agent-loop" },
  ]);

  // Project one saved run only. Confirmed starts supersede creation, but remain distinct.
  function visibleSummaryDelegatedActions(metadata) {
    const actions = Array.isArray(metadata?.delegated_actions) ? metadata.delegated_actions : [];
    const targetKey = (action) => {
      const reference = action?.agent_reference;
      return reference?.server_id && reference?.agent_key
        ? JSON.stringify([reference.server_id, reference.agent_key]) : null;
    };
    const started = new Set(actions.filter(action => action?.action === "agent_started")
      .map(targetKey).filter(Boolean));
    return actions.filter(action => action?.action !== "agent_created" || !started.has(targetKey(action)));
  }

  function normalizeAgentSort(value, config = {}) {
    const raw = String(value || "").trim();
    const aliases = config.aliases || {};
    const normalized = aliases[raw] || raw;
    const options = Array.isArray(config.options) ? config.options : [];
    const fallback = config.defaultSort || "";
    return options.some((option) => option.value === normalized) ? normalized : fallback;
  }

  function currentAgentSortOption(sort, config = {}) {
    const options = Array.isArray(config.options) ? config.options : [];
    const normalized = normalizeAgentSort(sort, config);
    return options.find((option) => option.value === normalized) ||
      options.find((option) => option.value === config.defaultSort) ||
      null;
  }

  function agentSortUsesProjectGroups(sort, config = {}) {
    return currentAgentSortOption(sort, config)?.scope !== "agents";
  }

  function agentActivityTimestamp(agent) {
    return Date.parse(agent?.updated_at || agent?.finished_at || agent?.started_at || agent?.created_at || "") || 0;
  }

  function compareDisplayText(a, b) {
    return String(a || "").localeCompare(String(b || ""), undefined, { sensitivity: "base", numeric: true });
  }

  function compareAgentsByName(a, b) {
    const byName = compareDisplayText(a?.name || a?.key, b?.name || b?.key);
    if (byName !== 0) return byName;

    return compareDisplayText(a?.key, b?.key);
  }

  function compareAgentsByNameDesc(a, b) {
    return -compareAgentsByName(a, b);
  }

  function compareAgentsByUpdatedAt(a, b, direction) {
    const left = agentActivityTimestamp(a);
    const right = agentActivityTimestamp(b);
    const byUpdatedAt = direction === "asc" ? left - right : right - left;
    if (byUpdatedAt !== 0) return byUpdatedAt;

    return compareAgentsByName(a, b);
  }

  function noActionNeeded(agent) {
    return String(agent?.last_result || "").toLowerCase() === "no action" ||
      String(agent?.status || "").toLowerCase() === "no_action_needed";
  }

  function agentNeedsResponse(agent) {
    return Boolean(agent?.awaiting_input || agent?.latest_inquiry);
  }

  function agentScheduleStatusClass(agent, schedules = []) {
    const scheduleKey = String(agent?.schedule_key || "").trim();
    const schedule = (Array.isArray(schedules) ? schedules : [])
      .find((candidate) => String(candidate?.key || "") === scheduleKey);
    if (!schedule) return "info";

    const status = String(schedule.status || "scheduled").toLowerCase();
    if (status === "stopped") return "fail";
    if (status === "paused" || schedule.paused || schedule.enabled === false) return "need";
    if (status === "scheduled") return "done";
    return "info";
  }

  function compareQuickSwitchAgents(a, b) {
    if (agentNeedsResponse(a) !== agentNeedsResponse(b)) return agentNeedsResponse(a) ? -1 : 1;
    if (noActionNeeded(a) !== noActionNeeded(b)) return noActionNeeded(a) ? 1 : -1;
    return compareAgentsByUpdatedAt(a, b, "desc");
  }

  function agentSearchMatch(agent, project, query) {
    const normalizedQuery = String(query || "").trim().toLowerCase();
    if (!normalizedQuery) return null;

    const candidates = [
      { field: "agent_name", priority: 0, value: agent?.name },
      { field: "project_name", priority: 1, value: project?.name },
      { field: "group_name", priority: 2, value: project?.group },
    ];
    const candidate = candidates.find(({ value }) =>
      String(value || "").toLowerCase().includes(normalizedQuery));
    return candidate ? { field: candidate.field, priority: candidate.priority } : null;
  }

  function projectSearchMatch(project, query) {
    return agentSearchMatch(null, project, query);
  }

  function highlightSearchParts(value, query) {
    const text = String(value || "");
    const normalizedQuery = String(query || "").trim().toLowerCase();
    if (!normalizedQuery) return [{ text, highlighted: false }];

    const normalizedText = text.toLowerCase();
    const parts = [];
    let cursor = 0;
    let matchIndex = normalizedText.indexOf(normalizedQuery);
    while (matchIndex >= 0) {
      if (matchIndex > cursor) parts.push({ text: text.slice(cursor, matchIndex), highlighted: false });
      const matchEnd = matchIndex + normalizedQuery.length;
      parts.push({ text: text.slice(matchIndex, matchEnd), highlighted: true });
      cursor = matchEnd;
      matchIndex = normalizedText.indexOf(normalizedQuery, cursor);
    }
    if (cursor < text.length) parts.push({ text: text.slice(cursor), highlighted: false });
    return parts.length ? parts : [{ text, highlighted: false }];
  }

  function rankMatchingAgents(agents, query, projectFor, fallbackCompare) {
    const normalizedQuery = String(query || "").trim().toLowerCase();
    if (!normalizedQuery) return [...agents].sort(fallbackCompare);

    return agents
      .map((agent, sourceIndex) => ({
        agent,
        match: agentSearchMatch(agent, projectFor(agent), normalizedQuery),
        sourceIndex,
      }))
      .filter(({ match }) => match)
      .sort((left, right) => (
        left.match.priority - right.match.priority ||
        fallbackCompare(left.agent, right.agent) ||
        left.sourceIndex - right.sourceIndex
      ))
      .map(({ agent }) => agent);
  }

  function compareAgentsBySort(a, b, sort, config = {}) {
    switch (normalizeAgentSort(sort, config)) {
      case "relevancy":
        return compareQuickSwitchAgents(a, b);
      case "agent_name_desc":
        return compareAgentsByNameDesc(a, b);
      case "agent_updated_desc":
        return compareAgentsByUpdatedAt(a, b, "desc");
      case "agent_updated_asc":
        return compareAgentsByUpdatedAt(a, b, "asc");
      default:
        return compareAgentsByName(a, b);
    }
  }

  // Groups agents into delegation trees. Each tree starts at a root (no parent
  // in the list) and lists its agents depth-first with depth 0 for the root.
  // Roots and children use the supplied comparator (recent first by default).
  // Orphans become roots; cycles are broken by visiting each agent once.
  function groupAgentsByDelegation(agents, compare = (a, b) => compareAgentsByUpdatedAt(a, b, "desc")) {
    const list = Array.isArray(agents) ? agents : [];
    const keys = new Set(list.map((agent) => agent?.key).filter(Boolean));
    const childrenByParent = new Map();
    const roots = [];
    list.forEach((agent) => {
      const parentKey = agent?.delegation?.parent?.key;
      if (parentKey && parentKey !== agent.key && keys.has(parentKey)) {
        const children = childrenByParent.get(parentKey) || [];
        children.push(agent);
        childrenByParent.set(parentKey, children);
      } else {
        roots.push(agent);
      }
    });

    const visited = new Set();
    const collect = (agent, depth, entries) => {
      if (!agent || visited.has(agent)) return;
      visited.add(agent);
      entries.push({ agent, depth });
      (childrenByParent.get(agent.key) || []).sort(compare).forEach((child) => collect(child, depth + 1, entries));
    };
    const trees = [];
    const addTree = (root) => {
      if (!root || visited.has(root)) return;
      const entries = [];
      collect(root, 0, entries);
      trees.push({ root, entries });
    };
    roots.sort(compare).forEach(addTree);
    // Agents left unvisited sit inside a delegation cycle; surface them as roots.
    list.slice().sort(compare).forEach(addTree);
    return trees;
  }

  // Search keeps the whole matching tree visible without changing disclosure state.
  function switcherDelegationEntries(agents, { compare, matches = null, expanded = false, overrides = new Map() } = {}) {
    const unique = [...new Map((agents || []).filter(agent => agent?.key).map(agent => [agent.key, agent])).values()];
    return groupAgentsByDelegation(unique, compare).flatMap(tree => {
      if (matches && !tree.entries.some(entry => matches.has(entry.agent.key))) return [];
      let hiddenBelow = Infinity;
      return tree.entries.flatMap((entry, index, entries) => {
        if (entry.depth > hiddenBelow) return [];
        hiddenBelow = Infinity;
        let end = index + 1;
        while (end < entries.length && entries[end].depth > entry.depth) end++;
        const childCount = end - index - 1;
        const open = Boolean(matches) || (overrides.has(entry.agent.key) ? overrides.get(entry.agent.key) : expanded);
        if (childCount && !open) hiddenBelow = entry.depth;
        return [{ ...entry, childCount, expanded: open }];
      });
    });
  }

  function parseRoute(hash, config = {}) {
    const { parts, params } = parsedHashRoute(hash);
    const topTabs = Array.isArray(config.topTabs) ? config.topTabs : [];
    if (parts[0] === "agent-create" && parts[1]) return { type: "agentCreate", id: parts[1] };
    const simpleAgentRoute = parseSimpleAgentRoute(parts);
    if (simpleAgentRoute) return simpleAgentRoute;
    if (parts[0] === "agent" && parts[1] && parts[2] === "summary") {
      return { type: "agentSummary", key: parts[1], summaryId: parts[3] || "" };
    }
    if (parts[0] === "agent" && parts[1] && parts[2] === "pr-diffs") {
      return { type: "agentPullRequests", key: parts[1], pullRequestId: parts[3] || "",
        ...(params.has("file") && params.has("snapshot") ? { diffFile: params.get("file"), diffSnapshot: params.get("snapshot") } : {}) };
    }
    if (parts[0] === "agent" && parts[1] && parts[2] === "attachment" && parts[3]) {
      return { type: "agentAttachment", key: parts[1], attachmentId: parts[3] };
    }
    if (parts[0] === "agent" && parts[1]) return { type: "agent", key: parts[1] };
    if (parts[0] === "notification" && parts[1]) return { type: "notification", id: parts[1] };
    if (parts[0] === "attachment" && parts[1]) return { type: "attachment", id: parts[1] };
    if (parts[0] === "projects" && parts[1] === "new") return { type: "projectForm", mode: "create" };
    if (parts[0] === "project" && parts[1] && parts[2] === "files") {
      return {
        type: "projectWorkspace",
        key: parts[1],
        path: params.get("path") || "",
        file: params.get("file") || "",
      };
    }
    if (parts[0] === "project" && parts[1] && parts[2] === "diff") {
      const route = { type: "projectDiff", key: parts[1], scope: normalizeDiffScope(params.get("scope") || parts[3]) };
      const backTo = parseBackToRoute(params.get("back_to") || params.get("return_to"));
      if (backTo) route.backTo = backTo;
      return route;
    }
    if (parts[0] === "project" && parts[1] && parts[2] === "agent" && parts[3] === "new") {
      return { type: "agentForm", mode: "create", projectKey: parts[1] };
    }
    if (parts[0] === "project" && parts[1] && parts[2] === "edit") {
      return { type: "projectForm", key: parts[1] };
    }
    if (parts[0] === "project" && parts[1] && parts[2] === "action" && parts[3]) {
      return { type: "guard", key: parts[1], action: parts[3] };
    }
    if (parts[0] === "project" && parts[1]) {
      const route = { type: "project", key: parts[1] };
      const backTo = parseBackToRoute(params.get("back_to") || params.get("return_to"));
      if (backTo) route.backTo = backTo;
      return route;
    }
    if (parts[0] === "schedule" && parts[1] === "new") {
      return { type: "scheduleForm", mode: "create", projectKey: params.get("project") || "" };
    }
    if (parts[0] === "schedule" && parts[1] && parts[2] === "message") {
      return { type: "scheduleMessage", key: parts[1] };
    }
    if (parts[0] === "schedule" && parts[1] && parts[2] === "edit") {
      return { type: "scheduleForm", mode: "edit", key: parts[1] };
    }
    if ((parts[0] === "settings" || parts[0] === "setup") && parts[1] === "hidden") return { type: "hiddenSettings" };
    if (parts[0] === "setup") return { type: "tab", tab: "settings" };
    if (parts[0] === "search" || parts[0] === "projects") return { type: "tab", tab: "agents" };
    if (topTabs.includes(parts[0])) return { type: "tab", tab: parts[0] };
    return { type: "tab", tab: "now" };
  }

  function notificationTargetRoute(notification) {
    if (notification?.kind !== "agent") return null;
    if (!["active", "archived"].includes(String(notification.target_state || ""))) return null;
    const key = String(notification.agent_key || "").trim();
    return key ? { type: "agent", key } : null;
  }

  function parseSimpleAgentRoute(parts) {
    if (parts[0] !== "agent" || !parts[1]) return null;

    const descriptor = AGENT_SIMPLE_ROUTES.find((candidate) => candidate.segment === parts[2]);
    if (!descriptor) return null;
    return {
      type: descriptor.type,
      ...(descriptor.mode ? { mode: descriptor.mode } : {}),
      key: parts[1],
    };
  }

  function parsedHashRoute(hash) {
    const text = String(hash || "").replace(/^#/, "");
    const [path, query = ""] = text.split("?", 2);
    return {
      parts: path.split("/").filter(Boolean).map(decodeURIComponent),
      params: new URLSearchParams(query),
    };
  }

  function parseBackToRoute(value) {
    const text = String(value || "").replace(/^#/, "");
    const parts = text.split("/").filter(Boolean).map(decodeURIComponent);
    if (parts[0] === "agent" && parts[1]) return { type: "agent", key: parts.slice(1).join("/") };
    return null;
  }

  function normalizeDiffScope(value) {
    const scope = String(value || "").trim();
    return ["worktree", "staged", "all"].includes(scope) ? scope : "worktree";
  }

  function routeHash(route) {
    if (route.type === "agentCreate") return `#agent-create/${encodeURIComponent(route.id)}`;
    if (route.type === "agent") return `#agent/${encodeURIComponent(route.key)}`;
    if (route.type === "agentSummary") {
      const suffix = route.summaryId ? `/${encodeURIComponent(route.summaryId)}` : "";
      return `#agent/${encodeURIComponent(route.key)}/summary${suffix}`;
    }
    if (route.type === "agentPullRequests") {
      const suffix = route.pullRequestId ? `/${encodeURIComponent(route.pullRequestId)}` : "";
      const query = route.diffFile != null ? `?file=${encodeURIComponent(route.diffFile)}&snapshot=${encodeURIComponent(route.diffSnapshot)}` : "";
      return `#agent/${encodeURIComponent(route.key)}/pr-diffs${suffix}${query}`;
    }
    const simpleAgentHash = simpleAgentRouteValue(route, (descriptor) =>
      `#agent/${encodeURIComponent(route.key)}/${descriptor.segment}`);
    if (simpleAgentHash) return simpleAgentHash;
    if (route.type === "agentForm" && route.mode === "create") {
      return `#project/${encodeURIComponent(route.projectKey)}/agent/new`;
    }
    if (route.type === "agentAttachment") {
      return `#agent/${encodeURIComponent(route.key)}/attachment/${encodeURIComponent(route.attachmentId)}`;
    }
    if (route.type === "attachment") return `#attachment/${encodeURIComponent(route.id)}`;
    if (route.type === "notification") return `#notification/${encodeURIComponent(route.id)}`;
    if (route.type === "projectWorkspace") {
      const params = new URLSearchParams();
      if (route.path) params.set("path", route.path);
      if (route.file) params.set("file", route.file);
      const query = params.toString();
      return `#project/${encodeURIComponent(route.key)}/files${query ? `?${query}` : ""}`;
    }
    if (route.type === "projectDiff") {
      const params = new URLSearchParams();
      params.set("scope", normalizeDiffScope(route.scope));
      const backTo = backRouteValue(route.backTo);
      if (backTo) params.set("back_to", backTo);
      return `#project/${encodeURIComponent(route.key)}/diff?${params.toString()}`;
    }
    if (route.type === "projectForm" && route.mode === "create") return "#projects/new";
    if (route.type === "projectForm") return `#project/${encodeURIComponent(route.key)}/edit`;
    if (route.type === "project") {
      return `#project/${encodeURIComponent(route.key)}${routeBackQuery(route)}`;
    }
    if (route.type === "guard") {
      return `#project/${encodeURIComponent(route.key)}/action/${encodeURIComponent(route.action)}`;
    }
    if (route.type === "scheduleForm" && route.mode === "create") {
      const params = new URLSearchParams();
      if (route.projectKey) params.set("project", route.projectKey);
      const query = params.toString();
      return `#schedule/new${query ? `?${query}` : ""}`;
    }
    if (route.type === "scheduleForm" && route.mode === "edit") return `#schedule/${encodeURIComponent(route.key)}/edit`;
    if (route.type === "scheduleMessage") return `#schedule/${encodeURIComponent(route.key)}/message`;
    if (route.type === "hiddenSettings") return "#settings/hidden";
    return `#${route.tab}`;
  }

  function simpleAgentRouteValue(route, build) {
    const descriptor = AGENT_SIMPLE_ROUTES.find((candidate) =>
      candidate.type === route.type && (!candidate.mode || candidate.mode === route.mode));
    return descriptor ? build(descriptor) : "";
  }

  function routeBackQuery(route) {
    const value = backRouteValue(route.backTo);
    return value ? `?back_to=${encodeURIComponent(value)}` : "";
  }

  function backRouteValue(route) {
    if (route?.type === "agent" && route.key) return `agent/${route.key}`;
    return "";
  }

  function routeStateKey(route) {
    if (route.type === "agentCreate") return `agent-create:${route.id}`;
    if (route.type === "agent") return `agent:${route.key}`;
    if (route.type === "agentSummary") return `agent-summary:${route.key}:${route.summaryId || ""}`;
    if (route.type === "agentAttachment") return `agent-attachment:${route.key}:${route.attachmentId}`;
    if (route.type === "agentPullRequests") return `agent-pull-requests:${route.key}:${route.pullRequestId || ""}${route.diffFile != null ? `:${route.diffSnapshot}:${route.diffFile}` : ""}`;
    if (route.type === "attachment") return `attachment:${route.id}`;
    if (route.type === "notification") return `notification:${route.id}`;
    if (route.type === "agentForm" && route.mode === "create") return `agent-form:create:${route.projectKey}`;
    const simpleAgentState = simpleAgentRouteValue(route, (descriptor) => `${descriptor.statePrefix}:${route.key}`);
    if (simpleAgentState) return simpleAgentState;
    if (route.type === "projectForm") return route.mode === "create" ? "project-create-form" : `project-form:${route.key}`;
    if (route.type === "project") return `project:${route.key}`;
    if (route.type === "projectWorkspace") return `project-workspace:${route.key}:${route.path || ""}:${route.file || ""}`;
    if (route.type === "projectDiff") return `project-diff:${route.key}:${normalizeDiffScope(route.scope)}:${backRouteValue(route.backTo)}`;
    if (route.type === "guard") return `guard:${route.key}:${route.action}`;
    if (route.type === "scheduleForm" && route.mode === "create") return `schedule-form:create:${route.projectKey || ""}`;
    if (route.type === "scheduleForm" && route.mode === "edit") return `schedule-form:edit:${route.key}`;
    if (route.type === "scheduleMessage") return `schedule-message:${route.key}`;
    if (route.type === "hiddenSettings") return "settings:hidden";
    return `tab:${route.tab}`;
  }

  function shouldPreserveControl(control, active) {
    if (control.type === "file") return false;
    if (control === active) return true;
    if (control.type === "checkbox" || control.type === "radio") {
      return control.checked !== control.defaultChecked;
    }
    return control.value !== control.defaultValue;
  }

  function elementStateKey(element, index) {
    if (element.dataset.stateKey) return element.dataset.stateKey;
    if (element.id) return `id:${element.id}`;
    if (element.name) return `${element.tagName.toLowerCase()}:name:${element.name}`;
    if (element.tagName.toLowerCase() === "details") {
      const summary = element.querySelector("summary")?.textContent?.trim() || "";
      return `details:${summary}:${index}`;
    }
    return `${element.tagName.toLowerCase()}:${index}`;
  }

  function draftableTextControl(control, inputTypes) {
    if (control.disabled || control.type === "hidden") return false;
    if (control.tagName.toLowerCase() === "textarea") return true;
    if (control.tagName.toLowerCase() !== "input") return false;

    return inputTypes.has(String(control.type || "text").toLowerCase());
  }

  function controlState(control) {
    if (control.type === "checkbox" || control.type === "radio") {
      return { checked: control.checked };
    }
    return {
      value: control.value,
      selection: textSelectionFor(control),
      scroll: controlScrollFor(control),
    };
  }

  function restoreControlState(control, stored) {
    if (control.type === "checkbox" || control.type === "radio") {
      control.checked = !!stored.checked;
    } else if (Object.prototype.hasOwnProperty.call(stored, "value")) {
      control.value = stored.value;
      restoreTextSelection(control, stored.selection);
      restoreControlScroll(control, stored.scroll);
    }
  }

  function controlScrollFor(control) {
    return {
      top: Math.max(0, control.scrollTop || 0),
      left: Math.max(0, control.scrollLeft || 0),
    };
  }

  function restoreControlScroll(control, scroll) {
    if (!scroll) return;

    control.scrollTop = scroll.top || 0;
    control.scrollLeft = scroll.left || 0;
  }

  function textSelectionFor(control) {
    if (typeof control.selectionStart !== "number") return null;
    return {
      start: control.selectionStart,
      end: control.selectionEnd ?? control.selectionStart,
    };
  }

  function restoreTextSelection(control, selection) {
    if (!selection || typeof control.setSelectionRange !== "function") return;

    const start = Math.min(selection.start, control.value.length);
    const end = Math.min(selection.end, control.value.length);
    control.setSelectionRange(start, end);
  }

  function safeLocalStorageGet(key) {
    try {
      return localStorage.getItem(key);
    } catch (_error) {
      return null;
    }
  }

  function safeLocalStorageSet(key, value) {
    try {
      localStorage.setItem(key, value);
    } catch (_error) {
      return false;
    }
    return true;
  }

  function safeLocalStorageRemove(key) {
    try {
      localStorage.removeItem(key);
    } catch (_error) {
      return false;
    }
    return true;
  }

  function markdownHeadingSlug(text) {
    return String(text || "")
      .trim()
      .toLowerCase()
      .normalize("NFKD")
      .replace(/[^\p{Letter}\p{Number}\s-]/gu, "")
      .replace(/\s/g, "-");
  }

  function decodeHashFragment(value) {
    try {
      return decodeURIComponent(value);
    } catch (_error) {
      return value;
    }
  }

  function attachmentId(attachment) {
    return String(attachment?.id || "").trim();
  }

  function attachmentKind(attachment) {
    const type = String(attachment?.type || "").trim().toLowerCase();
    if (type === "file" || type === "link") return type;

    const target = String(attachment?.url || attachment?.path || "").trim();
    if (/^https?:\/\//i.test(target)) return "link";

    const legacyKind = String(attachment?.kind || "").trim().toLowerCase();
    return legacyKind === "link" ? "link" : "file";
  }

  function attachmentKindLabel(kind) {
    if (kind === "file") return "file";
    return "link";
  }

  function attachmentHref(attachment) {
    const target = attachmentTarget(attachment);
    if (attachmentKind(attachment) !== "link") {
      const id = attachmentId(attachment);
      if (!id) return "";

      const agentKey = String(attachment?.agent_key || "").trim();
      return agentKey ? routeHash({ type: "agentAttachment", key: agentKey, attachmentId: id }) : routeHash({ type: "attachment", id });
    }

    return /^https?:\/\//i.test(target) ? target : "";
  }

  function attachmentTarget(attachment) {
    return String(attachmentKind(attachment) === "link" ? attachment?.url || "" : attachment?.path || attachment?.url || "").trim();
  }

  function attachmentTargetForMatch(attachment) {
    const direct = attachmentTarget(attachment);
    if (direct) return normalizeAttachmentTargetForMatch(direct);
    if (attachmentKind(attachment) === "link") {
      return normalizeAttachmentTargetForMatch(attachment?.path || attachment?.url || "");
    }
    return "";
  }

  function normalizeAttachmentTargetForMatch(value) {
    return String(value || "")
      .trim()
      .replace(/\/+$/, "");
  }

  function attachmentTargetsMatch(left, right) {
    const leftTarget = normalizeAttachmentTargetForMatch(left);
    const rightTarget = normalizeAttachmentTargetForMatch(right);
    if (!leftTarget || !rightTarget) return false;
    if (leftTarget === rightTarget) return true;

    const leftLower = leftTarget.toLowerCase();
    const rightLower = rightTarget.toLowerCase();
    if (leftLower === rightLower) return true;
    return leftLower.endsWith(`/${rightLower}`) || rightLower.endsWith(`/${leftLower}`);
  }

  function attachmentBlobPath(id, options = {}) {
    const path = `/attachments/${encodeURIComponent(id)}/blob`;
    return options.cacheBust ? `${path}?v=${Date.now()}` : path;
  }

  function attachmentContentVersion(attachment) {
    const timestamp = Date.parse(String(attachment?.content_mtime || ""));
    return Number.isNaN(timestamp) ? 0 : timestamp;
  }

  function attachmentTargetLabel(target) {
    if (!target) return "";

    try {
      const url = new URL(target);
      return `${url.host}${url.pathname}`.replace(/\/$/, "");
    } catch (_error) {
      return target;
    }
  }

  function conversationLoading(conversation, fetching = false) {
    return !conversation?.loaded || conversation.loading === true || fetching === true;
  }

  function stableConversationValue(value) {
    if (Array.isArray(value)) return value.map(stableConversationValue);
    if (!value || typeof value !== "object") return value;
    return Object.keys(value).sort().reduce((result, key) => {
      result[key] = stableConversationValue(value[key]);
      return result;
    }, {});
  }

  // A run can amend an existing block without assigning it a new ID. Include
  // the stable ID and rendered fields in the snapshot identity so amendments
  // are staged instead of being mistaken for an unchanged conversation.
  function conversationBlockIdentity(block) {
    const metadata = block?.metadata || {};
    const id = block?.id || block?.event_id || metadata.id || metadata.event_id;
    return JSON.stringify([
      id || "",
      block?.kind || "",
      block?.role || "",
      block?.tool_name || "",
      block?.created_at || metadata.created_at || "",
      block?.content || "",
      stableConversationValue(metadata),
    ]);
  }

  function conversationBlocksMatch(left, right) {
    if (!Array.isArray(left) || !Array.isArray(right) || left.length !== right.length) return false;
    return left.every((block, index) => conversationBlockIdentity(block) === conversationBlockIdentity(right[index]));
  }

  // Stretch a poll interval when the last request was slow, capped at 4x.
  function slowPollDelay(baseMs, lastDurationMs, slowMs = 1500) {
    if (!(lastDurationMs > slowMs)) return baseMs;
    return baseMs * Math.min(4, Math.ceil(lastDurationMs / slowMs));
  }

  function conversationSnapshotRequestMode(conversation, agentRevision, options = {}) {
    if (options.manual === true || !conversation?.loaded) return "snapshot";
    if (!options.force && (conversation.agentRevision ?? conversation.revision) === agentRevision && !conversation.loading && !conversation.error) return "none";
    return "metadata";
  }

  // Entering a Conversation should always reveal its newest message. After
  // that first view, retain an intentional move into older history when new
  // content arrives in the background.
  function shouldAutoScrollConversation({ marker, previousMarker, entered = false, atBottom = true } = {}) {
    if (marker === null || marker === undefined) return false;
    if (entered || previousMarker === undefined) return true;
    return marker !== previousMarker && atBottom;
  }

  function agentSucceeded(agent) {
    if (agent?.last_result) return agent.last_result === "success";
    return ["succeeded", "success"].includes(String(agent?.status || ""));
  }

  function conversationMarkerState(agent, blocks, { loading = false, unavailable = false } = {}) {
    if (!agent || loading || unavailable || agent.awaiting_input || agent.blocked) return null;
    const runId = String(agent.current_run_id || "");
    if (agent.running === true && agent.status === "running" && runId) {
      return { mode: "running", key: `${agent.key}:${runId}:running`, label: "Agent is working" };
    }
    if (agent.running || agent.status !== "succeeded" || agent.last_result !== "success" ||
        agent.last_exit_code !== 0 || !agent.finished_at || !runId) return null;
    const tail = Array.isArray(blocks) ? blocks[blocks.length - 1] : null;
    if (tail?.kind !== "run_summary" || !String(tail.content || "").trim() ||
        tail.metadata?.status !== "success" || tail.metadata?.run_id !== runId) return null;
    return { mode: "complete", key: `${agent.key}:${runId}:complete`, label: "You have reached the end." };
  }

  function shouldOpenSucceededAgentSummary(previous, next, routeType) {
    if (routeType !== "agent" || !previous || !next) return false;
    if (previous.scheduled || next.scheduled || previous.schedule_key || next.schedule_key) return false;
    return !agentSucceeded(previous) && agentSucceeded(next);
  }

  function summaryFreshness(blocks, summaryId, pendingUpdate = null) {
    const conversation = Array.isArray(blocks) ? blocks : [];
    const id = String(summaryId || "");
    const summaryIndex = id ? conversation.findIndex((block) => (
      block?.kind === "run_summary" && String(block?.metadata?.summary_id || block?.created_at || "") === id
    )) : -1;
    const laterBlocks = summaryIndex >= 0 ? conversation.slice(summaryIndex + 1) : [];
    const newerSummary = laterBlocks.filter((block) => block?.kind === "run_summary").at(-1);
    const pending = Boolean(pendingUpdate);
    const unseenCount = Number(pendingUpdate?.unseenCount ?? pendingUpdate?.unseen?.length ?? 0);

    return {
      stale: pending || laterBlocks.length > 0,
      loading: pendingUpdate?.loading === true,
      unseenCount: Number.isFinite(unseenCount) ? Math.max(0, unseenCount) : 0,
      newerSummaryId: String(newerSummary?.metadata?.summary_id || newerSummary?.created_at || ""),
    };
  }

  function unseenConversationBlocks(rendered, incoming) {
    const seen = new Map();
    (Array.isArray(rendered) ? rendered : []).forEach((block) => {
      const identity = conversationBlockIdentity(block);
      seen.set(identity, (seen.get(identity) || 0) + 1);
    });
    return (Array.isArray(incoming) ? incoming : []).filter((block) => {
      const identity = conversationBlockIdentity(block);
      const remaining = seen.get(identity) || 0;
      if (remaining > 0) {
        seen.set(identity, remaining - 1);
        return false;
      }
      return true;
    });
  }

  function pendingConversationBlockAcknowledged(pending, serverBlocks) {
    const pendingId = String(pending?.client_request_id || "");
    return (Array.isArray(serverBlocks) ? serverBlocks : []).some((block) => {
      const metadata = block?.metadata || {};
      const serverIds = [block?.client_request_id, metadata.client_request_id, metadata.inquiry_intent_id]
        .filter(Boolean)
        .map(String);
      if (pendingId) return serverIds.includes(pendingId);
      if (String(pending?.kind || "") !== String(block?.kind || "") ||
          String(pending?.role || "") !== String(block?.role || "") ||
          String(pending?.content || "") !== String(block?.content || "")) return false;

      const pendingTime = Date.parse(String(pending?.created_at || ""));
      const serverTime = Date.parse(String(block?.created_at || metadata.created_at || ""));
      // Legacy agent sends do not have a request ID. A nearby equal message is
      // the server acknowledgement; an older repeated prompt remains distinct.
      return Number.isFinite(pendingTime) && Number.isFinite(serverTime) && Math.abs(pendingTime - serverTime) <= 120_000;
    });
  }

  const PULL_REQUEST_CONTEXT_OPEN = "[TYCHO_PR_DIFF_CONTEXT]";
  const PULL_REQUEST_CONTEXT_CLOSE = "[/TYCHO_PR_DIFF_CONTEXT]";
  const PULL_REQUEST_CONTEXT_COMMENT = "Comment on this range:\n";

  function parsePullRequestContextMessage(value) {
    const content = String(value || "");
    if (!content.includes(PULL_REQUEST_CONTEXT_OPEN)) return null;

    const segments = [];
    let cursor = 0;
    while (cursor < content.length) {
      const start = content.indexOf(PULL_REQUEST_CONTEXT_OPEN, cursor);
      if (start < 0) {
        const trailing = content.slice(cursor);
        if (trailing) segments.push({ type: "text", text: trailing });
        break;
      }

      const prefix = content.slice(cursor, start);
      if (prefix) segments.push({ type: "text", text: prefix });
      const payloadStart = start + PULL_REQUEST_CONTEXT_OPEN.length;
      if (content[payloadStart] !== "\n") return null;
      const closeStart = content.indexOf(`\n${PULL_REQUEST_CONTEXT_CLOSE}`, payloadStart + 1);
      if (closeStart < 0) return null;

      let payload;
      try {
        payload = JSON.parse(content.slice(payloadStart + 1, closeStart));
      } catch (_error) {
        return null;
      }
      if (!validPullRequestContextPayload(payload)) return null;

      cursor = closeStart + PULL_REQUEST_CONTEXT_CLOSE.length + 1;
      let comment = "";
      if (content.startsWith(`\n${PULL_REQUEST_CONTEXT_COMMENT}`, cursor)) {
        const commentStart = cursor + PULL_REQUEST_CONTEXT_COMMENT.length + 1;
        const nextContext = content.indexOf(`\n${PULL_REQUEST_CONTEXT_OPEN}`, commentStart);
        comment = content.slice(commentStart, nextContext < 0 ? content.length : nextContext);
        cursor = nextContext < 0 ? content.length : nextContext + 1;
      } else if (content.startsWith(`\n${PULL_REQUEST_CONTEXT_OPEN}`, cursor)) {
        cursor += 1;
      } else if (cursor < content.length) {
        return null;
      }
      segments.push({ type: "pull_request_context", payload, comment });
    }

    return segments.some((segment) => segment.type === "pull_request_context") ? segments : null;
  }

  function validPullRequestContextPayload(payload) {
    if (!plainObject(payload) || !plainObject(payload.identity) || !Array.isArray(payload.lines) || !payload.lines.length) {
      return false;
    }

    const identity = payload.identity;
    if (!validPullRequestUrl(identity.url) || !nonEmptyString(identity.repository) ||
        !Number.isInteger(identity.number) || identity.number < 1) return false;
    if (!identityFieldsMatchUrl(identity)) return false;
    if (["snapshot_id", "base_sha", "head_sha"].some((key) =>
      identity[key] !== undefined && !nonEmptyString(identity[key]))) return false;
    if (payload.omitted_lines !== undefined &&
        (!Number.isInteger(payload.omitted_lines) || payload.omitted_lines < 1)) return false;
    if (payload.snapshot_truncated !== undefined && payload.snapshot_truncated !== true) return false;

    return payload.lines.every(validPullRequestContextLine);
  }

  function validPullRequestContextLine(line) {
    if (!plainObject(line) || !nonEmptyString(line.path) || typeof line.content !== "string") return false;
    if (line.old_path !== undefined && !nonEmptyString(line.old_path)) return false;
    if (!["left", "right", "both"].includes(line.side) ||
        !["added", "removed", "context"].includes(line.kind)) return false;
    if (line.old_number !== undefined && (!Number.isInteger(line.old_number) || line.old_number < 1)) return false;
    if (line.new_number !== undefined && (!Number.isInteger(line.new_number) || line.new_number < 1)) return false;
    if (line.kind === "added") return line.side === "right" && line.new_number !== undefined;
    if (line.kind === "removed") return line.side === "left" && line.old_number !== undefined;
    return line.side === "both" && (line.old_number !== undefined || line.new_number !== undefined);
  }

  function validPullRequestUrl(value) {
    return /^https:\/\/github\.com\/[^/?#]+\/[^/?#]+\/pull\/[1-9]\d*$/.test(String(value || ""));
  }

  function identityFieldsMatchUrl(identity) {
    const match = String(identity.url).match(/^https:\/\/github\.com\/([^/?#]+)\/([^/?#]+)\/pull\/([1-9]\d*)$/);
    return Boolean(match) && `${match[1]}/${match[2]}` === identity.repository && Number(match[3]) === identity.number;
  }

  function plainObject(value) {
    return Boolean(value) && typeof value === "object" && !Array.isArray(value);
  }

  function nonEmptyString(value) {
    return typeof value === "string" && value.trim().length > 0;
  }

  function agentComposerState(agent) {
    if (agent?.latest_inquiry) return "inquiry";
    if (agent?.suspended_inquiry) return "composer";
    if (agent && Object.hasOwn(agent, "latest_inquiry")) return "composer";
    if (agent?.awaiting_input) return "inquiry-loading";
    return "composer";
  }

  function compareAgentStateRevision(left, right) {
    const a = left?.state_revision, b = right?.state_revision;
    if (typeof a !== "string" || typeof b !== "string" || !/^\d+$/.test(a) || !/^\d+$/.test(b)) return 0;
    const difference = BigInt(a) - BigInt(b);
    return difference > 0n ? 1 : difference < 0n ? -1 : 0;
  }

  function reconcileAgentDetail(detail, catalogAgent) {
    if (!detail) return catalogAgent || null;
    if (!catalogAgent || compareAgentStateRevision(detail, catalogAgent) > 0) return detail;

    const revisionChanged = Boolean(
      detail.revision && catalogAgent.revision && detail.revision !== catalogAgent.revision
    );
    return {
      ...detail,
      ...catalogAgent,
      ...(revisionChanged || inquiryResolved(detail, catalogAgent) ? { detail_stale: true } : {}),
    };
  }

  function reconcileAgentDetailRead(detail, catalogBefore, catalog) {
    if (!catalog || detail.archived) return detail;

    // The content revision can advance when memory, attachments, or logs change.
    // Only the revision of the captured store record can order lifecycle values.
    const order = compareAgentStateRevision(detail, catalog);
    if (order > 0) return detail;

    const older = order < 0;
    const observed = older ? catalog : {};
    if (!older && catalog !== catalogBefore) {
      // Fallback activity and older peers can report a change without a new revision.
      // Apply only overlapping fields observed to change while this read was pending.
      for (const [field, value] of Object.entries(catalog)) {
        if (Object.hasOwn(detail, field) &&
            JSON.stringify(value) !== JSON.stringify(catalogBefore?.[field]) &&
            JSON.stringify(value) !== JSON.stringify(detail[field])) observed[field] = value;
      }
    }
    if (!Object.keys(observed).length) return detail;

    const merged = { ...detail, ...observed, detail_stale: true };
    if (inquiryResolved(detail, observed)) merged.latest_inquiry = null;
    return merged;
  }

  // A cached inquiry is stale once the server reports the agent is no longer awaiting input.
  function inquiryResolved(detail, activity) {
    return Boolean(detail?.latest_inquiry) && activity?.awaiting_input === false;
  }

  function mergeActivityServers(servers, peerResults) {
    const peersByKey = new Map(
      (Array.isArray(peerResults) ? peerResults : []).filter(Boolean).map((peer) => [peer.serverKey, peer])
    );
    return (Array.isArray(servers) ? servers : []).map((server) => {
      const peer = peersByKey.get(server.key);
      if (!peer) return server;
      if (peer.failed) {
        return {
          ...server,
          ready: false,
          activity_error: peer.error || "Activity temporarily unavailable",
          activity_status: peer.status || 0,
          activity_retry_after_ms: peer.retryAfterMs || 0,
        };
      }
      return {
        ...server,
        ready: peer.ready,
        agents: peer.agents,
        activity_error: null,
        activity_status: null,
        activity_retry_after_ms: null,
      };
    });
  }

  function activityFetchFailure(error) {
    if (error?.name === "AbortError" || error?.code === "ABORT_ERR") return false;

    const status = Number(error?.status) || 0;
    return status >= 500 && !String(error?.message || "").includes("rejected broker credentials");
  }

  function nextActivityPollingFailure(previous, error, threshold = 3) {
    if (!activityFetchFailure(error)) return previous || null;

    const failures = (Number(previous?.failures) || 0) + 1;
    return {
      failures,
      status: Number(error?.status) || 0,
      stopped: failures >= threshold,
    };
  }

  function shouldPollServerActivity(failure, options = {}) {
    return options.manual === true || !failure?.stopped;
  }

  function clearActivityPollingFailure(failures, serverKey) {
    failures?.delete?.(serverKey);
  }

  global.TychoRemoteHelpers = Object.freeze({
    agentComposerState,
    agentActivityTimestamp,
    agentScheduleStatusClass,
    agentSearchMatch,
    activityFetchFailure,
    agentSortUsesProjectGroups,
    attachmentBlobPath,
    attachmentContentVersion,
    attachmentHref,
    attachmentId,
    attachmentKind,
    attachmentKindLabel,
    attachmentTarget,
    attachmentTargetForMatch,
    attachmentTargetLabel,
    attachmentTargetsMatch,
    backRouteValue,
    clearActivityPollingFailure,
    compareAgentsBySort,
    compareDisplayText,
    compareQuickSwitchAgents,
    groupAgentsByDelegation,
    switcherDelegationEntries,
    conversationBlockIdentity,
    conversationBlocksMatch,
    conversationLoading,
    conversationMarkerState,
    conversationSnapshotRequestMode,
    slowPollDelay,
    controlState,
    currentAgentSortOption,
    decodeHashFragment,
    draftableTextControl,
    elementStateKey,
    markdownHeadingSlug,
    highlightSearchParts,
    mergeActivityServers,
    nextActivityPollingFailure,
    notificationTargetRoute,
    normalizeAttachmentTargetForMatch,
    normalizeDiffScope,
    normalizeAgentSort,
    pendingConversationBlockAcknowledged,
    parsePullRequestContextMessage,
    parseRoute,
    projectSearchMatch,
    rankMatchingAgents,
    inquiryResolved,
    compareAgentStateRevision,
    reconcileAgentDetail,
    reconcileAgentDetailRead,
    routeHash,
    routeStateKey,
    restoreControlState,
    restoreTextSelection,
    safeLocalStorageGet,
    safeLocalStorageRemove,
    safeLocalStorageSet,
    shouldPreserveControl,
    shouldAutoScrollConversation,
    shouldPollServerActivity,
    shouldOpenSucceededAgentSummary,
    summaryFreshness,
    visibleSummaryDelegatedActions,
    stableConversationValue,
    textSelectionFor,
    unseenConversationBlocks,
  });
})(window);
