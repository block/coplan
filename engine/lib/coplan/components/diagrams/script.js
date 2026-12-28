// Small line notation for the existing diagram specifications. No DOM or evaluation.
const colors = ["blue", "teal", "violet", "pink", "green", "slate"]
const identifier = /^[\p{L}_][\p{L}\p{N}_-]*$/u

function parse(source) {
  if (typeof source !== "string") throw new TypeError("script → string")
  const edges = []
  let step = 0
  for (const [i, raw] of source.split("\n").entries()) {
    const line = raw.trim()
    if (!line || line.startsWith("//")) continue
    const fail = expected => { throw new Error(`script[${i + 1}] → ${expected}`) }
    if (line.startsWith(">")) {
      const edge = edges.at(-1)
      if (!edge || !line.slice(1).trim()) fail("A -> B ⏎ > …")
      edge.note = [edge.note, line.slice(1).trim()].filter(Boolean).join(" ")
      continue
    }
    const parallel = line.startsWith("+")
    const [message, ...updates] = line.slice(parallel ? 1 : 0).split("|")
    const colon = message.indexOf(":")
    const label = colon < 0 ? undefined : message.slice(colon + 1).trim()
    const parts = (colon < 0 ? message : message.slice(0, colon)).split(/(-{1,2}>{1,2})/).map(part => part.trim())
    if (parts.length < 3 || parts.some((part, j) => j % 2 === 0 && !identifier.test(part))) fail("A -> B: …")
    if (parallel && (!step || parts.length > 3)) fail("A -> B ⏎ + A -> C")
    for (let j = 2; j < parts.length; j += 2) {
      if (!parallel) step++
      edges.push({from: parts[j - 2], to: parts[j], dashed: parts[j - 1].startsWith("--"), label, step})
    }
    if (updates.length) {
      const values = new Map()
      for (const update of updates) {
        const equals = update.indexOf("=")
        const key = update.slice(0, equals).trim()
        if (equals < 1 || !identifier.test(key) || values.has(key)) fail("| A=value")
        values.set(key, update.slice(equals + 1).trim())
      }
      edges.at(-1).values = Object.fromEntries(values)
    }
  }
  if (!edges.length) throw new Error("script → A -> B")
  return edges
}

function compile(layout, source, {nodes = {}, ...options} = {}) {
  const edges = parse(source)
  const keys = new Set([...Object.keys(nodes), ...edges.flatMap(edge => [edge.from, edge.to])])
  const cards = Array.from(keys, (key, i) => {
    const node = Object.hasOwn(nodes, key) ? nodes[key] : {}
    return [key, {color: colors[i % colors.length], ...(typeof node === "string" ? {label: node} : node)}]
  })
  const animate = layout === "sequence" || edges.some(e => e.values || e.note)
  return {animate, autoplay: false, loop: false, ...options, layout, nodes: Object.fromEntries(cards), edges}
}

export const sequence = (source, options) => compile("sequence", source, options)
export const flow = (source, options) => compile("flow", source, options)
export const radial = (source, options) => compile("radial", source, options)

// Merge identical transitions across sequential walks. The states module
// validates continuity, shared start state and terminal states as usual.
export function walks(routes, {states = {}, ...options} = {}) {
  // Break layout cycles in traversal order, even when only the terminal
  // cards have style overrides.
  const nodes = new Map(), transitions = new Map()
  let initial
  const paths = Object.entries(routes).map(([name, source]) => {
    const path = parse(source).map(({from, to, label, dashed, step, note, values}, i) => {
      if (dashed || step !== i + 1 || note || values) throw new Error(`walks[${name}] → A -> B: …`)
      initial ??= from
      for (const key of [from, to]) if (!nodes.has(key)) nodes.set(key, key)
      const event = [from, to, label ?? ""]
      const key = JSON.stringify(event)
      if (!transitions.has(key)) transitions.set(key, ["t" + transitions.size, event])
      return transitions.get(key)[0]
    })
    return [name, path]
  })
  return {initial, ...options, states: {...Object.fromEntries(nodes), ...states},
    transitions: Object.fromEntries(transitions.values()), paths: Object.fromEntries(paths)}
}
