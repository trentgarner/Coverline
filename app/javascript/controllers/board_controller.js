import { Controller } from "@hotwired/stimulus"
import { computeAxis, drawAxis, barHtml, escapeHtml, textColor } from "controllers/timeline_bar"

// The live board. The server renders every agent once; after that, Turbo Streams swap single rows as statuses change
// and once a minute as the clock moves the numbers. This controller keeps the page right as that happens: filters,
// sorting, the spotlight panel and footer totals (worked out from the figures on each row), the flash on a changed
// row, the schedule trackers, and the Live badge. (Time-in-status timers are the separate "elapsed" controller.)
export default class extends Controller {
  static targets = ["search", "team", "statusFilter", "sort", "belowOnly", "oooOnly", "totals", "summary", "spotlight", "count", "empty", "axis", "live", "bar"]
  static values = { statuses: Object, timeZone: String, dayStart: Number, cftTarget: Number, tstTarget: Number }

  connect() {
    this.loadedAt = Date.now()
    this.serverOffset = Number(this.element.dataset.elapsedServerNowValue || 0) - this.loadedAt
    this.lastStatus = new Map()
    this.firstPass = true
    this.restoreFromUrl()
    this.observer = new MutationObserver((mutations) => {
      const rowsChanged = mutations.some((m) => [...m.addedNodes].some((n) => n.nodeType === 1 && n.matches?.("tr.board-row")))
      if (rowsChanged) this.apply()
    })
    this.watch()
    this.apply()
    this.refreshTimer = setInterval(() => this.apply(), 30000) // moves the "now" line
    this.liveTimer = setInterval(() => this.updateLive(), 1000)
    this.onMorph = () => { this.restoreFromUrl(); this.watch(); this.apply() }
    document.addEventListener("turbo:morph", this.onMorph)
    this.updateLive()
  }

  disconnect() {
    this.observer?.disconnect()
    clearInterval(this.refreshTimer)
    clearInterval(this.liveTimer)
    document.removeEventListener("turbo:morph", this.onMorph)
  }

  watch() {
    this.observer.disconnect()
    this.observer.observe(this.element.querySelector("table"), { childList: true, subtree: true })
  }

  // --- controls -------------------------------------------------------------------------------

  changed() { this.saveToUrl(); this.apply() }

  reset() {
    this.searchTarget.value = ""
    this.teamTarget.value = ""
    this.statusFilterTarget.value = ""
    this.sortTarget.value = "name"
    this.belowOnlyTarget.checked = false
    this.oooOnlyTarget.checked = false
    this.changed()
  }

  saveToUrl() {
    const params = new URLSearchParams()
    const set = (key, value, fallback = "") => { if (value && value !== fallback) params.set(key, value) }
    set("q", this.searchTarget.value.trim())
    set("team", this.teamTarget.value)
    set("status", this.statusFilterTarget.value)
    set("sort", this.sortTarget.value, "name")
    set("below", this.belowOnlyTarget.checked ? "1" : "")
    set("ooa", this.oooOnlyTarget.checked ? "1" : "")
    const query = params.toString()
    history.replaceState(history.state, "", query ? `${location.pathname}?${query}` : location.pathname)
  }

  restoreFromUrl() {
    const params = new URLSearchParams(location.search)
    this.searchTarget.value = params.get("q") || ""
    this.teamTarget.value = params.get("team") || ""
    this.statusFilterTarget.value = params.get("status") || ""
    this.sortTarget.value = params.get("sort") || "name"
    this.belowOnlyTarget.checked = params.get("below") === "1"
    this.oooOnlyTarget.checked = params.get("ooa") === "1"
  }

  // --- the main pass: flash, filter, sort, summarize, draw ------------------------------------

  apply() {
    this.observer.disconnect() // our own changes must not trigger another pass
    const rows = [...this.element.querySelectorAll("tr.board-row")]
    this.flashChanged(rows)
    this.filter(rows)
    this.sortGroups()
    this.updateTotals(rows)
    this.updateSummary(rows.filter((r) => !r.hidden))
    this.renderSpotlight(rows)
    this.drawBars(rows)
    this.watch()
  }

  flashChanged(rows) {
    rows.forEach((row) => {
      const id = row.dataset.userId
      const status = row.dataset.statusId
      if (!this.firstPass && this.lastStatus.has(id) && this.lastStatus.get(id) !== status) {
        row.classList.remove("row-flash")
        void row.offsetWidth // restart the animation if it's already running
        row.classList.add("row-flash")
      }
      this.lastStatus.set(id, status)
    })
    this.firstPass = false
  }

  filter(rows) {
    const q = this.searchTarget.value.trim().toLowerCase()
    const team = this.teamTarget.value
    const status = this.statusFilterTarget.value
    const belowOnly = this.belowOnlyTarget.checked
    const outOnly = this.oooOnlyTarget.checked
    rows.forEach((row) => {
      const d = row.dataset
      const show = (!q || d.name.includes(q)) && (!team || d.teamId === team) && (!status || d.statusId === status) &&
        (!belowOnly || isBelow(d)) && (!outOnly || d.outNow === "1")
      row.hidden = !show
    })
    this.element.querySelectorAll("tbody[data-team-body]").forEach((body) => {
      const visible = [...body.querySelectorAll("tr.board-row")].filter((r) => !r.hidden).length
      const header = body.querySelector("tr[data-team-header]")
      header.hidden = visible === 0
      const count = header.querySelector("[data-team-count]")
      if (count) count.textContent = `${visible} ${visible === 1 ? "agent" : "agents"}`
    })
    const shown = rows.filter((r) => !r.hidden).length
    this.countTarget.textContent = `${shown} of ${rows.length} ${rows.length === 1 ? "agent" : "agents"}`
    this.emptyTarget.classList.toggle("d-none", shown > 0 || rows.length === 0)
  }

  sortGroups() {
    const mode = this.sortTarget.value
    const num = (v, fallback) => (v === "" || v === undefined ? fallback : Number(v))
    this.element.querySelectorAll("tbody[data-team-body]").forEach((body) => {
      const rows = [...body.querySelectorAll("tr.board-row")]
      const byName = (a, b) => a.dataset.name.localeCompare(b.dataset.name)
      let sorted
      if (mode === "time") {
        // longest in their current status first; agents with no data last
        sorted = rows.slice().sort((a, b) => (num(a.dataset.since, Infinity) - num(b.dataset.since, Infinity)) || byName(a, b))
      } else if (mode === "status") {
        sorted = rows.slice().sort((a, b) => (num(a.dataset.statusOrder, 999) - num(b.dataset.statusOrder, 999)) || byName(a, b))
      } else if (mode === "adherence") {
        // lowest adherence first; agents with no schedule last
        sorted = rows.slice().sort((a, b) => (num(a.dataset.adhPct, Infinity) - num(b.dataset.adhPct, Infinity)) || byName(a, b))
      } else {
        sorted = rows.slice().sort(byName)
      }
      if (sorted.some((row, i) => row !== rows[i])) sorted.forEach((row) => body.appendChild(row))
    })
  }

  updateTotals(rows) {
    const counts = new Map()
    rows.filter((r) => !r.hidden && r.dataset.statusId).forEach((r) => counts.set(r.dataset.statusId, (counts.get(r.dataset.statusId) || 0) + 1))
    const ordered = Object.entries(this.statusesValue).sort((a, b) => a[1].order - b[1].order)
    this.totalsTarget.innerHTML = ordered.map(([id, s]) =>
      `<span class="me-3"><span class="badge rounded-pill" style="background-color:${s.color};color:${textColor(s.color)}">${counts.get(id) || 0} ${escapeHtml(s.name)}</span></span>`
    ).join("")
  }

  // --- the footer: team totals for the agents in view ------------------------------------------

  updateSummary(visible) {
    const n = (row, key) => Number(row.dataset[key] || 0)
    const counted = visible.filter((r) => !r.dataset.excluded)
    const logged = counted.reduce((sum, r) => sum + n(r, "loggedS"), 0)
    const cft = counted.reduce((sum, r) => sum + n(r, "cftS"), 0)
    const scheduled = visible.reduce((sum, r) => sum + n(r, "schedS"), 0)
    const adherent = visible.reduce((sum, r) => sum + n(r, "adhS"), 0)
    const count = (test) => visible.filter(test).length
    const teamCft = logged > 0 ? (cft * 100) / logged : null
    const teamAdherence = scheduled > 0 ? (adherent * 100) / scheduled : null
    const belowCft = count((r) => r.dataset.cftBelow === "1")
    const stats = [
      stat("Team CFT", teamCft === null ? "—" : pct(teamCft), teamCft !== null && teamCft < this.cftTargetValue ? "text-danger" : "text-success", `${belowCft} below target`, belowCft > 0 ? "text-danger" : ""),
      stat("Short on TST", String(count((r) => isShort(r.dataset))), count((r) => isShort(r.dataset)) > 0 ? "text-danger" : ""),
      stat("Team adherence", teamAdherence === null ? "—" : pct(teamAdherence)),
      stat("Out of adherence now", String(count((r) => r.dataset.outNow === "1")), count((r) => r.dataset.outNow === "1") > 0 ? "text-danger" : ""),
      stat("Late logins", String(count((r) => r.dataset.late === "1"))),
      stat("Left early", String(count((r) => r.dataset.early === "1"))),
      stat("Absent", String(count((r) => r.dataset.absent === "1")), count((r) => r.dataset.absent === "1") > 0 ? "text-danger" : "")
    ]
    const html = stats.join("")
    // (also redraw if a page refresh emptied it, which leaves the cached text unchanged)
    if (html !== this.summaryHtml || !this.summaryTarget.firstElementChild) { this.summaryTarget.innerHTML = html; this.summaryHtml = html }
  }

  // --- the spotlight: agents missing a target, impossible to overlook --------------------------

  renderSpotlight(rows) {
    const people = rows.map((row) => {
      const d = row.dataset
      return {
        id: d.userId, name: d.displayName, href: d.href, cftBelow: d.cftBelow === "1", cftPct: d.cftPct === "" ? NaN : Number(d.cftPct), cftGap: Number(d.cftGap || 0),
        logged: Number(d.loggedS || 0), tstTarget: Number(d.tstTargetS || 0), tstState: d.tstState, endOfDay: d.endOfDay === "1",
        breakdown: JSON.parse(d.breakdown || "[]")
      }
    })
    const breakdown = (p) => p.breakdown.length ? p.breakdown.slice(0, 4).map(([name, minutes]) => `${escapeHtml(name)} ${minutes}m`).join(" · ") : "no time away from the phones"
    const who = (p) => `<a href="${escapeHtml(p.href)}" class="fw-medium link-body-emphasis">${escapeHtml(p.name)}</a>`
    const cftList = people.filter((p) => p.cftBelow).sort((a, b) => a.cftPct - b.cftPct)
    const tstList = people.filter((p) => p.tstState === "cannot_reach" || p.tstState === "short").sort((a, b) => a.logged - b.logged)
    const eodList = people.filter((p) => p.endOfDay).sort((a, b) => (a.cftPct || 0) - (b.cftPct || 0)) // no CFT yet (NaN) sorts first

    const html = [
      spotlightCard("spotlight-cft", `Below CFT target (${this.cftTargetValue}%)`, cftList, (p) =>
        `<div>${who(p)} <span class="text-danger fw-semibold">${pct(p.cftPct)}</span> <span class="text-body-secondary small">${p.cftGap.toFixed(1)} points below</span></div>
         <div class="small text-body-secondary">${breakdown(p)}</div>`),
      spotlightCard("spotlight-tst", `Short on TST (${hm(this.tstTargetValue)})`, tstList, (p) =>
        `<div>${who(p)} <span class="text-danger fw-semibold">${hm(p.logged)}</span> <span class="text-body-secondary small">of ${hm(p.tstTarget)}
           · ${p.tstState === "short" ? "finished short" : "can't reach the target"}</span></div>`),
      spotlightCard("spotlight-eod", "End of day: finished below a target", eodList, (p) =>
        `<div>${who(p)} <span class="small">TST <strong class="${p.tstState === "short" ? "text-danger" : ""}">${hm(p.logged)}</strong>
           · CFT <strong class="${p.cftBelow ? "text-danger" : ""}">${Number.isNaN(p.cftPct) ? "—" : pct(p.cftPct)}</strong></span></div>
         <div class="small text-body-secondary">${breakdown(p)}</div>`)
    ].join("")
    if (html !== this.spotlightHtml || !this.spotlightTarget.firstElementChild) { this.spotlightTarget.innerHTML = html; this.spotlightHtml = html }
  }

  // --- the schedule trackers ------------------------------------------------------------------

  get now() { return Date.now() + this.serverOffset }

  drawBars(rows) {
    const now = this.now
    const items = rows.map((r) => ({
      events: JSON.parse(r.dataset.events || "[]"),
      schedule: JSON.parse(r.dataset.schedule || "null"),
      markers: JSON.parse(r.dataset.markers || "null")
    }))
    const axis = computeAxis(items, this.dayStartValue, now, this.timeZoneValue)
    drawAxis(this.axisTarget, axis, this.timeZoneValue)
    const stamp = `${axis.start}|${axis.end}|${Math.floor(now / 30000)}`
    rows.forEach((row, i) => {
      const bar = row.querySelector(".board-bar")
      const signature = `${stamp}|${row.dataset.events}|${row.dataset.schedule}|${row.dataset.markers}`
      if (bar.dataset.signature === signature) return
      bar.dataset.signature = signature
      bar.innerHTML = barHtml(items[i], axis, now, this.statusesValue, this.timeZoneValue)
    })
  }

  // --- connection badge -----------------------------------------------------------------------

  updateLive() {
    const sources = [...document.querySelectorAll("turbo-cable-stream-source")]
    const live = sources.length > 0 && sources.every((s) => s.hasAttribute("connected"))
    this.liveTarget.textContent = live ? "Live" : "Reconnecting…"
    this.liveTarget.classList.toggle("text-bg-success", live)
    this.liveTarget.classList.toggle("text-bg-secondary", !live)
  }
}

// --- helpers ----------------------------------------------------------------------------------

const isShort = (d) => d.tstState === "cannot_reach" || d.tstState === "short"
const isBelow = (d) => d.cftBelow === "1" || isShort(d)
const pct = (value) => `${Number(value.toFixed(1))}%`

// 24120 seconds -> "6h 42m", 2700 -> "45m"
function hm(seconds) {
  const total = Math.floor(seconds / 60)
  const h = Math.floor(total / 60)
  const m = total % 60
  return h > 0 ? `${h}h ${String(m).padStart(2, "0")}m` : `${m}m`
}

function stat(label, value, valueClass = "", note = "", noteClass = "text-body-secondary") {
  return `<span class="board-stat me-4"><span class="text-body-secondary">${label}</span> <strong class="${valueClass}">${value}</strong>` +
    `${note ? ` <span class="small ${noteClass || "text-body-secondary"}">(${note})</span>` : ""}</span>`
}

function spotlightCard(id, title, people, item) {
  const body = people.length
    ? `<ul class="list-group list-group-flush">${people.map((p) => `<li class="list-group-item py-2" data-user-id="${p.id}">${item(p)}</li>`).join("")}</ul>`
    : `<div class="card-body py-3 text-body-secondary small">Nobody right now.</div>`
  const tone = people.length ? "text-bg-danger" : "text-bg-success"
  return `<div class="col-lg-4"><div class="card h-100" id="${id}"><div class="card-header d-flex justify-content-between align-items-center fw-semibold">
    <span>${escapeHtml(title)}</span><span class="badge ${tone}">${people.length}</span></div>${body}</div></div>`
}
