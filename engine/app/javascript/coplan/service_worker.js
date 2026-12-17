export function serviceWorkerUrl() {
  return document.head.querySelector("meta[name='coplan-service-worker-url']")?.content || null
}

export async function registerServiceWorker() {
  const url = serviceWorkerUrl()
  if (!url || !("serviceWorker" in navigator)) return null

  return navigator.serviceWorker.register(url)
}
