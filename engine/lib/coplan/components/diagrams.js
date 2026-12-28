// Import this entry point directly in a browser or use diagrams@1 in Coplan.
import { svg, icon, palette, tone, paper, ink, muted, line, tint, mono, height, rect, text, html } from "./diagrams/drawing.js"
import { flow, sequence, radial, trace } from "./diagrams/layouts.js"
import { playback, defaultLabels, selector } from "./diagrams/playback.js"
export { icon, icons } from "./diagrams/drawing.js"

function model({nodes, edges, zones = {}, layout = "flow", lanes}) {
  if (!["flow", "sequence", "radial", "trace"].includes(layout)) throw new Error(`layout "${layout}" ∉ flow, sequence, radial, trace`)
  const context = document.createElement("canvas").getContext("2d")
  function measure(value, font) {
    context.font = font
    return Math.ceil(context.measureText(value).width)
  }
  const items = Object.entries(nodes || {}).map(([id, value]) => {
    const node = typeof value === "string" ? {label: value} : value
    const label = node.label ?? id
    const zone = node.zone
    if (zone != null && !Object.hasOwn(zones, zone)) throw new Error(`nodes.${id}.zone "${zone}" ∉ zones`)
    const color = node.color ?? zones[zone]?.color ?? "blue"
    const width = node.width ?? Math.max(138, 74 + measure(label, "600 15px system-ui"), 74 + measure(node.detail || "", "12px system-ui"))
    const size = node.height ?? height
    if (!Number.isFinite(width) || !Number.isFinite(size) || width < 48 || size < 32) throw new Error(`nodes.${id} → width ≥ 48, height ≥ 32`)
    if (lanes && !Object.hasOwn(lanes, node.lane)) throw new Error(`nodes.${id}.lane ∉ lanes`)
    if (layout === "trace" && !(Number.isFinite(node.start) && node.start >= 0 && Number.isFinite(node.end) && node.end > node.start)) {
      throw new Error(`nodes.${id} → 0 ≤ start < end`)
    }
    return {id, zone, label, lane: node.lane, height: size, draw: node.draw, start: node.start, end: node.end, detail: node.detail, icon: node.icon ?? "service", color, width, value: node.value}
  })
  if (!items.length) throw new Error("nodes = {}")
  if (layout === "trace" && edges?.length) throw new Error("trace → edges = []")
  const byId = new Map(items.map(item => [item.id, item]))
  function lookup(id) {
    if (!byId.has(id)) throw new Error(`"${id}" ∉ nodes`)
    return byId.get(id)
  }
  if (!edges && layout === "radial") edges = items.slice(1).map(item => [items[0].id, item.id])
  const links = (edges ?? []).map((value, index) => {
    const {from, to, label, color, dashed, step = index + 1} = Array.isArray(value)
      ? {from: value[0], to: value[1], label: value[2]} : value
    const a = lookup(from), b = lookup(to)
    if (!Number.isSafeInteger(step) || step < 1) throw new Error(`edges[${index}].step ≥ 1`)
    const summary = `${a.label} → ${b.label}${label ? " · " + label : ""}`
    return {a, b, label, dashed, step, summary, id: value.id, values: Array.isArray(value) ? undefined : value.values,
      note: value.note, color: tone(color ?? a.color),
      labelWidth: label ? 18 + measure(label, "500 12px system-ui") : 0}
  })
  const timeline = layout === "trace"
  const steps = Map.groupBy(timeline ? items : links, item => timeline ? item.start : item.step)
  const end = timeline ? Math.max(...items.map(item => item.end)) : steps.size
  const frames = [...steps].sort(([a], [b]) => a - b).map(([key, active], index) => ({
    active, at: timeline ? key : index,
    color: timeline ? tone(active[0].color) : active[0].color,
    summary: active.map(item => timeline ? item.label : item.summary).join(" / ")
  }))
  return {items, links, zones, lanes, layout, measure, frames, end}
}

function drawBand(scene, {x, y, w, h, zone, name, key}) {
  const color = tone(zone.color ?? "blue")
  const badge = icon(zone.icon ?? "cloud", 19)
  badge.setAttribute("x", x + 17)
  badge.setAttribute("y", y + 13)
  badge.style.color = color
  scene.append(rect(x, y, w, h, 19, tint(color, 5), {"data-zone": key, stroke: tint(color, 48), "stroke-dasharray": "5 4"}),
    badge, text(x + 44, y + 27, name, 13, color, {"font-weight": 600}))
}

function drawNode(scene, n, id) {
  const {width: w, height, label, detail} = n
  const color = tone(n.color)
  const group = svg("g", {"data-node": n.id, transform: `translate(${n.x - w / 2} ${n.y - height / 2})`})
  n.group = group
  // Playback, hover, keyboard focus and selection share one contour.
  n.ring = rect(0, 0, w, height, 13, "none", {"data-highlight": "", "pointer-events": "none",
    stroke: color, "stroke-width": 2, opacity: 0})
  if (n.draw) {
    n.draw({group, highlight: n.ring, id: n.id, width: w, height, label, detail, color, paper, ink, muted, tint, svg, text, rect, icon})
    group.append(n.ring)
    scene.append(group)
    return
  }
  const gradient = svg("linearGradient", {id, x2: "80%", y2: "100%"})
  gradient.append(svg("stop", {offset: 0, "stop-color": `color-mix(in srgb, ${palette[n.color][0]}, white 22%)`}),
    svg("stop", {offset: 1, "stop-color": palette[n.color][0]}))
  const glyph = icon(n.icon, 23)
  const middle = (height - (n.live ? 32 : 0)) / 2
  glyph.setAttribute("x", 18.5)
  glyph.setAttribute("y", middle - 11.5)
  glyph.style.color = "white"
  group.append(gradient, rect(0, 4, w, height, 13, "rgba(12,32,66,.055)"),
    rect(0, 0, w, height, 13, paper, {stroke: tint(color, 35)}),
    rect(12, middle - 18, 36, 36, 10, `url(#${id})`), glyph,
    text(60, middle + (detail ? -3 : 5), label, 15, ink, {"font-weight": 600}))
  if (detail) group.append(text(60, middle + 15, detail, 12, muted))
  if (n.live) {
    n.readout = text(w / 2, height - 15, n.value ?? "—", 14, color,
      {"data-value": "", "font-family": mono, "font-weight": 600, "text-anchor": "middle"})
    group.append(rect(9, height - 34, w - 18, 28, 7, tint(color, 8)), n.readout)
  }
  group.append(n.ring)
  scene.append(group)
}

function drawLink(routes, captions, e) {
  const group = svg("g", {"data-edge": e.step, fill: "none", stroke: line, "stroke-width": 1.75})
  e.path = svg("path", {d: e.d, "stroke-dasharray": e.dashed ? "5 5" : "none"})
  group.append(e.path)
  routes.append(group)
  e.length = e.path.getTotalLength()
  const tip = e.path.getPointAtLength(e.length)
  const prev = e.path.getPointAtLength(e.length - 1)
  const angle = Math.atan2(tip.y - prev.y, tip.x - prev.x) * 180 / Math.PI
  group.append(svg("path", {d: "M-8 -4L0 0-8 4", transform: `translate(${tip.x} ${tip.y}) rotate(${angle})`,
    "stroke-linecap": "round", "stroke-linejoin": "round"}))
  e.route = group
  const [x, y] = e.caption
  if (e.number) {
    const cx = x - e.side * (e.labelWidth / 2 + 13)
    captions.append(svg("circle", {cx, cy: y, r: 11, fill: paper, stroke: tint(e.color, 45)}),
      text(cx, y + 4, e.number, 11, e.color, {"font-family": mono, "text-anchor": "middle", "font-weight": 600}))
  }
  if (e.label) {
    e.badge = rect(x - e.labelWidth / 2, y - 11, e.labelWidth, 22, 7, paper, {stroke: tint(line, 50)})
    e.captionText = text(x, y + 4, e.label, 12, muted, {"font-weight": 500, "text-anchor": "middle"})
    captions.append(e.badge, e.captionText)
  }
  e.packet = svg("g", {fill: e.color, opacity: 0, "pointer-events": "none"})
  e.packet.append(svg("circle", {r: 12, opacity: .12}), svg("circle", {r: 8, opacity: .25}),
    svg("circle", {r: 5, stroke: paper, "stroke-width": 1.6}))
  e.trail = svg("path", {d: e.d, fill: "none", stroke: e.color, "stroke-width": 5,
    "stroke-linecap": "round", "stroke-dasharray": `22 ${e.length + 22}`, opacity: 0})
  routes.append(e.trail, e.packet)
}

function draw(view, graph, vertical, id) {
  const {layout} = graph
  const scene = svg("g", {})
  view.replaceChildren(scene)
  if (layout === "trace") trace(graph, scene)
  else drawNetwork(scene, graph, vertical, id)
  const {x, y, width, height} = scene.getBBox()
  const pad = vertical ? 12 : 28
  const fullWidth = width + pad * 2
  view.setAttribute("viewBox", [x - pad, y - 30, fullWidth, height + 60].join(" "))
  view.style.maxWidth = fullWidth * (layout === "sequence" ? 1.05 : 1.25) + "px"
  view.style.minWidth = Math.ceil(fullWidth * (vertical ? .7 : .77)) + "px"
}

function drawNetwork(scene, graph, vertical, id) {
  const {layout, items, links} = graph
  if (layout === "sequence") sequence(graph, scene)
  if (layout === "radial") radial(graph, scene)
  if (layout === "flow") flow(graph, vertical).forEach(band => drawBand(scene, band))
  const routes = svg("g", {}), captions = svg("g", {})
  scene.append(routes, captions)
  links.forEach(e => drawLink(routes, captions, e))
  items.forEach((item, i) => drawNode(scene, item, id + "-" + i))
}

let serial = 0

// A choice can change the entire graph. Keep the controls (and keyboard
// focus) mounted, and retire the old player only once its replacement works.
function choices(root, spec, labels) {
  const rows = Object.entries(spec.choices)
  if (!rows.length || typeof spec.build !== "function") throw new Error("choices → build")
  const shell = html("div", "font-family:system-ui,sans-serif")
  const stage = html("div", "")
  const marks = new Map()
  let player, selection, disposed = false
  function select(patch) {
    if (disposed) return
    const next = Object.freeze({...selection, ...patch})
    for (const [key, value] of Object.entries(next)) {
      if (!marks.get(key)?.names.includes(value)) throw new Error(`"${value}" ∉ choices.${key}`)
    }
    const visible = rows.map(([key]) => marks.get(key).when(next))
    const child = render(stage, {title: spec.title, ...spec.build(next)}, labels)
    player?.destroy()
    player = child
    selection = next
    rows.forEach(([key], i) => {
      const {row, mark} = marks.get(key)
      row.hidden = !visible[i]
      mark(selection[key])
    })
  }
  for (const [key, group] of rows) {
    const names = Array.isArray(group) ? group : group?.options
    if (!key.trim() || !Array.isArray(names) || !names.length || names.some(n => typeof n !== "string" || !n.trim()) ||
        new Set(names).size !== names.length) throw new Error(`choices.${key} → [string, …]`)
    const row = html("div", "margin-bottom:8px")
    const mark = selector(row, names, labels, name => select({[key]: name}), key)
    marks.set(key, {names, row, mark, when: group.when ?? (() => true)})
    shell.append(row)
  }
  shell.append(stage)
  root.append(shell)
  function destroy() {
    disposed = true
    player?.destroy()
    shell.remove()
  }
  try {
    select(Object.fromEntries(rows.map(([key]) => [key, marks.get(key).names[0]])))
  } catch (error) {
    destroy()
    throw error
  }
  return {select, destroy, get player() { return player }, get selection() { return selection }}
}

export function render(root, spec, messages = {}) {
  const labels = {...defaultLabels, ...messages}
  if (spec.choices) return choices(root, spec, labels)
  const graph = model(spec)
  const {layout, items} = graph
  const direction = spec.direction ?? "auto"
  if (!["auto", "right", "down"].includes(direction)) throw new Error("direction ∉ auto, right, down")
  const id = "diagram-" + ++serial
  const container = html("div", `border:1px solid ${tint(line, 44)};border-radius:14px;overflow:hidden;
    background:light-dark(#f8fafd,#141922);font-family:system-ui,sans-serif`)
  const style = document.createElement("style")
  style.textContent = `#${id} button:hover { box-shadow:0 0 0 3px ${tint(tone("blue"), 18)} }
    #${id} button:focus-visible { outline:2px solid ${tone("blue")};outline-offset:2px }`
  container.id = id
  const viewport = html("div", `overflow-x:auto;overflow-y:hidden;background-image:radial-gradient(${tint(line, 30)} .85px,transparent 1px);background-size:16px 16px`)
  const view = svg("svg", {width: "100%", role: "img", "aria-label": spec.title || items.map(n => n.label).join(", ")})
  view.style.cssText = "display:block;margin:auto;height:auto;font-family:system-ui,sans-serif"
  viewport.append(view)
  container.append(style, viewport)

  const clock = playback(container, graph, spec, labels)
  const disposers = [], layoutListeners = []
  function onLayout(listener) {
    layoutListeners.push(listener)
    if (vertical !== undefined) listener(view)
  }
  let vertical, disposed = false
  function layoutView() {
    const down = layout === "flow" && !graph.lanes && (direction === "down" || (direction === "auto" && container.clientWidth < 540))
    if (down === vertical || disposed || !container.clientWidth) return
    vertical = down
    draw(view, graph, vertical, id)
    if (spec.fit) view.style.minWidth = "0"
    const description = layout === "trace"
      ? items.map(n => `${n.label} ${n.start}–${n.end} ms`).join(". ")
      : graph.frames.map(step => step.summary).join(". ")
    view.append(svg("desc", {}, description))
    clock.drawn()
    layoutListeners.forEach(listener => listener(view))
  }
  const resize = new ResizeObserver(layoutView)
  function destroy() {
    if (disposed) return
    disposed = true
    resize.disconnect()
    clock.destroy()
    disposers.forEach(dispose => dispose())
    container.remove()
  }
  const player = {
    svg: view, play: clock.play, pause: clock.pause, seek: clock.seek, choose: clock.choose, destroy,
    get index() { return clock.index }, get playing() { return clock.playing }, get scenario() { return clock.scenario },
    get values() { return clock.values }
  }
  root.append(container)
  try {
    layoutView()
    resize.observe(container)
    if (spec.attach) {
      const dispose = spec.attach({container, viewport, player, labels, render, onLayout})
      if (dispose) disposers.push(dispose)
    }
    if (spec.caption) {
      const caption = html("div", `font:14px/1.5 system-ui;background:${paper};color:${ink};padding:12px 16px;
        overflow-wrap:anywhere;border-top:1px solid ${tint(line, 35)}`)
      caption.textContent = spec.caption
      container.append(caption)
    }
  } catch (error) {
    destroy()
    throw error
  }
  return player
}
