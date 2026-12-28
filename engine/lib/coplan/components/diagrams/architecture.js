// Original resource symbols on the same 24 × 24 grid as the core icon set.
const paths = {
  region: "M3 6h18v14H3ZM8 6V3h8v3M7 11h3v5H7zm7 0h3v5h-3z",
  vpc: "M3 3h18v18H3zM7 7h4v4H7zm6 6h4v4h-4zm-2-4h4v4",
  subnet: "M3 4h18v16H3zM7 8v8m5-8v8m5-8v8",
  balancer: "M2 12h6q3 0 3-3V7q0-3 3-3h7m-3-3 3 3-3 3M8 12h13m-3-3 3 3-3 3M8 12q3 0 3 3v2q0 3 3 3h7m-3-3 3 3-3 3",
  cluster: "M4 7 12 2l8 5v10l-8 5-8-5ZM4 7l8 5 8-5m-8 5v10M8 9V5m8 4V5",
  pod: "M4 6h16v12H4zM8 10h2v4H8zm6 0h2v4h-2z",
  ingress: "M6 4h14v16H6M2 12h13m-5-5 5 5-5 5",
  replica: "M3 8h13v13H3zM7 8V4h13v13h-4M8 14h3m-1.5-1.5v3",
  topic: "M3 6q8 2 16-3v16q-8-5-16-3zM6 16l2 5h4l-2-5M22 8v6",
  bucket: "M4 5q8-5 16 0l-2 15q-6 3-12 0ZM4 5q8 5 16 0M9 12l3-2 3 2v4l-3 2-3-2Z",
  firewall: "M2 5h20v15H2zM2 10h20M2 15h20M9 5v5m7-5v5M6 10v5m7-5v5M9 15v5m7-5v5",
  function: "M5 3h5l7 17h4M4 20l7-14M3 17l3 3m-3 0h4",
  tunnel: "M3 20v-8a9 9 0 0 1 18 0v8M7 20v-8a5 5 0 0 1 10 0v8m-5 0V9m-3 4 3-4 3 4",
  rack: "M4 3h16v18H4zM4 9h16M4 15h16M8 6h.2M8 12h.2M8 18h.2",
  shard: "M3 5q4-3 8 0v14q-4 3-8 0ZM3 5q4 4 8 0m3 0q4-3 8 0v14q-4 3-8 0Zm0 0q4 4 8 0",
  mesh: "M4 6 12 2l8 4v12l-8 4-8-4ZM4 6l16 12M4 18 20 6M12 2v20"
}
export const resources = Object.freeze(Object.fromEntries(Object.entries(paths).map(([key, path]) => [key, {path}])))

export function loadBalancer(label, options = {}) {
  return {label, icon: resources.balancer, color: "blue", ...options}
}

// Keep a pool compact when every replica behaves identically. Use separate
// nodes instead when individual machines have their own traffic or failures.
export function pool(label, replicas, options = {}) {
  if (!Number.isSafeInteger(replicas) || replicas < 1) throw new Error("replicas ≥ 1")
  return {
    label, color: "teal", width: 174, height: 76, ...options,
    draw({group, highlight, width, height, label, detail, icon, rect, text, paper, color, tint, ink, muted}) {
      highlight.setAttribute("rx", 11)
      highlight.setAttribute("y", 8)
      highlight.setAttribute("width", width - 8)
      highlight.setAttribute("height", height - 8)
      for (const offset of [0, 4, 8]) {
        group.append(rect(8 - offset, offset, width - 8, height - 8, 11, paper, {stroke: tint(color, 50)}))
      }
      const glyph = icon(options.icon ?? resources.cluster, 24)
      glyph.setAttribute("x", 14)
      glyph.setAttribute("y", height / 2 - 8)
      glyph.style.color = color
      group.append(glyph, text(48, height / 2 + (detail ? 0 : 9), label, 14, ink, {"font-weight": 600}),
        rect(width - 48, height / 2 - 8, 32, 24, 8, tint(color, 12)),
        text(width - 32, height / 2 + 8, "×" + replicas, 12, color, {"text-anchor": "middle", "font-weight": 600}))
      if (detail) group.append(text(48, height / 2 + 17, detail, 12, muted))
    }
  }
}
