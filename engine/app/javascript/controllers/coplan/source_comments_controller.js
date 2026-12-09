import { t } from "coplan/ui_messages"
import { Controller } from "@hotwired/stimulus"
import { captureReactionFocus } from "coplan/reaction_focus"
import { commentWindowTop } from "coplan/comment_window"
import { revealSections } from "coplan/collapsed_sections"

// The panel stays inside this Stimulus scope, even in the modal expander.
// Only signed source ranges cross the wire; SVG ids are render-time lookup
// keys, and never become comment identities.
export default class extends Controller {
  static targets = ["panel", "quote", "discussions", "token", "revision", "body", "outdated", "composer", "threadTools", "preview", "imageStatus", "attachment", "region", "file", "discard"]

  connect() {
    this.drafts = new Map()
    this.annotationDrafts = new Map()
    this.replyDrafts = new Map()
    this.panelHome = document.createComment("element comment panel")
    this.panelTarget.before(this.panelHome)
    this.threads = this.element.querySelector("#plan-threads")
    this.observer = new MutationObserver(() => this.refresh())
    if (this.threads) this.observer.observe(this.threads, { childList: true, subtree: true })
    this.panelObserver = new ResizeObserver(() => this.positionPanel())
    this.panelObserver.observe(this.panelTarget)
    this.refresh()
  }

  disconnect() {
    this.clearAnnotation()
    this.deferredReactionRender = null
    this.observer?.disconnect()
    this.panelObserver?.disconnect()
    this.panelHome?.remove()
  }

  beforeCache() {
    this.dismiss()
  }

  key(event) {
    if (event.ctrlKey || event.metaKey || event.altKey || !["Enter", " ", "c", "C"].includes(event.key) || event.target.closest("button, input, textarea, [contenteditable]")) return
    if (!window.getSelection().isCollapsed) return
    const element = event.target.closest("[data-source-target]")
    if (!element) return
    const diagram = element.closest(".mermaid-diagram, .expander--diagram")
    if (diagram && (event.key.toLowerCase() === "c" || !diagram.classList.contains("is-comment-mode"))) return
    if (event.target.closest("a") && !diagram?.classList.contains("is-comment-mode")) return
    event.preventDefault()
    event.stopPropagation()
    this.show(element)
  }

  focusComposer() {
    const textarea = this.composerTarget.hidden
      ? this.discussionsTarget.querySelector(".thread-popover__reply textarea")
      : this.bodyTarget
    if (textarea) textarea.focus({ preventScroll: true })
    else this.focusClose()
  }

  focusClose() {
    Array.from(this.panelTarget.querySelectorAll('[data-action~="coplan--source-comments#dismiss"]'))
      .find(button => button.getClientRects().length)?.focus({ preventScroll: true })
  }

  discussionKey(event) {
    if (!this.panelTarget.matches(":popover-open") || event.defaultPrevented || event.isComposing || event.keyCode === 229) return
    if (event.ctrlKey || event.metaKey || event.altKey || event.target.closest("input, textarea, select, [contenteditable]")) return
    const activeId = document.getElementById(this.panelTarget.dataset.navigationThreadId)?.dataset.threadId
    const activeDiscussion = this.discussionsTarget.children.length > 1
      ? Array.from(this.discussionsTarget.children).find(thread => thread.dataset.threadId === activeId)
      : null
    const discussion = event.target.closest(".source-comments__discussion") || activeDiscussion || this.panelTarget
    if (event.key === "r") {
      discussion.querySelector(".thread-popover__reply textarea")?.focus({ preventScroll: true })
    } else if (event.key === "e") {
      discussion.querySelector('form[data-action-name="resolve"]')?.requestSubmit()
    } else return
    event.preventDefault()
    event.stopPropagation()
  }

  select(event) {
    if (event.target.closest("input, button, mark.anchor-highlight") || !window.getSelection().isCollapsed) return
    const element = event.target.closest("[data-source-target]")
    if (!element) return
    const diagram = element.closest(".mermaid-diagram, .expander--diagram")
    if (event.target.closest("a")) {
      if (!diagram?.classList.contains("is-comment-mode")) return
      event.preventDefault()
    }
    if (diagram && !diagram.classList.contains("is-comment-mode") && !event.target.closest("[data-source-badge]")) return
    if (element.matches("td, th") && !event.target.closest("[data-source-badge]")) {
      this.browse(element)
      element.focus({ preventScroll: true })
      return
    }
    this.show(element, this.showResolved, !event.target.closest("[data-source-badge]"))
    return true
  }

  get showResolved() {
    return !this.element.classList.contains("plan-layout--hide-resolved")
  }

  resolvedVisibilityChanged() {
    this.includeResolved = this.showResolved
    this.saveReplyDrafts()
    this.refresh()
  }

  show(element, includeResolved = this.showResolved, focusReply = true, annotation = null) {
    // Badges are rebuilt on broadcasts; anchor to the lasting connection.
    if (element.ownerSVGElement && JSON.parse(element.dataset.sourceTarget).kind === "mermaid_edge") {
      element = Array.from(element.ownerSVGElement.querySelectorAll("path.flowchart-link[data-source-target]:not(.source-edge-hit)"))
        .find(path => path.dataset.sourceTarget === element.dataset.sourceTarget) || element
    }
    this.includeResolved = includeResolved
    this.openThreadIds = new Set()
    this.clearBrowse()
    this.saveReplyDrafts()
    this.saveDraft()
    this.clearAnnotation()
    const target = JSON.parse(element.dataset.sourceTarget)
    this.selection = target
    this.selectionBeforeUpdate = null
    this.showingOutdated = false
    this.trigger = element
    const preview = element.cloneNode(true)
    preview.querySelectorAll("[data-source-badge], button").forEach(el => el.remove())
    this.quoteTarget.closest(".comment-form__anchor").hidden = target.kind === "table_cell"
    this.quoteTarget.textContent = target.kind === "table_cell" ? "" : target.kind === "mermaid_diagram" ? target.label :
      preview.textContent.trim() || target.label
    if (annotation) {
      this.annotation = annotation
      this.discardTarget.hidden = false
      this.renderAnnotation()
    }
    const expanded = element.closest("dialog.expander, .document-component:popover-open")
    const draft = annotation || this.drafts.get(target.token)
    this.openDraft = draft
    this.tokenTarget.value = draft?.target?.token || target.token
    this.revisionTarget.value = draft?.revision || expanded?.dataset.sourceRevision || this.sourceRevision(element)
    const canReattach = !draft?.body && (annotation || !this.matchingThreads(target).some(thread => thread.dataset.threadStatus === "open"))
    this.bodyTarget.value = draft?.body || (canReattach && this.reattachDraft) || ""
    if (canReattach || draft?.body) this.reattachDraft = null
    this.element.querySelector("#source-comment-error").textContent = ""

    const panel = this.panelTarget
    try { panel.hidePopover() } catch {}
    if (expanded) expanded.append(panel)
    else this.panelHome.after(panel)
    this.renderDiscussions()
    this.paintSelection()
    panel.showPopover()
    this.positionPanel()
    this.discussionsTarget.scrollTop = 0
    if (focusReply) this.focusComposer()
    else this.focusClose()
  }

  browse(element) {
    this.clearBrowse()
    this.browseTarget = element
    this.trigger = element
    element.classList.add("is-source-browsing")
  }

  browseFocus(event) {
    if (event.target !== this.browseTarget && event.target.matches("td[data-source-target], th[data-source-target]")) this.browse(event.target)
  }

  commentOnCell(event) {
    const dialog = event.currentTarget.closest("dialog")
    const cell = dialog?.contains(this.browseTarget) ? this.browseTarget : dialog?.querySelector(".is-cursor[data-source-target]")
    if (cell) this.show(cell)
  }

  saveDraft() {
    if (!this.selection) return
    const target = this.openDraft?.target || this.selection
    const token = target.token
    const body = this.bodyTarget.value
    const drafts = this.annotation ? this.annotationDrafts : this.drafts
    if (this.panelTarget.querySelector("#source-comment-error [data-selection-changed]")) {
      this.reattachDraft = body
      drafts.delete(token)
    } else if (body.trim()) {
      const revision = this.openDraft?.revision || this.revisionTarget.value
      const draft = Object.assign(this.openDraft || this.annotation || {}, { body, revision, target })
      drafts.set(token, draft)
      this.openDraft = draft
    } else drafts.delete(token)
  }

  resumeAnnotation(event) {
    const draft = this.annotationDrafts.get(JSON.parse(event.target.dataset.sourceTarget).token)
    if (!draft) return
    event.preventDefault()
    this.show(event.target, this.showResolved, true, draft)
  }

  discardAnnotation() {
    this.bodyTarget.value = ""
    this.dismiss()
  }

  componentAnnotation(event) {
    const annotation = event.detail
    this.show(event.target, this.showResolved, true, annotation)
    annotation.capture.then(({label, png}) => {
      annotation.capture = null
      if (label) annotation.region.label = label
      annotation.png = png
      if (this.annotation !== annotation) return
      this.renderAnnotation()
      if (this.postAfterCapture) {
        this.postAfterCapture = false
        this.composerTarget.requestSubmit(this.composerTarget.querySelector('[type="submit"]'))
      }
    })
  }

  waitForImage(event) {
    if (!this.annotation?.capture) return
    event.preventDefault()
    this.postAfterCapture = true
    this.imageStatusTarget.classList.remove("visually-hidden")
    this.imageStatusTarget.textContent = t("coplan.client.components.posting")
  }

  renderAnnotation() {
    const {region, capture, png} = this.annotation
    this.regionTarget.value = JSON.stringify(region)
    this.regionTarget.disabled = false
    const area = region.w || region.h ? t("coplan.client.components.area", region) : t("coplan.client.components.point", region)
    this.quoteTarget.textContent = [this.selection.label, region.quote || region.label, area, !capture && !png && t("coplan.client.components.image_unavailable")].filter(Boolean).join(" · ")
    this.imageStatusTarget.classList.add("visually-hidden")
    this.imageStatusTarget.textContent = capture ? t("coplan.client.components.preparing") : ""
    this.attachmentTarget.hidden = !capture && !png
    this.attachmentTarget.style.aspectRatio = `${region.width} / ${region.height}`
    if (!png) return
    const transfer = new DataTransfer()
    transfer.items.add(new File([png], "component.png", {type: "image/png"}))
    this.fileTarget.files = transfer.files
    this.fileTarget.disabled = false
    this.previewURL = URL.createObjectURL(png)
    this.previewTarget.src = this.previewURL
    this.previewTarget.hidden = false
  }

  componentDiscussions(event) {
    this.show(event.currentTarget.parentElement.querySelector("[data-source-target]"))
  }

  clearAnnotation() {
    if (this.previewURL) URL.revokeObjectURL(this.previewURL)
    this.previewURL = null
    this.annotation = null
    this.postAfterCapture = false
    if (!this.hasRegionTarget) return
    this.attachmentTarget.hidden = this.discardTarget.hidden = true
    this.imageStatusTarget.textContent = ""
    this.regionTarget.disabled = this.fileTarget.disabled = this.previewTarget.hidden = true
    this.fileTarget.value = this.regionTarget.value = ""
    this.previewTarget.removeAttribute("src")
  }

  commentOnDiagram(event) {
    this.show(event.currentTarget)
  }

  clearBrowse() {
    this.browseTarget?.classList.remove("is-source-browsing")
    this.browseTarget = null
  }

  dismissFromOutside(event) {
    if (!this.panelTarget.matches(":popover-open") || this.panelTarget.contains(event.target)) return
    // Preserve drafts without consuming the click or moving focus away from
    // whatever the reader is choosing next (including another source target).
    this.dismiss(null, false)
  }

  panelToggled(event) {
    // Shared discussion navigation can close the native popover directly.
    // Ignore a queued close if show() has already reopened it for a new target.
    if (event.newState === "closed" && !this.panelTarget.matches(":popover-open") && (this.selection || this.showingOutdated)) {
      this.dismiss(null, false)
    }
  }

  dismiss(event, restoreFocus = true) {
    // Let nested link entry cancel itself before dismissing the discussion.
    if (event?.key === "Escape" && event.target.closest?.(".composer__link:not([hidden])")) return
    // This document capture handler runs before the nested menu receives Escape.
    if (event?.key === "Escape" && document.querySelector(".microphone-settings__panel:popover-open, .comment-reactions__picker:popover-open")) return
    this.panelTarget.dispatchEvent(new CustomEvent("coplan:composer-close", { bubbles: true }))
    if (event && !this.panelTarget.matches(":popover-open")) return
    event?.preventDefault()
    event?.stopPropagation()
    this.saveDraft()
    this.saveReplyDrafts()
    this.clearBrowse()
    try { this.panelTarget.hidePopover() } catch {}
    if (this.panelHome.nextSibling !== this.panelTarget) this.panelHome.after(this.panelTarget)
    this.clearAnnotation()
    this.selection = null
    this.openDraft = null
    this.selectionBeforeUpdate = null
    this.openThreadIds = new Set()
    this.showingOutdated = false
    this.paintSelection()
    if (restoreFocus) this.trigger?.focus({ preventScroll: true })
  }

  // Expander sends this before removing its dialog. Preserve the one panel
  // (and any typed draft) instead of deleting it with the modal.
  expanderClosing(event) {
    if (!event.target.contains(this.panelTarget) && !event.target.contains(this.browseTarget)) return
    this.dismiss()
  }

  beforeContentReplaced(event) {
    if (event.target.contains(this.panelTarget)) this.dismiss(null, false)
    // The grid/diagram controller closes its expander after the body swap.
    // Save its open draft now so it can move with the other stored drafts.
    else if (event.target.id === "plan-content-body" && this.panelTarget.closest("dialog.expander[open]")) this.saveDraft()
  }

  submitted(event) {
    if (!event.detail.success) return
    if (event.target.dataset.actionName === "resolve") {
      this.dismiss()
      return
    }
    if (event.target.contains(this.bodyTarget)) {
      const token = this.openDraft?.target?.token || this.selection?.token
      if (!this.regionTarget.disabled && this.selection) this.quoteTarget.textContent = this.selection.label
      this.clearAnnotation()
      this.bodyTarget.value = ""
      this.drafts.delete(token)
      this.annotationDrafts.delete(token)
      this.openDraft = null
      this.selectionBeforeUpdate = null
    } else {
      event.target.querySelectorAll("textarea").forEach(textarea => { textarea.value = "" })
      this.replyDrafts.delete(event.target.closest("[data-thread-id]")?.dataset.threadId)
    }
    // Streams may render before or after submit-end. Reconcile here and
    // on canonical-thread mutations, preserving other threads' reply forms.
    this.renderDiscussions()
  }

  matchingThreads(target) {
    return Array.from(this.threads?.children || []).filter(thread =>
      thread.dataset.anchorDigest === target.digest && thread.dataset.anchorKind === target.kind && thread.dataset.outOfDate !== "true" &&
      Number(thread.dataset.anchorStart) === target.start && Number(thread.dataset.anchorEnd) === target.end &&
      thread.dataset.anchorText === target.text)
  }

  sourceRevision(element) {
    return element?.closest("form.document-editor")?.getAttribute("data-coplan--editor-revision-value") ||
      this.element.querySelector("#plan-content-body")?.getAttribute("data-coplan--live-update-revision-value") || ""
  }

  saveReplyDrafts() {
    this.discussionsTarget.querySelectorAll("[data-thread-id]").forEach(thread => {
      const textarea = thread.querySelector(".thread-popover__reply textarea")
      if (textarea) this.replyDrafts.set(thread.dataset.threadId, textarea.value)
    })
  }

  showOutdated() {
    this.dismiss()
    this.showingOutdated = true
    this.composerTarget.hidden = true
    this.renderDiscussions()
    this.panelTarget.showPopover()
    this.positionPanel()
    this.focusClose()
  }

  openThread(event) {
    const data = this.threads?.querySelector(`[data-thread-id="${CSS.escape(event.detail.threadId)}"]`)
    if (!data) return
    if (data.dataset.outOfDate === "true") this.showOutdated()
    else {
      const surface = this.element.querySelector("dialog.expander[open]") || this.element
      const element = Array.from(surface.querySelectorAll("[data-source-target]")).find(el =>
        !el.classList.contains("source-edge-hit") && this.matchingThreads(JSON.parse(el.dataset.sourceTarget)).includes(data))
      if (!element) return // Mermaid may still be rendering; the caller retries.
      const slide = element.closest(".deck-region .deck-slide")
      if (slide) slide.dispatchEvent(new CustomEvent("coplan:deck-reveal", {
        bubbles: true, detail: { slide: slide.dataset.slide }
      }))
      revealSections(element)
      element.scrollIntoView({ block: "center", behavior: "instant" })
      this.show(element, data.dataset.threadStatus === "resolved", event.detail.focusReply === true)
    }
    this.panelTarget.dataset.navigationThreadId = data.id
    event.preventDefault()
    const thread = Array.from(this.discussionsTarget.children).find(el => el.dataset.threadId === event.detail.threadId)
    thread?.scrollIntoView({ block: "nearest" })
  }

  outdatedThreads() {
    return Array.from(this.threads?.children || []).filter(thread =>
      thread.dataset.anchorKind && thread.dataset.outOfDate === "true")
  }

  renderDiscussions() {
    if (!this.selection && !this.showingOutdated) return
    if (this.deferredReactionRender) return
    // Any canonical mutation can rebuild this entire panel, including an
    // unrelated reply. Protect the controls we are about to remove, rather
    // than inferring affected gestures from the incoming stream's contents.
    const active = Array.from(this.discussionsTarget.querySelectorAll(".comment-reactions"))
      .map(element => this.application.getControllerForElementAndIdentifier(element, "coplan--comment-reactions"))
      .filter(controller => controller?.interacting)
    if (active.length) {
      const pending = Promise.all(active.map(controller => controller.whenIdle()))
      this.deferredReactionRender = pending
      pending.then(() => {
        if (this.deferredReactionRender !== pending || !this.element.isConnected) return
        this.deferredReactionRender = null
        // Re-read current canonical threads and recheck interactions. Several
        // broadcasts may have arrived while this single rebuild was waiting.
        this.renderDiscussions()
      })
      return
    }
    // Keep the actual reply forms alive through broadcasts, including a
    // form whose submit-end is still pending. Rebuilding those forms either
    // loses a draft/focus or detaches the submission event from this panel.
    this.saveReplyDrafts()
    const restoreReactionFocus = captureReactionFocus()
    const focused = this.discussionsTarget.contains(document.activeElement) ? document.activeElement : null
    const replies = new Map(Array.from(this.discussionsTarget.children).map(thread =>
      [thread.dataset.threadId, thread.querySelector(".thread-popover__reply")]))
    const editingComments = new Map(Array.from(this.discussionsTarget.querySelectorAll(".comment:has(.comment__editor:not([hidden]))"))
      .map(comment => [comment.dataset.commentId, comment]))
    let matches = !this.regionTarget.disabled ? [] : this.showingOutdated ? this.outdatedThreads() : this.matchingThreads(this.openDraft?.target || this.selection)
    if (matches.length) this.selectionBeforeUpdate = null
    else if (this.regionTarget.disabled && this.selectionBeforeUpdate) matches = this.matchingThreads(this.selectionBeforeUpdate)
    const openThreads = matches.filter(thread => thread.dataset.threadStatus === "open")
    if (this.openThreadIds?.size && !openThreads.length) {
      this.dismiss()
      return
    }
    this.openThreadIds = new Set(openThreads.map(thread => thread.dataset.threadId))
    const threads = this.showingOutdated || this.includeResolved ? matches : openThreads
    const discussions = threads.map(thread => {
      const copy = thread.cloneNode(true)
      copy.removeAttribute("id")
      copy.removeAttribute("data-anchor-text")
      copy.className = "source-comments__discussion"
      for (const name of ["viewer-is-plan-author", "viewer-is-thread-author"]) {
        copy.classList.toggle(name, thread.classList.contains(name))
      }
      copy.querySelectorAll("[id]").forEach(el => el.removeAttribute("id"))
      const popover = copy.querySelector("[popover]")
      popover.removeAttribute("popover")
      popover.className = "source-comments__thread"
      popover.removeAttribute("style")
      popover.removeAttribute("data-controller")
      popover.removeAttribute("data-action")
      popover.querySelectorAll(".comment-window__move, .comment-window__resize").forEach(el => el.remove())
      const quote = copy.querySelector(".thread-popover__quote")
      if (thread.dataset.anchorKind === "table_cell" && !this.showingOutdated) quote?.remove()
      else if (!this.showingOutdated && quote) quote.textContent = this.quoteTarget.textContent
      copy.querySelectorAll(".comment").forEach(comment => {
        const previous = editingComments.get(comment.dataset.commentId)
        if (previous?.dataset.commentVersion !== comment.dataset.commentVersion) return
        // Reactions change without bumping the comment version; keep the
        // draft but show the latest reactions.
        const reactions = comment.querySelector(".comment-reactions")
        if (reactions) previous.querySelector(".comment-reactions")?.replaceWith(reactions)
        comment.replaceWith(previous)
      })
      copy.querySelectorAll("img.component-snapshot").forEach(image => { image.loading = "eager" })
      const previousReply = replies.get(copy.dataset.threadId)
      const nextReply = copy.querySelector(".thread-popover__reply")
      if (previousReply && nextReply) nextReply.replaceWith(previousReply)
      else {
        const textarea = copy.querySelector(".thread-popover__reply textarea")
        if (textarea) textarea.value = this.replyDrafts.get(copy.dataset.threadId) || ""
      }
      return copy
    })
    this.discussionsTarget.replaceChildren(...discussions)
    if (!threads.some(thread => thread.id === this.panelTarget.dataset.navigationThreadId)) {
      this.panelTarget.dataset.navigationThreadId = threads[0]?.id || ""
    }
    this.threadToolsTarget.replaceChildren()
    if (discussions.length === 1) {
      const tools = discussions[0].querySelector("[data-window-thread-tools]")
      this.threadToolsTarget.append(tools)
      discussions[0].querySelector(".comment-window__bar").remove()
    }
    if (focused?.isConnected && this.panelTarget.matches(":popover-open")) focused.focus({ preventScroll: true })
    restoreReactionFocus()
    this.composerTarget.hidden = this.showingOutdated || threads.length > 0
    this.panelTarget.classList.toggle("comment-form", !this.composerTarget.hidden)
    this.panelTarget.classList.toggle("thread-popover", this.composerTarget.hidden)
    this.positionPanel()
  }

  positionPanel(event) {
    const panel = this.panelTarget
    if (!panel.matches(":popover-open") || (event?.type === "scroll" && panel.contains(event.target))) return
    if (panel.dataset.positioned === "true") return
    const mobile = window.matchMedia("(max-width: 640px)").matches
    panel.classList.toggle("comment-form--sheet", mobile && !this.composerTarget.hidden)
    panel.classList.toggle("thread-popover--sheet", mobile && this.composerTarget.hidden)
    if (mobile) {
      panel.style.top = ""
      panel.style.left = ""
      return
    }
    const anchor = this.showingOutdated ? this.outdatedTarget : this.trigger
    if (!anchor?.isConnected) return
    const rect = anchor.getBoundingClientRect()
    const minimumTop = commentWindowTop(panel)
    let left = rect.right + 12
    if (left + panel.offsetWidth > window.innerWidth - 16) left = rect.left - panel.offsetWidth - 12
    panel.style.left = `${Math.max(16, Math.min(left, window.innerWidth - panel.offsetWidth - 16))}px`
    panel.style.top = `${Math.max(minimumTop, Math.min(rect.top, window.innerHeight - panel.offsetHeight - 16))}px`
  }

  refresh(event) {
    if (event?.type === "coplan:expander-opened") event.target.dataset.sourceRevision = this.sourceRevision()
    if (event?.target.id === "plan-content-body" && event.detail?.previousRevision) {
      this.advanceSelections(event.target, event.detail.previousRevision, event.detail.sourceEdits)
    }
    const outdatedCount = this.outdatedThreads().length
    this.outdatedTarget.hidden = outdatedCount === 0
    this.outdatedTarget.textContent = t("coplan.client.discussions.outdated_discussions", { count: outdatedCount })
    // Badges are derived from the shared thread data on each broadcast;
    // expanded clones and document elements consequently share identity.
    this.element.querySelectorAll("[data-source-badge], .source-edge-badges").forEach(el => el.remove())
    this.element.querySelectorAll("[data-source-target]").forEach(element => {
      if (element.classList.contains("source-edge-hit")) return
      const target = JSON.parse(element.dataset.sourceTarget)
      const threads = this.matchingThreads(target).filter(thread => this.showResolved || thread.dataset.threadStatus === "open")
      element.classList.toggle("has-source-comments", threads.length > 0)
      if (target.kind === "mermaid_diagram") {
        element.hidden = !element.classList.contains("has-source-comments") &&
          !element.closest(".is-comment-mode")
      }
      element.setAttribute("aria-label", t("coplan.client.discussions.element_discussions", { label: target.label, count: threads.length }))
      if (target.kind === "component" && element.parentElement.querySelector("[data-component-discussions]")) {
        const count = element.parentElement.querySelector("[data-component-discussions]")
        count.hidden = threads.length === 0
        count.textContent = String(threads.length)
        count.setAttribute("aria-label", t("coplan.client.components.open_discussions", {count: threads.length, label: target.label}))
        element.setAttribute("aria-label", t("coplan.client.components.comment_on", {label: target.label}))
        return
      }
      // Measure before inserting badges so subsequent markers don't shift
      // with the growing SVG group's bounding box.
      if (element.classList.contains("source-edge-label")) return
      const bounds = threads.length && element.ownerSVGElement ? element.getBBox() : null
      threads.forEach((thread, index) => this.addBadge(element, thread, index, bounds))
    })
    if (this.selection && !this.trigger?.isConnected) {
      const surface = this.panelTarget.closest("dialog.expander[open]") || this.element
      const replacement = Array.from(surface.querySelectorAll("[data-source-target]:not(.source-edge-hit):not(.source-edge-label):not([data-source-badge])"))
        .find(element => JSON.parse(element.dataset.sourceTarget).token === this.selection.token)
      if (replacement) {
        this.trigger = replacement
        this.positionPanel()
      }
    }
    this.paintSelection()
    this.renderDiscussions()
    this.element.dispatchEvent(new CustomEvent("coplan:anchors-updated", { bubbles: true }))
  }

  advanceSelections(body, previousRevision, edits) {
    const expander = this.panelTarget.closest("dialog.expander")
    const active = this.selection && this.revisionTarget.value === previousRevision &&
      (!expander || this.selection.kind === "table_cell") &&
      !this.panelTarget.closest(".document-component:popover-open")
    if (!active && !this.drafts.size && !this.annotationDrafts.size) return

    // Mermaid's signed targets exist before its SVG is painted.
    const targets = Array.from(body.querySelectorAll("[data-source-target]"), element => JSON.parse(element.dataset.sourceTarget))
    for (const source of body.querySelectorAll("[data-source-targets]")) {
      const { nodes, edges, diagram } = JSON.parse(source.dataset.sourceTargets)
      targets.push(...Object.values(nodes), ...edges, diagram)
    }
    const revision = this.sourceRevision()
    for (const drafts of [this.drafts, this.annotationDrafts]) {
      for (const [token, draft] of drafts) {
        if (draft.revision !== previousRevision) continue
        const target = advanceTarget(draft.target, edits, targets)
        if (!target || (token !== target.token && drafts.has(target.token))) continue
        if (token !== target.token) drafts.delete(token)
        drafts.set(target.token, Object.assign(draft, { revision, target }))
      }
    }

    if (!active) return
    const replacement = advanceTarget(this.selection, edits, targets)
    if (!replacement) {
      // Keep the original revision. An expanded draft needs reattachment even
      // when edit data is missing, because its old cell is about to disappear.
      if ((edits || expander) && !this.composerTarget.hidden && this.panelTarget.matches(":popover-open")) {
        const notice = document.createElement("span")
        notice.dataset.selectionChanged = "true"
        notice.textContent = this.panelTarget.dataset.selectionChangedMessage
        this.panelTarget.querySelector("#source-comment-error").replaceChildren(notice)
      }
      return
    }
    // The expander will close after the swap. Its stored draft already moved
    // to the new token above, while its visible cells still show the old revision.
    if (expander) return
    this.selectionBeforeUpdate ||= this.selection
    this.selection = replacement
    this.tokenTarget.value = replacement.token
    this.revisionTarget.value = revision
  }

  paintSelection() {
    this.element.querySelectorAll("[data-source-target]").forEach(element => {
      const target = JSON.parse(element.dataset.sourceTarget)
      element.classList.toggle("is-source-selected", this.selection?.token === target.token)
    })
  }

  addBadge(element, thread, index, bounds) {
    const svg = element.ownerSVGElement
    const badge = svg ? document.createElementNS("http://www.w3.org/2000/svg", "g") : document.createElement("span")
    badge.dataset.sourceBadge = ""
    // `thread` is the server-rendered DOM element, not a model: its id
    // is comment_thread_<uuid>, the same identity used by prose marks.
    badge.dataset.threadId = thread.id
    badge.classList.add("source-thread-badge", "anchor-highlight", `anchor-highlight--${thread.dataset.threadStatus}`)
    badge.setAttribute("aria-label", t("coplan.client.discussions.open_discussion", { position: index + 1 }))
    if (svg) {
      const path = element.matches("path") ? element : null
      let point = { x: bounds.x + bounds.width + index * 18, y: bounds.y }
      let layer
      if (path) {
        const root = path.parentElement.parentElement
        layer = root.querySelector(":scope > .source-edge-badges")
        if (!layer) {
          layer = document.createElementNS(svg.namespaceURI, "g")
          layer.classList.add("source-edge-badges")
          root.append(layer)
        }
        const label = Array.from(svg.querySelectorAll(".source-edge-label"))
          .find(label => label.dataset.sourceTarget === path.dataset.sourceTarget)
        const anchor = label || path
        const box = label?.getBBox()
        const midpoint = path.getPointAtLength(path.getTotalLength() / 2)
        point = label ? { x: box.x + box.width + 8 + index * 18, y: box.y - 4 } :
          { x: midpoint.x + index * 18, y: midpoint.y - 10 }
        point = new DOMPoint(point.x, point.y).matrixTransform(anchor.getCTM()).matrixTransform(layer.getCTM().inverse())
      }
      badge.setAttribute("transform", `translate(${point.x}, ${point.y})`)
      const circle = document.createElementNS(svg.namespaceURI, "circle")
      circle.setAttribute("r", "7")
      const text = document.createElementNS(svg.namespaceURI, "text")
      text.setAttribute("dy", ".35em")
      text.textContent = String(index + 1)
      badge.append(circle, text)
      if (path) {
        badge.dataset.sourceTarget = element.dataset.sourceTarget
        badge.dataset.action = "click->coplan--source-comments#select keydown->coplan--source-comments#key"
        layer.append(badge)
      } else element.append(badge)
    } else {
      badge.textContent = String(index + 1)
      badge.style.right = `${6 + index * 24}px`
      element.append(badge)
    }
  }
}

function advanceTarget(target, edits, targets) {
  if (!edits) return targets.find(candidate => candidate?.token === target.token)
  let { start, end } = target
  for (const [from, to, delta] of edits) {
    if (to <= start) {
      start += delta
      end += delta
    } else if (from < end) return null
  }
  return targets.find(candidate => candidate?.kind === target.kind && candidate.start === start &&
    candidate.end === end && candidate.text === target.text)
}
