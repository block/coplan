// Drafts use IndexedDB so a document, merge base, and authorship evidence can
// exceed localStorage limits. Existing localStorage backups remain readable.
let database
const writes = new Map()
const CHECKPOINT_LIMIT = 128 * 1024

// The browser can abort IndexedDB on shutdown. Small drafts get a synchronous
// checkpoint while the asynchronous write is pending. Large snapshots avoid
// synchronous storage on every keystroke; shutdown may attempt one explicitly.
export function checkpointDraft(key, raw) {
  try { localStorage.setItem(key, raw); return true }
  catch { return false }
}

function removeCheckpoint(key, expectedRaw) {
  try {
    if (canRemove(localStorage.getItem(key), expectedRaw)) localStorage.removeItem(key)
  } catch {}
}

export function draftTimestamp(raw) {
  try { return JSON.parse(raw)?.savedAt || 0 } catch { return 0 }
}

// Recovery selects the newest backend copy. Clearing that snapshot must also
// retire older copies it shadowed, but must preserve a newer or ambiguous peer.
function canRemove(raw, expectedRaw) {
  return raw == null || expectedRaw === undefined || raw === expectedRaw || draftTimestamp(raw) < draftTimestamp(expectedRaw)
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

async function transact(mode, action) {
  const opening = openDatabase()
  const db = await opening
  return new Promise((resolve, reject) => {
    let transaction
    try { transaction = db.transaction("drafts", mode) }
    catch (error) {
      if (error.name === "InvalidStateError" && database === opening) database = null
      reject(error)
      return
    }
    const request = action(transaction.objectStore("drafts"))
    transaction.oncomplete = () => resolve(request?.result)
    transaction.onerror = transaction.onabort = () => reject(transaction.error || new Error("Draft storage transaction failed"))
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

export function writeDraft(key, raw) {
  if (raw.length <= CHECKPOINT_LIMIT) checkpointDraft(key, raw)
  return enqueue(key, async () => {
    await transact("readwrite", store => store.put(raw, key))
    removeCheckpoint(key, raw)
  }, true)
}

export async function draftDigest(raw) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw))
  return Array.from(new Uint8Array(bytes), byte => byte.toString(16).padStart(2, "0")).join("")
}

export function removeDraft(key, expectedRaw) {
  // Clear the checkpoint now, before a later write can install a newer one.
  removeCheckpoint(key, expectedRaw)
  return enqueue(key, async () => {
    // The read and conditional delete share a transaction: another tab's newer
    // backup must not be cleared by a save of the version we recovered earlier.
    await transact("readwrite", store => {
      const request = store.get(key)
      request.onsuccess = () => {
        if (canRemove(request.result, expectedRaw)) store.delete(key)
      }
      return request
    })
  })
}

export async function draftEntries(prefix, { strict = false } = {}) {
  await Promise.allSettled([...writes.values()].map(entry => entry.promise))
  const entries = new Map()
  try {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith(prefix)) entries.set(key, localStorage.getItem(key))
    }
  } catch {}
  try {
    await transact("readonly", store => {
      const request = store.openCursor(IDBKeyRange.bound(prefix, prefix + "\uffff"))
      request.onsuccess = () => {
        const cursor = request.result
        if (!cursor) return
        const local = entries.get(cursor.key)
        if (!local || draftTimestamp(cursor.value) >= draftTimestamp(local)) entries.set(cursor.key, cursor.value)
        cursor.continue()
      }
      return request
    })
  } catch (error) {
    if (strict) throw error
    // Legacy localStorage drafts remain recoverable when IndexedDB is disabled.
  }
  return [...entries].map(([key, raw]) => ({key, raw}))
}
