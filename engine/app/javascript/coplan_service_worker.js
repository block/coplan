// Coplan service worker.
// Served by Coplan::ServiceWorkersController#show with Cache-Control: no-cache.
// Default scope is the engine mount point.

const settings = __COPLAN_PWA_SETTINGS__

self.addEventListener("install", (event) => {
  // Activate immediately on update so notifications use the latest handler.
  self.skipWaiting()
})

self.addEventListener("activate", (event) => {
  event.waitUntil(self.clients.claim())
})

// Keep application pages on the network. Only replace failed top-level GET
// navigations, so redirects, HTTP errors, frames, and writes behave as usual.
self.addEventListener("fetch", (event) => {
  const { request } = event
  if (request.method !== "GET" || request.mode !== "navigate" || request.destination !== "document") return
  if (!request.url.startsWith(self.registration.scope)) return

  event.respondWith(fetch(request).catch(offlineResponse))
})

function offlineResponse() {
  const nonce = self.crypto.randomUUID()
  return new Response(offlinePage().replace("__COPLAN_RETRY_NONCE__", nonce), {
    status: 503,
    headers: {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
      "Content-Security-Policy": `default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; base-uri 'none'; frame-ancestors 'none'`
    }
  })
}

function offlinePage() {
  const pages = settings.offlinePages
  for (const language of self.navigator.languages) {
    const tag = language.toLowerCase()
    const locale = Object.keys(pages).find(key => key.toLowerCase() === tag)
    if (locale) return pages[locale]
    const base = tag.split("-")[0]
    if (Object.hasOwn(pages, base)) return pages[base]
  }
  return pages[settings.defaultLocale]
}

// Push payloads are JSON: { title, body, url, tag }
// `tag` groups/dedups notifications (e.g., "comment-thread-#{id}").
// `url` may include a hash for deep-linking to a thread popover.
//
// We always call showNotification() — even when the push has no data — both
// because Chrome will spawn a generic "This site has been updated in the
// background" notification if we don't (counts as a violation of the
// userVisibleOnly: true contract), and because it makes the DevTools
// "Push" test button useful for verifying the SW is actually wired up.
self.addEventListener("push", (event) => {
  let payload = { title: "Coplan", body: "" }
  if (event.data) {
    try {
      payload = event.data.json()
    } catch {
      payload = { title: "Coplan", body: event.data.text() }
    }
  } else {
    payload = { title: "Coplan", body: "Test push (no payload)" }
  }

  const title = payload.title || "Coplan"
  const options = {
    body: payload.body || "",
    tag: payload.tag,
    data: { url: payload.url },
    icon: settings.icon,
    badge: settings.icon
  }

  console.log("[coplan-sw] push received, showing notification", { title, options })
  event.waitUntil(
    self.registration.showNotification(title, options).catch((err) => {
      console.error("[coplan-sw] showNotification failed", err)
    })
  )
})

self.addEventListener("notificationclick", (event) => {
  event.notification.close()
  const targetUrl = event.notification.data?.url
  if (!targetUrl) return

  event.waitUntil((async () => {
    const allClients = await self.clients.matchAll({
      type: "window",
      includeUncontrolled: true
    })

    // Prefer focusing an existing Coplan tab and navigating it. We compare
    // origins so a Coplan tab on /aiko/one handles a notification for
    // /sam/liveorder/two without spawning a new window.
    const targetUrlObj = new URL(targetUrl, self.location.origin)
    for (const client of allClients) {
      const clientUrl = new URL(client.url)
      if (clientUrl.origin !== targetUrlObj.origin) continue
      if ("focus" in client) {
        await client.focus()
        if ("navigate" in client && client.url !== targetUrlObj.href) {
          await client.navigate(targetUrlObj.href)
        }
        return
      }
    }

    if (self.clients.openWindow) {
      await self.clients.openWindow(targetUrl)
    }
  })())
})
