import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["row"]

  rowTargetConnected(row) {
    if (!row.hasAttribute("data-restore-favorite-order")) return

    // Undo adds only the restored row so overlapping requests on different
    // favorites cannot bring back rows that another response removed.
    row.removeAttribute("data-restore-favorite-order")
    const next = this.rowTargets.find(item => item.dataset.favoriteOrder < row.dataset.favoriteOrder)
    if (next) next.before(row)
  }
}
