// Compile a finite state machine into one stable graph and validated walks.
// Transitions are keyed separately from their displayed event names.
export function stateMachine({states, initial, transitions, paths, ...options}) {
  if (!states || typeof initial !== "string" || !Object.hasOwn(states, initial)) throw new Error(`initial "${initial}" ∉ states`)
  const nodes = Object.fromEntries(Object.entries(states).map(([id, value]) => {
    const state = typeof value === "string" ? {label: value} : value
    return [id, {
      color: state.final ? "teal" : id === initial ? "blue" : "violet", ...state,
      draw({group, highlight, label, width, height, ink, paper, color, svg, text, rect, tint}) {
        highlight.setAttribute("rx", 16)
        group.append(rect(0, 0, width, height, 16, paper, {stroke: tint(color, 55)}))
        if (state.final) group.append(rect(5, 5, width - 10, height - 10, 12, "none", {stroke: tint(color, 35)}))
        const dot = svg("circle", {cx: 21, cy: height / 2, r: 5, fill: id === initial ? color : paper, stroke: color, "stroke-width": 2})
        group.append(dot, text(37, height / 2 + 5, label, 15, ink, {"font-weight": 600}))
      }
    }]
  }))
  const edges = Object.entries(transitions ?? {}).map(([id, transition]) => {
    if (!id.trim() || !Array.isArray(transition)) throw new Error(`transitions.${id} → [from, to, label]`)
    const [from, to, label] = transition
    if (typeof from !== "string" || typeof to !== "string" || !Object.hasOwn(states, from) || !Object.hasOwn(states, to) || states[from].final) {
      throw new Error(`transitions.${id}: ${from} → ${to}`)
    }
    return {id, from, to, label: label ?? id}
  })
  if (!paths || Array.isArray(paths) || !Object.keys(paths).length) throw new Error("paths → { name: [transitionId, …] }")
  for (const [name, path] of Object.entries(paths)) {
    if (!name.trim() || !Array.isArray(path) || !path.length) throw new Error(`paths[${name}] → [transitionId, …]`)
    let current = initial
    for (const id of path) {
      if (typeof id !== "string" || !Object.hasOwn(transitions ?? {}, id) || transitions[id][0] !== current) {
        throw new Error(`paths[${name}]: ${current} ↛ ${id}`)
      }
      current = transitions[id][1]
    }
  }
  return {loop: false, autoplay: false, ...options, initial, nodes, edges, scenarios: paths, stateful: true, animate: true, layout: "flow"}
}
