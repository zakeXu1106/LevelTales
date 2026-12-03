"use strict";
const el = id => document.getElementById(id);
const login = el("login");
const editor = el("editor");
const template = el("template");
let token = "";
let role = "";
let cursor = "";
let revision;
let generation = 0;

function logout() {
  generation++;
  token = role = cursor = "";
  revision = undefined;
  for (const id of ["editor", "catalog", "operations", "logout"]) el(id).hidden = true;
  el("books").replaceChildren();
  el("records").replaceChildren();
  for (const form of document.forms) form.reset();
  login.hidden = false;
}
async function api(path, method = "GET", body, hash) {
  const current = generation;
  const headers = {Authorization: "Bearer " + token};
  if (body) headers["Content-Type"] = "application/json";
  if (hash) headers["If-Match"] = hash;
  const response = await fetch("/v1" + path, {
    method, headers, body: body && JSON.stringify(body), cache: "no-store", credentials: "omit", redirect: "error"
  });
  if (current !== generation) throw Error("会话已更换。");
  if (response.status === 401) { logout(); throw Error("会话已失效，请重新登录。"); }
  if (!response.ok) {
    const detail = await response.json().catch(() => ({}));
    throw Error(detail.code || detail.error?.code || ("HTTP " + response.status));
  }
  return response.status === 204 ? {} : response.json();
}
function event(node, name, action) {
  node.addEventListener(name, async e => {
    e.preventDefault();
    const button = e.submitter || (node.tagName === "BUTTON" ? node : null);
    if (button) button.disabled = true;
    el("status").textContent = "";
    try { await action(); } catch (error) { el("status").textContent = error.message; }
    finally { if (button) button.disabled = false; }
  });
}
function paragraph(parent, tag, text) {
  const node = document.createElement(tag);
  node.textContent = text;
  parent.append(node);
  return node;
}
function action(parent, name, fn) {
  event(paragraph(parent, "button", name), "click", fn);
}
event(login, "submit", async () => {
  token = login.elements.token.value.trim();
  login.elements.token.value = "";
  try {
    const session = await api("/session");
    role = session.role;
    if (!["admin_editor", "admin_reviewer", "admin_ops"].includes(role)) throw Error("需要运营人员会话。");
  } catch (error) { logout(); throw error; }
  login.hidden = true;
  el("logout").hidden = false;
  editor.hidden = role !== "admin_editor";
  el("catalog").hidden = role === "admin_ops";
  el("operations").hidden = role !== "admin_ops";
  if (role === "admin_editor") await categories();
  if (role === "admin_ops") await records("jobs"); else await catalog();
});
event(el("logout"), "click", async () => { try { await api("/sessions/current", "DELETE"); } finally { logout(); } });
async function categories() {
  const result = await api("/categories");
  const select = template.elements.categoryId;
  select.replaceChildren(new Option("未分类", ""));
  for (const item of result.items) select.add(new Option(item.name, item.id));
}
event(el("category"), "submit", async () => {
  const field = el("category").elements.name;
  await api("/admin/categories", "POST", {name: field.value.trim()});
  field.value = "";
  await categories();
});
event(el("license"), "submit", async () => {
  const f = el("license").elements;
  const data = await api("/admin/licenses", "POST", {
    holder: f.holder.value, source: f.source.value, regions: f.regions.value.toUpperCase().split(",").map(s => s.trim()),
    startsAt: Date.parse(f.starts.value)/1000, endsAt: Date.parse(f.ends.value)/1000,
    canNarrate: f.narrate.checked, canAdapt: f.adapt.checked
  });
  template.elements.licenseId.value = data.licenseId;
  el("status").textContent = "已登记授权 " + data.licenseId;
});
function edit(book) {
  revision = book;
  template.reset();
  const f = template.elements;
  f.licenseId.disabled = Boolean(book);
  f.categoryId.disabled = Boolean(book);
  el("editTitle").textContent = book ? "修订绘本草稿" : "新建绘本草稿";
  if (book) {
    for (const key of ["title", "language", "ageBand", "categoryId"]) f[key].value = book[key] || "";
    f.pages.value = book.pages.map(p => p.text).join("\n");
    template.scrollIntoView();
  }
}
event(el("resetEdit"), "click", () => edit());
event(template, "submit", async () => {
  const f = template.elements;
  const body = {title: f.title.value, language: f.language.value, ageBand: f.ageBand.value,
    pages: f.pages.value.split("\n").filter(s => s.trim()).map(text => ({text}))};
  if (!revision) {
    body.licenseId = f.licenseId.value.trim();
    if (f.categoryId.value) body.categoryId = f.categoryId.value;
  }
  await api(revision ? "/admin/templates/" + revision.bookId + "/versions" : "/admin/templates",
    "POST", body, revision?.contentHash);
  edit();
  await catalog();
  el("status").textContent = "草稿已保存，可交给审核人员。";
});
async function catalog(append = false) {
  const list = el("books");
  const data = await api("/admin/templates" + (append && cursor ? "?cursor=" + encodeURIComponent(cursor) : ""));
  if (!append) list.replaceChildren();
  for (const book of data.items) {
    const row = document.createElement("article");
    list.append(row);
    paragraph(row, "h2", book.title);
    paragraph(row, "p", [book.language, book.ageBand + " 月", "v" + book.version, book.status].join(" · "));
    if (book.license) paragraph(row, "p", book.license.holder + " · " + book.license.source);
    const pages = document.createElement("ol");
    row.append(pages);
    for (const page of book.pages) paragraph(pages, "li", page.text);
    if (role === "admin_editor") action(row, "编辑新版本", () => edit(book));
    if (role !== "admin_reviewer") continue;
    const perform = async (stage, body = {}) => {
      await api("/admin/versions/" + book.versionId + "/" + stage, "POST", body);
      await catalog();
    };
    if (book.status === "draft") {
      for (const [label, decision] of [["通过审核","approved"],["退回","rejected"]]) {
        action(row, label, () => perform("review", {decision, contentHash: book.contentHash}));
      }
    } else if (book.status === "reviewed") action(row, "加入本服务目录", () => perform("publish"));
    else if (book.status === "published") action(row, "从目录下架", () => perform("withdraw"));
  }
  cursor = data.nextCursor || "";
  el("moreBooks").hidden = !cursor;
  if (!list.childElementCount) paragraph(list, "p", "暂无模板。");
}
async function records(kind) {
  const data = await api("/admin/" + kind);
  const list = el("records");
  list.replaceChildren();
  for (const item of data[kind] || data.items || []) {
    const row = document.createElement("article");
    list.append(row);
    if (kind === "audit") {
      paragraph(row, "h2", item.action);
      paragraph(row, "p", new Date(item.recorded_at * 1000).toLocaleString() + " · " + item.object_id);
    } else {
      paragraph(row, "h2", item.kind + " · " + item.stage);
      paragraph(row, "p", [item.jobId, item.status, item.completed + "/" + item.total, item.error].filter(Boolean).join(" · "));
      const deletion = item.providerDeletion;
      if (deletion) {
        const result = deletion.status === "provider_model_deleted" ? "供应商模型删除已确认" : "供应商模型删除待确认";
        paragraph(row, "p", result + " · " + new Date(deletion.at * 1000).toLocaleString());
      }
      if (item.kind === "deletion" && item.retryable) action(row, "重试清理", async () => {
        await api("/admin/deletions/" + item.jobId + "/retry", "POST", {}); await records(kind);
      });
    }
  }
  if (!list.childElementCount) paragraph(list, "p", "暂无记录。");
}
for (const key of ["jobs","deletions","audit"]) event(el(key), "click", () => records(key));
event(el("loadCatalog"), "click", () => catalog());
event(el("moreBooks"), "click", () => catalog(true));


async function bookReports() {
  const result = await api("/admin/read-along-reports");
  const list = el("records");
  list.replaceChildren();
  if (!result.items.length) paragraph(list, "p", "暂无绘本举报。");
  const reasons = {inappropriate: "不适龄", illustration: "插图", audio: "旁白", other: "其他"};
  const states = {open: "待处理", reviewed: "已检查", referred: "已转交内容复审"};
  for (const report of result.items) {
    const row = document.createElement("article");
    list.append(row);
    paragraph(row, "h2", (reasons[report.reason] || "举报") + " · " + states[report.status]);
    paragraph(row, "p", "书目 " + report.bookId + " · 版本 " + report.versionId);
    if (report.status !== "reviewed") action(row, "标记已检查", async () => {
      await api("/admin/read-along-reports/" + report.id, "POST", {status: "reviewed"});
      await bookReports();
    });
    if (report.status === "open") action(row, "转交内容复审", async () => {
      await api("/admin/read-along-reports/" + report.id, "POST", {status: "referred"});
      await bookReports();
    });
  }
}
event(el("bookReports"), "click", bookReports);
