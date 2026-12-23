import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["button", "error"]
  static values = { addLabel: String, removeLabel: String }

  sync({ detail: { favorited } }) {
    this.buttonTarget.setAttribute("aria-pressed", String(favorited))
    this.buttonTarget.title = favorited ? this.removeLabelValue : this.addLabelValue
    this.buttonTarget.form.elements.namedItem("favorited").value = String(!favorited)
  }

  rememberFocus() {
    this.hadFocus = document.activeElement === this.buttonTarget
  }

  beforeResponse(event) {
    if (event.detail.fetchResponse.failed) event.preventDefault()
  }

  finished(event) {
    if (this.hadFocus && document.activeElement === document.body) {
      this.buttonTarget.focus({ preventScroll: true })
    }
    if (!event.detail.success) {
      document.getElementById("coplan-toasts").append(this.errorTarget.content.cloneNode(true))
    }
  }
}
