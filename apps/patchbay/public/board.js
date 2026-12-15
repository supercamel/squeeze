"use strict";

const $ = id => document.getElementById(id);
const states = {backlog: "Backlog", active: "In progress", done: "Done"};
const paths = {
  refresh: "M20 11a8 8 0 1 0-2 6M20 4v7h-7",
  lock: "M5 10h14v11H5zM8 10V7a4 4 0 1 1 8 0v3m-4 5v2",
  help: "M21.5 12a9.5 9.5 0 1 1-19 0 9.5 9.5 0 1 1 19 0M9 9a3 3 0 1 1 4 3c-1 .4-1 1-1 2m0 3v.1",
  plus: "M5 12h14M12 5v14",
  close: "M6 6l12 12M18 6 6 18",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0m-2 5 6 6",
  tag: "M3 4h9l9 9-8 8-10-10zM8 8h.1",
  signal: "M5 19v-4m7 4V9m7 10V4",
  board: "M3 4h18v16H3zM9 4v16m6 0V4",
  list: "M3 6h1m4 0h13M3 12h1m4 0h13M3 18h1m4 0h13",
  trash: "M3 6h18M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7",
  backlog: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0",
  active: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0 M12 7a5 5 0 0 1 0 10Z",
  done: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0 M8 12l3 3 5-6",
  bug: "M7 9h10v6a5 5 0 0 1-10 0zM9 9V7a3 3 0 0 1 6 0v2M3 7l4 3M3 14h4m-4 6 4-3M21 7l-4 3m4 4h-4m4 6-4-3M12 14v5",
  feature: "M12 2l3 7 7 3-7 3-3 7-3-7-7-3 7-3z",
  task: "M4 4h16v16H4zM8 12l3 3 5-6"
};
function icon(name, size = 17) {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  for (const [key, value] of Object.entries({
    viewBox: "0 0 24 24", width: size, height: size, fill: "none", stroke: "currentColor",
    "stroke-width": 2, "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": true
  })) svg.setAttribute(key, value);
  const level = ["low", "medium", "high"].indexOf(name);
  if (level >= 0) {
    for (let i = 0; i < 3; i++) {
      const bar = document.createElementNS(ns, "path");
      bar.setAttribute("d", "M" + (5 + 7*i) + " 20v-" + (5 + 5*i));
      bar.setAttribute("stroke-width", 4);
      if (level < i) bar.setAttribute("stroke", "#dfe0e8");
      svg.append(bar);
    }
  } else {
    const path = document.createElementNS(ns, "path");
    path.setAttribute("d", paths[name]);
    if (name === "backlog") path.setAttribute("stroke-dasharray", "3 4");
    svg.append(path);
  }
  return svg;
}
function node(tag, style, text = "") {
  const element = document.createElement(tag);
  element.className = style;
  element.textContent = text;
  return element;
}
document.querySelectorAll("[data-icon]").forEach(el => el.prepend(icon(el.dataset.icon)));

let rows = [], selected = null, dragging = null, key = "", busy = false, asList = false;
const number = id => "PB-" + String(id).padStart(3, "0");
function notice(text = "") {
  const target = $("editor").open ? $("problem") : $("message");
  target.hidden = !text;
  target.textContent = text;
}

async function request(method = "GET", row = null, body = null) {
  const headers = {};
  if (key) headers.Authorization = "Bearer " + key;
  if (row) headers["If-Match"] = '"' + row.revision + '"';
  if (body) headers["Content-Type"] = "application/json";
  const response = await fetch("/api/issues" + (row ? "/" + row.id : ""), {
    method, headers, body: body ? JSON.stringify(body) : null, cache: "no-store"
  });
  if (response.status === 403) {
    const attempted = Boolean(key);
    lock();
    throw new Error(attempted ? "Check the access key and try again." : "");
  }
  if (!response.ok) {
    const messages = {
      400: "Check the fields. Titles can use 160 UTF-8 bytes and descriptions 2,000.",
      409: "This board holds 100 issues. Delete an issue to make space.",
      412: "This issue has changed. Copy any edits, close this dialog and refresh the board.",
      413: "The issue is too large. Shorten the description."
    };
    throw new Error(messages[response.status] || "Request failed. Refresh the board and try again.");
  }
  if (response.status !== 204) return response.json();
}

async function run(action) {
  if (busy) return;
  busy = true;
  notice();
  const controls = ["save", "remove", "refresh", "lock", "new", "cancel"];
  controls.forEach(id => $(id).disabled = true);
  try {
    await action();
  } catch (error) {
    notice(error instanceof TypeError ? "Cannot reach Patchbay. Check the server and refresh." : error.message);
  } finally {
    busy = false;
    controls.forEach(id => $(id).disabled = false);
  }
}

function lock() {
  key = "";
  rows = [];
  selected = dragging = null;
  $("count").textContent = $("heading").textContent = "";
  $("issue").reset();
  $("editor").close();
  $("issues").replaceChildren();
  resetFilters();
  $("workspace").hidden = $("refresh").hidden = $("lock").hidden = true;
  $("unlock").hidden = false;
  $("mode").textContent = "Locked";
  $("mode").classList.remove("online");
  $("key").focus();
}
function reload() {
  return run(async () => {
    rows = await request();
    $("workspace").hidden = $("refresh").hidden = false;
    $("unlock").hidden = true;
    $("lock").hidden = !key;
    $("mode").textContent = key ? "Private board" : "Demo board";
    $("mode").classList.add("online");
    render();
  });
}

function card(row) {
  const el = node("button", "card");
  const code = node("span", "code", number(row.id));
  const title = node("span", "subject", row.title);
  const type = node("span", "chip " + row.kind.toLowerCase(), row.kind);
  type.prepend(icon(row.kind.toLowerCase(), 14));
  const level = node("span", "level " + row.priority.toLowerCase(), row.priority);
  level.prepend(icon(row.priority.toLowerCase(), 15));
  if (asList) {
    const state = node("span", "state " + row.status, states[row.status]);
    state.prepend(icon(row.status));
    el.append(code, title, type, level, state);
  } else {
    const top = node("span", "row");
    top.append(code, level);
    el.append(top, title, type);
    el.draggable = true;
    el.ondragstart = event => {
      dragging = row;
      event.dataTransfer.setData("text/plain", number(row.id));
      event.dataTransfer.effectAllowed = "move";
      el.classList.add("dragging");
    };
    el.ondragend = () => {
      el.classList.remove("dragging");
      dragging = null;
      document.querySelectorAll(".over").forEach(s => s.classList.remove("over"));
    };
  }
  el.onclick = () => edit(row);
  return el;
}

function column(status, items) {
  const el = node("section", "column");
  const header = node("h2", "row " + status, states[status]);
  const add = node("button", "plain");
  add.setAttribute("aria-label", "New issue in " + states[status]);
  add.append(icon("plus"));
  add.onclick = () => edit(null, status);
  header.prepend(icon(status, 19));
  header.append(node("span", "total", items.length), add);
  el.append(header, ...items.map(card));
  if (!items.length) el.append(node("p", "empty", "No issues here"));
  el.ondragover = event => {
    if (!dragging || busy) return;
    event.preventDefault();
    el.classList.add("over");
  };
  el.ondragleave = event => {
    if (!el.contains(event.relatedTarget)) el.classList.remove("over");
  };
  el.ondrop = event => {
    event.preventDefault();
    el.classList.remove("over");
    const row = dragging;
    dragging = null;
    if (!row || row.status === status) return;
    const {title, details, kind, priority} = row;
    save(row, {title, details, kind, priority, status});
  };
  return el;
}

function render() {
  const query = $("search").value.trim().toLowerCase();
  const kind = $("kind").value, priority = $("priority").value;
  const items = rows.filter(row =>
    (!kind || row.kind === kind) && (!priority || row.priority === priority) &&
    [number(row.id), row.title, row.details].some(value => value.toLowerCase().includes(query))
  );
  $("clear").hidden = !query && !kind && !priority;
  $("count").textContent = items.length === rows.length ? rows.length : items.length + " of " + rows.length;
  $("board").setAttribute("aria-pressed", !asList);
  $("list").setAttribute("aria-pressed", asList);
  $("issues").className = asList ? "rows" : "columns";
  const views = asList ? items.map(card) :
    Object.keys(states).map(state => column(state, items.filter(row => row.status === state)));
  $("issues").replaceChildren(...views);
  $("hint").textContent = !rows.length ? "Create your first issue to get started." :
    !items.length ? "No issues match your filters." : asList ? "Open an issue to edit it." :
    "Drag issues between columns or open an issue to edit it.";
}

function resetFilters() {
  $("search").value = $("kind").value = $("priority").value = "";
}
function edit(row = null, status = "backlog") {
  if (busy) return;
  selected = row;
  $("heading").textContent = row ? number(row.id) : "New issue";
  $("remove").hidden = !row;
  $("save").textContent = row ? "Save changes" : "Create issue";
  $("problem").hidden = true;
  $("issue").reset();
  $("issue").elements.status.value = status;
  if (row) for (const input of $("issue").elements) {
    if (input.name) input.value = row[input.name];
  }
  $("editor").showModal();
}
function save(row, body) {
  run(async () => {
    const changed = await request(row ? "PUT" : "POST", row, body);
    if (row) rows = rows.map(old => old.id === row.id ? changed : old);
    else { rows.unshift(changed); resetFilters(); }
    $("editor").close();
    render();
  });
}
$("issue").onsubmit = event => {
  event.preventDefault();
  const values = Object.fromEntries(new FormData(event.target));
  values.title = values.title.trim();
  if (!values.title) return notice("Enter a title.");
  save(selected, values);
};
$("remove").onclick = () => {
  if (!selected || !confirm("Delete " + number(selected.id) + "? This cannot be undone.")) return;
  run(async () => {
    await request("DELETE", selected);
    rows = rows.filter(row => row.id !== selected.id);
    $("editor").close();
    render();
  });
};
$("unlock").onsubmit = event => {
  event.preventDefault();
  if (busy) return;
  key = $("key").value;
  $("key").value = "";
  reload();
};
$("lock").onclick = () => { notice(); lock(); };
$("new").onclick = () => edit();
$("refresh").onclick = reload;
$("help").onclick = () => {
  $("aboutMode").textContent = $("lock").hidden && !$("workspace").hidden ?
    "This shared local demo resets when the server restarts. Keep private information out of it." :
    "A private board stores issues on this computer. Lock the board when you finish.";
  $("about").showModal();
};
$("editor").oncancel = event => { if (busy) event.preventDefault(); };
document.querySelectorAll(".close").forEach(button => {
  button.onclick = () => { if (!busy) button.closest("dialog").close(); };
});
$("search").oninput = $("kind").onchange = $("priority").onchange = render;
$("clear").onclick = () => { resetFilters(); render(); };
$("board").onclick = () => { asList = false; render(); };
$("list").onclick = () => { asList = true; render(); };
document.addEventListener("keydown", event => {
  if ($("workspace").hidden || document.querySelector("dialog[open]") || event.altKey ||
      event.ctrlKey || event.metaKey || event.target.matches("input,select,textarea")) return;
  if (event.key === "/") { event.preventDefault(); $("search").focus(); }
  if (event.key.toLowerCase() === "n") edit();
});
reload();
