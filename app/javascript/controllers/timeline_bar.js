// Drawing helpers for the horizontal schedule tracker, shared by the board and the agent page.
// An event is [startMs, endMs | null (still going), statusId]. A schedule is { start, end, blocks: [[fromMs, toMs, category]] }.
// Markers are { late: [fromMs, toMs] | null, early: [fromMs, toMs] | null, absent: boolean }.

const HOUR = 3600000
const BLOCK_LABELS = { break: "Break", lunch: "Lunch", meeting: "Meeting", pto: "PTO", vto: "VTO" }

export function escapeHtml(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c])
}

export function textColor(hex) {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16))
  return (r * 299 + g * 587 + b * 114) / 1000 >= 150 ? "#212529" : "#ffffff"
}

// Whole-hour boundaries in the organization's time zone (works for zones on a half hour too).
export function floorToHour(ms, timeZone) {
  const parts = new Intl.DateTimeFormat("en-US", { timeZone, minute: "numeric", second: "numeric", hourCycle: "h23" }).formatToParts(ms)
  const get = (type) => Number(parts.find((p) => p.type === type)?.value || 0)
  return ms - get("minute") * 60000 - get("second") * 1000 - (ms % 1000)
}

// The time span all bars share: from the earliest of the first status change today and any shift start (on the hour)
// to the latest of the last shift end (on the hour) and a little past now, and never narrower than 8 hours.
export function computeAxis(items, dayStart, now, timeZone) {
  const starts = []
  const ends = []
  items.forEach(({ events, schedule }) => {
    events.forEach((e) => starts.push(Math.max(e[0], dayStart)))
    if (schedule) { starts.push(schedule.start); ends.push(schedule.end) }
  })
  const start = floorToHour(starts.length ? Math.min(...starts) : now - 4 * HOUR, timeZone)
  let end = Math.max(floorToHour(now, timeZone) + 2 * HOUR, start + 8 * HOUR)
  if (ends.length) end = Math.max(end, floorToHour(Math.max(...ends) + HOUR - 1, timeZone))
  return { start, end, span: end - start }
}

export function drawAxis(element, axis, timeZone) {
  const signature = `${axis.start}|${axis.end}`
  if (element.dataset.signature === signature) return
  element.dataset.signature = signature
  const fmt = new Intl.DateTimeFormat("en-US", { timeZone, hour: "numeric" })
  let html = ""
  for (let t = axis.start; t < axis.end; t += HOUR) {
    html += `<span class="board-tick" style="left:${((t - axis.start) / axis.span) * 100}%">${fmt.format(t).replace(" ", "").toLowerCase()}</span>`
  }
  element.innerHTML = html
}

// One agent's bar: the schedule as a light background lane, the actual statuses over it, then the red markers.
export function barHtml(item, axis, now, statuses, timeZone) {
  const { events, schedule, markers } = item
  const clock = new Intl.DateTimeFormat("en-US", { timeZone, hour: "numeric", minute: "2-digit" })
  const pct = (ms) => ((Math.min(Math.max(ms, axis.start), axis.end) - axis.start) / axis.span) * 100
  const box = (from, to, cls, title, text = "") => {
    const left = pct(from)
    const width = pct(to) - left
    return width > 0 ? `<span class="${cls}" style="left:${left}%;width:${width}%" title="${escapeHtml(title)}">${text}</span>` : ""
  }
  const line = (at, title) => `<span class="board-line" style="left:${pct(at)}%" title="${escapeHtml(title)}"></span>`

  let scheduled = ""
  if (schedule) {
    scheduled += box(schedule.start, schedule.end, "board-sched board-sched-working", `Scheduled ${clock.format(schedule.start)}–${clock.format(schedule.end)}`)
    schedule.blocks.forEach(([from, to, category]) => {
      scheduled += box(from, to, `board-sched board-sched-${category}`, `${BLOCK_LABELS[category] || category} ${clock.format(from)}–${clock.format(to)}`)
    })
  }

  const actual = events.map(([from, to, statusId]) => {
    const status = statuses[statusId] || { name: "Status", color: "#adb5bd" }
    const title = `${status.name} ${clock.format(from)}–${to ? clock.format(to) : "now"}`
    const left = pct(from)
    const width = pct(to ?? now) - left
    return width > 0 ? `<span class="board-seg" style="left:${left}%;width:${width}%;background-color:${status.color}" title="${escapeHtml(title)}"></span>` : ""
  }).join("")

  let marks = ""
  if (markers?.absent && schedule) {
    marks += box(schedule.start, schedule.end, "board-absent", `Absent: ${clock.format(schedule.start)}–${clock.format(schedule.end)}`, "Absent")
  } else if (markers) {
    if (markers.late) marks += box(markers.late[0], markers.late[1], "board-gap", `Late: ${clock.format(markers.late[0])}–${clock.format(markers.late[1])}`) + line(markers.late[0], "Shift start")
    if (markers.early) marks += box(markers.early[0], markers.early[1], "board-gap", `Left early: ${clock.format(markers.early[0])}–${clock.format(markers.early[1])}`) + line(markers.early[0], `Went offline ${clock.format(markers.early[0])}`)
  }

  return `<div class="board-lane board-lane-sched">${scheduled}</div><div class="board-lane board-lane-actual">${actual}</div>${marks}<span class="board-now" style="left:${pct(now)}%"></span>`
}
