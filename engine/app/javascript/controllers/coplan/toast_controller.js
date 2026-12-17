import { Controller } from "@hotwired/stimulus"

// A self-dismissing toast. Server-rendered Turbo Stream toasts append into
// #coplan-toasts with this controller attached. Interactive toasts bind
// pause and resume so an action stays available while being used.
export default class extends Controller {
  static values = { duration: { type: Number, default: 4000 } }

  connect() {
    this.startTimer()
  }

  disconnect() {
    this.pause()
  }

  pause() {
    clearTimeout(this.timer)
  }

  resume() {
    if (this.element.matches(":hover, :focus-within") || this.element.querySelector("form[aria-busy=true]")) return

    this.startTimer()
  }

  preserve(event) {
    if (event.target === this.element) event.preventDefault()
  }

  startTimer() {
    this.pause()
    this.timer = setTimeout(() => this.element.remove(), this.durationValue)
  }
}
