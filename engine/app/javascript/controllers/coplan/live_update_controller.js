import { Controller } from "@hotwired/stimulus"
import { captureViewport, restoreViewport } from "coplan/viewport_anchor"
import { renderedBlocks } from "coplan/content_sections"
import { captureDeckPositions, restoreDeckPositions } from "coplan/deck_state"

/*
 * coplan--live-update
 *
 * Listens for the custom <turbo-stream action="coplan-replace-if-clean">
 * payloads broadcast by Broadcaster#replace_plan_content. When an agent
 * (or anyone) commits a new revision elsewhere, the server pushes the new
 * rendered body to every open tab. This controller decides what to do:
 *
 * Swap the reading body in place and flash the sections this revision touched.
 * Comment forms live outside that body. New anchored comments submit the
 * revision they were composed on so only changes to their selection conflict.
 *
 * The custom Turbo Stream action is registered exactly once per page —
 * we use a window-level flag so multiple live-update controllers (one per
 * plan body) don't fight each other.
 */
export default class extends Controller {
  static values = {
    revision: Number
  }

  connect() {
    this.constructor.registerStreamAction()
  }

  static registerStreamAction() {
    if (typeof window === "undefined") return
    if (window.__coplanLiveUpdateRegistered) return
    if (typeof window.Turbo === "undefined" || !window.Turbo.StreamActions) {
      // Turbo not ready yet — try again once it loads.
      document.addEventListener("turbo:load", () => this.registerStreamAction(), { once: true })
      return
    }

    // Keep the wire action compatible with tabs opened before deployment.
    // Upgraded readers additionally reject stale projections. Header markup
    // carries metadata freshness for broadcasts and direct request responses.
    const replace = window.Turbo.StreamActions.replace
    window.Turbo.StreamActions.replace = function () {
      let revision = Number(this.getAttribute("data-revision")) || 0
      if (this.getAttribute("target") === "plan-header") {
        const incoming = this.templateContent.querySelector("#plan-header")
        const current = document.getElementById("plan-header")
        const incomingTime = incoming?.dataset.planUpdatedAt
        const currentTime = current?.dataset.planUpdatedAt
        revision = Number(incoming?.dataset.planRevision) || revision
        const currentRevision = Number(current?.dataset.planRevision) || 0
        if (revision <= currentRevision && incomingTime && currentTime && incomingTime < currentTime) return
      }
      if (revision && !acceptDeliveryRevision(revision)) return
      replace.call(this)
    }

    window.Turbo.StreamActions["coplan-replace-if-clean"] = function () {
      // `this` is the <turbo-stream> element. Standard Turbo API.
      const targetId = this.getAttribute("target")
      const incomingRevision = parseInt(this.getAttribute("data-revision"), 10) || null
      const target = document.getElementById(targetId)
      if (!target) return

      // If the local DOM is already at this revision (or newer), skip — this
      // tab is the one that issued the edit, no need to re-render.
      const currentRevision = parseInt(target.getAttribute("data-coplan--live-update-revision-value"), 10) || 0
      // A delayed revision can still identify sections changed during a show.
      // Merge that attribution into the newer queued body without replacing it.
      const pendingRevision = target.__pendingDeckUpdate?.incomingRevision
      const contributesQueuedAttribution = incomingRevision > currentRevision &&
        incomingRevision < pendingRevision && target.querySelector(".deck--presenting")
      if (!acceptDeliveryRevision(incomingRevision) && !contributesQueuedAttribution) return
      let changedKeys = []
      let sectionUpdate = null
      let sourceEdits = null
      try {
        // ChangedSections::Result serializes as {"keys": [...], "rewritten": bool}.
        // A full rewrite arrives with no keys, so the swap stays flash-free
        // instead of lighting up the whole document. A bare array is accepted
        // too, in case a not-yet-upgraded server is still broadcasting one.
        const parsed = JSON.parse(this.getAttribute("data-changed-sections") || "[]")
        changedKeys = Array.isArray(parsed) ? parsed : (Array.isArray(parsed?.keys) ? parsed.keys : [])
        sectionUpdate = JSON.parse(this.getAttribute("data-section-update") || "null")
        sourceEdits = JSON.parse(this.getAttribute("data-source-edits") || "null")
      } catch { /* malformed attribute — fall back to a flash-free swap */ }

      if (incomingRevision && currentRevision >= incomingRevision) {
        // A local save already installed the body. Keep marker attribution
        // current without swapping it again or disturbing an active editor.
        if (currentRevision === incomingRevision && sectionUpdate) {
          target.dispatchEvent(new CustomEvent("coplan:section-update", {
            bubbles: true, detail: { keys: sectionUpdate.keys || changedKeys, update: sectionUpdate }
          }))
        }
        return
      }

      // `templateContent` is a DocumentFragment — it has no `innerHTML`.
      // Use replaceChildren(fragment) to swap the contents of target in one
      // shot. Stimulus controllers inside target will disconnect + reconnect.
      const fragment = this.templateContent

      if (target.querySelector(".deck--presenting")) {
        // Keep the active deck and its presenter connected. Apply the latest
        // body after the show, retaining every queued section's attribution.
        const previous = target.__pendingDeckUpdate
        const latest = previous?.incomingRevision > incomingRevision ? previous :
          { fragment: fragment.cloneNode(true), incomingRevision }
        if (latest !== previous && incomingRevision === (previous?.incomingRevision ?? currentRevision) + 1 && sourceEdits) {
          latest.sourceEdits = previous ? previous.sourceEdits && previous.sourceEdits.concat(sourceEdits) : sourceEdits
        }
        const combined = mergeSectionUpdates(previous?.sectionUpdate, sectionUpdate)
        const keys = [...new Set([...(previous?.changedKeys || []), ...changedKeys])]
        target.__pendingDeckUpdate = { ...latest, changedKeys: combined?.rewritten ? [] : keys, sectionUpdate: combined }
        if (!target.__deckStopListener) {
          target.__deckStopListener = () => {
            const pending = target.__pendingDeckUpdate
            target.__pendingDeckUpdate = null
            if (!pending) return
            applyContent(target, pending.fragment, pending.incomingRevision, pending.changedKeys, pending.sectionUpdate, pending.sourceEdits)
          }
          target.addEventListener("coplan:deck-stopped", target.__deckStopListener)
        }
      } else {
        const edits = incomingRevision === currentRevision + 1 ? sourceEdits : null
        applyContent(target, fragment, incomingRevision, changedKeys, sectionUpdate, edits)
      }
    }

    window.__coplanLiveUpdateRegistered = true
  }
}

// Rendering runs outside the write lock. Every fragment from that render
// shares a watermark so a late header, body, or anchor projection cannot
// move any part of the page behind a revision it has already received.
function acceptDeliveryRevision(revision) {
  const body = document.getElementById("plan-content-body")
  const editor = document.querySelector("form.document-editor")
  const root = body || editor
  if (!root) return false
  const current = Math.max(Number(body?.getAttribute("data-coplan--live-update-revision-value") || 0),
    Number(editor?.getAttribute("data-coplan--editor-revision-value") || 0),
    Number(root.dataset.coplanDeliveryRevision || 0))
  if (revision && revision < current) return false
  if (revision) root.dataset.coplanDeliveryRevision = String(revision)
  return true
}

function mergeSectionUpdates(previous, incoming) {
  if (!previous) return incoming
  if (!incoming) return previous
  const updates = {}
  for (const update of [previous, incoming]) {
    for (const key of update.keys || []) {
      const candidate = update.updates?.[key] || update
      if (!updates[key] || candidate.revision >= updates[key].revision) updates[key] = candidate
    }
  }
  const latest = incoming.revision >= previous.revision ? incoming : previous
  return {
    ...latest, updates, keys: Object.keys(updates),
    rewritten: Boolean(previous.rewritten || incoming.rewritten)
  }
}

function applyContent(target, fragment, incomingRevision, changedKeys, sectionUpdate, sourceEdits = null) {
  const viewport = captureViewport(target)
  const previousRevision = target.getAttribute("data-coplan--live-update-revision-value")
  const oldSections = snapshotSections(target, changedKeys)
  const deckPositions = captureDeckPositions(target)
  target.dispatchEvent(new CustomEvent("coplan:before-content-replaced", { bubbles: true }))
  target.replaceChildren(fragment)
  restoreDeckPositions(target, deckPositions)
  if (incomingRevision) target.setAttribute("data-coplan--live-update-revision-value", String(incomingRevision))
  target.dispatchEvent(new CustomEvent("coplan:content-updated", {
    bubbles: true, detail: { keys: sectionUpdate?.keys || changedKeys, update: sectionUpdate, sourceEdits, previousRevision }
  }))
  restoreViewport(target, viewport)
  const restoredScrollY = window.scrollY
  requestAnimationFrame(() => {
    // A scroll since the initial restore takes precedence over the old anchor.
    if (window.scrollY === restoredScrollY) restoreViewport(target, viewport)
  })
  if (changedKeys.length > 0) {
    const offscreenKeys = flashChangedSections(target, changedKeys, oldSections)
    if (offscreenKeys.length > 0) {
      target.dispatchEvent(new CustomEvent("coplan:remote-change", {
        bubbles: true, detail: { keys: offscreenKeys }
      }))
    }
  } else refreshAnchors(target)
}

/* ---------------------------------------------------------------------
 * Diff flashes. Section boundaries and slugs use the exact walk the
 * changed-sections and TOC controllers use (top-level h1–h3 children of
 * .markdown-rendered, slugified text, -2/-3 duplicate suffixes), so
 * server keys and client sections stay in lockstep.
 */
const TOP_KEY = "__top__"
const FLASH_MS = 2600
const MAX_DIFF_TOKENS = 600

function slugify(text, used) {
  let base = text
    .toLowerCase()
    .replace(/\s+/g, "-")
    .replace(/[^a-z0-9-]/g, "")
    .replace(/-{2,}/g, "-")
    .replace(/^-|-$/g, "")
  if (base === "") base = "section"
  let slug = base
  let suffix = 2
  while (used.has(slug)) slug = `${base}-${suffix++}`
  used.add(slug)
  return slug
}

// Map of section key → array of block elements (live nodes for the new
// DOM; for snapshots we keep outerHTML/text copies instead).
function sectionBlocks(root) {
  const sections = new Map([[TOP_KEY, []]])
  const used = new Set()
  let currentKey = TOP_KEY

  for (const node of renderedBlocks(root)) {
    if (/^H[1-3]$/.test(node.tagName)) {
      currentKey = slugify(node.textContent, used)
      sections.set(currentKey, [])
    }
    sections.get(currentKey).push(node)
  }
  return sections
}

function snapshotSections(root, keys) {
  if (!keys || keys.length === 0) return new Map()
  const wanted = new Set(keys)
  const snapshot = new Map()
  for (const [key, blocks] of sectionBlocks(root)) {
    if (!wanted.has(key)) continue
    snapshot.set(key, blocks.map(el => {
      const rows = tableRows(el)
      if (rows) return { rows: rows.map(tableRowContent) }
      return { tag: el.tagName, html: el.outerHTML, text: el.textContent, plainText: el.childElementCount === 0 }
    }))
  }
  return snapshot
}

function tableRows(block) {
  if (block.matches("table")) return Array.from(block.rows)
  if (block.matches(".data-grid")) {
    const table = block.querySelector(":scope > .data-grid__frame > table")
    if (table) return Array.from(table.rows)
  }
}

function tableRowContent(row) {
  const copy = row.cloneNode(true)
  copy.querySelectorAll("[data-source-badge]").forEach(badge => badge.remove())
  copy.querySelectorAll("mark.anchor-highlight").forEach(mark => mark.replaceWith(...mark.childNodes))
  copy.querySelectorAll("[data-sourcepos], [data-line]").forEach(node => {
    node.removeAttribute("data-sourcepos")
    node.removeAttribute("data-line")
  })
  // Signed targets and discussion decoration change independently of the cells.
  copy.querySelectorAll("[data-source-target]").forEach(cell => {
    cell.removeAttribute("data-source-target")
    cell.removeAttribute("aria-label")
    cell.classList.remove("has-source-comments", "is-source-selected", "is-source-browsing")
    if (!cell.classList.length) cell.removeAttribute("class")
  })
  return `${row.parentElement.tagName}:${copy.innerHTML}`
}

function matchUnchanged(contents, previous) {
  const moved = new Map()
  previous.forEach((content, index) => {
    if (content === contents[index]) return
    if (!moved.has(content)) moved.set(content, [])
    moved.get(content).push(index)
  })
  // Reserve same-position matches before looking for content that moved.
  return contents.map((content, index) => {
    if (content === previous[index]) return index
    return moved.get(content)?.pop()
  })
}

function previousTableRows(tables, previous) {
  if (tables.length === previous.length) return previous

  // Match unchanged tables first when an insertion or deletion shifts their positions.
  const matches = matchUnchanged(tables.map(rows => JSON.stringify(rows)), previous.map(rows => JSON.stringify(rows)))
  const used = new Set(matches)
  const remaining = previous.filter((rows, index) => !used.has(index))
  let next = 0
  return matches.map(index => index === undefined ? remaining[next++] : previous[index])
}

function flashChangedSections(root, keys, oldSections) {
  const wanted = new Set(keys)
  const flashed = []
  const offscreen = new Set()

  for (const [key, blocks] of sectionBlocks(root)) {
    if (!wanted.has(key)) continue
    const oldBlocks = oldSections.get(key) || []
    const oldHtml = new Set(oldBlocks.map((b) => b.html))
    const tableBlocks = blocks.map(tableRows)
    const tables = tableBlocks.filter(Boolean).map(rows => rows.map(tableRowContent))
    const oldTables = previousTableRows(tables, oldBlocks.filter(block => block.rows).map(block => block.rows))
    let tableIndex = 0
    const recordFlash = element => {
      flashed.push(element)
      const rect = element.getBoundingClientRect()
      if (rect.bottom <= 0 || rect.top >= window.innerHeight) offscreen.add(key)
    }

    blocks.forEach((block, i) => {
      const rows = tableBlocks[i]
      if (rows) {
        const contents = tables[tableIndex]
        const matches = matchUnchanged(contents, oldTables[tableIndex++] || [])
        for (const [index, row] of rows.entries()) {
          if (matches[index] !== undefined) continue
          row.classList.add("agent-flash-block")
          recordFlash(row)
        }
        return
      }
      if (oldHtml.has(block.outerHTML)) return // block untouched

      const old = oldBlocks[i]
      if (
        old && old.tag === block.tagName && old.plainText &&
        block.childElementCount === 0 && blocks.length === oldBlocks.length
      ) {
        renderWordFlash(block, old.text, block.textContent)
      } else {
        block.classList.add("agent-flash-block")
      }
      recordFlash(block)
    })
  }

  if (flashed.length > 0) {
    // Deliberately no scrollIntoView: a remote edit must never move a reader
    // who didn't ask to navigate. On-screen changes flash; off-screen ones
    // settle unseen, and that's fine.
    setTimeout(() => { settleFlashes(root); refreshAnchors(root) }, FLASH_MS)
  } else refreshAnchors(root)
  return Array.from(offscreen)
}

function refreshAnchors(root) {
  if (root.id === "plan-content-body") root.dispatchEvent(new CustomEvent("coplan:highlight-settled", { bubbles: true }))
}

// Word-level flash for a plain-text block: rebuild its text as a
// common/inserted/deleted word sequence with <ins>/<del> wrappers. The
// wrappers are temporary — settleFlashes() strips them — so comment
// anchors and copy/paste see clean text again within a couple seconds.
function renderWordFlash(block, oldText, newText) {
  const oldTokens = tokenize(oldText)
  const newTokens = tokenize(newText)
  if (oldTokens.length > MAX_DIFF_TOKENS || newTokens.length > MAX_DIFF_TOKENS) {
    block.classList.add("agent-flash-block")
    return
  }

  block.replaceChildren()
  for (const part of diffTokens(oldTokens, newTokens)) {
    if (part.type === "same") {
      block.appendChild(document.createTextNode(part.text))
    } else {
      const el = document.createElement(part.type === "ins" ? "ins" : "del")
      el.className = "agent-flash"
      el.textContent = part.text
      block.appendChild(el)
    }
  }
}

function tokenize(text) {
  return text.split(/(\s+)/).filter((t) => t.length > 0)
}

// Plain LCS word diff — paragraphs are small, O(n·m) is nothing, and it
// keeps the page dependency-free (no bundler, importmap-only app).
function diffTokens(a, b) {
  const n = a.length, m = b.length
  const lcs = Array.from({ length: n + 1 }, () => new Uint16Array(m + 1))
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      lcs[i][j] = a[i] === b[j] ? lcs[i + 1][j + 1] + 1 : Math.max(lcs[i + 1][j], lcs[i][j + 1])
    }
  }

  const parts = []
  const push = (type, text) => {
    const last = parts[parts.length - 1]
    if (last && last.type === type) last.text += text
    else parts.push({ type, text })
  }

  let i = 0, j = 0
  while (i < n && j < m) {
    if (a[i] === b[j]) { push("same", a[i]); i++; j++ }
    else if (lcs[i + 1][j] >= lcs[i][j + 1]) { push("del", a[i]); i++ }
    else { push("ins", b[j]); j++ }
  }
  while (i < n) { push("del", a[i]); i++ }
  while (j < m) { push("ins", b[j]); j++ }
  return parts
}

function settleFlashes(root) {
  for (const del of root.querySelectorAll("del.agent-flash")) del.remove()
  for (const ins of root.querySelectorAll("ins.agent-flash")) {
    ins.replaceWith(document.createTextNode(ins.textContent))
  }
  for (const block of root.querySelectorAll(".agent-flash-block")) {
    block.classList.remove("agent-flash-block")
  }
  root.normalize()
}
