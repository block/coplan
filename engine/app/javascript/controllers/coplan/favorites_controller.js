import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["query", "row", "noMatches"]

  connect() {
    this.refreshRows()
  }

  refreshRows(event) {
    if (event && event.target !== this.element) return

    this.rows = this.rowTargets.map(row => [row, this.normalize(row.dataset.searchText)])
    this.filter()
  }

  filter() {
    const terms = this.normalize(this.queryTarget.value).trim().split(/\s+/)
    let hasMatch = false
    for (const [row, text] of this.rows) {
      row.hidden = !terms.every(term => text.includes(term))
      if (!row.hidden) hasMatch = true
    }
    if (this.hasNoMatchesTarget) this.noMatchesTarget.hidden = hasMatch
  }

  openFirst(event) {
    if (event.isComposing) return

    event.preventDefault()
    const firstMatch = this.rowTargets.find(row => !row.hidden)
    firstMatch?.querySelector(".plan-row__title").click()
  }

  normalize(text) {
    return text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "").replace(/[/\-]+/g, " ")
  }
}
