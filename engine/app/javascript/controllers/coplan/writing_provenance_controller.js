import { t } from "coplan/ui_messages"
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["trigger", "panel", "details", "highlight", "inspection", "tooltip", "error"]
  static values = { url: String, revision: Number }

  connect() {
    this.abort = new AbortController()
    this.attempts = 0
    // A native popover can open before a cold-loaded controller connects.
    if (this.panelTarget.matches(":popover-open")) { this.position(); this.load() }
  }
  disconnect() {
    this.abort.abort()
    clearTimeout(this.retryTimer)
    this.clearHighlights()
  }

  toggle(event) {
    if (event.newState !== "open") return
    this.position()
    if (!this.loaded) this.load()
  }

  dismiss() { this.hideTooltip(); if (this.panelTarget.matches(":popover-open")) this.panelTarget.hidePopover() }

  editorReady() { this.finish(); this.editing = true; this.updateAvailability() }
  editorClosed() { this.updateAvailability() }
  readerUpdated() { this.editing = Boolean(document.querySelector('[data-editing="true"]')); this.finish(); this.updateAvailability() }
  updateAvailability() {
    if (!this.hasHighlightTarget) return
    const editing = this.editing || document.querySelector('[data-editing="true"]')
    this.highlightTarget.disabled = Boolean(editing)
    this.highlightTarget.textContent = editing ? t("coplan.client.reader.finish_editing") : t("coplan.client.reader.inspect_writing")
  }
  preventEdit(event) { if (this.highlighted) { event.preventDefault(); event.stopImmediatePropagation() } }
  inspectionKey(event) {
    if (!this.highlighted || event.ctrlKey || event.metaKey || event.altKey) return
    const documentAction = event.target.closest("#plan-content-body") && !event.target.closest(".deck-toolbar__step") && ["Enter", " "].includes(event.key)
    if (documentAction || ["c", "e"].includes(event.key.toLowerCase())) { event.preventDefault(); event.stopImmediatePropagation() }
  }
  inspectClick(event) {
    if (!this.highlighted) return
    if (event.target.closest(".deck-toolbar__step")) return
    if (event.target.closest('#plan-content-body, #plan-toolbar a, .site-nav__edit')) {
      event.preventDefault(); event.stopImmediatePropagation()
      this.hover(event)
    }
  }
  finish(event) {
    if (this.highlighted) event?.preventDefault()
    this.clearHighlights()
    if (this.hasHighlightTarget) this.highlightTarget.setAttribute("aria-pressed", "false")
  }
  hideTooltip() { if (this.tooltipTarget.matches(":popover-open")) this.tooltipTarget.hidePopover(); this.hovered = null }

  hover(event) {
    if (!this.highlighted) return
    const root = document.getElementById("plan-content-body")
    if (!root?.contains(event.target)) { this.hideTooltip(); return }
    const caret = document.caretPositionFromPoint?.(event.clientX, event.clientY)
    const fallback = !caret && document.caretRangeFromPoint?.(event.clientX, event.clientY)
    const node = caret?.offsetNode || fallback?.startContainer
    const offset = caret?.offset ?? fallback?.startOffset
    const entry = this.nodeRanges?.get(node)?.find(item => offset >= item.range.startOffset && offset < item.range.endOffset)
    // A caret may snap to the nearest text outside its actual painted bounds.
    const onText = entry && [...entry.range.getClientRects()].some(rect => event.clientX >= rect.left && event.clientX <= rect.right && event.clientY >= rect.top && event.clientY <= rect.bottom)
    if (!onText) { this.hideTooltip(); return }
    if (this.hovered !== entry) {
      this.hovered = entry
      const source = entry.source || {kind:"unknown"}
      const agent = [...new Set([source.agent_name, source.harness_name].filter(Boolean))].join(" · ") || t("coplan.client.reader.ai_agent")
      const who = source.kind === "human" ? source.user_name || "Human" : source.kind === "ai" ? agent : t("coplan.client.reader.unknown_author")
      const title = document.createElement("strong"); title.textContent = who
      const detail = document.createElement("span")
      const date = source.origin_at && new Date(source.origin_at)
      const minutes = date ? Math.round((date.getTime() - Date.now()) / 60000) : null
      const relative = minutes === null ? null : new Intl.RelativeTimeFormat(undefined,{numeric:"auto"}).format(Math.abs(minutes) < 60 ? minutes : Math.abs(minutes) < 1440 ? Math.round(minutes / 60) : Math.round(minutes / 1440), Math.abs(minutes) < 60 ? "minute" : Math.abs(minutes) < 1440 ? "hour" : "day")
      detail.textContent = [source.origin_revision && t("coplan.client.reader.added_in_version", { revision: source.origin_revision }), relative].filter(Boolean).join(" · ") || t("coplan.client.reader.origin_unrecorded")
      const context = document.createElement("small")
      context.textContent = [source.model, source.kind === "unknown" && source.user_name && t("coplan.client.reader.added_by", { name: source.user_name }), date && date.toLocaleString(document.documentElement.lang,{dateStyle:"medium",timeStyle:"short"})].filter(Boolean).join(" · ")
      this.tooltipTarget.replaceChildren(title, detail, context)
      this.tooltipTarget.showPopover()
    }
    const width = this.tooltipTarget.offsetWidth, height = this.tooltipTarget.offsetHeight
    this.tooltipTarget.style.left = `${Math.max(8, Math.min(event.clientX + 12, document.documentElement.clientWidth - width - 8))}px`
    this.tooltipTarget.style.top = `${Math.max(8, event.clientY + 18 + height > innerHeight - 80 ? event.clientY - height - 12 : event.clientY + 18)}px`
  }

  position() {
    if (!this.panelTarget.matches(":popover-open")) return
    const rect = this.triggerTarget.getBoundingClientRect()
    const viewportWidth = document.documentElement.clientWidth
    this.panelTarget.style.maxWidth = `${Math.max(0, viewportWidth - 24)}px`
    const width = this.panelTarget.offsetWidth
    this.panelTarget.style.left = `${Math.max(12, Math.min(rect.left, viewportWidth - width - 12))}px`
    this.panelTarget.style.top = `${Math.max(12, Math.min(rect.bottom + 8, innerHeight - this.panelTarget.offsetHeight - 12))}px`
  }

  async load() {
    if (this.loading || this.abort.signal.aborted) return
    this.loading = true
    this.detailsTarget.setAttribute("aria-busy", "true")
    try {
      const response = await fetch(this.urlValue, { headers: { Accept: "text/html" }, signal: this.abort.signal })
      if (response.status === 202) {
        this.detailsTarget.textContent = t("coplan.client.reader.calculating_origin")
        if (++this.attempts < 5) this.retryTimer = setTimeout(() => this.load(), 1500)
        else this.showRetry(t("coplan.client.reader.still_calculating"))
        return
      }
      if (!response.ok || response.redirected) throw new Error(t("coplan.client.reader.load_origin_failed"))
      const html = await response.text()
      if (this.abort.signal.aborted) return
      this.detailsTarget.innerHTML = html
      this.loaded = true
      this.updateAvailability()
      this.position()
    } catch (error) {
      if (error.name !== "AbortError") this.showRetry(t("coplan.client.reader.load_origin_failed"))
    } finally {
      this.loading = false
      if (!this.abort.signal.aborted) this.detailsTarget.removeAttribute("aria-busy")
    }
  }

  showRetry(message) {
    const text = document.createElement("p"); text.textContent = message
    const retry = document.createElement("button"); retry.type = "button"; retry.textContent = t("coplan.client.reader.retry")
    retry.className = "btn btn--ghost btn--sm"; retry.dataset.action = "coplan--writing-provenance#retry"
    this.detailsTarget.replaceChildren(text, retry)
    this.position()
  }
  retry() { this.attempts = 0; this.load() }

  async highlight() {
    if (this.highlighted) { this.finish(); return }
    if (this.editing || document.querySelector('[data-editing="true"]')) { this.updateAvailability(); return }
    if (!globalThis.Highlight || !globalThis.CSS?.highlights) {
      this.highlightTarget.textContent = t("coplan.client.reader.source_highlights_unavailable")
      this.highlightTarget.disabled = true
      return
    }
    const root = document.getElementById("plan-content-body")
    if (!root || root.querySelector("[contenteditable=true]")) {
      this.highlightTarget.textContent = t("coplan.client.reader.close_editor")
      return
    }
    this.highlightTarget.disabled = true
    this.highlightTarget.textContent = t("coplan.client.reader.loading_sources")
    if (this.hasErrorTarget) this.errorTarget.hidden = true
    try {
      const response = await fetch(this.urlValue, { headers: { Accept: "application/json" }, signal: this.abort.signal })
      if (response.status === 422) throw new Error((await response.json()).error)
      if (!response.ok || response.redirected || response.status === 202) throw new Error(t("coplan.client.reader.sources_unavailable"))
      const data = await response.json()
      if (this.abort.signal.aborted) return
      const displayedRevision = Number(root?.getAttribute("data-coplan--live-update-revision-value"))
      if (data.revision !== this.revisionValue || data.revision !== displayedRevision) throw new Error(t("coplan.client.reader.source_document_changed"))
      if (this.editing || document.querySelector('[data-editing="true"]')) { this.updateAvailability(); return }
      const ranges = this.sourceRanges(root, data.rendered)
      if (!Object.values(ranges).some(list => list.length)) throw new Error(t("coplan.client.reader.no_source_matches"))
      for (const [kind, list] of Object.entries(ranges)) CSS.highlights.set(`coplan-writing-${kind}`, new Highlight(...list))
      this.highlighted = true
      window.getSelection()?.removeAllRanges()
      this.inspectionTarget.hidden = false
      document.body.dataset.writingInspection = "true"
      this.dismiss()
      this.highlightTarget.textContent = t("coplan.client.reader.inspect_writing")
      this.highlightTarget.setAttribute("aria-pressed", "true")
    } catch (error) {
      if (error.name !== "AbortError") {
        this.highlightTarget.textContent = t("coplan.client.reader.inspect_writing")
        if (this.hasErrorTarget) { this.errorTarget.textContent = error.message; this.errorTarget.hidden = false }
        this.position()
      }
    } finally { if (!this.abort.signal.aborted) this.highlightTarget.disabled = Boolean(this.editing || document.querySelector('[data-editing="true"]')) }
  }

  sourceRanges(root, rendered) {
    const ranges = { human: [], ai: [], unknown: [] }
    this.nodeRanges = new WeakMap()
    let end = 0
    const spans = rendered.runs.map(([length, key]) => { const from = end; end += length; const source = rendered.sources[key]; return { from, to: end, source, kind: source?.kind || "unknown" } })
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
    let cursor = 0, spanIndex = 0, rangeCount = 0, node
    while ((node = walker.nextNode())) {
      const parent = node.parentElement
      if (parent.closest("button, script, style, svg, .document-component, .deck-toolbar, .deck-notes, .mermaid-diagram, .mermaid-container, .mermaid, .code-header, .iframe-content-block, .iframe-content-block__unavailable, [data-source-badge], [data-math-style], [contenteditable]")) continue
      const offsets = [], chars = []
      let offset = 0
      for (const char of node.textContent) {
        if (!/\s/u.test(char)) { chars.push(char); for (let i = 0; i < char.length; i++) offsets.push(offset + i) }
        offset += char.length
      }
      const text = chars.join("")
      if (!text) continue
      const start = rendered.text.indexOf(text, cursor)
      if (start < 0) continue
      while (spanIndex < spans.length && spans[spanIndex].to <= start) spanIndex++
      for (let index = spanIndex; index < spans.length && spans[index].from < start + text.length; index++) {
        const span = spans[index]
        if (!ranges[span.kind] || span.to <= start || span.from >= start + text.length) continue
        const from = Math.max(start, span.from) - start, to = Math.min(start + text.length, span.to) - start
        if (++rangeCount > 10000) throw new Error(t("coplan.client.reader.too_large_to_inspect"))
        const range = document.createRange()
        range.setStart(node, offsets[from]); range.setEnd(node, offsets[to - 1] + 1)
        ranges[span.kind].push(range)
        const entries = this.nodeRanges.get(node) || []
        entries.push({range, source:span.source})
        this.nodeRanges.set(node, entries)
      }
      cursor = start + text.length
    }
    return ranges
  }

  clearHighlights() {
    if (this.highlighted) for (const kind of ["human", "ai", "unknown"]) CSS.highlights.delete(`coplan-writing-${kind}`)
    this.highlighted = false
    this.nodeRanges = null
    delete document.body.dataset.writingInspection
    if (this.hasInspectionTarget) this.inspectionTarget.hidden = true
    this.hideTooltip()
  }
}
