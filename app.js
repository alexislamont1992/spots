(() => {
  "use strict";
  const CFG = window.SPOTS_CONFIG || {};
  const $ = (s) => document.querySelector(s);
  const esc = (v) => String(v ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const fmtDay = new Intl.DateTimeFormat(undefined, { weekday: "short", month: "short", day: "numeric" });
  const fmtTime = new Intl.DateTimeFormat(undefined, { hour: "numeric", minute: "2-digit" });

  const S = {
    sb: null, me: null, myName: "", myUser: "", anon: false, mode: "login",
    crews: [], members: {}, names: {}, handles: {}, plans: [], pm: [],
    tab: "open", filter: "all", armed: null, loaded: false, error: "",
    adding: null, found: [],
  };
  const DOMAIN = "spots.app";           // hidden login email: username@spots.app
  const USER_RE = /^[a-z0-9_]{3,20}$/;
  const cleanUser = (v) => String(v || "").trim().replace(/^@/, "").toLowerCase();
  const emailOf = (u) => `${u}@${DOMAIN}`;
  const params = new URLSearchParams(location.search);
  let pendingJoin = params.get("join");
  let focusPlan = params.get("plan");

  // ---------- small helpers ----------
  function show(view) {
    for (const v of ["setup", "auth", "app"]) $("#v-" + v).hidden = v !== view;
    $("#headActions").hidden = view !== "app";
  }
  function toast(msg) {
    const t = $("#toast"); t.textContent = msg; t.classList.add("show");
    clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), 3200);
  }
  const name = (id) => (id === S.me ? "You" : S.names[id] || "Someone");
  const initial = (id) => (id === S.me ? S.myName || "Y" : S.names[id] || "?").trim()[0].toUpperCase();
  const handle = (id) => (id === S.me ? S.myUser : S.handles[id]) || "";
  const nameAt = (id) => `${esc(name(id))}${handle(id) ? ` <span class="at">@${esc(handle(id))}</span>` : ""}`;
  const crewOf = (id) => S.crews.find((c) => c.id === id);
  const rows = (p) => S.pm.filter((r) => r.plan_id === p.id);
  const going = (p) => rows(p).filter((r) => r.status === "going")
    .sort((a, b) => (a.user_id === p.host ? -1 : b.user_id === p.host ? 1 : a.updated_at.localeCompare(b.updated_at)))
    .map((r) => r.user_id);
  const waitlist = (p) => rows(p).filter((r) => r.status === "waitlist").sort((a, b) => a.updated_at.localeCompare(b.updated_at)).map((r) => r.user_id);
  const myStatus = (p) => (rows(p).find((r) => r.user_id === S.me) || {}).status || null;
  const inviteUrl = (code, planId) => `${location.origin}${location.pathname}?join=${encodeURIComponent(code)}${planId ? "&plan=" + encodeURIComponent(planId) : ""}`;

  async function share(text, url) {
    if (navigator.share) {
      try { await navigator.share({ text, url }); return; } catch (e) { if (e && e.name === "AbortError") return; }
    }
    try { await navigator.clipboard.writeText(`${text} ${url}`); toast("Link copied. Paste it in a text or group chat."); }
    catch (e) { window.prompt("Copy this link:", url); }
  }

  // ---------- data ----------
  async function refresh() {
    const sb = S.sb;
    const since = new Date(Date.now() - 3 * 3600e3).toISOString();
    const [c, m, p] = await Promise.all([
      sb.from("crews").select("id,name,invite_code,created_by").order("created_at"),
      sb.from("crew_members").select("crew_id,user_id"),
      sb.from("plans").select("*").eq("cancelled", false).gte("starts_at", since).order("starts_at"),
    ]);
    const err = c.error || m.error || p.error;
    if (err) { S.error = "Couldn't load plans: " + err.message; render(); return; }
    S.error = "";
    S.crews = c.data || [];
    S.members = {};
    for (const r of m.data || []) (S.members[r.crew_id] ||= []).push(r.user_id);
    S.plans = p.data || [];
    const ids = S.plans.map((x) => x.id);
    if (ids.length) {
      const r = await sb.from("plan_members").select("plan_id,user_id,status,updated_at").in("plan_id", ids);
      S.pm = r.data || [];
    } else S.pm = [];
    const uids = [...new Set([...(m.data || []).map((x) => x.user_id), ...S.pm.map((x) => x.user_id)])].filter((id) => id !== S.me);
    if (uids.length) {
      const r = await sb.from("profiles").select("id,name,username").in("id", uids);
      for (const x of r.data || []) { S.names[x.id] = x.name; S.handles[x.id] = x.username; }
    }
    if (S.filter !== "all" && !crewOf(S.filter)) S.filter = "all";
    S.loaded = true;
    render();
  }
  let soonT;
  const soon = () => { clearTimeout(soonT); soonT = setTimeout(refresh, 300); };

  // ---------- render ----------
  function visible() {
    return S.plans.filter((p) => {
      if (S.filter !== "all" && p.crew_id !== S.filter) return false;
      const st = myStatus(p);
      const involved = p.host === S.me || st === "going" || st === "waitlist";
      return S.tab === "mine" ? involved : !involved && st !== "passed" && new Date(p.starts_at) > new Date();
    });
  }

  function card(p) {
    const g = going(p), w = waitlist(p), st = myStatus(p), d = new Date(p.starts_at);
    const left = p.spots - g.length, isHost = p.host === S.me, crew = crewOf(p.crew_id);
    const status = left > 0 ? `<span class="tag open">${left} spot${left > 1 ? "s" : ""} left</span>` : `<span class="tag full">Filled</span>`;
    const dibs = Date.now() < new Date(p.open_all_at).getTime() ? `<span class="tag">First dibs until ${esc(fmtTime.format(new Date(p.open_all_at)))}</span>` : "";
    const sheet = Array.from({ length: p.spots }, (_, i) => {
      const id = g[i];
      return id
        ? `<li><span class="dot">${esc(initial(id))}</span><span class="${id === S.me ? "you" : ""}">${esc(name(id))}${id === p.host ? " · host" : ""}</span></li>`
        : `<li class="empty"><span class="dot">+</span><span>Open spot</span></li>`;
    }).join("");
    const waitTxt = w.length ? `<p class="wait">Waitlist: ${w.map((id) => esc(name(id))).join(", ")}</p>` : "";
    const id = esc(p.id);
    const shareBtn = `<button class="quiet" data-a="share" data-id="${id}">Share</button>`;
    let acts;
    if (isHost) acts = `${shareBtn}<button class="danger" data-a="cancel" data-id="${id}">${S.armed === p.id ? "Tap again to cancel" : "Cancel plan"}</button>`;
    else if (st === "going") acts = `${shareBtn}<button class="quiet" data-a="leave" data-id="${id}">Drop out</button>`;
    else if (st === "waitlist") acts = `<span class="hint">You're #${w.indexOf(S.me) + 1} on the waitlist</span><button class="quiet" data-a="leave" data-id="${id}">Leave waitlist</button>`;
    else acts = `<span class="hint">Swipe right to join, left to pass</span><button class="quiet" data-a="pass" data-id="${id}">Pass</button><button class="primary" data-a="join" data-id="${id}">${left > 0 ? "I'm in" : "Join waitlist"}</button>`;
    const swipe = !isHost && !st;
    return `<article class="card${focusPlan === p.id ? " focus" : ""}" id="plan-${id}" data-id="${id}" ${swipe ? "data-swipe" : ""}>
      <span class="stamp in">IN</span><span class="stamp pass">PASS</span>
      <div class="tags"><span class="tag">${esc(p.activity)}</span>${crew ? `<span class="tag">${esc(crew.name)}</span>` : ""}${status}${dibs}</div>
      <div class="head"><div class="time">${esc(fmtTime.format(d))}<small>${esc(fmtDay.format(d))}</small></div>
        <div><p class="title">${esc(p.title)}</p>
        <div class="meta">${p.place ? esc(p.place) + " · " : ""}posted by ${esc(name(p.host))}</div>
        ${p.note ? `<div class="meta">${esc(p.note)}</div>` : ""}</div></div>
      <ul class="sheet">${sheet}</ul>${waitTxt}
      <div class="actions">${acts}</div></article>`;
  }

  function render() {
    $("#renameBtn").textContent = S.myName;
    $("#chips").innerHTML = [`<button data-f="all" aria-pressed="${S.filter === "all"}">All crews</button>`]
      .concat(S.crews.map((c) => `<button data-f="${esc(c.id)}" aria-pressed="${S.filter === c.id}">${esc(c.name)}</button>`)).join("");
    $("#status").innerHTML = S.error ? `<p class="note">${esc(S.error)}</p>` : !S.loaded ? `<p class="note">Loading…</p>` : "";
    if (!S.loaded) { $("#list").innerHTML = ""; return; }
    renderCrews();
    if (!S.crews.length) {
      $("#list").innerHTML = `<div class="empty-state"><h2>Start with a crew</h2><p>A crew is the group you invite from: your golf circle, run club or family. Create one, add people by username or share its link, then post plans to it.</p><button class="primary" data-a="crews">Create a crew</button></div>`;
      return;
    }
    const v = visible();
    $("#list").innerHTML = v.length ? v.map(card).join("")
      : S.tab === "open"
        ? `<div class="empty-state"><h2>Nothing open right now</h2><p>When someone in your crews posts a tee time, run or dinner with open spots, it shows up here.</p><button class="primary" data-a="new">Post a plan</button></div>`
        : `<div class="empty-state"><h2>No plans yet</h2><p>Plans you post or join show up here.</p><button class="primary" data-a="new">Post a plan</button></div>`;
  }

  function renderCrews() {
    $("#crewList").innerHTML = S.crews.length ? S.crews.map((c) => {
      const n = (S.members[c.id] || []).length, mine = c.created_by === S.me;
      return `<div class="crew"><b>${esc(c.name)}</b>
        <button class="primary" data-c="add" data-id="${esc(c.id)}">Add people</button>
        <button class="quiet" data-c="invite" data-id="${esc(c.id)}">Invite link</button>
        ${mine ? "" : `<button class="quiet" data-c="leave" data-id="${esc(c.id)}">Leave</button>`}
        <span class="meta">${n} member${n === 1 ? "" : "s"}: ${(S.members[c.id] || []).map(nameAt).join(", ")}</span></div>`;
    }).join("") : `<p class="small">No crews yet.</p>`;
    if (S.adding && !crewOf(S.adding)) closeAdder();
    else if (S.adding) renderFound();
  }

  // ---------- add people to a crew ----------
  function openAdder(c) {
    S.adding = c.id; S.found = [];
    $("#adderTitle").textContent = `Add people to ${c.name}`;
    $("#adderQ").value = ""; renderFound(); $("#adder").hidden = false;
    $("#adder").scrollIntoView({ block: "nearest" }); $("#adderQ").focus();
  }
  function closeAdder() { S.adding = null; S.found = []; $("#adder").hidden = true; }
  function renderFound() {
    const q = cleanUser($("#adderQ").value), inCrew = S.members[S.adding] || [];
    $("#adderResults").innerHTML = q.length < 2
      ? `<p class="small">Type at least 2 letters of their username or name.</p>`
      : S.found === null ? `<p class="small">Searching…</p>`
      : !S.found.length ? `<p class="small">Nobody found. They need a Spots account first, or send them the invite link.</p>`
      : S.found.map((u) => `<div class="person"><span>${esc(u.name)} · <span class="at">@${esc(u.username)}</span></span>${
          inCrew.includes(u.id) ? `<span class="in">In crew</span>` : `<button class="primary" data-u="${esc(u.id)}">Add</button>`}</div>`).join("");
  }
  let searchT, searchN = 0;
  $("#adderQ").addEventListener("input", () => {
    clearTimeout(searchT);
    const q = cleanUser($("#adderQ").value);
    S.found = q.length < 2 ? [] : null; renderFound();
    if (q.length < 2) return;
    searchT = setTimeout(async () => {
      const n = ++searchN;
      const { data, error } = await S.sb.rpc("search_users", { q });
      if (n !== searchN) return;                       // a newer search is on its way
      if (error) { S.found = []; toast("Search failed: " + error.message); }
      else S.found = data || [];
      renderFound();
    }, 250);
  });
  $("#adderResults").addEventListener("click", async (e) => {
    const b = e.target.closest("button[data-u]"); if (!b || !S.adding) return;
    const u = S.found.find((x) => x.id === b.dataset.u); if (!u) return;
    b.disabled = true;
    const crew = crewOf(S.adding);
    const { error } = await S.sb.rpc("add_to_crew", { c: S.adding, u: u.id });
    if (error) { b.disabled = false; toast("Couldn't add: " + error.message); return; }
    S.names[u.id] = u.name; S.handles[u.id] = u.username;
    (S.members[S.adding] ||= []).includes(u.id) || S.members[S.adding].push(u.id);
    renderFound(); toast(`${u.name} is in ${crew ? crew.name : "the crew"}.`);
    refresh();
  });
  $("#adderClose").addEventListener("click", closeAdder);
  $("#crewsDlg").addEventListener("close", closeAdder);

  // ---------- actions ----------
  async function act(a, id) {
    const p = S.plans.find((x) => x.id === id);
    if (!p) return;
    if (a === "share") {
      const crew = crewOf(p.crew_id), d = new Date(p.starts_at), left = p.spots - going(p).length;
      const text = `${p.title}, ${fmtDay.format(d)} ${fmtTime.format(d)}. ${left > 0 ? `${left} spot${left > 1 ? "s" : ""} left` : "Full, waitlist open"}. Tap to grab one:`;
      return share(text, inviteUrl(crew.invite_code, p.id));
    }
    if (a === "cancel") {
      if (S.armed !== id) { S.armed = id; render(); setTimeout(() => { if (S.armed === id) { S.armed = null; render(); } }, 4000); return; }
      S.armed = null;
      const { error } = await S.sb.from("plans").update({ cancelled: true }).eq("id", id);
      toast(error ? "Couldn't cancel: " + error.message : "Plan cancelled.");
      return refresh();
    }
    const fn = { join: "join_plan", pass: "pass_plan", leave: "leave_plan" }[a];
    const { data, error } = await S.sb.rpc(fn, { p: id });
    if (error) { toast("Something went wrong: " + error.message); return refresh(); }
    toast({
      going: "You're in! See you there.",
      waitlist: "It's full. You're on the waitlist and move up automatically if someone drops.",
      passed: "Passed. It won't show here again.",
      promoted: "You dropped out. Your spot went to the next person on the waitlist.",
      none: "Done.",
      locked: "That plan isn't open to you yet.",
      gone: "That plan was cancelled.",
      past: "That plan already started.",
    }[data] || "Done.");
    refresh();
  }

  $("#list").addEventListener("click", (e) => {
    const b = e.target.closest("button"); if (!b) return;
    if (b.dataset.a === "new") return openPlanForm();
    if (b.dataset.a === "crews") return $("#crewsDlg").showModal();
    act(b.dataset.a, b.dataset.id);
  });
  $("#chips").addEventListener("click", (e) => { const b = e.target.closest("button"); if (b) { S.filter = b.dataset.f; render(); } });
  for (const t of ["open", "mine"]) $("#tab-" + t).addEventListener("click", () => setTab(t));
  function setTab(t) {
    S.tab = t;
    $("#tab-open").setAttribute("aria-selected", t === "open");
    $("#tab-mine").setAttribute("aria-selected", t === "mine");
    render();
  }
  for (const b of document.querySelectorAll("[data-close]")) b.addEventListener("click", () => b.closest("dialog").close());

  // swipe right = join, left = pass
  let drag = null;
  $("#list").addEventListener("pointerdown", (e) => {
    const c = e.target.closest(".card[data-swipe]");
    if (!c || e.target.closest("button")) return;
    drag = { c, x: e.clientX, dx: 0, id: c.dataset.id }; c.classList.add("drag");
  });
  window.addEventListener("pointermove", (e) => {
    if (!drag) return;
    drag.dx = e.clientX - drag.x; if (Math.abs(drag.dx) < 6) return;
    drag.c.style.transform = `translateX(${drag.dx}px) rotate(${drag.dx / 30}deg)`;
    drag.c.querySelector(".stamp.in").style.opacity = Math.max(0, drag.dx / 110);
    drag.c.querySelector(".stamp.pass").style.opacity = Math.max(0, -drag.dx / 110);
  });
  const endDrag = () => {
    if (!drag) return;
    const { c, dx, id } = drag; drag = null; c.classList.remove("drag");
    if (Math.abs(dx) > 110) {
      c.style.transform = `translateX(${dx > 0 ? 600 : -600}px) rotate(${dx > 0 ? 20 : -20}deg)`; c.style.opacity = "0";
      act(dx > 0 ? "join" : "pass", id);
    } else { c.style.transform = ""; c.querySelectorAll(".stamp").forEach((s) => (s.style.opacity = 0)); }
  };
  window.addEventListener("pointerup", endDrag);
  window.addEventListener("pointercancel", endDrag);

  // ---------- new plan ----------
  function fillCore() {
    const crewId = $("#f-crew").value;
    const others = (S.members[crewId] || []).filter((u) => u !== S.me);
    $("#f-core").innerHTML = others.length
      ? others.map((u) => `<label class="check"><input type="checkbox" value="${esc(u)}">${esc(name(u))}</label>`).join("")
      : `<p class="small">Nobody else in this crew yet. Use Crews → Add people.</p>`;
  }
  function openPlanForm() {
    if (!S.crews.length) { $("#crewsDlg").showModal(); toast("Create a crew first."); return; }
    $("#f-crew").innerHTML = S.crews.map((c) => `<option value="${esc(c.id)}">${esc(c.name)}</option>`).join("");
    if (S.filter !== "all") $("#f-crew").value = S.filter;
    const t = new Date(); t.setDate(t.getDate() + (((6 - t.getDay() + 7) % 7) || 7));
    $("#f-date").value = `${t.getFullYear()}-${String(t.getMonth() + 1).padStart(2, "0")}-${String(t.getDate()).padStart(2, "0")}`;
    fillCore();
    $("#planDlg").showModal(); $("#f-title").focus();
  }
  $("#newBtn").addEventListener("click", openPlanForm);
  $("#f-crew").addEventListener("change", fillCore);
  $("#planForm").addEventListener("submit", async (e) => {
    e.preventDefault();
    const when = new Date(`${$("#f-date").value}T${$("#f-time").value}`);
    if (isNaN(when) || when < new Date()) { toast("Pick a date and time in the future."); return; }
    const core = [...$("#f-core").querySelectorAll("input:checked")].map((i) => i.value);
    const hours = core.length ? Number($("#f-hours").value) : 0;
    const plan = {
      crew_id: $("#f-crew").value, activity: $("#f-act").value, title: $("#f-title").value.trim(),
      place: $("#f-place").value.trim() || null, note: $("#f-note").value.trim() || null,
      starts_at: when.toISOString(), spots: Math.max(2, Math.min(20, parseInt($("#f-spots").value, 10) || 4)),
      core, open_all_at: new Date(Date.now() + hours * 3600e3).toISOString(), host: S.me,
    };
    const btn = e.submitter; if (btn) btn.disabled = true;
    const { error } = await S.sb.from("plans").insert(plan);
    if (btn) btn.disabled = false;
    if (error) { toast("Couldn't post: " + error.message); return; }
    $("#planDlg").close(); $("#planForm").reset(); $("#f-spots").value = 4; $("#f-time").value = "08:10"; $("#f-hours").value = "6";
    setTab("mine");
    toast(hours ? `Posted. First dibs for ${hours}h, then the whole crew sees it.` : "Posted. Your crew can grab the spots now.");
    refresh();
  });

  // ---------- crews ----------
  $("#crewsBtn").addEventListener("click", () => { renderCrews(); $("#crewsDlg").showModal(); });
  $("#crewForm").addEventListener("submit", async (e) => {
    e.preventDefault();
    const n = $("#crewName").value.trim(); if (!n) return;
    const { error } = await S.sb.from("crews").insert({ name: n, created_by: S.me });
    if (error) { toast("Couldn't create crew: " + error.message); return; }
    $("#crewName").value = ""; toast(`${n} created. Tap Invite to share its link.`);
    refresh();
  });
  $("#crewList").addEventListener("click", async (e) => {
    const b = e.target.closest("button"); if (!b) return;
    const c = crewOf(b.dataset.id); if (!c) return;
    if (b.dataset.c === "add") return openAdder(c);
    if (b.dataset.c === "invite") return share(`Join "${c.name}" on Spots so you see when we need people:`, inviteUrl(c.invite_code));
    if (b.dataset.c === "leave") {
      const { error } = await S.sb.from("crew_members").delete().eq("crew_id", c.id).eq("user_id", S.me);
      toast(error ? "Couldn't leave: " + error.message : `You left ${c.name}.`); refresh();
    }
  });

  // ---------- name ----------
  async function saveName(n) {
    const { error } = await S.sb.from("profiles").upsert({ id: S.me, name: n });
    if (error) { toast("Couldn't save your name: " + error.message); return false; }
    S.myName = n; return true;
  }
  $("#renameBtn").addEventListener("click", () => { $("#newName").value = S.myName; $("#nameDlg").showModal(); });
  $("#nameForm").addEventListener("submit", async (e) => {
    e.preventDefault();
    if (await saveName($("#newName").value.trim())) { $("#nameDlg").close(); render(); }
  });
  $("#logoutBtn").addEventListener("click", async () => {
    await S.sb.auth.signOut();
    location.replace(location.pathname);              // fresh page: no old channels or timers
  });

  // ---------- log in / create account ----------
  function setMode(m) {
    S.mode = m;
    const up = m === "signup";
    $("#mode-login").setAttribute("aria-selected", !up);
    $("#mode-signup").setAttribute("aria-selected", up);
    for (const el of document.querySelectorAll("#v-auth [data-signup]")) el.hidden = !up;
    $("#a-pass").autocomplete = up ? "new-password" : "current-password";
    $("#authSubmit").textContent = up ? "Create account" : "Log in";
    $("#authErr").textContent = "";
    checkUser();
  }
  $("#mode-login").addEventListener("click", () => setMode("login"));
  $("#mode-signup").addEventListener("click", () => setMode("signup"));

  let userT, userN = 0;
  function userMsg(text, cls) { const m = $("#a-userMsg"); m.textContent = text; m.className = "field-msg" + (cls ? " " + cls : ""); }
  function checkUser() {
    clearTimeout(userT); userN++;
    const u = cleanUser($("#a-user").value);
    if (S.mode !== "signup" || !u) return userMsg(S.mode === "signup" ? "3–20 letters, numbers or _" : "");
    if (!USER_RE.test(u)) return userMsg(u.length < 3 ? "At least 3 characters." : "Only letters, numbers and _ (up to 20).", "bad");
    userMsg("Checking…");
    const n = userN;
    userT = setTimeout(async () => {
      const { data, error } = await S.sb.rpc("is_username_available", { u });
      if (n !== userN) return;
      if (error) userMsg("");
      else userMsg(data ? `@${u} is free` : "Username taken", data ? "ok" : "bad");
    }, 300);
  }
  $("#a-user").addEventListener("input", checkUser);

  const authErr = (m) => { $("#authErr").textContent = m; };
  const isTaken = (err) => ["user_already_exists", "email_exists", "identity_already_exists"].includes(err?.code)
    || /already (been )?registered|already exists/i.test(err?.message || "");

  $("#authForm").addEventListener("submit", async (e) => {
    e.preventDefault();
    authErr("");
    const u = cleanUser($("#a-user").value), pw = $("#a-pass").value, up = S.mode === "signup";
    const display = $("#a-name").value.trim();
    if (!USER_RE.test(u)) return authErr(up ? "Pick a username: 3–20 letters, numbers or _." : "Wrong username or password.");
    if (up && !display) return authErr("Add a display name so friends know it's you.");
    if (up && pw.length < 8) return authErr("Password needs at least 8 characters.");
    if (!pw) return authErr("Enter your password.");
    const btn = $("#authSubmit"); btn.disabled = true;
    try {
      let user;
      if (!up) {
        const { data, error } = await S.sb.auth.signInWithPassword({ email: emailOf(u), password: pw });
        if (error) return authErr(error.code === "invalid_credentials" || error.status === 400 ? "Wrong username or password." : "Couldn't log in: " + error.message);
        user = data.user;
      } else if (S.anon) {
        // Old name-only session: turn it into a real account so crews and plans stay.
        const { data, error } = await S.sb.auth.updateUser({ email: emailOf(u), password: pw });
        if (error) return authErr(isTaken(error) ? "Username taken." : "Couldn't create account: " + error.message);
        user = data.user;
        if (!user.email) return authErr("Account not finished: turn off “Confirm email” in Supabase, then try again.");
      } else {
        const { data, error } = await S.sb.auth.signUp({ email: emailOf(u), password: pw });
        if (error) return authErr(isTaken(error) ? "Username taken." : error.code === "weak_password" ? "Pick a stronger password (at least 8 characters)." : "Couldn't create account: " + error.message);
        // With "Confirm email" on, Supabase returns no session (and for a taken username, a user with no identities).
        if (data.user && !(data.user.identities || []).length) return authErr("Username taken.");
        if (!data.session) return authErr("Account not finished: turn off “Confirm email” in Supabase.");
        user = data.user;
      }
      S.me = user.id; S.anon = false; S.myUser = u;
      const { data: prof } = await S.sb.from("profiles").select("name,username").eq("id", S.me).maybeSingle();
      const want = up ? display : prof?.name || u;
      // Saving the profile also fills in its @username (the database sets it from the login).
      if (up || !prof || !prof.username) { if (!(await saveName(want))) return; }
      else S.myName = prof.name;
      $("#a-pass").value = "";
      start();
    } finally { btn.disabled = false; }
  });

  // ---------- boot ----------
  async function start() {
    $("#myHandle").textContent = S.myUser ? "@" + S.myUser : "";
    show("app"); render();
    if (pendingJoin) {
      const { data, error } = await S.sb.rpc("join_crew", { code: pendingJoin });
      if (error) toast("That invite link isn't valid anymore.");
      else S.filter = data;
      pendingJoin = null;
    }
    history.replaceState(null, "", location.pathname);
    await refresh();
    if (focusPlan) {
      const el = document.getElementById("plan-" + focusPlan);
      if (el) {
        const p = S.plans.find((x) => x.id === focusPlan);
        if (p && (p.host === S.me || myStatus(p) === "going" || myStatus(p) === "waitlist")) setTab("mine");
        setTimeout(() => document.getElementById("plan-" + focusPlan)?.scrollIntoView({ behavior: "smooth", block: "center" }), 50);
      } else toast("That plan isn't open to you yet, or it was cancelled.");
      setTimeout(() => { focusPlan = null; render(); }, 5000);
    }
    S.sb.channel("spots")
      .on("postgres_changes", { event: "*", schema: "public", table: "plans" }, soon)
      .on("postgres_changes", { event: "*", schema: "public", table: "plan_members" }, soon)
      .on("postgres_changes", { event: "*", schema: "public", table: "crew_members" }, soon)
      .subscribe();
    setInterval(refresh, 60e3);
    document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
  }

  async function boot() {
    if (!CFG.SUPABASE_URL || !CFG.SUPABASE_ANON_KEY || !window.supabase) { show("setup"); return; }
    S.sb = window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY);
    let { data: { session } } = await S.sb.auth.getSession();
    if (session) {
      // The saved session may belong to an account that was deleted: check with the server.
      const { error } = await S.sb.auth.getUser();
      if (error && (error.status === 401 || error.status === 403 || /not exist|not found/i.test(error.message))) {
        await S.sb.auth.signOut({ scope: "local" });
        session = null;
      }
    }
    if (session && !session.user.is_anonymous) {
      S.me = session.user.id;
      S.myUser = (session.user.email || "").endsWith("@" + DOMAIN) ? session.user.email.split("@")[0] : "";
      const { data } = await S.sb.from("profiles").select("name,username").eq("id", S.me).maybeSingle();
      if (data) S.myName = data.name;
      else if (!(await saveName(S.myUser || "Me"))) return;
      return start();
    }
    let mode = "login";
    if (session) {
      // Left over from the name-only version: offer to keep everything by creating an account.
      S.anon = true; S.me = session.user.id; mode = "signup";
      const { data } = await S.sb.from("profiles").select("name").eq("id", S.me).maybeSingle();
      if (data) $("#a-name").value = data.name;
      $("#authNote").textContent = "Spots now uses accounts. Create one to keep your crews and plans on this device and use them anywhere.";
      $("#authNote").hidden = false;
    }
    if (pendingJoin) {
      const { data } = await S.sb.rpc("crew_name_by_code", { code: pendingJoin });
      if (data) $("#invite").textContent = `You've been invited to join ${data}. Log in or create an account to join.`;
      if (!session) mode = "signup";
    }
    show("auth"); setMode(mode); $("#a-user").focus();
  }
  boot();
})();
