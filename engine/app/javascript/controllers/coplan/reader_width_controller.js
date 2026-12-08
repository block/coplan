import { Controller } from "@hotwired/stimulus"

const STORAGE_KEY = "coplan.reader-width"
const WIDTH_PROPERTY = "--reader-width"
const KEYBOARD_STEP = 24
const PROXIMITY = 28

export default class extends Controller {
  static targets = ["grip"]

  connect() {
    try {
      this.restore(localStorage.getItem(STORAGE_KEY))
    } catch {
      // Keep the current page's width when browser storage is unavailable.
    }
  }

  disconnect() {
    cancelAnimationFrame(this.repositionFrame)
    this.repositionFrame = null
  }

  sync(event) {
    if (event.key === STORAGE_KEY || event.key === null) this.restore(event.newValue)
  }

  trackPointer(event) {
    if (event.pointerType === "touch") return

    this.pointer = { x: event.clientX, y: event.clientY }
    this.updateProximity()
  }

  pointerOut(event) {
    if (event.relatedTarget === null) this.clearPointer()
  }

  clearPointer() {
    this.pointer = null
    this.updateProximity()
  }

  updateProximity() {
    if (this.drag) return

    const grip = this.gripTarget
    const bounds = grip.getBoundingClientRect()
    const pointer = this.pointer
    const nearby = Boolean(pointer && bounds.width &&
      pointer.x >= bounds.left - PROXIMITY && pointer.x <= bounds.right + PROXIMITY &&
      pointer.y >= bounds.top - PROXIMITY && pointer.y <= bounds.bottom + PROXIMITY)
    grip.toggleAttribute("data-nearby", nearby)
  }

  start(event) {
    if (event.button !== 0 || this.drag) return

    this.drag = {
      pointerId: event.pointerId,
      startX: event.clientX,
      startWidth: this.element.getBoundingClientRect().width,
      savedWidth: document.documentElement.style.getPropertyValue(WIDTH_PROPERTY),
      changed: false
    }
    this.gripTarget.setAttribute("data-resizing", "")
    event.currentTarget.setPointerCapture(event.pointerId)
  }

  move(event) {
    if (event.pointerId !== this.drag?.pointerId) return

    // Each edge moves half the width change, so the grip keeps up with the pointer.
    const width = this.clamp(this.drag.startWidth + 2 * (event.clientX - this.drag.startX))
    if (width === null) return this.cancel(event)

    this.drag.changed ||= width !== Math.round(this.drag.startWidth)
    if (this.drag.changed) this.apply(width)
  }

  finish(event) {
    if (event.pointerId !== this.drag?.pointerId) return

    this.move(event)
    if (!this.drag) return
    if (this.drag.changed) this.remember(this.clamp(this.element.getBoundingClientRect().width))
    this.endDrag()
  }

  cancel(event) {
    if (event.pointerId !== this.drag?.pointerId) return

    this.restore(this.drag.savedWidth)
    this.endDrag()
  }

  endDrag() {
    this.drag = null
    this.gripTarget.removeAttribute("data-resizing")
    this.updateProximity()
  }

  narrower(event) {
    this.adjust(event, -KEYBOARD_STEP)
  }

  wider(event) {
    this.adjust(event, KEYBOARD_STEP)
  }

  adjust(event, delta) {
    event.preventDefault()
    const width = this.clamp(this.element.getBoundingClientRect().width + delta)
    if (width !== null) this.setWidth(width)
  }

  reset(event) {
    event.preventDefault()
    this.setWidth(null)
  }

  clamp(width) {
    const style = getComputedStyle(this.element)
    const maximum = parseFloat(style.maxWidth)
    const minimum = parseFloat(style.minWidth)
    if (!Number.isFinite(maximum) || !Number.isFinite(minimum)) return null

    return Math.round(Math.min(maximum, Math.max(minimum, width)))
  }

  setWidth(width) {
    this.apply(width)
    this.remember(width)
  }

  restore(stored) {
    const width = parseFloat(stored)
    this.apply(Number.isFinite(width) && width > 0 ? width : null)
  }

  apply(width) {
    const style = document.documentElement.style
    const value = width === null ? "" : `${width}px`
    if (style.getPropertyValue(WIDTH_PROPERTY) === value) return

    if (value) style.setProperty(WIDTH_PROPERTY, value)
    else style.removeProperty(WIDTH_PROPERTY)

    this.repositionFrame ??= requestAnimationFrame(() => {
      this.repositionFrame = null
      window.dispatchEvent(new CustomEvent("coplan:reader-width-changed"))
    })
  }

  remember(width) {
    try {
      if (width === null) localStorage.removeItem(STORAGE_KEY)
      else localStorage.setItem(STORAGE_KEY, String(width))
    } catch {
      // Resizing still works for the current page without storage.
    }
  }
}
