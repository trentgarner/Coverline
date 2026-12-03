import { Controller } from "@hotwired/stimulus"
import { computeAxis, drawAxis, barHtml } from "controllers/timeline_bar"

// One agent's schedule tracker for today (the agent page): the schedule on top, what they actually did underneath.
// Redraws when the page is refreshed by a live update, and every 30 seconds so the "now" line keeps moving.
export default class extends Controller {
  static targets = ["axis", "bar"]
  static values = { events: Array, statuses: Object, schedule: Object, markers: Object, timeZone: String, dayStart: Number, serverNow: Number }

  connect() {
    this.loadedAt = Date.now()
    this.draw()
    this.timer = setInterval(() => this.draw(), 30000)
    // A page refresh (morph) empties the bar the server rendered, whether or not any figure changed, so redraw after it.
    this.onMorph = () => this.draw()
    document.addEventListener("turbo:morph", this.onMorph)
  }

  disconnect() {
    clearInterval(this.timer)
    document.removeEventListener("turbo:morph", this.onMorph)
  }

  eventsValueChanged() { if (this.loadedAt) this.draw() }
  scheduleValueChanged() { if (this.loadedAt) this.draw() }
  markersValueChanged() { if (this.loadedAt) this.draw() }

  // A refresh brings a new server time; measure from now, not from the original page load.
  serverNowValueChanged() { if (this.loadedAt) this.loadedAt = Date.now() }

  draw() {
    const now = Date.now() + (this.serverNowValue ? this.serverNowValue - this.loadedAt : 0)
    const schedule = this.hasScheduleValue && this.scheduleValue.start ? this.scheduleValue : null
    const item = { events: this.eventsValue, schedule, markers: this.markersValue }
    const axis = computeAxis([ item ], this.dayStartValue, now, this.timeZoneValue)
    drawAxis(this.axisTarget, axis, this.timeZoneValue)
    this.barTarget.innerHTML = barHtml(item, axis, now, this.statusesValue, this.timeZoneValue)
  }
}
