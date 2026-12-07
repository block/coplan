// Drafts use IndexedDB so a document, merge base, and authorship evidence can
// exceed localStorage limits. Existing localStorage backups remain readable.
let database
const writes = new Map()

function openDatabase() {
  if (!database) database = new Promise((resolve, reject) => {
    const request = indexedDB.open("coplan-editor-drafts", 1)
    request.onupgradeneeded = () => request.result.createObjectStore("drafts")
    request.onerror = () => { database = null; reject(request.error) }
    request.onsuccess = () => {
      const db = request.result
      db.onversionchange = () => { db.close(); database = null }
      resolve(db)
    }
  }).catch(error => { database = null; throw error })
  return database
}

async function transact(mode, action) {
  const db = await openDatabase()
  return new Promise((resolve, reject) => {
    const transaction = db.transaction("drafts", mode)
    const request = action(transaction.objectStore("drafts"))
    transaction.oncomplete = () => resolve(request?.result)
    transaction.onerror = transaction.onabort = () => reject(transaction.error || new Error("Draft storage transaction failed"))
  })
}

function enqueue(key, action) {
  const operation = (writes.get(key) || Promise.resolve()).catch(() => {}).then(action)
  writes.set(key, operation)
  const release = () => { if (writes.get(key) === operation) writes.delete(key) }
  operation.then(release, release)
  return operation
}

export function writeDraft(key, raw) {
  return enqueue(key, () => transact("readwrite", store => store.put(raw, key)))
}

export function removeDraft(key, expectedRaw) {
  return enqueue(key, async () => {
    try {
      if (expectedRaw === undefined || localStorage.getItem(key) === expectedRaw) localStorage.removeItem(key)
    } catch {}
    // The read and conditional delete share a transaction: another tab's newer
    // backup must not be cleared by a save of the version we recovered earlier.
    await transact("readwrite", store => {
      const request = store.get(key)
      request.onsuccess = () => {
        if (expectedRaw === undefined || request.result === expectedRaw) store.delete(key)
      }
      return request
    })
  })
}

export async function draftEntries(prefix) {
  await Promise.allSettled([...writes.values()])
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
        let localTime = 0, storedTime = 0
        try { localTime = JSON.parse(local)?.savedAt || 0 } catch {}
        try { storedTime = JSON.parse(cursor.value)?.savedAt || 0 } catch {}
        if (!local || storedTime >= localTime) entries.set(cursor.key, cursor.value)
        cursor.continue()
      }
      return request
    })
  } catch {
    // Legacy localStorage drafts remain recoverable when IndexedDB is disabled.
  }
  return [...entries].map(([key, raw]) => ({key, raw}))
}
