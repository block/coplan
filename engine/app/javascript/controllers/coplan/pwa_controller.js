import { Controller } from "@hotwired/stimulus"
import { registerServiceWorker } from "coplan/service_worker"

let registrationStarted = false

export default class extends Controller {
  connect() {
    // Turbo can reconnect the controller on each visit.
    if (registrationStarted) return

    registrationStarted = true
    registerServiceWorker().catch(() => {
      // Browsing still works when the browser declines worker registration.
      registrationStarted = false
    })
  }
}
