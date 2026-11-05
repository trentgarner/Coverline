import { Controller } from "@hotwired/stimulus"

// The schedule forms: add and remove break / lunch / meeting / time-off rows, fill in the end time from the
// organization's default break and lunch lengths, "full day" PTO / VTO, copy to the rest of the week, and
// select-all by team on the bulk form.
export default class extends Controller {
  static targets = ["rows", "template", "row", "shiftStart", "shiftEnd", "overnightNote"]
  static values = { lengths: Object, date: String }

  connect() {
    this.rowTargets.forEach((row) => this.syncRow(row))
    this.shiftChanged()
  }

  // An end time earlier than the start time means the shift runs overnight.
  shiftChanged() {
    const start = this.shiftStartTarget.value
    const end = this.shiftEndTarget.value
    this.overnightNoteTarget.hidden = !(start && end && end < start)
  }

  addBlock() {
    this.counter = (this.counter || 1000) + 1
    this.rowsTarget.insertAdjacentHTML("beforeend", this.templateTarget.innerHTML.replaceAll("NEW_INDEX", this.counter))
    this.syncRow(this.rowsTarget.lastElementChild)
  }

  removeBlock(event) {
    event.target.closest("[data-schedule-form-target='row']").remove()
  }

  categoryChanged(event) {
    const row = event.target.closest("[data-schedule-form-target='row']")
    this.syncRow(row)
    this.fillEnd(row)
  }

  startChanged(event) {
    this.fillEnd(event.target.closest("[data-schedule-form-target='row']"))
  }

  // Typing an end time yourself stops it being filled in for you.
  endEdited(event) {
    event.target.dataset.touched = "1"
  }

  fullDayChanged(event) {
    this.syncRow(event.target.closest("[data-schedule-form-target='row']"))
  }

  restOfWeek() {
    this.copyBoxes.forEach((box) => {
      const weekday = new Date(`${box.value}T00:00:00`).getDay()
      box.checked = box.value > this.dateValue && weekday >= 1 && weekday <= 5
    })
  }

  clearCopy() {
    this.copyBoxes.forEach((box) => { box.checked = false })
  }

  toggleGroup(event) {
    event.target.closest("[data-group]").querySelectorAll("input[name='user_ids[]']").forEach((box) => { box.checked = event.target.checked })
  }

  get copyBoxes() {
    return this.element.querySelectorAll("input[name='copy_dates[]']")
  }

  // PTO and VTO get a "Full day" box; a full day has no times to enter.
  syncRow(row) {
    const timeOff = ["pto", "vto"].includes(row.querySelector("select").value)
    const wrap = row.querySelector("[data-role='full-day-wrap']")
    const box = wrap.querySelector("input[type='checkbox']")
    wrap.hidden = !timeOff
    if (!timeOff) box.checked = false
    row.querySelectorAll("input[type='time']").forEach((input) => { input.disabled = box.checked })
  }

  fillEnd(row) {
    const minutes = this.lengthsValue[row.querySelector("select").value]
    const start = row.querySelector("[data-role='start']").value
    const end = row.querySelector("[data-role='end']")
    if (!minutes || !start || end.dataset.touched) return
    const [hours, mins] = start.split(":").map(Number)
    const total = (hours * 60 + mins + minutes) % (24 * 60)   // past midnight wraps, for overnight shifts
    end.value = `${String(Math.floor(total / 60)).padStart(2, "0")}:${String(total % 60).padStart(2, "0")}`
  }
}
