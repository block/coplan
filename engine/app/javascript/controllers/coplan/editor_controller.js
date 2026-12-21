import { t } from "coplan/ui_messages"
import { Controller } from "@hotwired/stimulus"
import { commandFor } from "coplan/shortcuts"
import { writeDraft, removeDraft, draftEntries, checkpointDraft, draftDigest, draftOrder, compareDrafts } from "coplan/draft_storage"

// One network operation at a time. Every response is reconciled with both the
// sent snapshot and edits typed while it was in flight. Nothing clears a draft
// until the server has acknowledged that exact content.
export default class extends Controller {
  static targets = ["textarea", "surface", "status", "statusText", "statusAnnouncement", "back", "rawSurface", "toolbar", "formatControls", "moreTools", "newLanguage", "codePicker", "contentPicker", "componentChoiceButton", "componentChoices", "componentGuide", "codeOption", "draftNotice", "backupNotice", "legacyDraftNotice", "conflict", "error", "retry", "review", "replace", "latest", "style", "subscription", "citationDialog", "citationBody", "citationTitle", "citationError", "citationSave", "uploadNotice", "uploadMessage", "uploadDismiss"]
  static values = { planId: String, userId: String, draftScope: String, revision: Number, stateUrl: String, tokenUrl: String, previewUrl: String, leaseUrl: String, attachmentsUrl: String, inline: Boolean, embedDomains: Array, componentCatalog: Object }

  revisionValueChanged(revision) {
    if (this.inlineValue) this.element.dispatchEvent(new CustomEvent("coplan:editor-revision", { bubbles: true, detail: { revision } }))
  }

  async connect() {
    this.active = true
    this.inlineVisible = !this.inlineValue
    this.base = { ...this.snapshot(), revision: this.revisionValue }
    this.token = crypto.randomUUID()
    this.creationKey = crypto.randomUUID()
    await this.restoreDraft(await this.discardDraftOnReload())
    if (!this.active) return
    // Turbo owns subscribing/unsubscribing as its element enters/leaves the DOM.
    // Catch up on connection, including revisions committed while disconnected.
    this.subscriptionObserver = new MutationObserver(records => {
      if (records.some(record => record.target.hasAttribute("connected"))) this.refresh()
    })
    this.subscriptionObserver.observe(this.subscriptionTarget, { subtree: true, attributes: true, attributeFilter: ["connected"] })
    try {
      const [rich, merge, origins] = await Promise.all([import("coplan/rich_document"), import("coplan/merge_text"), import("coplan/input_origins")])
      if (!this.active) return
      this.merge = merge
      this.richModule = rich
      this.InputOrigins = origins.InputOrigins
      this.recoverLegacyNewDocumentTitle(rich)
      this.inputOrigins = new origins.InputOrigins(this.textareaTarget.value, this.recoveredDraft?.data?.inputOrigins)
      this.mode = "rich"
      this.richEditor = rich.createRichDocument(this.surfaceTarget, this.textareaTarget.value,
        (content, kind) => this.editorChanged("rich", content, kind), state => this.updateToolbar(state), source => this.preview(source),
        this.inlineValue ? this.comments() : [], { documentTitle: true, componentCatalog: this.componentCatalogValue,
          uploadFiles: files => this.uploadFiles(files), uploadError: message => this.uploadNotice(message, true) })
      if (this.inlineValue) {
        const threads = document.getElementById("plan-threads")
        if (threads) {
          this.commentsObserver = new MutationObserver(() => {
            this.richEditor?.updateComments(this.comments(), { preserveRanges: this.contentDirty() })
            this.element.dispatchEvent(new CustomEvent("coplan:anchors-updated", { bubbles: true }))
          })
          this.commentsObserver.observe(threads, { childList: true })
        }
      }
      this.editor = this.richEditor
      this.updateToolbar(this.editor.toolbarState())
      if (this.inlineValue && this.hasMoreToolsTarget) {
        this.toolResizeObserver = new ResizeObserver(() => this.updateToolOverflow())
        this.toolResizeObserver.observe(this.toolbarTarget)
        this.toolResizeObserver.observe(this.formatControlsTarget)
        requestAnimationFrame(() => this.updateToolOverflow())
      }
      // Fresh inline drafts open as the document itself. A recovered draft
      // restores the mode in which the author was working.
      if (!this.inlineValue || !this.isNew || this.recoveredDraft) {
        try { this.setMode(sessionStorage.getItem(`coplan-editor-mode-${this.userIdValue}`) || "rich") } catch {}
      }
      if (!this.blocked) this.setStatus(this.dirty() ? t("coplan.client.editor.draft_recovered") : this.isNew ? t("coplan.client.editor.start_writing") : t("coplan.client.editor.saved_version", { revision: this.base.revision }))
      // Retire leases from the previous prototype, without acquiring one.
      if (this.leaseUrlValue) await this.request(this.leaseUrlValue, "DELETE", {}).catch(() => {})
      if (!this.active) return
      if (!this.isNew) {
        await this.refresh()
        if (!this.active) return
        if (this.dirty()) this.scheduleSave()
      }
      if (this.inlineValue) this.element.dispatchEvent(new CustomEvent("coplan:editor-ready", { bubbles: true, detail: { controller: this } }))
    } catch (error) {
      this.fail(error.message || t("coplan.client.editor.editor_load_failed"))
      if (this.inlineValue) this.element.dispatchEvent(new CustomEvent("coplan:editor-error", { bubbles: true, detail: { error } }))
    }
  }

  disconnect() {
    this.active = false
    this.legacyReview = null
    this.subscriptionObserver?.disconnect()
    this.commentsObserver?.disconnect()
    this.toolResizeObserver?.disconnect()
    clearTimeout(this.saveTimer)
    clearTimeout(this.refreshTimer)
    clearTimeout(this.compositionTimer)
    clearTimeout(this.uploadNoticeTimer)
    this.persistDraft()
    this.richEditor?.destroy()
    this.rawEditor?.destroy()
    for (const abort of this.uploadRequests || []) abort.abort()
    this.noteToast?.remove()
    this.releaseIdle()
    this.releaseComposition()
  }

  get isNew() { return this.planIdValue === "new" }
  uploadNotice(message, error = false) {
    if (!this.active) return
    clearTimeout(this.uploadNoticeTimer)
    if (error) (this.uploadErrors ||= new Set()).add(message)
    // Progress and later successes must not erase a rejected file. Keep its
    // explanation until the author dismisses it, including while leaving.
    if (this.uploadErrors?.size) { message = Array.from(this.uploadErrors).join(" "); error = true }
    this.uploadNoticeTarget.hidden = false
    this.uploadMessageTarget.textContent = message
    this.uploadDismissTarget.hidden = !error
    this.uploadNoticeTarget.dataset.error = String(error)
    this.uploadNoticeTarget.setAttribute("role", error ? "alert" : "status")
    this.uploadNoticeTarget.showPopover()
    if (!error && !message.startsWith("Uploading ")) this.uploadNoticeTimer = setTimeout(() => {
      this.uploadNoticeTarget.hidePopover()
      this.uploadNoticeTarget.hidden = true
    }, 6000)
  }
  dismissUploadErrors() {
    this.uploadErrors?.clear()
    this.uploadNoticeTarget.hidePopover()
    this.uploadNoticeTarget.hidden = true
  }
  async uploadFiles(files) {
    this.uploadNotice(t("coplan.client.editor.uploading_file", { files: files.length === 1 ? files[0].name : t("coplan.client.editor.upload_files_count", { count: files.length }) }))
    // The normal creation key makes this safe even when a previous create
    // response was lost. Wait for creation before attaching to the new plan.
    if (this.isNew && !await this.flush(true)) throw new Error(t("coplan.client.editor.save_before_upload"))
    if (!this.active) return []
    const body = new FormData()
    for (const file of files) body.append("files[]", file)
    const abort = new AbortController()
    ;(this.uploadRequests ||= new Set()).add(abort)
    const timer = setTimeout(() => abort.abort(), 120000)
    try {
      const response = await fetch(this.attachmentsUrlValue, { method: "POST", body, signal: abort.signal,
        headers: { Accept: "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content } })
      if (response.redirected || response.status === 401) throw new Error(t("coplan.client.editor.sign_in_before_upload"))
      if (!response.headers.get("content-type")?.includes("application/json")) throw new Error(t("coplan.client.editor.upload_failed_with_session"))
      const result = await response.json()
      if (!response.ok && response.status !== 422) throw new Error(result.error || t("coplan.client.editor.upload_failed"))
      if (!this.active) return []
      if (result.streams) window.Turbo?.renderStreamMessage(result.streams)
      const errors = result.errors || []
      const reused = result.attachments.filter(file => file.reused).length
      const uploaded = result.attachments.length - reused
      const messages = []
      if (uploaded) messages.push(t("coplan.client.editor.uploaded", { count: uploaded }))
      if (reused) messages.push(t("coplan.client.editor.reused", { count: reused }))
      this.uploadNotice(errors.length ? t("coplan.client.editor.retry_rejected_uploads", { errors: errors.join(" ") }) :
        messages.join(" "), errors.length > 0)
      return result.attachments
    } catch (error) {
      if (error.name === "AbortError") throw new Error(t("coplan.client.editor.upload_interrupted"))
      throw new Error(t("coplan.client.editor.retry_interrupted_upload", { error: error.message }))
    } finally {
      clearTimeout(timer)
      this.uploadRequests.delete(abort)
    }
  }
  templateNoteRejected() {
    this.noteToast?.remove()
    const toast = document.createElement("div")
    toast.className = "flash flash--alert toasts__toast"
    toast.dataset.controller = "coplan--toast"
    toast.setAttribute("role", "alert")
    toast.textContent = t("coplan.client.editor.comment_end_marker")
    document.getElementById("coplan-toasts").append(toast)
    this.noteToast = toast
  }
  snapshot() {
    return { content: this.textareaTarget.value, title: this.base?.title || "Untitled",
      tags: this.element.querySelector('[name="plan[tag_names]"]').value }
  }
  dirty() { return JSON.stringify(this.snapshot()) !== JSON.stringify({ content: this.base.content, title: this.base.title, tags: this.base.tags }) }
  contentDirty() { return this.textareaTarget.value !== this.base.content }
  setStatus(message, state = "idle") {
    if (!this.active) return
    // Typing during a request must not hide its spinner or an unresolved error.
    if (state === "dirty") {
      if (["saving", "error", "conflict"].includes(this.statusTarget.dataset.state)) return
      state = this.dirty() ? "queued" : "idle"
      if (state === "idle") {
        message = t("coplan.client.editor.saved_version", { revision: this.base.revision })
      } else {
        message = this.inlineValue ? t("coplan.client.editor.ready_to_save") : t("coplan.client.editor.saving_soon")
      }
    }
    if (this.statusTextTarget.textContent !== message) this.statusTextTarget.textContent = message
    if (this.hasStatusAnnouncementTarget && this.statusAnnouncementTarget.textContent !== message) this.statusAnnouncementTarget.textContent = message
    this.statusTarget.dataset.state = state
    this.statusTarget.title = state === "saved" ? `${message} · ${new Date().toLocaleTimeString(document.documentElement.lang)}` : message
    if (this.inlineValue) {
      const close = this.statusTarget.closest(".document-editor__close-inline")
      this.retryOffered = state === "error" && this.retryable
      close.dataset.state = state === "saved" ? "idle" : state
      close.disabled = ["loading", "saving"].includes(state)
      let label
      switch (state) {
        case "loading": label = t("coplan.client.editor.opening"); break
        case "queued": label = t("coplan.client.editor.done_and_save"); break
        case "saving": label = t("coplan.client.editor.saving_document"); break
        case "error": label = this.retryOffered ? t("coplan.client.editor.retry_sync") : message; break
        case "conflict": label = t("coplan.client.editor.reload_conflict"); break
        default: label = t("coplan.client.editor.done_editing")
      }
      close.setAttribute("aria-label", label)
      close.title = ["error", "conflict", "loading", "saving"].includes(state) ? message : t("coplan.client.editor.done_editing_status", { message })
    }
  }

  async request(url, method = "GET", body, tokenOnly = false) {
    const abort = new AbortController(), timer = setTimeout(() => abort.abort(), 15000)
    try {
      const response = await fetch(url, { method, signal: abort.signal, cache: "no-store",
        headers: { "Content-Type": "application/json", Accept: tokenOnly ? "text/html" : "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }) })
      if (response.redirected || response.status === 401) throw Object.assign(new Error(t("coplan.client.editor.sign_in_and_retry")), { code: "sign_in_required" })
      const token = response.headers.get("X-CSRF-Token")
      if (response.ok && token) document.querySelector('meta[name="csrf-token"]')?.setAttribute("content", token)
      if (tokenOnly) {
        if (!response.ok || !token) throw new Error(t("coplan.client.editor.session_refresh_failed"))
        return true
      }
      if (!response.headers.get("content-type")?.includes("application/json")) {
        if (response.status === 422) throw Object.assign(new Error(t("coplan.client.editor.session_changed")), { code: "sign_in_required" })
        throw new Error(t("coplan.client.editor.sync_failed"))
      }
      const data = await response.json()
      if (!response.ok) throw Object.assign(new Error(data.error || t("coplan.client.editor.save_failed")), data, { status: response.status })
      return data
    } catch (error) {
      if (error.name === "AbortError") throw new Error(t("coplan.client.editor.save_timed_out"))
      throw error
    } finally { clearTimeout(timer) }
  }

  input(event) {
    // ProseMirror transactions already report document edits, once per change.
    if (event && event.target.name !== "plan[tag_names]") return
    if (!this.editor) return
    this.setStatus(null, "dirty")
    this.persistDraft()
    this.scheduleSave()
  }
  scheduleSave(delay = 900) {
    clearTimeout(this.saveTimer)
    if (!this.discarding && !this.blocked && !this.retryable) this.saveTimer = setTimeout(() => this.flush(false), delay)
  }
  submit(event) { event.preventDefault(); this.flush(true) }
  async flush(manual = false, overwriteRevision = null, finalize = false) {
    clearTimeout(this.saveTimer)
    if (this.discarding) return false
    if (this.editor && !this.isNew && !this.dirty() && !overwriteRevision && !finalize) return true
    // A selected type may prefill a template. Choosing it is still a local
    // draft; the first content edit, including a title edit, creates the plan.
    if (this.isNew && !manual && this.textareaTarget.value === this.base.content) {
      this.setStatus(t("coplan.client.editor.start_writing"), "idle")
      return false
    }
    if (!this.editor) return this.fail(t("coplan.client.editor.editor_loading"))
    if (this.composing) { this.scheduleSave(250); return }
    if (this.busy) {
      if (!manual) { this.scheduleSave(250); return false }
      await this.whenIdle()
      if (!this.active) return false
      return this.flush(manual, overwriteRevision, finalize)
    }
    if (this.blocked && !overwriteRevision) { if (manual && !this.inlineValue) this.setStatus(t("coplan.client.editor.resolve_before_save"), "error"); return false }
    if (!manual && !this.element.checkValidity()) { this.setStatus(t("coplan.client.editor.fix_field_draft"), "error"); return false }
    if (!this.element.checkValidity() && this.inlineValue) this.revealDetails()
    if (!this.element.reportValidity()) { this.setStatus(t("coplan.client.editor.fix_field"), "error"); return }
    const sent = this.isNew ? (this.creationSnapshot ||= this.snapshot()) : this.snapshot(), sentBase = { ...this.base }
    // Keep attribution tied to the exact snapshot retried after a lost create.
    const inputSources = this.isNew ? (this.creationInputSources ||= sent.content === this.inputOrigins.content ? this.inputOrigins.payload() : {runs: [[sent.content.length, "unknown"]]}) : this.inputOrigins.payload()
    this.busy = true
    this.setStatus(t("coplan.client.editor.saving"), "saving")
    this.persistDraft()
    try {
      const result = await this.request(this.element.action, this.isNew ? "POST" : "PATCH", {
        creation_key: this.isNew ? this.creationKey : undefined,
        plan_type_id: this.isNew ? this.element.querySelector('[name="plan_type_id"]')?.value : undefined,
        folder_id: this.isNew ? this.element.querySelector('[name="folder_id"]')?.value : undefined,
        content: sent.content, input_sources: inputSources, plan: { tag_names: sent.tags }, finalize,
        base_revision: sentBase.revision, base_metadata: { tag_names: overwriteRevision ? this.pendingRemote.tags : sentBase.tags },
        overwrite_revision: overwriteRevision
      })
      if (this.isNew) {
        this.clearDraft()
        this.creationSnapshot = null
        this.creationInputSources = null
        if (result.inline_after_create && this.inlineValue) {
          window.history.replaceState(window.history.state, "", result.edit_url)
          const canonicalUrl = new URL(result.edit_url, window.location.href)
          canonicalUrl.searchParams.delete("edit")
          this.backTarget.href = canonicalUrl.href
        } else if (result.inline_after_create) this.pendingInlineVisitUrl = result.edit_url
        this.planIdValue = result.id
        this.element.action = result.update_url
        this.stateUrlValue = result.state_url
        this.leaseUrlValue = result.lease_url
        this.attachmentsUrlValue = result.attachments_url
        if (this.active) {
          if (!result.inline_after_create) window.history.replaceState(window.history.state, "", result.edit_url)
          this.subscriptionTarget.innerHTML = result.subscription_html
        }
      }
      // The server may have rebased the sent snapshot. Apply only its delta
      // to the current draft, including keystrokes that arrived during save.
      await this.whenCompositionEnds()
      this.accept(result, sent)
      if (this.inlineValue) this.element.dispatchEvent(new CustomEvent("coplan:editor-saved", { bubbles: true, detail: { revision: result.revision } }))
      const newerChanges = this.dirty()
      this.setStatus(newerChanges ? (this.inlineValue ? t("coplan.client.editor.ready_to_save") : t("coplan.client.editor.saved_changes_pending")) : t("coplan.client.editor.saved_version", { revision: result.revision }),
        newerChanges ? "queued" : "saved")
      this.persistDraft()
      if (this.pendingInlineVisitUrl && !newerChanges && this.active && !this.richEditor?.uploading && !this.uploadErrors?.size) {
        const url = this.pendingInlineVisitUrl
        this.pendingInlineVisitUrl = null
        this.leaving = true
        if (window.Turbo) window.Turbo.visit(url, { action: "replace" })
        else window.location.replace(url)
      }
      return true
    } catch (error) {
      // A definite validation rejection did not create anything. A lost or
      // uncertain response keeps the original request snapshot for safe retry.
      if (this.isNew && error.status === 422) { this.creationSnapshot = null; this.creationInputSources = null; this.persistDraft() }
      if (error.code === "overlapping_edits" || error instanceof this.merge.MergeConflict) this.showConflict(error.code === "overlapping_edits" ? error : this.pendingRemote, error.message)
      else {
        this.fail(error.message || t("coplan.client.editor.offline_draft"), error.code)
      }
      return false
    } finally {
      this.busy = false
      this.releaseIdle()
      if (this.active) {
        if (this.dirty() && !this.blocked && !this.retryable) this.scheduleSave()
        else if (this.refreshPending) { this.refreshPending = false; this.refresh() }
      }
    }
  }

  accept(remote, ancestor = this.base) {
    const local = this.snapshot()
    this.pendingRemote = remote
    const merged = {
      content: this.merge.mergeText(ancestor.content, local.content, remote.content),
      title: remote.title,
      tags: this.merge.mergeField(ancestor.tags, local.tags, remote.tags, t("coplan.client.editor.tag_conflict"))
    }
    // Update before dispatching remote steps; those transactions preserve local
    // undo history and selection and intentionally do not call input().
    if (this.active) {
      const contentChanged = this.textareaTarget.value !== merged.content
      this.inputOrigins?.record(merged.content, "unknown")
      this.updateEditors(merged.content)
      this.textareaTarget.value = merged.content
      if (contentChanged && this.inlineValue) this.element.dispatchEvent(new CustomEvent("coplan:editor-content-changed", { bubbles: true }))
      for (const [name, value] of [["plan[tag_names]", merged.tags]]) {
        const input = this.element.querySelector(`[name="${name}"]`)
        if (input.value !== value) input.value = value
      }
      if (remote.url) this.backTarget.href = remote.url
      if (this.inlineValue) document.title = `${remote.title} — Coplan`
    }
    this.base = { content: remote.content, title: remote.title, tags: remote.tags, revision: remote.revision }
    this.revisionValue = remote.revision
    this.retryable = false
    this.blocked = false
    this.pendingRemote = null
    if (this.active) { this.conflictTarget.hidden = true; this.draftNoticeTarget.hidden = true }
  }

  async refresh() {
    if (!this.active || this.isNew || !this.editor || this.navigating) return false
    if (this.busy || this.composing) { this.refreshPending = true; return false }
    this.busy = true
    try {
      const remote = await this.request(this.stateUrlValue)
      if (!this.active) return
      if (this.blocked) { this.pendingRemote = remote; this.latestTarget.textContent = remote.content; this.replaceTarget.hidden = false; return true }
      const wasRetryable = this.retryable
      const updated = remote.revision !== this.base.revision || remote.tags !== this.base.tags
      await this.whenCompositionEnds()
      if (!this.active) return
      this.accept(remote)
      this.persistDraft()
      if (updated) this.setStatus(this.dirty() ? t("coplan.client.editor.merged_live") : t("coplan.client.editor.updated_live", { revision: remote.revision }), this.dirty() ? "dirty" : "idle")
      else if (wasRetryable && !this.dirty()) this.setStatus(t("coplan.client.editor.saved_version", { revision: remote.revision }), "saved")
      if (this.dirty()) this.scheduleSave()
      return true
    } catch (error) {
      if (error instanceof this.merge.MergeConflict) this.showConflict(this.pendingRemote, error.message)
      else if (this.dirty()) this.fail(error.code === "sign_in_required" ? error.message : t("coplan.client.editor.offline_retry"), error.code)
      else if (this.inlineValue && this.statusTarget.dataset.state === "saving") this.fail(t("coplan.client.editor.check_saved_version_failed"))
      return false
    } finally {
      this.busy = false
      this.releaseIdle()
      if (this.refreshPending) { this.refreshPending = false; this.refresh() }
    }
  }
  stream(event) {
    const target = event.target.getAttribute?.("target")
    // Content/header streams can precede their transaction's commit. History
    // is broadcast by PlanVersion.after_create_commit, so fetch again then.
    if (!["plan-content-body", "plan-header", "plan-title", "plan-history-list"].includes(target)) {
      if (event.target.getAttribute?.("action") === "coplan-replace-if-clean") event.preventDefault()
      return
    }
    event.preventDefault() // Never let a reading-view stream replace the editor.
    clearTimeout(this.refreshTimer)
    this.refreshTimer = setTimeout(() => this.refresh(), 80)
  }
  async reconnect(event) {
    event?.preventDefault()
    if (!this.active || this.blocked || (this.inlineValue && !this.retryable && !this.retryOffered)) return
    await this.whenIdle()
    if (!this.active) return
    this.retryable = false
    if (this.inlineValue) this.setStatus(t("coplan.client.editor.retrying_sync"), "saving")
    if (this.isNew) {
      try {
        await this.request(this.tokenUrlValue, "GET", undefined, true)
        if (this.active) await this.flush(true)
      } catch (error) { this.fail(error.message, error.code) }
      return
    }
    if (!await this.refresh() || !this.active || this.blocked) return
    if (this.dirty()) await this.flush(true)
    else this.setStatus(t("coplan.client.editor.saved_version", { revision: this.base.revision }), "saved")
  }
  showConflict(remote, message) {
    this.blocked = true
    this.pendingRemote = remote
    clearTimeout(this.saveTimer)
    this.fail(this.inlineValue ? t("coplan.client.editor.reload_saved_version", { message }) : t("coplan.client.editor.review_both_versions", { message }))
    if (remote && this.active) { this.latestTarget.textContent = remote.content; this.replaceTarget.hidden = false }
    this.persistDraft()
  }
  replace(event) {
    event.preventDefault()
    if (this.pendingRemote && window.confirm(t("coplan.client.editor.confirm_replace_reviewed", { revision: this.pendingRemote.revision }))) this.flush(true, this.pendingRemote.revision)
  }
  async discardChanges(event) {
    event?.preventDefault()
    if (this.discarding) return
    this.discarding = true
    this.legacyReview = null
    clearTimeout(this.saveTimer)
    this.setStatus(t("coplan.client.editor.reverting"), "saving")
    this.element.inert = true
    try {
      await this.whenIdle()
      if (!this.active) return
      await this.clearDraft({ discard: true })
      if (!this.active) return
      this.token = crypto.randomUUID()
      // A connection error has no pendingRemote; the last acknowledged
      // snapshot still gives us a useful, immediate way out.
      const latest = this.pendingRemote || this.base
      this.base = { content: latest.content, title: latest.title, tags: latest.tags, revision: latest.revision }
      this.applyBase()
      this.revisionValue = latest.revision
      if (latest.url) this.backTarget.href = latest.url
      this.blocked = false
      this.retryable = false
      this.pendingRemote = null
      this.conflictTarget.hidden = true
      this.draftNoticeTarget.hidden = true
      this.setStatus(t("coplan.client.editor.reverted", { revision: latest.revision }), "saved")
      this.refresh()
    } finally { this.element.inert = false; this.discarding = false }
  }
  applyBase() {
    this.inputOrigins?.record(this.base.content, "unknown")
    this.updateEditors(this.base.content)
    this.textareaTarget.value = this.base.content
    this.element.querySelector('[name="plan[tag_names]"]').value = this.base.tags

  }
  fail(message, code = null) {
    if (!this.active) return
    this.retryable = !this.blocked
    const status = code === "sign_in_required" ? t("coplan.client.editor.session_draft_retained") : this.inlineValue ? (this.blocked ? t("coplan.client.editor.conflict_restart") : t("coplan.client.editor.save_failed_click")) : t("coplan.client.editor.not_saved")
    this.setStatus(status, this.blocked && this.inlineValue ? "conflict" : "error")
    this.errorTarget.textContent = this.blocked ? message : t("coplan.client.editor.editing_save_failed", { message })
    this.conflictTarget.dataset.kind = this.blocked ? "conflict" : "save-error"
    this.retryTarget.hidden = this.blocked
    this.reviewTarget.hidden = !this.blocked
    this.replaceTarget.hidden = true
    this.conflictTarget.hidden = this.inlineValue
  }

  format(event) {
    const command = event.currentTarget.dataset.command
    if (this.editor !== this.richEditor && !["undo", "redo"].includes(command)) return
    const editor = ["undo", "redo"].includes(command) ? this.editor : this.richEditor
    if (!["undo", "redo"].includes(command)) editor?.captureSelection()
    editor?.command(command, event.currentTarget.value)
  }
  keepSelection(event) {
    if (event.target.closest("select")) this.richEditor?.captureSelection()
    if (event.target.closest("button")) event.preventDefault()
  }
  updateToolbar(state) {
    const rawFocused = (this.editor === this.rawEditor && !!this.rawEditor) || !!document.activeElement?.closest(".document-editor__content-block, .document-editor__block-source")
    const formattingDisabled = rawFocused || state.templateNote
    this.toolbarTarget.querySelector('[popovertarget="coplan-insert-code"]').disabled = formattingDisabled || state.documentTitle
    this.toolbarTarget.querySelector('[popovertarget="coplan-insert-content"]').disabled = formattingDisabled || state.documentTitle
    if (formattingDisabled && this.contentPickerTarget.matches(":popover-open")) this.contentPickerTarget.hidePopover()
    if (formattingDisabled && this.codePickerTarget.matches(":popover-open")) this.codePickerTarget.hidePopover()
    this.toolbarTarget.querySelectorAll("[data-command]").forEach(button => {
      const command = button.dataset.command
      button.disabled = formattingDisabled || (state.documentTitle && ["bullet", "ordered", "quote"].includes(command))
      if (button.tagName === "SELECT") {
        button.disabled = rawFocused || state.documentTitle
        button.value = rawFocused ? "0" : state.heading || "0"
        button.querySelector('option[value="comment"]').disabled = !state.canHideComment
        return
      }
      if (["undo", "redo"].includes(command)) button.disabled = !(this.editor?.historyState() || state)[command]
      else button.setAttribute("aria-pressed", String(!formattingDisabled && !!state[command]))
    })
  }
  style(event) {
    if (this.editor !== this.richEditor) return
    this.richEditor.captureSelection()
    const value = event.currentTarget.value
    this.richEditor?.command({ "0": "paragraph", code: "code_block", comment: "hidden_comment" }[value] || "heading", value)
    this.updateToolbar(this.richEditor.toolbarState())
  }
  updateToolOverflow() {
    if (!this.active || !this.hasMoreToolsTarget || !this.hasFormatControlsTarget) return
    const controls = this.formatControlsTarget
    const button = this.moreToolsTarget
    const overflowing = controls.scrollWidth > controls.clientWidth + 2
    button.hidden = !overflowing
    if (!overflowing) return
    const atEnd = controls.scrollLeft + controls.clientWidth >= controls.scrollWidth - 3
    button.textContent = atEnd ? "‹" : "›"
    button.setAttribute("aria-label", atEnd ? t("coplan.client.editor.earlier_formatting") : t("coplan.client.editor.more_formatting"))
    button.title = button.getAttribute("aria-label")
  }
  scrollTools() {
    const controls = this.formatControlsTarget
    const atEnd = controls.scrollLeft + controls.clientWidth >= controls.scrollWidth - 3
    controls.scrollBy({ left: atEnd ? -controls.scrollWidth : controls.clientWidth * 0.7, behavior: "smooth" })
  }
  keydown(event) {
    if (commandFor("editor", event) === "save") { event.preventDefault(); this.flush(true) }
  }
  beforeUnload(event) {
    if (!this.active || (!this.dirty() && !this.richEditor?.uploading)) return
    if (!this.discarding) this.persistDraft()
    // A queued IndexedDB write is not durable yet. Try a final synchronous
    // copy; the unsaved-changes prompt remains when storage cannot fit it.
    if (!this.discarding && this.base && this.dirty()) checkpointDraft(this.draftKey(), this.draftSnapshot())
    event.preventDefault()
    event.returnValue = ""
  }
  back(event) {
    event.preventDefault()
    if (this.inlineValue && this.backupError) this.backupNoticeTarget.hidden = false
    if (this.inlineValue && this.blocked) window.location.reload()
    // A recovered snapshot clears retryable before its scheduled save starts.
    // Keep the action consistent with the Retry sync control still on screen.
    else if (this.inlineValue && this.retryOffered) this.reconnect()
    else if (this.inlineValue) this.closeInline()
    else this.navigate(() => this.backTarget.href, { finalize: true })
  }
  async closeInline() {
    if (this.navigating) return
    this.navigating = true
    try {
      // Any wait can admit another upload or edit. Reach one shared idle
      // point before freezing the form, rather than draining each queue once.
      while (true) {
        await this.richEditor?.whenUploadsIdle()
        await this.whenIdle()
        await this.whenCompositionEnds()
        if (!this.active || this.blocked) return
        if (this.richEditor?.uploading || this.busy) continue
        if (this.uploadErrors?.size) return
        if (this.isNew && this.textareaTarget.value === this.base.content) {
          this.element.dispatchEvent(new CustomEvent("coplan:editor-closed", { bubbles: true,
            detail: { controller: this, snapshot: { ...this.base } } }))
          return
        }
        if (!this.element.checkValidity()) this.revealDetails()
        if (!this.element.reportValidity()) return
        if (this.dirty()) {
          if (!await this.flush(true) || !this.active || this.blocked) return
          continue
        }
        this.element.inert = true
        if (!await this.flush(true, null, true) || !this.active || this.blocked) return
        this.element.dispatchEvent(new CustomEvent("coplan:editor-closed", { bubbles: true,
          detail: { controller: this, snapshot: { ...this.base } } }))
        return
      }
    } finally { this.element.inert = false; this.navigating = false }
  }
  showInline(anchor, { focus = true } = {}) {
    this.inlineVisible = true
    if (focus) this.richEditor?.focusText(anchor?.text, anchor?.occurrence)
  }
  revealDetails() {
    this.richEditor?.focusTitle()
  }
  comments() {
    return Array.from(document.querySelectorAll('#plan-threads [data-anchor-text]:not([data-anchor-kind="component"], [data-thread-out-of-date="true"])'), thread => ({
      id: thread.id, text: thread.dataset.anchorText,
      occurrence: Number.parseInt(thread.dataset.anchorOccurrence || "0", 10) || 0,
      status: thread.dataset.threadStatus || "open"
    }))
  }
  beforeVisit(event) {
    if (this.leaving) return
    event.preventDefault()
    if ((this.retryable || this.blocked) && !this.richEditor?.uploading && !this.uploadErrors?.size) this.leaveWithDraft(event.detail.url)
    else this.navigate(() => event.detail.url)
  }
  async leaveWithDraft(url) {
    if (this.navigating || this.discarding) return
    this.navigating = true
    this.element.inert = true
    try {
      while (this.active) {
        const backup = this.persistDraft()
        const generation = this.backupGeneration
        const backedUp = await backup
        if (!this.active) return
        // Remote reconciliation can change the draft while storage is busy.
        if (generation !== this.backupGeneration) continue
        if (this.discarding) return
        if (!backedUp && !checkpointDraft(this.draftKey(), this.draftSnapshot())) return
        this.leaving = true
        window.Turbo.visit(url)
        return
      }
    } finally { this.element.inert = false; this.navigating = false }
  }
  whenIdle() { return this.busy ? new Promise(resolve => (this.idleWaiters ||= []).push(resolve)) : Promise.resolve() }
  releaseIdle() { for (const resolve of this.idleWaiters || []) resolve(); this.idleWaiters = [] }
  async navigate(destination, { finalize = false } = {}) {
    if (this.navigating) return
    this.navigating = true
    this.backTarget.setAttribute("aria-busy", "true")
    try {
      while (true) {
        await this.richEditor?.whenUploadsIdle()
        if (this.busy || this.dirty()) this.setStatus(t("coplan.client.editor.saving_before_back"), "saving")
        await this.whenIdle()
        await this.whenCompositionEnds()
        if (!this.active) return
        if (this.richEditor?.uploading || this.busy) continue
        if (this.uploadErrors?.size) return
        if (this.isNew && this.textareaTarget.value === this.base.content) {
          this.leaving = true
          window.Turbo.visit(destination())
          return
        }
        if ((!this.isNew || this.dirty()) && !this.element.reportValidity()) { this.setStatus(t("coplan.client.editor.fix_field_before_back"), "error"); return }
        if (this.blocked) { this.setStatus(t("coplan.client.editor.resolve_before_back"), "error"); return }
        if (this.dirty()) {
          if (!await this.flush(true) || !this.active || this.blocked) return
          continue
        }
        this.element.inert = true
        if (finalize && (!await this.flush(true, null, true) || !this.active || this.blocked)) return
        this.leaving = true
        // Do not preview a reading-page snapshot taken before this save.
        window.Turbo.cache.clear()
        window.Turbo.visit(destination())
        return
      }
    } finally {
      this.element.inert = false
      this.navigating = false
      if (this.active) this.backTarget.removeAttribute("aria-busy")
    }
  }

  switchMode(event) { this.setMode(event.currentTarget.dataset.mode) }
  setMode(mode) {
    if (!this.richEditor || !["rich", "markdown", "dual"].includes(mode) || mode === this.mode || this.composing) return
    const sourceSelection = this.editor?.sourceSelection()
    if (mode !== "rich" && !this.rawEditor) this.rawEditor = this.richModule.createMarkdownDocument(this.rawSurfaceTarget, this.textareaTarget.value,
      (content, kind) => this.editorChanged("markdown", content, kind))
    this.mode = mode
    this.element.querySelectorAll(".document-editor__mode [data-mode]").forEach(button => button.setAttribute("aria-pressed", String(button.dataset.mode === mode)))
    try { sessionStorage.setItem(`coplan-editor-mode-${this.userIdValue}`, mode) } catch {}
    this.editor = mode === "markdown" ? this.rawEditor : this.richEditor
    this.updateEditors(this.textareaTarget.value)
    this.surfaceTarget.hidden = mode === "markdown"
    this.rawSurfaceTarget.hidden = mode === "rich"
    this.element.dataset.mode = mode
    this.surfaceTarget.querySelectorAll(".document-editor__code-language").forEach(input => { input.disabled = mode === "markdown" })
    this.element.querySelectorAll("[data-mode]").forEach(button => button.setAttribute("aria-pressed", String(button.dataset.mode === mode)))
    if (this.inlineVisible) {
      if (sourceSelection) (this.editor === this.rawEditor ? this.rawEditor.select(sourceSelection.from, sourceSelection.to) : this.richEditor.selectSource(sourceSelection.from, sourceSelection.to))
      else this.editor.view.focus()
    }
    this.updateToolbar(this.richEditor.toolbarState())
  }
  get composing() { return !!(this.richEditor?.view.composing || this.rawEditor?.view.composing) }
  focusPane(event) {
    if (this.rawSurfaceTarget.contains(event.target)) this.editor = this.rawEditor
    else if (this.surfaceTarget.contains(event.target)) this.editor = this.richEditor
    if (this.richEditor) this.updateToolbar(this.richEditor.toolbarState())
  }
  editorChanged(origin, content, inputKind = "unknown") {
    this.inputOrigins?.record(content, inputKind)
    this.textareaTarget.value = content
    const counterpart = origin === "rich" ? this.rawEditor : this.richEditor
    // Never round-trip a composing DOM or the source of the transaction.
    if (!this.composing) counterpart?.update(content)
    this.input()
    if (this.inlineValue) this.element.dispatchEvent(new CustomEvent("coplan:editor-content-changed", { bubbles: true }))
  }
  updateEditors(content) {
    this.richEditor?.update(content)
    this.rawEditor?.update(content)
  }
  whenCompositionEnds() {
    return this.active && this.composing ? new Promise(resolve => (this.compositionWaiters ||= []).push(resolve)) : Promise.resolve()
  }
  releaseComposition() {
    for (const resolve of this.compositionWaiters || []) resolve()
    this.compositionWaiters = []
  }
  compositionEnded() {
    // ProseMirror finishes its DOM reconciliation after compositionend.
    clearTimeout(this.compositionTimer)
    const finish = () => {
      if (!this.active) return
      if (this.composing) { this.compositionTimer = setTimeout(finish, 20); return }
      this.updateEditors(this.textareaTarget.value)
      this.releaseComposition()
      if (this.dirty()) this.scheduleSave()
      if (this.refreshPending && !this.busy) { this.refreshPending = false; this.refresh() }
    }
    this.compositionTimer = setTimeout(finish, 20)
  }
  prepareCodePicker(event) {
    if (event.newState !== "open") return
    this.richEditor.captureSelection()
    this.newLanguageTarget.value = ""
    this.customLanguageOrigin = "human"
    this.filterCodeLanguages()
    this.positionCodePicker(true)
  }
  codePickerToggled(event) {
    const open = event.newState === "open"
    this.newLanguageTarget.setAttribute("aria-expanded", String(open))
    if (!open) return
    this.positionCodePicker()
    this.newLanguageTarget.focus()
  }
  positionCodePicker(opening = false) {
    if (opening !== true && !this.codePickerTarget.matches(":popover-open")) return
    const trigger = this.element.querySelector('[popovertarget="coplan-insert-code"]')
    const rect = trigger.getBoundingClientRect(), picker = this.codePickerTarget
    const availableBelow = window.innerHeight - rect.bottom - 16
    const width = picker.offsetWidth || parseFloat(getComputedStyle(picker).width)
    const above = picker.offsetHeight > 0 && availableBelow < 220 && rect.top > availableBelow
    picker.style.maxHeight = `${Math.max(120, above ? rect.top - 16 : availableBelow)}px`
    picker.style.left = `${Math.max(8, Math.min(rect.left, window.innerWidth - width - 8))}px`
    picker.style.top = `${above ? Math.max(8, rect.top - picker.offsetHeight - 6) : rect.bottom + 6}px`
  }
  filterCodeLanguages(event) {
    if (event?.type === "input" && !/^(insertText|insertCompositionText|delete)/.test(event.inputType || "")) this.customLanguageOrigin = "unknown"
    const query = this.newLanguageTarget.value.trim().toLowerCase()
    for (const option of this.codeOptionTargets) {
      option.hidden = !`${option.textContent} ${option.dataset.language}`.toLowerCase().includes(query)
    }
    this.highlightCodeOption(this.codeOptionTargets.find(option => !option.hidden))
    this.positionCodePicker()
  }
  highlightCodeOption(selected) {
    for (const option of this.codeOptionTargets) option.setAttribute("aria-selected", String(option === selected))
    if (selected) this.newLanguageTarget.setAttribute("aria-activedescendant", selected.id)
    else this.newLanguageTarget.removeAttribute("aria-activedescendant")
  }
  codePickerKeydown(event) {
    if (event.isComposing) return
    const options = this.codeOptionTargets.filter(option => !option.hidden)
    const selected = options.findIndex(option => option.getAttribute("aria-selected") === "true")
    if (["ArrowDown", "ArrowUp"].includes(event.key)) {
      event.preventDefault()
      const next = options[(selected + (event.key === "ArrowDown" ? 1 : -1) + options.length) % options.length]
      this.highlightCodeOption(next)
      next?.scrollIntoView({ block: "nearest" })
    } else if (event.key === "Enter") {
      event.preventDefault()
      this.insertCode()
    } else if (event.key === "Escape") {
      event.preventDefault()
      this.codePickerTarget.hidePopover()
      // Native focus restoration can reset the caret to the document title.
      // Preserve the model's insertion point when dismissing the picker.
      this.richEditor.view.focus()
    }
  }
  chooseCodeLanguage(event) {
    this.insertCodeLanguage(event.currentTarget.dataset.language)
  }
  insertCode() {
    const selected = this.codeOptionTargets.find(option => !option.hidden && option.getAttribute("aria-selected") === "true")
    this.insertCodeLanguage(selected?.dataset.language ?? this.newLanguageTarget.value.trim(), selected ? "human" : this.customLanguageOrigin || "unknown")
  }
  insertCodeLanguage(language, origin = "human") {
    if (this.editor !== this.richEditor) return
    if (/[\r\n`]/.test(language)) {
      this.newLanguageTarget.setCustomValidity(t("coplan.client.editor.invalid_code_language"))
      this.newLanguageTarget.reportValidity()
      this.newLanguageTarget.setCustomValidity("")
      return
    }
    this.newLanguageTarget.setCustomValidity("")
    this.newLanguageTarget.closest("[popover]").hidePopover()
    this.richEditor.insertCode(language, origin)
  }
  deleteCode(event) {
    const position = event.currentTarget.closest(".document-editor__block").coplanPosition()
    this.richEditor.deleteCode(position)
  }
  blockSourceChanged(event) {
    const block = event.currentTarget.closest(".document-editor__block")
    const position = block.coplanPosition(), node = this.richEditor.view.state.doc.nodeAt(position)
    const input = event.currentTarget, value = input.value, start = input.selectionStart, end = input.selectionEnd
    const source = node.attrs.kind === "presentation" ? (() => {
      const parts = this.richModule.presentationContent(node.attrs.source)
      const content = event.currentTarget.value
      return parts.before + content + (content.endsWith("\n") ? "" : "\n") + parts.after
    })() : event.currentTarget.value
    const inputKind = /^(insertText|insertCompositionText|insertLineBreak|delete)/.test(event.inputType || "") ? "human" : "unknown"
    this.richEditor.setBlockSource(position, source, inputKind)
    // Structural separator lines must not alter the field while it is being
    // typed into (including native select-all replacement).
    if (node.attrs.kind === "presentation" && input.value !== value) {
      input.value = value; input.setSelectionRange(start, end)
    }
  }
  switchComponentView(event) {
    event.currentTarget.closest(".document-editor__component").coplanComponentView(event.currentTarget.dataset.componentView)
  }
  syncComponentColors(event) {
    event.currentTarget.closest(".document-editor__component").coplanSyncColors()
  }
  componentComposition(event) {
    event.currentTarget.closest(".document-editor__component").coplanCompose(event.type === "compositionstart")
  }
  componentFieldChanged(event) {
    const field = event.currentTarget
    const block = field.closest(".document-editor__component")
    const origin = event.type === "change" || /^(insertText|insertCompositionText|insertLineBreak|delete)/.test(event.inputType || "") ? "human" : "unknown"
    this.richEditor.setBlockSource(block.coplanPosition(), block.coplanComponentSource(field), origin)
  }
  togglePresentationPreview(event) {
    event.currentTarget.closest(".document-editor__block").coplanTogglePreview()
  }
  toggleBlockSource(event) {
    const block = event.currentTarget.closest(".document-editor__block")
    const input = block.querySelector("textarea")
    input.hidden = !input.hidden
    event.currentTarget.textContent = input.hidden ? t("coplan.client.editor.edit_table") : t("coplan.client.editor.done")
    if (!input.hidden) input.focus({ preventScroll: true })
  }
  blockKeydown(event) {
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "z") {
      event.preventDefault(); event.stopPropagation()
      this.richEditor.command(event.shiftKey ? "redo" : "undo")
      event.currentTarget.focus({ preventScroll: true })
    }
  }
  embedChanged(event) {
    const block = event.currentTarget.closest(".document-editor__block")
    const attrs = Object.fromEntries(Array.from(block.querySelectorAll("[data-embed-attribute]"), input => [input.dataset.embedAttribute, input.value]))
    const inputKind = /^(insertText|insertCompositionText|delete)/.test(event.inputType || "") ? "human" : "unknown"
    this.richEditor.setBlockSource(block.coplanPosition(), this.richModule.iframeSource(attrs), inputKind)
  }
  deleteContentBlock(event) {
    const position = event.currentTarget.closest(".document-editor__block").coplanPosition()
    this.richEditor.deleteContentBlock(position)
  }
  prepareContentPicker(event) {
    if (event.newState !== "open") return
    if (this.hasComponentChoicesTarget) {
      this.componentChoicesTarget.hidden = true
      this.componentChoiceButtonTarget.setAttribute("aria-expanded", "false")
    }
    this.richEditor.captureSelection()
    this.positionContentPicker(true)
  }
  contentPickerToggled(event) {
    const open = event.newState === "open"
    this.element.querySelector('[popovertarget="coplan-insert-content"]').setAttribute("aria-expanded", String(open))
    if (open) {
      this.positionContentPicker(true)
      this.contentPickerTarget.querySelector("button").focus({ preventScroll: true })
    }
  }
  positionContentPicker(opening = false) {
    if (opening !== true && !this.contentPickerTarget.matches(":popover-open")) return
    const rect = this.element.querySelector('[popovertarget="coplan-insert-content"]').getBoundingClientRect()
    const picker = this.contentPickerTarget, width = picker.offsetWidth || 200, height = picker.offsetHeight || 104
    picker.style.left = `${Math.max(8, Math.min(rect.left, window.innerWidth - width - 8))}px`
    picker.style.top = `${window.innerHeight - rect.bottom < height + 16 ? Math.max(8, rect.top - height - 6) : rect.bottom + 6}px`
  }
  insertPresentation() {
    this.insertContentBlock("::: {.presentation}\n\n# Slide title\n\nSlide content.\n\n:::\n", '[data-presentation-source]')
  }
  toggleComponentChoices() {
    const choices = this.componentChoicesTarget
    choices.hidden = !choices.hidden
    this.componentChoiceButtonTarget.setAttribute("aria-expanded", String(!choices.hidden))
    this.positionContentPicker()
    if (!choices.hidden) choices.querySelector("button")?.focus({ preventScroll: true })
  }
  insertComponent(event) {
    const name = event.currentTarget.dataset.componentType
    const type = this.componentCatalogValue.types[name]
    const attribute = name ? ` type="${name}"` : ""
    const block = this.insertContentBlock(`::: {.component${attribute}}\n\n${type.example}\n\n:::\n`)
    block?.coplanComponentView("edit")
  }
  openComponentGuide(event) {
    const name = event.currentTarget.dataset.componentType
    const type = this.componentCatalogValue.types[name]
    const dialog = this.componentGuideTarget
    dialog.querySelector("h2").textContent = t("coplan.client.components.guide_title", {label: type.label})
    const description = dialog.querySelector("[data-guide-description]")
    description.textContent = type.guide || ""
    description.hidden = !type.guide
    dialog.querySelector("[data-guide-example]").textContent = type.example
    const bindings = dialog.querySelector("[data-guide-bindings]")
    bindings.textContent = t("coplan.client.components.available", {bindings: ["root", ...type.bindings].join(", ")})
    bindings.hidden = !type.bindings.length
    dialog.showModal()
  }
  closeComponentGuide() {
    this.componentGuideTarget.close()
  }
  insertEmbed() {
    const source = this.richModule.iframeSource({ src: "https://", title: t("coplan.client.editor.embed_content"), width: "100%", height: "480" })
    this.insertContentBlock(source, '[data-embed-attribute="src"]')
  }
  insertContentBlock(source, focusSelector) {
    if (this.editor !== this.richEditor) return
    this.contentPickerTarget.hidePopover()
    const view = this.richEditor.view
    const parsed = this.richModule.parseDocument(source).firstChild
    const node = parsed.type.create({ ...parsed.attrs, inserted: true })
    // An atomic content block has no text caret. Add after a selected block
    // rather than replacing the existing presentation or embed.
    const transaction = (view.state.selection.node ? view.state.tr.insert(view.state.selection.to, node) : view.state.tr.replaceSelectionWith(node)).scrollIntoView()
    let position
    transaction.doc.descendants((candidate, pos) => { if (candidate === node) position = pos })
    view.dispatch(transaction)
    const block = view.nodeDOM(position)
    if (focusSelector) block?.querySelector(focusSelector)?.focus({ preventScroll: true })
    return block
  }
  openCitation(event) {
    event.preventDefault(); event.stopPropagation()
    this.citationTrigger = event.currentTarget
    this.citationLabel = event.currentTarget.dataset.citationLabel
    const definition = this.findCitationDefinition(this.textareaTarget.value)
    this.citationOriginal = definition?.source || null
    this.citationTitleTarget.textContent = t("coplan.client.editor.citation_title", { label: this.citationLabel })
    this.citationBodyTarget.value = definition?.body || ""
    this.citationOrigins = new this.InputOrigins(this.citationBodyTarget.value)
    this.citationErrorTarget.textContent = ""
    this.citationDialogTarget.showModal()
    this.citationBodyTarget.focus({ preventScroll: true })
  }
  closeCitation() {
    this.citationDialogTarget.close()
    if (this.citationTrigger?.isConnected) this.citationTrigger.focus({ preventScroll: true })
  }
  findCitationDefinition(content) {
    const key = this.richModule.citationLabelKey(this.citationLabel)
    return this.richModule.citationDefinitions(content).find(d => this.richModule.citationLabelKey(d.label) === key)
  }
  citationInput(event) {
    const type = event.inputType || ""
    const kind = type.startsWith("history") ? "history" : /^(insertText|insertCompositionText|insertLineBreak|delete)/.test(type) ? "human" : "unknown"
    this.citationOrigins?.record(event.target.value, kind)
  }
  async saveCitation() {
    const body = this.citationBodyTarget.value.trim()
    if (!body) { this.citationErrorTarget.textContent = t("coplan.client.editor.citation_required"); this.citationBodyTarget.focus(); return }
    const content = this.textareaTarget.value
    const definition = this.findCitationDefinition(content)
    if ((definition?.source || null) !== this.citationOriginal) {
      this.citationErrorTarget.textContent = t("coplan.client.editor.citation_changed")
      return
    }
    const lines = body.split("\n")
    const source = `[^${definition?.label ?? this.citationLabel}]: ${lines[0]}\n` + lines.slice(1).map(line => `    ${line}\n`).join("")
    const from = definition?.from ?? content.length, to = definition?.to ?? content.length
    this.citationOrigins.record(this.citationBodyTarget.value, "unknown")
    this.citationOrigins.record(body, "unknown")
    const bodyRuns = this.citationOrigins.payload().runs
    const lead = definition || content.endsWith("\n\n") ? "" : "\n\n"
    const runs = [[from, "unknown"], [lead.length, "human"]]
    let offset = 0
    lines.forEach((line, index) => {
      const prefix = index ? "    " : `[^${definition?.label ?? this.citationLabel}]: `
      runs.push([prefix.length, "human"], ...this.InputOrigins.slice(bodyRuns, offset, offset + line.length), [1, "human"])
      offset += line.length + 1
    })
    runs.push([content.length - to, "unknown"])
    const replacement = lead + source
    this.richEditor.replaceSource(from, to, replacement, {source: content.slice(0, from) + replacement + content.slice(to), runs: runs.filter(([length]) => length > 0)})
    this.citationOriginal = source
    this.citationSaveTarget.disabled = true
    this.citationSaveTarget.textContent = t("coplan.client.editor.saving")
    try {
      if (await this.flush(true)) this.closeCitation()
      else this.citationErrorTarget.textContent = t("coplan.client.editor.citation_sync_failed")
    } finally { this.citationSaveTarget.disabled = false; this.citationSaveTarget.textContent = t("coplan.client.editor.save_citation") }
  }
  editSource(event) {
    const position = event.currentTarget.closest(".document-editor__block").coplanPosition()
    const range = this.richEditor.sourceRange(position)
    this.setMode("markdown")
    if (range) this.rawEditor.select(range.from, range.to)
  }
  async copyBlock(event) {
    const position = event.currentTarget.closest(".document-editor__block").coplanPosition()
    const range = this.richEditor.sourceRange(position)
    if (!range) return
    try {
      await navigator.clipboard.writeText(this.richEditor.content().slice(range.from, range.to))
      const button = event.currentTarget
      button.textContent = t("coplan.client.editor.copied")
      setTimeout(() => { if (button.isConnected) button.textContent = t("coplan.client.editor.copy") }, 1400)
    } catch { this.setStatus(t("coplan.client.editor.copy_block_failed"), "error") }
  }
  // A language edit is separate from typing code, even within history's
  // grouping delay. Undoing code must retain the chosen grammar.
  languageEditingBoundary() { this.richEditor?.closeHistory() }
  languageInput(event) { this.languageChanged(event) }
  languageChanged(event) {
    event.stopPropagation()
    const position = event.currentTarget.closest(".document-editor__block").coplanPosition()
    const kind = /^(insertText|insertCompositionText|delete)/.test(event.inputType || "") ? "human" : "unknown"
    if (!this.richEditor.setLanguage(position, event.currentTarget.value, kind)) {
      event.currentTarget.setCustomValidity(t("coplan.client.editor.invalid_fence"))
      event.currentTarget.reportValidity()
    } else event.currentTarget.setCustomValidity("")
  }
  async preview(content) {
    this.previews ||= new Map()
    if (this.previews.has(content)) return this.previews.get(content)
    if (this.previews.size > 40) this.previews.clear()
    const request = (async () => {
      const response = await fetch(this.previewUrlValue, { method: "POST", signal: AbortSignal.timeout(15000),
        headers: { "Content-Type": "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content }, body: JSON.stringify({ content }) })
      if (!response.ok || response.redirected) throw new Error(t("coplan.client.editor.preview_unavailable"))
      return response.text()
    })()
    this.previews.set(content, request)
    try { return await request }
    catch (error) {
      if (this.previews.get(content) === request) this.previews.delete(content)
      throw error
    }
  }

  draftPrefix() { return `coplan-rich-draft-${this.userIdValue}-${this.isNew ? `new-${this.draftScopeValue}` : this.planIdValue}-` }
  draftKey() { return this.draftPrefix() + this.token }
  tabDraftKey() { return `coplan-editor-tab-draft-${this.userIdValue}-${this.planIdValue}` }
  tabDraftKeys() {
    try { return JSON.parse(sessionStorage.getItem(this.tabDraftKey()) || "[]").filter(key => typeof key === "string" && key.startsWith(this.draftPrefix())) }
    catch { return [] }
  }
  async discardDraftOnReload() {
    if (this.isNew) return false
    if (window.__coplanEditorReloadHandled === this.draftPrefix()) return false
    const navigation = performance.getEntriesByType("navigation")[0]
    if (navigation?.type !== "reload" || navigation.name.split("#")[0] !== location.href.split("#")[0]) return false
    window.__coplanEditorReloadHandled = this.draftPrefix()
    await this.discardTrackedDrafts(this.tabDraftKeys())
    return true
  }
  discardedDrafts() {
    const drafts = new Map(this.pendingDiscards || [])
    const allowed = key => typeof key === "string" && (key.startsWith(this.draftPrefix()) || key === `coplan-editor-draft-${this.planIdValue}`)
    try {
      for (const item of JSON.parse(sessionStorage.getItem(this.tabDraftKey() + "-discarded") || "[]")) {
        const [key, digest] = Array.isArray(item) ? item : [item, "1"]
        if (allowed(key)) drafts.set(key, this.mergeDraftRetirements(drafts.get(key), digest))
      }
    } catch {}
    try {
      for (const key of Object.keys(localStorage)) {
        if (key.startsWith("coplan-discarded-") && allowed(key.slice("coplan-discarded-".length))) {
          const draftKey = key.slice("coplan-discarded-".length)
          const marker = localStorage.getItem(key)
          if (marker) drafts.set(draftKey, this.mergeDraftRetirements(marker, drafts.get(draftKey)))
        }
      }
    } catch {}
    return drafts
  }
  discardedDraftKeys() { return [...this.discardedDrafts().keys()] }
  mergeDraftRetirements(...values) {
    const expand = value => {
      if (!value) return []
      if (!value.startsWith("{")) return [value]
      const { also = [], ...primary } = JSON.parse(value)
      return [JSON.stringify(primary), ...also.flatMap(expand)]
    }
    const markers = [...new Set(values.flatMap(expand))]
    if (markers.includes("1")) return "1"
    const order = marker => marker.startsWith("{") ? JSON.parse(marker).order : null
    const stronger = (left, right) => {
      const a = order(left), b = order(right)
      return typeof a?.writer === "string" && a.writer === b?.writer &&
        Number.isSafeInteger(a.sequence) && Number.isSafeInteger(b.sequence) && a.sequence > b.sequence
    }
    // Later sequences retire earlier copies from that writer. Incomparable
    // legacy snapshots retain their own digests; wall clocks cannot order them.
    const retained = markers.filter(marker => !markers.some(other => stronger(other, marker)))
    if (retained.length <= 1) return retained[0]
    // Keep the primary digest/order readable by already-open older tabs.
    const primary = retained[0].startsWith("{") ? JSON.parse(retained[0]) : {digest: retained[0], savedAt: 0}
    return JSON.stringify({...primary, also: retained.slice(1)})
  }
  async isDiscardedDraft(raw, marker) {
    if (!marker) return false
    if (marker === "1") return true
    const expected = marker.startsWith("{") ? JSON.parse(marker) : { digest: marker, savedAt: 0 }
    if ((expected.order && compareDrafts(raw, JSON.stringify({backupOrder: expected.order})) === -1) || await draftDigest(raw) === expected.digest) return true
    for (const item of expected.also || []) if (await this.isDiscardedDraft(raw, item)) return true
    return false
  }
  async draftRetirement(raw) {
    return JSON.stringify({ digest: await draftDigest(raw), order: draftOrder(raw) })
  }
  async discardTrackedDrafts(requested = [], owner) {
    const discarded = this.discardedDrafts()
    const snapshots = new Map()
    for (const item of requested) {
      const {key, raw, retirement} = typeof item === "string" ? {key: item} : item
      const marker = raw === undefined ? "1" : retirement || await this.draftRetirement(raw)
      discarded.set(key, this.mergeDraftRetirements(discarded.get(key), marker))
      if (raw !== undefined) snapshots.set(key, raw)
    }
    if (!discarded.size) return
    this.pendingDiscards = discarded
    // Remember intent before async deletion so failed/aborted cleanup cannot
    // restore a deliberately discarded draft on the next visit.
    const remember = pending => {
      // Local markers survive closing the tab; session tracking remains a
      // fallback when localStorage rejects a write.
      for (const key of discarded.keys()) {
        try {
          if (pending.has(key)) {
            // Another tab may retire more snapshots while a digest is computed.
            pending.set(key, this.mergeDraftRetirements(localStorage.getItem("coplan-discarded-" + key), pending.get(key)))
            localStorage.setItem("coplan-discarded-" + key, pending.get(key))
          } else if (localStorage.getItem("coplan-discarded-" + key) === discarded.get(key)) localStorage.removeItem("coplan-discarded-" + key)
        } catch {}
      }
      try {
        if (pending.size) sessionStorage.setItem(this.tabDraftKey() + "-discarded", JSON.stringify([...pending]))
        else sessionStorage.removeItem(this.tabDraftKey() + "-discarded")
      } catch {}
    }
    remember(discarded)
    const entries = [...discarded]
    const results = await Promise.allSettled(entries.map(async ([key, digest]) => {
      if (digest === "1") return removeDraft(key, undefined, owner)
      // Clear known checkpoints even when IndexedDB is unavailable. Retain
      // the merged marker on failure so the remaining copies stay retired.
      if (snapshots.has(key)) await removeDraft(key, snapshots.get(key))
      const stored = (await draftEntries(key, { strict: true, includeShadowed: true })).filter(item => item.key === key)
      for (const item of stored) {
        if (await this.isDiscardedDraft(item.raw, digest)) await removeDraft(key, item.raw)
      }
    }))
    this.pendingDiscards = new Map(entries.filter((_, index) => results[index].status === "rejected"))
    remember(this.pendingDiscards)
    try {
      const retained = this.tabDraftKeys().filter(key => !discarded.has(key) || this.pendingDiscards.has(key))
      if (retained.length) sessionStorage.setItem(this.tabDraftKey(), JSON.stringify(retained))
      else sessionStorage.removeItem(this.tabDraftKey())
    } catch {}
  }
  draftSnapshot() {
    this.backupSequence = (this.backupSequence || 0) + 1
    return JSON.stringify({ ...this.snapshot(), backupOrder: {writer: this.token, sequence: this.backupSequence}, inputOrigins: this.inputOrigins?.draft(), creationInputSources: this.creationInputSources, revision: this.base.revision, base: this.base, creationKey: this.creationKey, creationSnapshot: this.creationSnapshot, reviewRequired: !!this.blocked, legacySource: this.legacySource, savedAt: Date.now() })
  }
  async persistDraft() {
    if (!this.base || this.discarding) return false
    const generation = this.backupGeneration = (this.backupGeneration || 0) + 1
    try {
      if (this.dirty() || this.blocked) {
        try { sessionStorage.setItem(this.tabDraftKey(), JSON.stringify([...new Set([...this.tabDraftKeys(), this.draftKey()])])) } catch {}
        const key = this.draftKey()
        if (this.ownedDraft?.key !== key) this.ownedDraft = { key, indexed: false }
        await writeDraft(key, this.draftSnapshot(), this.ownedDraft)
      }
      else await this.clearDraft()
      if (generation === this.backupGeneration) {
        const recovered = this.backupError
        this.backupError = false
        if (this.active) {
          this.backupNoticeTarget.hidden = true
          if (recovered && this.statusTextTarget.textContent === t("coplan.client.editor.storage_unavailable")) {
            this.setStatus(this.busy ? t("coplan.client.editor.saving") : t("coplan.client.editor.ready_to_save"), this.busy ? "saving" : "queued")
          }
        }
      }
      return true
    } catch {
      if (!this.active || generation !== this.backupGeneration) return false
      this.backupError = true
      this.backupNoticeTarget.hidden = false
      if (!this.blocked && !this.retryable) this.setStatus(t("coplan.client.editor.storage_unavailable"), "error")
      return false
    }
  }
  async restoreDraft(skipScopedDrafts = false) {
    try {
      await this.discardTrackedDrafts()
      const discarded = this.discardedDrafts()
      if (!this.isNew) {
        const key = `coplan-editor-draft-${this.planIdValue}`
        let raw, data
        try { raw = localStorage.getItem(key) } catch {}
        try { data = JSON.parse(raw) } catch {}
        if (!await this.isDiscardedDraft(raw, discarded.get(key)) && typeof data?.content === "string" && Number.isInteger(data.revision)) {
          this.legacyDraft = { key, raw, data, retirement: await this.draftRetirement(raw) }
          this.legacyDraftNoticeTarget.hidden = false
        }
      }
      if (skipScopedDrafts) return
      const recoverable = await Promise.all((await draftEntries(this.draftPrefix())).map(async item =>
        await this.isDiscardedDraft(item.raw, discarded.get(item.key)) ? null : item))
      const candidates = recoverable.filter(Boolean)
        .map(item => {
          try {
            const data = JSON.parse(item.raw)
            return typeof data?.content === "string" ? { ...item, data: { ...data, ...(item.ambiguous ? {reviewRequired: true} : {}) } } : null
          } catch { return null }
        }).filter(Boolean)
        .sort((a, b) => (b.data.savedAt || 0) - (a.data.savedAt || 0))
      if (!this.active) return
      const saved = candidates.find(item => item.key === this.draftKey()) || candidates.find(({ data }) => data.reviewRequired || data.content !== this.base.content || data.title !== this.base.title || data.tags !== this.base.tags)
      if (!saved) return
      saved.retirement = await this.draftRetirement(saved.raw)
      const draft = saved.data
      // Finish asynchronous preparation before exposing any recovered content.
      // Lifecycle backups must never see that content without its consent flag.
      const legacySource = draft.legacySource?.key === `coplan-editor-draft-${this.planIdValue}` ?
        { ...draft.legacySource, retirement: await this.draftRetirement(draft.legacySource.raw) } : null
      if (!this.active) return
      this.recoveredDraft = saved
      this.creationKey = draft.creationKey ?? this.creationKey
      this.creationSnapshot = draft.creationSnapshot
      this.creationInputSources = draft.creationInputSources
      if (draft.base) this.base = draft.base
      else if (draft.revision !== this.base.revision) { this.blocked = true; this.fail(t("coplan.client.editor.older_draft_review")) }
      this.textareaTarget.value = draft.content
      this.element.querySelector('[name="plan[tag_names]"]').value = draft.tags ?? this.base.tags
      this.draftNoticeTarget.hidden = false
      if (legacySource) {
        this.legacySource = legacySource
        this.legacyDraftNoticeTarget.hidden = true
      }
      if (draft.reviewRequired) { this.blocked = true; this.fail(t("coplan.client.editor.recovered_draft_review")) }
    } catch {}
  }
  recoverLegacyNewDocumentTitle(rich) {
    if (!this.isNew || !this.recoveredDraft) return
    // Older browser drafts stored the name separately. Preserve canonical H1s
    // (including deliberately empty ones) and repair only titleless snapshots.
    const normalize = snapshot => {
      if (!snapshot || typeof snapshot.content !== "string" || typeof snapshot.title !== "string") return snapshot
      const title = snapshot.title.replace(/\s+/g, " ").trim()
      // Blank lines are preserved nodes in the rich parser, but do not precede
      // the title semantically. Strip only whole blank lines, never indentation.
      const content = snapshot.content.replace(/^(?:[ \t]*\r?\n)+/, "")
      const first = rich.parseDocument(content).firstChild
      if (first?.type.name === "heading" && first.attrs.level === 1) {
        return content === snapshot.content ? snapshot : { ...snapshot, content }
      }
      if (!title) return snapshot
      const escaped = title.replace(/([\\`*_{}\[\]<>()#!|~&])/g, "\\$1")
      return { ...snapshot, content: `# ${escaped}\n\n${snapshot.content}` }
    }
    const original = this.recoveredDraft.data
    const recovered = normalize(original)
    this.recoveredDraft.data = recovered
    this.textareaTarget.value = recovered.content
    this.base = normalize(this.base)
    if (this.creationSnapshot) {
      const before = this.creationSnapshot.content
      this.creationSnapshot = normalize(this.creationSnapshot)
      if (this.creationInputSources && before !== this.creationSnapshot.content) {
        const origins = new this.InputOrigins(this.creationSnapshot.content, { source: before, runs: this.creationInputSources.runs })
        this.creationInputSources = origins.payload()
      }
    }
  }

  async reviewLegacyDraft(event) {
    if (!this.legacyDraft || !this.richEditor || this.discarding) return
    const review = this.legacyReview = Symbol()
    const cancelled = () => this.legacyReview !== review || !this.active || this.discarding
    const button = event.currentTarget
    button.disabled = true
    button.setAttribute("aria-busy", "true")
    try {
      // Keep the current draft durably before replacing the editor. Saves,
      // remote reconciliation and composition can start while storage waits.
      // Recheck all of them after every backup: a late accept() would otherwise
      // clear the legacy draft's confirmation block.
      while (!cancelled()) {
        while (this.busy || this.composing) {
          await this.whenIdle()
          if (cancelled()) return
          await this.whenCompositionEnds()
          if (cancelled()) return
        }
        const backup = this.persistDraft(), generation = this.backupGeneration
        const backedUp = await backup
        if (cancelled()) return
        if (this.busy || this.composing || generation !== this.backupGeneration) continue
        if (!backedUp && !checkpointDraft(this.draftKey(), this.draftSnapshot())) return
        break
      }
      // Discard wins even if its cleanup finished while this backup waited.
      if (cancelled()) return
      this.token = crypto.randomUUID()
      this.ownedDraft = null
      const latest = this.pendingRemote || this.base
      this.base = { ...latest }
      this.applyBase()
      this.legacySource = { key: this.legacyDraft.key, raw: this.legacyDraft.raw, retirement: this.legacyDraft.retirement }
      this.recoveredDraft = null
      this.updateEditors(this.legacyDraft.data.content)
      this.inputOrigins?.record(this.legacyDraft.data.content, "unknown")
      this.textareaTarget.value = this.legacyDraft.data.content
      this.legacyDraftNoticeTarget.hidden = true
      this.showConflict(latest, t("coplan.client.editor.review_before_replacing"))
      this.editor.view.focus()
    } finally {
      if (this.legacyReview === review) this.legacyReview = null
      button.disabled = false
      button.removeAttribute("aria-busy")
    }
  }
  async clearDraft({ discard = false } = {}) {
    const owner = this.ownedDraft, recovered = this.recoveredDraft, legacy = this.legacySource
    const tabKey = this.tabDraftKey()
    const generation = this.backupGeneration = (this.backupGeneration || 0) + 1
    this.backupError = false
    if (this.active) this.backupNoticeTarget.hidden = true
    const drafts = [owner, recovered, legacy].filter(Boolean)
    // Retire the owned slot synchronously and give later edits a fresh slot.
    // Recovered copies already carry their digest, computed when read, so
    // acknowledgement records retirement before any asynchronous deletion.
    if (owner) this.token = crypto.randomUUID()
    this.ownedDraft = null
    await this.discardTrackedDrafts(drafts, owner)
    const results = drafts.map(draft => ({status: this.discardedDraftKeys().includes(draft.key) ? "rejected" : "fulfilled"}))
    // A newer backup owns its session tracking. Failed save cleanups retain
    // recovery references; explicit discards retry from their persisted digests.
    if (generation !== this.backupGeneration) return
    const cleared = drafts.filter((_, index) => results[index].status === "fulfilled")
    if ((discard || cleared.includes(recovered)) && this.recoveredDraft === recovered) this.recoveredDraft = null
    if ((discard || cleared.includes(legacy)) && this.legacySource === legacy) this.legacySource = null
    if (discard && legacy && this.legacyDraft?.key === legacy.key && this.legacyDraft.raw === legacy.raw) this.legacyDraft = null
    try {
      const ownedDrafts = JSON.parse(sessionStorage.getItem(tabKey) || "[]").filter(key => !cleared.some(draft => draft.key === key))
      if (ownedDrafts.length) sessionStorage.setItem(tabKey, JSON.stringify(ownedDrafts))
      else sessionStorage.removeItem(tabKey)
    } catch {}
  }
  async discardDraft() {
    if (this.discarding) return
    this.discarding = true
    this.legacyReview = null
    clearTimeout(this.saveTimer)
    this.setStatus(t("coplan.client.editor.reverting"), "saving")
    this.element.inert = true
    try {
      await this.whenIdle()
      if (!this.active) return
      await this.clearDraft({ discard: true })
      if (!this.active) return
      this.token = crypto.randomUUID()
      this.applyBase()
      this.blocked = false
      this.draftNoticeTarget.hidden = true
      this.setStatus(t("coplan.client.editor.reverted", { revision: this.base.revision }), "saved")
      this.refresh()
    } finally { this.element.inert = false; this.discarding = false }
  }
}
