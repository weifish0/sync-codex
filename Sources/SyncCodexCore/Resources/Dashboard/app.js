const pairingParameters = new URLSearchParams(window.location.hash.replace(/^#/, ""));
const pairedCapability = pairingParameters.get("capability");
if (pairedCapability?.startsWith("scx_")) {
  window.sessionStorage.setItem("sync-codex-capability", pairedCapability);
  window.history.replaceState(null, "", `${window.location.pathname}${window.location.search}`);
}

const state = {
  snapshot: null,
  toastTimer: null,
  capability: window.sessionStorage.getItem("sync-codex-capability"),
};

const elements = {
  indexedTime: document.querySelector("#indexed-time"),
  refreshButton: document.querySelector("#refresh-button"),
  searchForm: document.querySelector("#search-form"),
  searchInput: document.querySelector("#search-input"),
  searchResults: document.querySelector("#search-results"),
  searchResultList: document.querySelector("#search-result-list"),
  closeSearch: document.querySelector("#close-search"),
  healthIcon: document.querySelector("#health-icon"),
  healthTitle: document.querySelector("#health-title"),
  healthSummary: document.querySelector("#health-summary"),
  deviceTrack: document.querySelector("#device-track"),
  issueSummary: document.querySelector("#issue-summary"),
  threadCount: document.querySelector("#thread-count"),
  threadList: document.querySelector("#thread-list"),
  projectCount: document.querySelector("#project-count"),
  projectList: document.querySelector("#project-list"),
  handoffList: document.querySelector("#handoff-list"),
  toast: document.querySelector("#toast"),
};

function svgIcon(id, className = "") {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  if (className) svg.setAttribute("class", className);
  svg.setAttribute("aria-hidden", "true");
  const use = document.createElementNS("http://www.w3.org/2000/svg", "use");
  use.setAttribute("href", `#${id}`);
  svg.append(use);
  return svg;
}

function relativeDate(value, short = false) {
  const date = new Date(value);
  const seconds = Math.round((date.getTime() - Date.now()) / 1000);
  const absolute = Math.abs(seconds);
  if (absolute < 60) return "just now";
  const formatter = new Intl.RelativeTimeFormat("en", { numeric: "auto", style: short ? "narrow" : "long" });
  if (absolute < 3600) return formatter.format(Math.round(seconds / 60), "minute");
  if (absolute < 86400) return formatter.format(Math.round(seconds / 3600), "hour");
  if (absolute < 604800) return formatter.format(Math.round(seconds / 86400), "day");
  return new Intl.DateTimeFormat("en", { month: "short", day: "numeric" }).format(date);
}

function projectLabel(identity) {
  try {
    const url = new URL(identity);
    return url.pathname.split("/").filter(Boolean).pop()?.replace(/\.git$/, "") || identity;
  } catch {
    return identity.split("/").filter(Boolean).pop() || identity;
  }
}

function showToast(message) {
  window.clearTimeout(state.toastTimer);
  elements.toast.textContent = message;
  elements.toast.hidden = false;
  state.toastTimer = window.setTimeout(() => { elements.toast.hidden = true; }, 3600);
}

async function requestJSON(path) {
  const headers = { Accept: "application/json" };
  if (state.capability) headers.Authorization = `Bearer ${state.capability}`;
  const response = await fetch(path, { headers, cache: "no-store" });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || `Request failed (${response.status})`);
  return data;
}

function renderDevices(devices) {
  elements.deviceTrack.replaceChildren();
  devices.forEach((device) => {
    const node = document.createElement("div");
    node.className = `device-node${device.issue ? " has-issue" : ""}`;
    const dot = document.createElement("span");
    dot.className = "device-node-dot";
    const name = document.createElement("span");
    name.textContent = device.name;
    const status = document.createElement("span");
    status.className = "device-state";
    status.textContent = `${device.kind === "local" ? "Local" : "SSH"} · ${device.state}`;
    node.append(dot, name, status);
    elements.deviceTrack.append(node);
  });
}

function renderHealth(snapshot) {
  elements.healthIcon.classList.toggle("has-issue", !snapshot.healthy);
  elements.healthTitle.textContent = snapshot.healthy ? "Hub is healthy" : "Hub needs attention";
  const deviceWord = snapshot.devices.length === 1 ? "device" : "devices";
  elements.healthSummary.textContent = `${snapshot.indexedThreads} threads indexed across ${snapshot.devices.length} ${deviceWord}`;
  elements.issueSummary.classList.toggle("has-issue", !snapshot.healthy);
  elements.issueSummary.lastElementChild.textContent = snapshot.healthy
    ? "No issues"
    : `${snapshot.issues.length} ${snapshot.issues.length === 1 ? "issue" : "issues"}`;
  elements.issueSummary.title = snapshot.issues.join("\n");
  renderDevices(snapshot.devices);
}

function renderThreads(snapshot) {
  elements.threadCount.textContent = `${snapshot.indexedThreads} indexed`;
  elements.threadList.replaceChildren();
  if (!snapshot.recentThreads.length) {
    const empty = document.createElement("div");
    empty.className = "thread-row";
    empty.textContent = "No indexed threads.";
    elements.threadList.append(empty);
    return;
  }
  snapshot.recentThreads.forEach((thread) => {
    const row = document.createElement("div");
    row.className = "thread-row";
    row.setAttribute("role", "row");
    row.title = `${thread.device} · ${thread.workingDirectory}`;
    const title = document.createElement("span");
    title.className = "thread-title";
    title.setAttribute("role", "cell");
    title.textContent = thread.title || "Untitled thread";
    const project = document.createElement("span");
    project.className = "thread-project";
    project.setAttribute("role", "cell");
    project.textContent = projectLabel(thread.projectIdentity);
    const date = document.createElement("time");
    date.className = "thread-date";
    date.setAttribute("role", "cell");
    date.dateTime = thread.updatedAt;
    date.textContent = relativeDate(thread.updatedAt);
    const mobileMeta = document.createElement("span");
    mobileMeta.className = "thread-mobile-meta";
    mobileMeta.textContent = `${projectLabel(thread.projectIdentity)} · ${relativeDate(thread.updatedAt, true)}`;
    row.append(title, project, date, svgIcon("icon-chevron", "thread-chevron"), mobileMeta);
    elements.threadList.append(row);
  });
}

function renderProjects(snapshot) {
  elements.projectCount.textContent = `${snapshot.projects.length} shown`;
  elements.projectList.replaceChildren();
  if (!snapshot.projects.length) {
    const empty = document.createElement("div");
    empty.className = "project-row";
    empty.textContent = "No projects indexed.";
    elements.projectList.append(empty);
    return;
  }
  snapshot.projects.forEach((project) => {
    const row = document.createElement("div");
    row.className = "project-row";
    const copy = document.createElement("div");
    const name = document.createElement("div");
    name.className = "project-name";
    name.textContent = project.name;
    const path = document.createElement("div");
    path.className = "project-path";
    path.textContent = `${project.path} · ${project.activeThreads + project.archivedThreads} threads`;
    copy.append(name, path);
    const status = document.createElement("span");
    status.className = "project-status";
    status.textContent = "Ready";
    row.append(svgIcon("icon-projects"), copy, status, svgIcon("icon-chevron", "project-chevron"));
    elements.projectList.append(row);
  });
}

function renderHandoffs(snapshot) {
  elements.handoffList.replaceChildren();
  if (!snapshot.recentHandoffs.length) {
    const empty = document.createElement("div");
    empty.className = "empty-state";
    const title = document.createElement("strong");
    title.textContent = "No handoffs yet";
    const detail = document.createElement("span");
    detail.textContent = "Completed transfers will appear here.";
    empty.append(svgIcon("icon-inbox"), title, detail);
    elements.handoffList.append(empty);
    return;
  }
  snapshot.recentHandoffs.forEach((handoff) => {
    const row = document.createElement("div");
    row.className = "handoff-row";
    const project = document.createElement("span");
    project.className = "handoff-project";
    project.textContent = projectLabel(handoff.projectIdentity);
    const route = document.createElement("span");
    route.className = "handoff-route";
    route.textContent = `${handoff.sourceDevice} → ${handoff.targetDevice}`;
    const status = document.createElement("span");
    status.className = `handoff-status ${handoff.status}`;
    status.textContent = handoff.status.replace(/([A-Z])/g, " $1");
    row.append(project, route, status);
    elements.handoffList.append(row);
  });
}

function renderSnapshot(snapshot) {
  state.snapshot = snapshot;
  elements.indexedTime.textContent = `Indexed ${relativeDate(snapshot.indexedAt, true)}`;
  elements.indexedTime.title = new Date(snapshot.indexedAt).toLocaleString();
  renderHealth(snapshot);
  renderThreads(snapshot);
  renderProjects(snapshot);
  renderHandoffs(snapshot);
}

async function loadSnapshot({ notify = false } = {}) {
  elements.refreshButton.classList.add("is-loading");
  elements.refreshButton.disabled = true;
  try {
    renderSnapshot(await requestJSON("/api/snapshot"));
    if (notify) showToast("Dashboard refreshed from the local index.");
  } catch (error) {
    elements.indexedTime.textContent = "Index unavailable";
    elements.healthTitle.textContent = "Dashboard unavailable";
    elements.healthSummary.textContent = error.message;
    showToast(error.message);
  } finally {
    elements.refreshButton.classList.remove("is-loading");
    elements.refreshButton.disabled = false;
  }
}

function renderSearch(report) {
  elements.searchResults.hidden = false;
  elements.searchResultList.replaceChildren();
  if (!report.matches.length) {
    const empty = document.createElement("div");
    empty.className = "search-result";
    empty.textContent = `No conversation matches for “${report.query}”.`;
    elements.searchResultList.append(empty);
  }
  report.matches.forEach((match) => {
    const result = document.createElement("article");
    result.className = "search-result";
    const heading = document.createElement("div");
    heading.className = "search-result-title";
    const title = document.createElement("span");
    title.textContent = match.title || "Untitled thread";
    const time = document.createElement("time");
    time.dateTime = match.updatedAt;
    time.textContent = relativeDate(match.updatedAt);
    heading.append(title, time);
    const meta = document.createElement("div");
    meta.className = "search-result-meta";
    meta.textContent = `${projectLabel(match.projectIdentity)} · ${match.device}${match.archived ? " · Archived" : ""}`;
    result.append(heading, meta);
    match.snippets.slice(0, 2).forEach((snippet) => {
      const text = document.createElement("p");
      text.className = "search-snippet";
      text.textContent = snippet;
      result.append(text);
    });
    elements.searchResultList.append(result);
  });
  if (report.issues.length) showToast(report.issues.map((issue) => `${issue.device}: ${issue.message}`).join(" · "));
}

elements.refreshButton.addEventListener("click", () => loadSnapshot({ notify: true }));
elements.searchInput.addEventListener("keydown", (event) => {
  if (event.key === "Enter") {
    event.preventDefault();
    elements.searchForm.requestSubmit();
  }
});
elements.searchForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  const query = elements.searchInput.value.trim();
  if (!query) return;
  elements.searchInput.disabled = true;
  try {
    renderSearch(await requestJSON(`/api/search?q=${encodeURIComponent(query)}`));
  } catch (error) {
    showToast(error.message);
  } finally {
    elements.searchInput.disabled = false;
    elements.searchInput.focus();
  }
});
elements.closeSearch.addEventListener("click", () => {
  elements.searchResults.hidden = true;
  elements.searchResultList.replaceChildren();
  elements.searchInput.value = "";
  elements.searchInput.focus();
});

document.querySelectorAll(".nav-item, .mobile-nav-item").forEach((item) => {
  item.addEventListener("click", () => {
    const selector = item.classList.contains("mobile-nav-item") ? ".mobile-nav-item" : ".nav-item";
    document.querySelectorAll(selector).forEach((candidate) => candidate.classList.remove("is-selected"));
    item.classList.add("is-selected");
  });
});

loadSnapshot();
