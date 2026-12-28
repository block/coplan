// Coplan Diagrams. A standalone browser ES module, with no network or framework dependencies.
// Icons are stroked paths on a 24 × 24 grid, so custom symbols use the same coordinate space.
export const icons = Object.freeze({
  api: "M8 6 2 12l6 6m8-12 6 6-6 6M14 3l-4 18",
  browser: "M4 4h16q2 0 2 2v12q0 2-2 2H4q-2 0-2-2V6q0-2 2-2ZM2 9h20M6 6.5h.1m3 0h.1",
  cache: "M14 2 4 14h7l-1 8 10-12h-7Z",
  chip: "M5 5h14v14H5zM9 9h6v6H9zM9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3m14-6h3m-3 6h3",
  cloud: "M7 19a5 5 0 1 1 .5-10A6.5 6.5 0 0 1 20 11a4.2 4.2 0 0 1-2 8Z",
  container: "M12 2 3 7v10l9 5 9-5V7ZM3 7l9 5 9-5m-9 5v10M7.5 4.5l9 5",
  database: "M4 6a8 3.5 0 1 0 16 0 8 3.5 0 1 0-16 0M4 6v12a8 3.5 0 0 0 16 0V6M4 12a8 3.5 0 0 0 16 0",
  device: "M8 2h8q2 0 2 2v16q0 2-2 2H8q-2 0-2-2V4q0-2 2-2ZM11 18h2",
  event: "M2 12h5l3-9 4 18 3-9h5",
  file: "M5 2h9l5 5v15H5ZM14 2v6h5M9 13h6m-6 4h4",
  filter: "M2 4h20l-8 9v6l-4 2v-8Z",
  function: "M4 18h2c6 0 2-14 8-14h2M5 10h9m0 3 6 7m0-7-6 7",
  gateway: "M3 12h9m-4-4 4 4-4 4M5 7V4h14v16H5v-3m11-8v6",
  globe: "M2 12a10 10 0 1 0 20 0 10 10 0 1 0-20 0m0 0h20M12 2c-6 5-6 15 0 20 6-5 6-15 0-20Z",
  key: "M13 11a5.5 5.5 0 1 1 3 3l-3 3h-3v3H7v2H2v-4ZM17 7h.1",
  layers: "M2 7 12 2l10 5-10 5ZM2 12l10 5 10-5M2 17l10 5 10-5",
  lock: "M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0v3m-4 5v2",
  mail: "M2 5h20v14H2ZM2 6l10 8L22 6",
  metrics: "M3 3v18h18M8 16v-5m5 5V5m5 11V8",
  network: "M9 2h6v6H9zM2 16h6v6H2zm14 0h6v6h-6zM12 8v4m-7 4v-4h14v4",
  queue: "M3 5h4v14H3zm7 0h4v14h-4zm7 0h4v14h-4z",
  server: "M3 3h18v7H3zm0 11h18v7H3zM7 6.5h.1m0 11H7m7-11h3m-3 11h3",
  service: "M12 2 21 7v10l-9 5-9-5V7ZM12 8l4 2v4l-4 2-4-2v-4Z",
  shield: "M12 2 4 5v6q0 7 8 11 8-4 8-11V5ZM8.5 12l2.5 2.5 5-5",
  storage: "M4 5a8 2.5 0 1 0 16 0 8 2.5 0 1 0-16 0m0 0 2 14q6 4 12 0l2-14M8 11q4 6 8 0",
  stream: "M2 10v4m4-8v12m4-15v18m4-14v10m4-12v14m4-9v4",
  terminal: "M2 4h20v16H2ZM6 9l3 3-3 3m6 0h5",
  user: "M8 7a4 4 0 1 0 8 0 4 4 0 1 0-8 0M4 21q0-6 8-6t8 6",
  worker: "M5 7h14q2 0 2 2v9q0 2-2 2H5q-2 0-2-2V9q0-2 2-2ZM12 3v4M9 12v2m6-2v2"
})

function svg(tag, attributes, text) {
  const element = document.createElementNS("http://www.w3.org/2000/svg", tag)
  for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, value)
  if (text != null) element.textContent = text
  return element
}

export function icon(name, size = 24) {
  const path = typeof name === "object" ? name?.path : Object.hasOwn(icons, name) && icons[name]
  if (!path) throw new Error(`icon "${name}" ∉ icons`)
  const symbol = svg("svg", {width: size, height: size, viewBox: "0 0 24 24", fill: "none",
    stroke: "currentColor", "stroke-width": 1.7, "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": true})
  symbol.append(svg("path", {d: path}))
  return symbol
}

const palette = {
  blue: ["#245ed9", "#80afff"], teal: ["#007b75", "#52dbc3"], violet: ["#7442cf", "#b79aff"],
  pink: ["#b73678", "#ff91be"], green: ["#247444", "#76db99"], slate: ["#526580", "#a6b9d4"]
}
const tone = name => {
  if (!Object.hasOwn(palette, name)) throw new Error(`color "${name}" ∉ ${Object.keys(palette).join(", ")}`)
  return `light-dark(${palette[name]})`
}
const paper = "light-dark(#fff,#1d232e)"
const ink = "var(--coplan-text, CanvasText)"
const muted = "light-dark(#53637b,#acbbcf)"
const line = "light-dark(#a2b2c9,#60718c)"
const tint = (color, percent) => `color-mix(in srgb, ${color} ${percent}%, transparent)`
const mono = "ui-monospace, SFMono-Regular, Consolas, monospace"
const height = 66
const rect = (x, y, width, height, rx, fill, extra = {}) => svg("rect", {x, y, width, height, rx, fill, ...extra})
const text = (x, y, label, size, fill = ink, extra = {}) =>
  svg("text", {x, y, "font-size": size, fill, ...extra}, label)

function html(tag, css) {
  const el = document.createElement(tag)
  el.style.cssText = css
  return el
}

export { svg, palette, tone, paper, ink, muted, line, tint, mono, height, rect, text, html }
