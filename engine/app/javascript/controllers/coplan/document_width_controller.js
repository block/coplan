import { t } from "coplan/ui_messages"
import { Controller } from "@hotwired/stimulus"

/*
 * coplan--document-width
 *
 * Sets how wide plan pages and the editor are on <html data-document-width>
 * as soon as a width is picked, then saves it in the background. Turbo keeps
 * <html> across navigations, so the next plan opened in this tab already
 * uses the new width.
 *
 * Saves go out one at a time, in the order they were picked, so the server
 * always ends on the latest pick. Only the latest pick's outcome touches the
 * page: a save that doesn't land puts back the width the server last
 * confirmed, on the radios and on <html>, and says so.
 */
export default class extends Controller {
  static targets = ["error"]
  static values = { url: String }

  connect() {
    this.saved = this.element.querySelector("input[name='document_width']:checked")?.value
    this.saving = null
  }

  select(event) {
    const width = event.target.value
    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.content
    this._apply(width)
    this._setError("")

    const save = this.saving = (this.saving || Promise.resolve())
      .then(() => this._save(width, csrfToken))
      .then(ok => {
        if (ok) this.saved = width
        return ok
      })
    save.then(ok => {
      if (save !== this.saving) return
      this.saving = null
      if (ok) return

      if (this.saved) {
        const restored = this.element.querySelector(`input[name='document_width'][value='${this.saved}']`)
        if (restored) restored.checked = true
        this._apply(this.saved)
      }
      this._setError(t("coplan.client.settings.save_document_width_failed"))
    })
  }

  async _save(width, csrfToken) {
    try {
      const response = await fetch(this.urlValue, {
        method: "PATCH",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded",
          "X-CSRF-Token": csrfToken
        },
        body: `document_width=${encodeURIComponent(width)}`
      })
      return response.ok
    } catch {
      // Offline or the request never landed — same outcome as a refusal.
      return false
    }
  }

  _apply(width) {
    document.documentElement.dataset.documentWidth = width
  }

  _setError(message) {
    if (!this.hasErrorTarget) return
    this.errorTarget.textContent = message
    this.errorTarget.hidden = message === ""
  }
}
