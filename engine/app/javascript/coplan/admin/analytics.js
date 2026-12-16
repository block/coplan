import { Controller } from "@hotwired/stimulus"
import { application } from "controllers/application"

class AnalyticsController extends Controller {
  static targets = ["plot", "bar", "date", "total", "value"]
  static values = { points: Array, labels: Array }

  connect() {
    this.points = this.pointsValue
    this.labels = this.labelsValue
    this.bars = this.barTargets
    const selected = this.bars.findIndex(bar => bar.dataset.selected === "true")
    this.select(selected < 0 ? this.points.length - 1 : selected)
  }

  point(event) {
    const rect = this.plotTarget.getBoundingClientRect()
    this.select(Math.floor((event.clientX - rect.left) / rect.width * this.points.length))
  }

  navigate(event) {
    const last = this.points.length - 1
    const keys = {
      ArrowLeft: this.index - 1, ArrowDown: this.index - 1,
      ArrowRight: this.index + 1, ArrowUp: this.index + 1,
      Home: 0, End: last
    }
    if (!(event.key in keys)) return
    event.preventDefault()
    this.select(keys[event.key])
  }

  select(position) {
    const index = Math.max(0, Math.min(position, this.points.length - 1))
    if (index === this.index) return
    if (this.index !== undefined) this.bars[this.index].dataset.selected = "false"
    this.index = index
    this.bars[index].dataset.selected = "true"
    const point = this.points[index]
    this.dateTarget.textContent = point.date
    this.totalTarget.textContent = point.total
    this.valueTargets.forEach((element, i) => { element.textContent = point.values[i] })
    const values = this.labels.map((label, i) => `${label} ${point.values[i]}`)
    this.plotTarget.setAttribute("aria-valuenow", index + 1)
    this.plotTarget.setAttribute("aria-valuetext", [point.date, point.total, ...values].join(", "))
  }
}

application.register("coplan--analytics", AnalyticsController)
