import { html, svg, ink, paper, mono, muted, line, tint, tone } from "./drawing.js"

function highlight(graph, active, route) {
  for (const n of graph.items) n.ring.setAttribute("opacity", 0)
  for (const e of graph.links) {
    const selected = active.includes(e)
    const opacity = route && !route.has(e) ? .5 : 1
    e.route.setAttribute("opacity", opacity)
    e.route.setAttribute("stroke", selected ? e.color : line)
    e.route.setAttribute("stroke-width", selected ? 2.6 : 1.75)
    e.badge?.setAttribute("stroke", selected ? e.color : tint(line, 50))
    e.captionText?.setAttribute("fill", selected ? e.color : muted)
    e.packet.setAttribute("opacity", 0)
    e.trail.setAttribute("opacity", 0)
    if (selected) {
      e.a.ring.setAttribute("opacity", .55)
      e.b.ring.setAttribute("opacity", .55)
    }
  }
}

function pulse(active, fraction, stateful) {
  for (const e of active) {
    const distance = Math.min(1, fraction * 1.2) * e.length
    const {x, y} = e.path.getPointAtLength(distance)
    const opacity = Math.max(0, Math.min(1, fraction * 16, (1 - fraction) * 6))
    e.trail.setAttribute("stroke-dashoffset", 22 - distance)
    e.trail.setAttribute("opacity", opacity * .45)
    e.packet.setAttribute("transform", `translate(${x} ${y})`)
    e.packet.setAttribute("opacity", opacity)
    if (!stateful) e.b.ring.setAttribute("opacity", .45 + .55 * Math.exp(-(((fraction - .83) * 12) ** 2)))
  }
}

const controlPaths = {
  replay: "M12 5a8 8 0 1 1-7.9 9h2A6 6 0 1 0 12 7v4L6 6l6-5Z",
  play: "M7 4L20 12 7 20Z", pause: "M6 5h4v14H6zm8 0h4v14h-4z",
  previous: "M5 5h2v14H5zM19 5 8 12l11 7Z", next: "M17 5h2v14h-2zM5 5l11 7-11 7Z"
}

function controls(container, labels, action, showReplay) {
  const bar = html("div", `display:flex;align-items:center;gap:4px;padding:10px 12px;background:${paper};border-top:1px solid ${tint(line, 35)}`)
  function button(name, primary = false) {
    const button = html("button", `display:grid;place-items:center;width:32px;height:32px;border:0;padding:0;border-radius:50%;cursor:pointer;flex:none;
      background:${primary ? "#245ed9" : "transparent"};color:${primary ? "white" : ink}`)
    button.type = "button"
    const glyph = svg("svg", {width: 18, height: 18, viewBox: "0 0 24 24", fill: "currentColor", "aria-hidden": true})
    const path = svg("path", {})
    glyph.append(path)
    button.append(glyph)
    const update = key => {
      path.setAttribute("d", controlPaths[key])
      button.title = labels[key]
      button.setAttribute("aria-label", labels[key])
      button.onclick = () => action(key)
    }
    update(name)
    bar.append(button)
    return update
  }
  if (showReplay) button("replay")
  button("previous")
  const toggle = button("play", true)
  button("next")
  const message = html("span", `font:500 13px system-ui;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;flex:1;padding-inline:6px;color:${ink}`)
  const counter = html("span", `font:12px ${mono};color:${muted};white-space:nowrap`)
  const track = html("div", `height:3px;background:${tint(line, 25)}`)
  const fill = html("div", "height:100%;transform-origin:left")
  track.append(fill)
  bar.append(message, counter)
  container.append(track, bar)
  return {
    toggle,
    progress: fraction => fill.style.transform = `scaleX(${fraction})`,
    show(index, {summary, color}, count) {
      message.textContent = message.title = summary
      counter.textContent = `${index + 1} / ${count}`
      fill.style.background = color
    }
  }
}

export const defaultLabels = {play: "Play", replay: "Play from start", pause: "Pause", previous: "Previous step", next: "Next step",
  scenario: "Scenario", zoomIn: "Zoom in", zoomOut: "Zoom out", reset: "Reset zoom", back: "Back", open: "Explore subsystem"}

// Scenarios reference the already routed edges. Only their styling and timing
// change, so choosing a different outcome never repositions the network.
function schedules(graph, {scenarios, duration = 1800, stateful, initial}) {
  if (!Number.isFinite(duration) || duration <= 0) throw new Error("duration > 0")
  const {layout, frames, end, links} = graph
  const cycle = duration * frames.length
  if (!scenarios) {
    const steps = frames.map(frame => ({...frame, at: frame.at / end * cycle}))
    return new Map([[null, {steps, cycle}]])
  }
  if (layout === "trace") throw new Error("trace → start, end")
  const edges = new Map()
  for (const edge of links) {
    if (edge.id == null) continue
    if (typeof edge.id !== "string" || !edge.id.trim()) throw new Error("edges.id → string")
    if (edges.has(edge.id)) throw new Error(`edges.id: ${edge.id} × 2`)
    edges.set(edge.id, edge)
  }
  const result = new Map()
  for (const [name, path] of Object.entries(scenarios)) {
    if (!name.trim() || !Array.isArray(path) || !path.length) throw new Error(`scenarios[${name}] → [edgeId, …]`)
    let elapsed = stateful ? duration : 0
    const route = new Set()
    const steps = path.map(item => {
      const step = typeof item === "string" ? {edges: [item]} : Array.isArray(item) ? {edges: item} : item
      const delay = step?.duration ?? duration
      if (!Number.isFinite(delay) || delay <= 0) throw new Error("step.duration > 0")
      if (!Array.isArray(step?.edges) || !step.edges.length) throw new Error("step.edges → [edgeId, …]")
      const active = step.edges.map(id => {
        if (!edges.has(id)) throw new Error(`scenarios[${name}] → "${id}" ∉ edges`)
        const edge = edges.get(id)
        route.add(edge)
        return edge
      })
      const at = elapsed
      elapsed += delay
      return {at, active, color: active[0].color, values: step.values, note: step.note,
        summary: step.label ?? active.map(edge => edge.summary).join(" / ")}
    })
    if (stateful) {
      const start = graph.items.find(node => node.id === initial)
      steps.unshift({at: 0, active: [], summary: start.label, color: tone(start.color)})
    }
    result.set(name, {steps, cycle: elapsed, route})
  }
  if (!result.size) throw new Error("scenarios = {}")
  return result
}

export function selector(container, names, labels, choose, caption) {
  const strip = html("div", `display:flex;align-items:center;gap:6px;flex-wrap:wrap;padding:8px;background:${paper};` +
    (caption ? `border:1px solid ${tint(line, 44)};border-radius:12px` : `border-bottom:1px solid ${tint(line, 35)}`))
  strip.setAttribute("role", "group")
  strip.setAttribute("aria-label", caption ?? labels.scenario)
  if (caption) {
    const heading = html("span", `font:600 13px system-ui;color:${ink};padding:0 8px;overflow-wrap:anywhere`)
    heading.textContent = caption
    strip.append(heading)
  }
  const buttons = names.map(name => {
    const button = html("button", "border:0;border-radius:8px;max-width:100%;overflow-wrap:anywhere;padding:8px 12px;cursor:pointer;font:600 13px system-ui")
    button.type = "button"
    button.textContent = name
    button.onclick = () => choose(name)
    strip.append(button)
    return button
  })
  container.prepend(strip)
  return name => buttons.forEach(button => {
    const selected = name === button.textContent
    button.setAttribute("aria-pressed", selected)
    button.style.background = selected ? tint(tone("blue"), 12) : "transparent"
    button.style.color = selected ? tone("blue") : muted
  })
}

// Materialize each walk independently. Seeking, looping and reversing all
// restore the same state without playing side effects or measuring again.
function snapshots(graph, timelines) {
  const byId = new Map(graph.items.map(n => [n.id, n]))
  function update(state, key, value) {
    const node = byId.get(key)
    if (!node || node.draw || graph.layout === "trace") throw new Error(`values.${key} → nodes.${key}`)
    if (typeof value !== "string" && !Number.isFinite(value)) throw new Error(`values.${key} → string | number`)
    if (!node.live) {
      node.live = true
      node.height = Math.max(60, node.height) + 32
    }
    node.width = Math.max(node.width, graph.measure(String(value), `600 14px ${mono}`) + 42)
    state.set(key, value)
  }
  const initial = new Map()
  for (const n of graph.items) if (n.value !== undefined) update(initial, n.id, n.value)
  const notes = new Set()
  for (const {steps} of timelines.values()) {
    const state = new Map(initial)
    let snapshot = Object.freeze(Object.fromEntries(initial))
    for (const step of steps) {
      const changes = new Map()
      const edges = graph.layout === "trace" ? [] : step.active
      for (const edge of edges) {
        for (const [key, value] of Object.entries(edge.values ?? {})) {
          if (changes.has(key) && changes.get(key) !== value) throw new Error(`values.${key} × 2`)
          changes.set(key, value)
        }
      }
      for (const [key, value] of Object.entries(step.values ?? {})) changes.set(key, value)
      for (const [key, value] of changes) update(state, key, value)
      if (changes.size) snapshot = Object.freeze(Object.fromEntries(state))
      step.values = snapshot
      step.note ??= edges.map(e => e.note).filter(Boolean).join(" ")
      if (step.note) notes.add(step.note)
    }
  }
  return notes
}

function captions(container, notes) {
  // Reserve the tallest caption at the actual frame width.
  const panel = html("div", `display:grid;padding:12px 16px;background:${paper};color:${ink};font:14px/1.5 system-ui;overflow-wrap:anywhere;border-top:1px solid ${tint(line, 35)}`)
  for (const note of notes) {
    const spacer = html("div", "grid-area:1/1;visibility:hidden")
    spacer.textContent = note
    panel.append(spacer)
  }
  const current = html("div", "grid-area:1/1")
  current.setAttribute("aria-live", "polite")
  panel.append(current)
  container.append(panel)
  return current
}

export function playback(container, graph, spec, labels) {
  const timelines = schedules(graph, spec)
  const notes = snapshots(graph, timelines)
  let scenario = timelines.keys().next().value
  let {steps, cycle, route} = timelines.get(scenario)
  const enabled = Boolean((spec.animate ?? spec.scenarios) && steps.length)
  const motion = matchMedia("(prefers-reduced-motion: reduce)")
  let playing = false, visible = true, destroyed = false, complete = false
  const start = spec.startAt ?? 0
  if (spec.startAt != null && (!enabled || !Number.isInteger(start) || start < 0 || [...timelines.values()].some(t => start >= t.steps.length))) {
    throw new RangeError("0 ≤ startAt < steps")
  }
  let index = start, elapsed = steps[start]?.at ?? 0, last, frame, notified

  function paint() {
    if (!ui || !ready) return
    const start = steps[index].at
    const until = steps[index + 1]?.at ?? cycle
    const position = (motion.matches ? start : elapsed) / cycle
    if (graph.layout === "trace") graph.position(position * graph.end)
    else if (!motion.matches) pulse(steps[index].active, (elapsed - start) / (until - start), spec.stateful)
    ui.progress(position)
  }
  let ready = false
  function select() {
    if (!ready) return
    const active = ui ? steps[index].active : []
    if (graph.layout !== "trace") highlight(graph, active, route)
    if (spec.stateful) {
      const current = active[0]?.b.id ?? spec.initial
      for (const node of graph.items) {
        node.group.setAttribute("data-current", node.id === current)
        node.ring.setAttribute("opacity", node.id === current ? 1 : 0)
      }
    }
    const step = steps[index]
    if (ui) {
      ui.show(index, step, steps.length)
      for (const n of graph.items) {
        if (n.readout) n.readout.textContent = Object.hasOwn(step.values, n.id) ? step.values[n.id] : "—"
      }
      if (caption) caption.textContent = step.note
    }
    paint()
    if (ui && notified !== step) {
      notified = step
      spec.onStep?.({index, scenario, values: step.values, summary: step.summary, note: step.note})
    }
  }
  function tick(now) {
    if (last != null) elapsed += now - last
    last = now
    if (elapsed >= cycle && spec.loop === false) {
      elapsed = cycle
      index = steps.length - 1
      complete = true
      select()
      pause()
      return
    }
    elapsed %= cycle
    const current = Math.max(0, steps.findLastIndex(step => step.at <= elapsed))
    if (current !== index) {
      index = current
      select()
    } else if (!motion.matches) paint()
    if (playing && visible) frame = requestAnimationFrame(tick)
  }
  function schedule() {
    cancelAnimationFrame(frame)
    last = null
    if (playing && visible) frame = requestAnimationFrame(tick)
  }
  function play() {
    if (!ui || destroyed) return
    if (complete) seek(0)
    playing = true
    ui.toggle("pause")
    schedule()
  }
  function pause() {
    playing = false
    ui?.toggle("play")
    schedule()
  }
  function seek(position) {
    if (!ui || destroyed) return
    if (!Number.isInteger(position) || position < 0 || position >= steps.length) throw new RangeError("0 ≤ index < steps")
    pause()
    complete = false
    index = position
    elapsed = steps[index].at
    select()
  }
  function choose(name) {
    if (destroyed) return
    if (!timelines.has(name)) throw new RangeError(`"${name}" ∉ scenarios`)
    scenario = name
    const timeline = timelines.get(name)
    steps = timeline.steps
    cycle = timeline.cycle
    route = timeline.route
    index = start
    elapsed = steps[start].at
    complete = false
    mark?.(name)
    select()
    schedule()
  }
  const mark = spec.scenarios ? selector(container, [...timelines.keys()], labels, choose) : null
  const ui = enabled ? controls(container, labels, action => {
    if (action === "replay") { seek(0); play() }
    else if (action === "play") play()
    else if (action === "pause") pause()
    else seek((index + (action === "next" ? 1 : -1) + steps.length) % steps.length)
  }, start > 0) : null
  const caption = enabled && notes.size ? captions(container, notes) : null
  function reduceMotion() {
    if (motion.matches) {
      pause()
      select()
    }
  }
  const visibility = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting
    schedule()
  })
  mark?.(scenario)
  if (ui) {
    motion.addEventListener("change", reduceMotion)
    visibility.observe(container)
    if (spec.autoplay !== false && !motion.matches) play()
  }
  function destroy() {
    destroyed = true
    pause()
    visibility.disconnect()
    motion.removeEventListener("change", reduceMotion)
  }
  function drawn() {
    ready = true
    select()
  }
  return {drawn, play, pause, seek, choose, destroy, get scenario() { return scenario },
    get index() { return index }, get playing() { return playing }, get values() { return steps[index]?.values }}
}
