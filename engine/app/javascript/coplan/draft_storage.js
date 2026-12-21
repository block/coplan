// Drafts use IndexedDB so a document, merge base, and authorship evidence can
// exceed localStorage limits. Existing localStorage backups remain readable.
let database
const writes = new Map()
// A conditional delete can queue behind a newer snapshot without retiring it.
const pendingBackups = new Map()
const activeWrites = new Map()
const CHECKPOINT_LIMIT = 128 * 1024

// The browser can abort IndexedDB on shutdown. Small drafts get a synchronous
// checkpoint while the asynchronous write is pending. Large snapshots avoid
// synchronous storage on every keystroke; shutdown may attempt one explicitly.
export function checkpointDraft(key, raw) {
  try { localStorage.setItem(key, raw); return true }
  catch { return false }
}

function removeCheckpoint(key, expectedRaw) {
  if (canRemove(localStorage.getItem(key), expectedRaw)) localStorage.removeItem(key)
}

export function draftTimestamp(raw) {
  try { return JSON.parse(raw)?.savedAt || 0 } catch { return 0 }
}

// Only a single writer's sequence establishes ordering. Wall clocks can move
// backwards or have reduced precision; ambiguous legacy copies must survive.
export function draftOrder(raw) {
  try { return JSON.parse(raw)?.backupOrder } catch { return null }
}
export function compareDrafts(left, right) {
  if (left === right) return 0
  const a = draftOrder(left), b = draftOrder(right)
  if (typeof a?.writer !== "string" || a.writer !== b?.writer ||
      !Number.isSafeInteger(a.sequence) || !Number.isSafeInteger(b.sequence) || a.sequence === b.sequence) return null
  return a.sequence > b.sequence ? 1 : -1
}
function canRemove(raw, expectedRaw) {
  if (raw == null || expectedRaw === undefined) return true
  const order = compareDrafts(raw, expectedRaw)
  return order !== null && order <= 0
}

function openDatabase() {
  if (!database) {
    const opening = new Promise((resolve, reject) => {
      const request = indexedDB.open("coplan-editor-drafts", 1)
      request.onupgradeneeded = () => request.result.createObjectStore("drafts")
      request.onerror = () => reject(request.error)
      request.onsuccess = () => {
        const db = request.result
        const reset = () => { if (database === opening) database = null }
        db.onclose = reset
        db.onversionchange = () => { db.close(); reset() }
        resolve(db)
      }
    })
    database = opening
    opening.catch(() => { if (database === opening) database = null })
  }
  return database
}

async function transact(mode, action, signal) {
  const opening = openDatabase()
  const db = await opening
  signal?.throwIfAborted()
  return new Promise((resolve, reject) => {
    let transaction
    try { transaction = db.transaction("drafts", mode) }
    catch (error) {
      if (error.name === "InvalidStateError" && database === opening) database = null
      reject(error)
      return
    }
    const abort = () => { try { transaction.abort() } catch {} }
    signal?.addEventListener("abort", abort, {once: true})
    const request = action(transaction.objectStore("drafts"))
    transaction.oncomplete = () => { signal?.removeEventListener("abort", abort); resolve(request?.result) }
    transaction.onerror = transaction.onabort = () => {
      signal?.removeEventListener("abort", abort)
      reject(transaction.error || new Error("Draft storage transaction failed"))
    }
  })
}

function enqueue(key, action, coalesce = false) {
  const previous = writes.get(key)
  // Keep only the newest pending snapshot. Deletes are ordering barriers:
  // a later write must never be moved ahead of an earlier cleanup operation.
  if (coalesce && previous?.coalesce && !previous.started) {
    previous.action = action
    return previous.promise
  }
  const entry = { action, coalesce, started: false }
  const operation = (previous?.promise || Promise.resolve()).catch(() => {}).then(() => {
    entry.started = true
    const run = entry.action
    entry.action = null
    return run()
  })
  entry.promise = operation
  writes.set(key, entry)
  const release = () => { if (writes.get(key) === entry) writes.delete(key) }
  operation.then(release, release)
  return operation
}

export function writeDraft(key, raw, owner) {
  const checkpointed = raw.length <= CHECKPOINT_LIMIT && checkpointDraft(key, raw)
  const backup = { raw }
  pendingBackups.set(key, backup)
  return enqueue(key, async () => {
    const controller = new AbortController()
    const active = activeWrites.get(key) || new Set()
    active.add(controller)
    activeWrites.set(key, active)
    try { await transact("readwrite", store => store.put(raw, key), controller.signal) }
    catch (error) {
      // A delete or a newer write may have taken this slot while IndexedDB
      // was opening. Never recreate the checkpoint it just cleared.
      if (controller.signal.aborted || pendingBackups.get(key) !== backup) throw error
      if (checkpointed) return
      const current = localStorage.getItem(key)
      if (!canRemove(current, raw) || !checkpointDraft(key, raw)) throw error
      return
    } finally {
      if (pendingBackups.get(key) === backup) pendingBackups.delete(key)
      active.delete(controller)
      if (!active.size) activeWrites.delete(key)
    }
    if (owner) owner.indexed = true
    // The committed IndexedDB copy is durable even if redundant-checkpoint
    // cleanup fails. Explicit retirement, below, must report that failure.
    try { removeCheckpoint(key, raw) } catch {}
  }, true)
}

export async function draftDigest(raw) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw))
  return Array.from(new Uint8Array(bytes), byte => byte.toString(16).padStart(2, "0")).join("")
}

export function removeDraft(key, expectedRaw, owner) {
  const backup = pendingBackups.get(key)
  if (backup && canRemove(backup.raw, expectedRaw)) pendingBackups.delete(key)
  if (expectedRaw === undefined) {
    // This slot belongs to the retiring writer. Release obsolete payloads
    // now, including active IndexedDB transactions queued behind slow storage.
    const pending = writes.get(key)
    if (pending?.coalesce && !pending.started) pending.action = () => Promise.resolve()
    for (const controller of activeWrites.get(key) || []) controller.abort()
  }
  // Clear the checkpoint now, before a later write can install a newer one.
  let checkpointError
  try { removeCheckpoint(key, expectedRaw) } catch (error) { checkpointError = error }
  return enqueue(key, async () => {
    // Only a fresh, writer-owned slot can prove no IndexedDB copy exists.
    // Inspect it inside the queue, after any in-flight put has settled.
    if (owner?.key === key && owner.indexed === false && expectedRaw === undefined) {
      if (checkpointError) throw checkpointError
      return
    }
    // The read and conditional delete share a transaction: another tab's newer
    // backup must not be cleared by a save of the version we recovered earlier.
    await transact("readwrite", store => {
      const request = store.get(key)
      request.onsuccess = () => {
        if (canRemove(request.result, expectedRaw)) store.delete(key)
      }
      return request
    })
    if (checkpointError) throw checkpointError
  })
}

export async function draftEntries(prefix, { strict = false, includeShadowed = false } = {}) {
  await Promise.allSettled([...writes.values()].map(entry => entry.promise))
  const entries = new Map()
  const ambiguous = []
  const shadowed = []
  try {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith(prefix)) {
        const raw = localStorage.getItem(key)
        if (raw !== null) entries.set(key, raw)
      }
    }
  } catch (error) {
    if (strict) throw error
  }
  try {
    await transact("readonly", store => {
      const request = store.openCursor(IDBKeyRange.bound(prefix, prefix + "\uffff"))
      request.onsuccess = () => {
        const cursor = request.result
        if (!cursor) return
        const local = entries.get(cursor.key)
        if (local == null) entries.set(cursor.key, cursor.value)
        else {
          const order = compareDrafts(cursor.value, local)
          if (order === null) ambiguous.push({key: cursor.key, raw: cursor.value, ambiguous: true})
          else {
            // Retirement must inspect both stores, even when recovery would
            // choose a newer unsaved copy and hide an older retired one.
            if (includeShadowed && cursor.value !== local) shadowed.push({key: cursor.key, raw: order >= 0 ? local : cursor.value})
            if (order >= 0) entries.set(cursor.key, cursor.value)
          }
        }
        cursor.continue()
      }
      return request
    })
  } catch (error) {
    if (strict) throw error
    // Legacy localStorage drafts remain recoverable when IndexedDB is disabled.
  }
  const ambiguousKeys = new Set(ambiguous.map(item => item.key))
  return [...entries].map(([key, raw]) => ({key, raw, ambiguous: ambiguousKeys.has(key)})).concat(ambiguous, shadowed)
}
