## From the counter to the cloud

A reader sends a payment to the gateway. The gateway checks for a duplicate before it records the sale. Pause the animation and use the arrows to follow each message.

::: {.component #payment-path type="diagram" title="A card payment at the counter"}

diagram({
  animate: true,
  zones: {
    shop: { label: "In store", icon: "network", color: "teal" },
    cloud: { label: "Payments cloud", icon: "cloud", color: "blue" }
  },
  nodes: {
    card: { label: "Reader", detail: "Terminal 04", icon: "device", zone: "shop" },
    api: { label: "Gateway", detail: "us-east-1", icon: "gateway", zone: "cloud" },
    cache: { label: "Dedup", detail: "Redis · 24 h", icon: "cache", color: "violet", zone: "cloud" },
    ledger: { label: "Ledger", detail: "MySQL", icon: "database", color: "teal", zone: "cloud" }
  },
  edges: [
    ["card", "api", "TLS"],
    ["api", "cache", "Check"],
    ["api", "ledger", "Write"],
    { from: "api", to: "card", label: "Approved", dashed: true, color: "teal" }
  ]
})

:::

## One sale, two attempts

The register misses the first response. On the second attempt, the gateway looks up the original receipt. Step through the exchange to see why the ledger gets only one write.

::: {.component #retry type="diagram" title="Retrying with the same payment key"}

diagram({
  layout: "sequence", animate: true, autoplay: false,
  nodes: {
    pos: { label: "Register", icon: "terminal" },
    api: { label: "Gateway", icon: "gateway", color: "violet" },
    db: { label: "Ledger", icon: "database", color: "teal" }
  },
  edges: [
    ["pos", "api", "Pay · key 42"],
    ["api", "db", "Commit sale"],
    { from: "db", to: "api", label: "Receipt 87", dashed: true },
    ["pos", "pos", "Timeout"],
    ["pos", "api", "Retry · key 42"],
    ["api", "db", "Find key 42"],
    { from: "db", to: "api", label: "Receipt 87", dashed: true },
    { from: "api", to: "pos", label: "200 · receipt 87", dashed: true }
  ]
})

:::

## Six subscribers, one event

A completed sale publishes one event. Each pair of subscribers starts work together. The receipt can reach the customer while the warehouse is still processing its batch.

::: {.component #fanout type="diagram" title="Payment event subscribers"}

diagram({
  layout: "radial", animate: true, duration: 2100,
  nodes: {
    bus: { label: "Event bus", detail: "sale.created", icon: "stream", color: "violet" },
    mail: { label: "Receipts", icon: "mail", color: "blue" },
    stock: { label: "Inventory", icon: "layers", color: "teal" },
    risk: { label: "Risk", icon: "shield", color: "pink" },
    archive: { label: "Archive", icon: "storage", color: "slate" },
    orders: { label: "Orders", icon: "container", color: "green" },
    stats: { label: "Metrics", icon: "metrics", color: "blue" }
  },
  edges: [
    { from: "bus", to: "mail", step: 1 },
    { from: "bus", to: "stock", step: 1 },
    { from: "bus", to: "risk", step: 2 },
    { from: "bus", to: "orders", step: 2 },
    { from: "bus", to: "stats", step: 3 },
    { from: "bus", to: "archive", step: 3 }
  ]
})

:::

## A symbol of your own

The scanner uses a custom SVG path. The other symbols come from the same library. Open this document in the editor to see the JavaScript, or choose **+ → Component → Diagram** to start a new one.

::: {.component #scanner type="diagram" title="Scan a barcode to look up an item"}

const barcode = { path: "M3 4v16M7 4v16M10 4v16M15 4v16M17 4v16M21 4v16" }
diagram({
  nodes: {
    scan: { label: "Scanner", icon: barcode, color: "pink" },
    lookup: { label: "Catalog", icon: "api", color: "violet" },
    stock: { label: "Stock", icon: "database", color: "teal" }
  },
  edges: [["scan", "lookup", "UPC"], ["lookup", "stock", "SKU"]]
})

:::

## Inside 240 milliseconds

Risk scoring and the balance check start together. The write must wait for both. Watch the blue line cross the request, then step back to compare the two calls.

::: {.component #timing type="diagram" title="Payment latency in milliseconds"}

diagram({
  layout: "trace", animate: true, duration: 1350,
  nodes: {
    request: { label: "POST /sales", icon: "gateway", start: 0, end: 240 },
    key: { label: "Dedup", icon: "cache", start: 10, end: 36, color: "violet" },
    risk: { label: "Risk score", icon: "shield", start: 40, end: 170, color: "pink" },
    balance: { label: "Balance", icon: "layers", start: 40, end: 126, color: "teal" },
    commit: { label: "Ledger", icon: "database", start: 174, end: 220, color: "green" },
    emit: { label: "Publish", icon: "stream", start: 222, end: 234, color: "violet" }
  }
})

:::

## Icon reference

Use any of these names in a node. This example imports the library directly in a Base component.

::: {.component #symbols uses="diagrams@1" title="Built-in technical symbols"}

const { icon, icons } = await import("diagrams")
root.style.cssText = "display:grid;grid-template-columns:repeat(auto-fit,minmax(88px,1fr));gap:8px"
for (const name of Object.keys(icons)) {
  const cell = document.createElement("div")
  cell.style.cssText = "display:grid;justify-items:center;gap:8px;padding:12px 0;background:var(--coplan-surface-muted);border-radius:10px;font:12px ui-monospace,monospace"
  const symbol = icon(name, 26)
  symbol.style.color = "var(--coplan-primary)"
  cell.append(symbol, name)
  root.append(cell)
}

:::
