// Field rows and operations are plain text. Size each card before routing.
export function modelCard(label, fields, {methods = [], color = "violet", ...options} = {}) {
  const context = document.createElement("canvas").getContext("2d")
  context.font = "13px ui-monospace, monospace"
  const lines = [...fields, ...methods]
  const width = Math.max(166, ...[label, ...lines].map(s => Math.ceil(context.measureText(s).width) + 42))
  return {
    label, width, height: 58 + lines.length * 23 + (methods.length ? 14 : 0), color, ...options,
    draw({group, highlight, label, width, height, color, tint, ink, paper, rect, text}) {
      highlight.setAttribute("rx", 12)
      group.append(rect(0, 0, width, height, 12, paper, {stroke: tint(color, 50)}),
        rect(4, 4, width - 8, 33, 9, tint(color, 10)),
        text(16, 26, label, 15, color, {"font-weight": 650}))
      let y = 59
      for (const [i, line] of lines.entries()) {
        if (i === fields.length) {
          group.append(rect(12, y - 12, width - 24, 1, 0, tint(color, 30)))
          y += 14
        }
        group.append(text(16, y, line, 13, i < fields.length ? ink : color, {"font-family": "ui-monospace, monospace"}))
        y += 23
      }
    }
  }
}

export function relationship(from, to, cardinality, label = "") {
  return {from, to, label: [cardinality, label].filter(Boolean).join(" · ")}
}

export function swimlanes({lanes, nodes, ...options}) {
  if (!lanes || !Object.keys(lanes).length) throw new Error("lanes = {}")
  if (Object.values(nodes).some(node => node.zone != null)) throw new Error("lane + zone")
  return {...options, nodes, lanes, layout: "flow", direction: "right"}
}
