import { svg, line, tint, tone, icon, rect, text, mono, ink, muted } from "./drawing.js"

// Pack a DAG into ranks by longest dependency. If only cycles remain, break
// the tie by declaration order. The backward arcs get dedicated outside lanes.
function ranks(items, links) {
  const pending = new Set(items)
  const result = []
  while (pending.size) {
    const incoming = new Set(links.filter(e => pending.has(e.a) && e.a !== e.b).map(e => e.b))
    const rank = [...pending].filter(item => !incoming.has(item))
    if (!rank.length) rank.push(pending.values().next().value)
    rank.forEach(item => pending.delete(item))
    result.push(rank)
  }
  return result
}

// Plan each group as a contiguous block. Siblings are ordered by the
// connections crossing their boundaries, then ranked independently.
function sections(items, links, zones) {
  const paths = new Map()
  for (const item of items) {
    const path = []
    let key = item.zone
    while (key != null) {
      if (!Object.hasOwn(zones, key) || path.includes(key)) throw new Error(`zones → ${key} → parent`)
      path.unshift(key)
      key = zones[key].parent
    }
    paths.set(item, path)
  }
  const blocks = []
  function visit(members, depth) {
    const key = item => paths.get(item)[depth]
    const groups = Map.groupBy(members, key)
    const inside = new Set(members)
    const arcs = links.filter(e => inside.has(e.a) && inside.has(e.b)).map(e => ({a: key(e.a), b: key(e.b)}))
    for (const group of ranks([...groups.keys()], arcs).flat()) {
      if (group == null) {
        const nodes = groups.get(group)
        blocks.push({path: paths.get(nodes[0]), layers: ranks(nodes, links)})
      } else visit(groups.get(group), depth + 1)
    }
  }
  visit(items, 0)
  return blocks
}

function swimlanes(lanes, columns, measure) {
  const bands = []
  let span = 0
  for (const [key, lane] of Object.entries(lanes)) {
    const zone = typeof lane === "string" ? {label: lane} : lane
    const name = zone.label ?? key
    const first = columns[0]
    first.depth = Math.max(first.depth, measure(name, "600 13px system-ui") + 40)
    const rows = columns.map(col => col.layer.filter(n => n.lane === key))
    const h = 58 + Math.max(0, ...rows.map(row => row.reduce((size, n) => size + n.height + 18, 0)))
    for (const row of rows) {
      let y = span + 44
      for (const item of row) {
        item.v = y + item.height / 2
        y += item.height + 18
      }
    }
    bands.push({zone, name, key, x: -18, y: span, h})
    span += h + 12
  }
  return {span, bands}
}

// Work in (along, across) coordinates so vertical flows share all routing rules.
function flow({items, links, zones, lanes, measure}, vertical) {
  const point = (u, v) => vertical ? [v, u] : [u, v]
  const along = item => vertical ? item.height : item.width
  const across = item => vertical ? item.width : item.height
  for (const item of items) item.rank = Infinity
  const groups = new Map(), columns = []
  let span = 0
  for (const {path, layers} of sections(items, links, zones)) {
    for (const layer of layers) {
      // Follow upstream order to reduce crossings on fan-out and join.
      const order = new Map(layer.map((n, i) => {
        const parents = links.filter(e => e.b === n && e.a.rank < columns.length).map(e => e.a.order)
        return [n, parents.length ? parents.reduce((a, b) => a + b) / parents.length : i]
      }))
      layer.sort((a, b) => order.get(a) - order.get(b))
      const breadth = layer.reduce((sum, n) => sum + across(n) + 30, -30)
      span = Math.max(span, breadth)
      layer.forEach((n, i) => { n.rank = columns.length; n.order = i })
      const column = {layer, breadth, depth: Math.max(...layer.map(along)), path}
      columns.push(column)
      path.forEach((key, i) => {
        const zone = zones[key], name = zone.label ?? key
        if (!groups.has(key)) groups.set(key, {zone, key, name, first: column, level: i})
        const band = groups.get(key)
        band.last = column
        band.depth = Math.max(band.depth || 0, path.length - i)
        const min = measure(name, "600 13px system-ui") + 52
        if (vertical) span = Math.max(span, min)
        else band.first.depth = Math.max(band.first.depth, min)
      })
    }
  }
  const rows = lanes && swimlanes(lanes, columns, measure)
  if (rows) span = rows.span
  let length = 0
  columns.forEach((column, i) => {
    const outbound = links.filter(e => e.a.rank === i && e.b.rank === i + 1)
    const branches = Map.groupBy(outbound, edge => edge.a)
    for (const edge of outbound) edge.branch = !vertical && branches.get(edge.a).length > 1
    const next = columns[i + 1]?.path || []
    const enter = next.filter(key => !column.path.includes(key)).length
    const leave = column.path.filter(key => !next.includes(key)).length
    const gap = vertical ? 78 + enter * 52 + leave * 16 :
      Math.max(86, ...outbound.map(e => e.branch ? 2 * e.labelWidth + 32 : e.labelWidth + 44)) + Math.max(0, enter + leave - 2) * 16
    column.start = length
    let v = (span - column.breadth) / 2
    for (const n of column.layer) {
      n.u = length + column.depth / 2
      if (!rows) n.v = v + across(n) / 2
      n.x = vertical ? n.v : n.u
      n.y = vertical ? n.u : n.v
      v += across(n) + 30
    }
    length += column.depth
    column.end = length
    if (i < columns.length - 1) length += gap
  })
  const bands = rows?.bands ?? [...groups.values()]
  for (const band of bands) {
    if (rows) {
      band.w = length + 36
      continue
    }
    const {start} = band.first, {end} = band.last
    const pad = 16 * band.depth
    const [x, y] = point(start - pad, -pad)
    const [w, h] = point(end - start + pad * 2, span + pad * 2)
    Object.assign(band, {x, y: y - 36 * band.depth, w, h: h + 36 * band.depth})
  }
  const outside = node => columns[node.rank].layer.every(other => other.v <= node.v)
  let track = span + Math.max(24, ...bands.map(band => (band.depth ?? 1) * 16))
  const direct = new Set()
  for (const e of links) {
    const {a, b} = e
    const pair = JSON.stringify([a.id, b.id])
    if (b.rank === a.rank + 1 && !direct.has(pair)) {
      direct.add(pair)
      const start = a.u + along(a) / 2, end = b.u - along(b) / 2 - 4
      const entered = columns[b.rank].path.filter(key => !columns[a.rank].path.includes(key)).length
      const mid = (start + end) / 2 - (vertical ? entered * 26 : 0)
      e.d = `M${point(start, a.v)}C${point(mid, a.v)} ${point(mid, b.v)} ${point(end, b.v)}`
      e.caption = point(mid, (a.v + b.v) / 2)
      // Keep fan-out labels in the destination half of the gap, where
      // sibling curves have separated and the packet remains visible.
      if (e.branch) e.caption = [end - 12 - e.labelWidth / 2, b.v]
      if (!vertical) e.caption[1] += b.v > a.v ? 21 : -21
      continue
    }
    track += vertical ? e.labelWidth / 2 + 20 : 34
    if (a !== b && outside(a) && outside(b)) {
      // With both outside ports free, a direct U avoids the boundary strokes.
      const turn = Math.sign(b.u - a.u) * 14
      e.d = `M${point(a.u, a.v + across(a) / 2)} L${point(a.u, track - 14)}
        Q${point(a.u, track)} ${point(a.u + turn, track)} L${point(b.u - turn, track)}
        Q${point(b.u, track)} ${point(b.u, track - 14)} L${point(b.u, b.v + across(b) / 2 + 4)}`
      e.caption = point((a.u + b.u) / 2, track)
    } else {
      // The gutters on either side of a rank stay clear even for short nodes.
      const s = columns[a.rank].end + 30, t = columns[b.rank].start - 30
      const curve = Math.sign(t - s) * 12
      e.d = `M${point(a.u + along(a) / 2, a.v)} L${point(s - 12, a.v)} Q${point(s, a.v)} ${point(s, a.v + 12)}
        L${point(s, track - 12)} Q${point(s, track)} ${point(s + curve, track)}
        L${point(t - curve, track)} Q${point(t, track)} ${point(t, track - 12)}
        L${point(t, b.v + 12)} Q${point(t, b.v)} ${point(t + 12, b.v)} L${point(b.u - along(b) / 2 - 4, b.v)}`
      e.caption = point((s + t) / 2, track)
    }
    if (vertical) track += e.labelWidth / 2
    else e.caption[1] += 16
  }
  return bands
}

function sequence({items, links}, background) {
  let x = 0, y = Math.max(...items.map(n => n.height)) / 2
  items.forEach((item, i) => {
    const adjacent = links.filter(e => (e.a === item && e.b === items[i - 1]) || (e.b === item && e.a === items[i - 1]))
    const spacing = Math.max(0, ...adjacent.map(e => e.labelWidth + 54))
    if (i) x += Math.max(spacing, (items[i - 1].width + item.width) / 2 + 30)
    item.x = x
    item.y = 0
  })
  for (const [i, e] of links.entries()) {
    const {a, b} = e
    y += 52
    const side = b.x < a.x ? -1 : 1
    const end = b.x - 6 * side
    if (a === b) {
      e.d = `M${a.x} ${y}h36q10 0 10 10v8q0 10-10 10H${end}`
      e.caption = [a.x + e.labelWidth / 2 + 38, y - 18]
      y += 28
    } else {
      e.d = `M${a.x} ${y}H${end}`
      e.caption = [(a.x + b.x) / 2 + 12 * side, y - 18]
    }
    e.number = i + 1
    e.side = side
  }
  for (const item of items) {
    background.append(svg("path", {d: `M${item.x} 0V${y + 28}`, stroke: line, "stroke-dasharray": "4 5"}),
      svg("circle", {cx: item.x, cy: y + 28, r: 3, fill: line}))
  }
}

function radial({items, links}, background) {
  const [center, ...spokes] = items
  const width = Math.max(...items.map(item => item.width))
  const rx = Math.max(width + 78, (width + 28) * spokes.length / (2 * Math.PI))
  const ry = Math.max(156, rx * .63, ...items.map(n => n.height + 80))
  center.x = center.y = 0
  if (spokes.length) {
    background.append(svg("ellipse", {rx, ry, fill: "none", stroke: line, "stroke-dasharray": "2 6"}))
    for (const r of [64, 78]) {
      background.append(svg("circle", {r, fill: tint(tone(center.color), 3), stroke: tint(tone(center.color), 18)}))
    }
  }
  spokes.forEach((n, i) => {
    const angle = 2 * Math.PI * i / spokes.length - Math.PI / 2
    n.x = rx * Math.cos(angle)
    n.y = ry * Math.sin(angle)
  })
  for (const e of links) {
    const {a, b} = e
    if (a !== center && b !== center || a === b) throw new Error("radial → " + center.id)
    const dx = b.x - a.x, dy = b.y - a.y
    const inset = n => Math.min(n.width / 2 / Math.abs(dx), n.height / 2 / Math.abs(dy))
    const start = inset(a), end = 1 - inset(b) - 4 / Math.hypot(dx, dy)
    const at = fraction => [a.x + dx * fraction, a.y + dy * fraction]
    e.d = `M${at(start)}L${at(end)}`
    e.caption = at((start + end) / 2)
  }
}

// The time axis is linear. Each distinct start time is a navigable stop.
function trace(graph, scene) {
  const {items} = graph
  const left = Math.max(...items.map(n => n.width))
  const width = 400, bottom = items.length * 48
  const ms = value => value.toLocaleString(document.documentElement.lang || undefined, {maximumFractionDigits: 3}) + " ms"
  const x = time => left + time / graph.end * width
  for (let i = 0; i <= 4; i++) {
    const time = graph.end * (i / 4)
    scene.append(svg("path", {d: `M${x(time)} 0V${bottom}`, stroke: tint(line, 65), "stroke-dasharray": "3 4"}),
      text(x(time), -12, ms(time), 11, muted, {"font-family": mono, "text-anchor": "middle"}))
  }
  items.forEach((item, i) => {
    const y = 24 + i * 48
    const color = tone(item.color)
    const symbol = icon(item.icon, 20)
    symbol.setAttribute("x", 0)
    symbol.setAttribute("y", y - 10)
    symbol.style.color = color
    const row = svg("g", {"data-node": item.id})
    const length = Math.max(2, x(item.end) - x(item.start))
    item.bar = rect(x(item.start), y - 9, length, 18, 5, color)
    row.append(symbol, text(30, y + 5, item.label, 14, ink, {"font-weight": 600}),
      rect(left, y - 9, width, 18, 5, tint(line, 9)), item.bar,
      text(left + width + 18, y + 4, ms(item.end - item.start), 12, color, {"font-family": mono, "font-weight": 600}))
    scene.append(row)
  })
  const cursor = svg("g", {fill: tone("blue"), visibility: "hidden"})
  cursor.append(rect(-1, 0, 2, bottom, 1, tone("blue")), svg("path", {d: "M-5 -4H5L0 3Z"}))
  scene.append(cursor)
  graph.position = time => {
    cursor.setAttribute("visibility", "visible")
    cursor.setAttribute("transform", `translate(${x(time)} 0)`)
    for (const item of items) {
      item.bar.setAttribute("opacity", time < item.start ? .24 : time >= item.end ? .55 : 1)
    }
  }
}

export { flow, sequence, radial, trace }
