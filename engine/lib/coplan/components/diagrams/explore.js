// Add keyboard-accessible inspection and zoom to any network specification.
// The parent SVG stays mounted and paused while the reader visits a child.
export function explore(spec) {
  const entries = Object.entries(spec.nodes).filter(([, n]) => n.inspect || n.subsystem)
  const details = new Map(entries)
  return {
    ...spec,
    attach(context) {
      const {container, viewport, player, render, labels, onLayout} = context
      const dispose = spec.attach?.(context)
      const view = player.svg
      const accent = "light-dark(#245ed9,#80afff)"
      const panel = document.createElement("div")
      panel.style.cssText = "display:flex;gap:8px;align-items:center;flex-wrap:wrap;padding:10px 12px;background:light-dark(#ffffff,#1d232e);border-top:1px solid light-dark(#dce3ee,#35445e)"
      const info = document.createElement("div")
      info.setAttribute("aria-live", "polite")
      info.style.cssText = "flex:1 1 190px;font:13px/1.5 system-ui;min-width:0"
      // Overlap the descriptions so even a long selection leaves the frame height stable.
      info.style.display = "grid"
      const descriptions = entries.map(([key, node]) => {
        const description = document.createElement("div")
        description.style.cssText = "grid-area:1/1;overflow-wrap:anywhere"
        const heading = document.createElement("strong")
        heading.textContent = node.label ?? key
        const body = document.createElement("div")
        body.textContent = node.inspect ?? ""
        description.append(heading, body)
        info.append(description)
        return {key, description}
      })
      panel.append(info)
      viewport.after(panel)
      function button(parent, label, caption, click) {
        const button = document.createElement("button")
        button.type = "button"
        button.textContent = caption
        button.title = label
        button.setAttribute("aria-label", label)
        button.style.cssText = `background:color-mix(in srgb,${accent} 9%,transparent);color:${accent};border:0;border-radius:8px;cursor:pointer;padding:8px 10px;min-width:34px;font:600 13px system-ui`
        button.onclick = click
        parent.append(button)
        return button
      }
      let selected = entries[0]?.[0], zoom = 1, child
      const dialog = document.createElement("dialog")
      dialog.style.cssText = "box-sizing:border-box;width:95%;max-width:95%;max-height:92dvh;border:1px solid #8494ab66;border-radius:14px;background:light-dark(#fff,#171d29);color:inherit;padding:12px"
      container.append(dialog)
      const header = document.createElement("div")
      header.style.cssText = "display:flex;align-items:center;gap:12px;margin-bottom:10px;font:600 15px system-ui"
      const title = document.createElement("strong")
      const mount = document.createElement("div")
      button(header, labels.back, "‹ " + labels.back, () => dialog.close())
      header.append(title)
      dialog.append(header, mount)
      dialog.onclose = () => {
        if (dialog.open) return
        child?.destroy()
        child = null
        mount.replaceChildren()
      }
      const open = button(panel, labels.open, labels.open + " ↗", () => {
        const node = details.get(selected)
        player.pause()
        title.textContent = node.label ?? selected
        child?.destroy()
        mount.replaceChildren()
        dialog.showModal()
        try {
          child = render(mount, {title: title.textContent, ...node.subsystem}, labels)
        } catch (error) {
          mount.textContent = error.message
        }
      })
      if (!entries.some(([, node]) => node.subsystem)) open.remove()
      const tools = document.createElement("div")
      tools.style.cssText = "display:flex;gap:4px;margin-left:auto"
      panel.append(tools)
      let naturalWidth, maxWidth
      function scale(value) {
        if (zoom === 1 && value > 1) {
          naturalWidth = view.getBoundingClientRect().width
          viewport.style.height = viewport.clientHeight + "px"
        }
        zoom = Math.max(1, Math.min(3, value))
        if (zoom === 1) {
          viewport.style.height = ""
          viewport.style.overflowY = "hidden"
          view.style.width = ""
          view.style.maxWidth = maxWidth
        } else {
          viewport.style.overflowY = "auto"
          view.style.width = naturalWidth * zoom + "px"
          view.style.maxWidth = "none"
        }
        reset.textContent = Math.round(zoom * 100) + "%"
        minus.disabled = zoom === 1
        plus.disabled = zoom === 3
      }
      const minus = button(tools, labels.zoomOut, "−", () => scale(zoom - .25))
      const reset = button(tools, labels.reset, "100%", () => scale(1))
      const plus = button(tools, labels.zoomIn, "+", () => scale(zoom + .25))
      function select(key) {
        selected = key
        const node = details.get(key)
        for (const item of descriptions) {
          item.description.style.visibility = item.key === key ? "visible" : "hidden"
        }
        open.style.visibility = node?.subsystem ? "visible" : "hidden"
        for (const target of view.querySelectorAll("[data-node][role=button]")) {
          target.setAttribute("aria-pressed", key === target.dataset.node)
        }
      }
      const style = document.createElement("style")
      const target = `#${container.id} [data-node][role=button]`
      const active = `${target}:is(:hover,:focus-visible,[aria-pressed=true])`
      style.textContent = `${target} {cursor:pointer}
        ${target}:has(> [data-highlight]) {outline:none}
        ${active} > [data-highlight] {stroke:${accent};opacity:1}
        ${target}:focus-visible > [data-highlight] {stroke-width:3;stroke-dasharray:6 3}
        ${active}:not(:has(> [data-highlight])) {outline:2px solid ${accent};outline-offset:2px}
        #${container.id} dialog::backdrop {background:rgb(9 18 36 / .42)}
        #${container.id} button:disabled {opacity:.4;cursor:default;box-shadow:none}`
      container.append(style)
      onLayout(() => {
        maxWidth = view.style.maxWidth
        scale(1)
        if (entries.length) view.setAttribute("role", "group")
        for (const target of view.querySelectorAll("[data-node]")) {
          const key = target.dataset.node
          if (!details.has(key)) continue
          target.setAttribute("role", "button")
          target.setAttribute("tabindex", "0")
          target.setAttribute("aria-label", details.get(key).label ?? key)
          target.onclick = () => { if (getSelection().isCollapsed) select(key) }
          target.onkeydown = event => {
            if (event.key === "Enter" || event.key === " ") {
              event.preventDefault()
              select(key)
            }
          }
        }
        select(selected)
      })
      return () => {
        child?.destroy()
        dispose?.()
      }
    }
  }
}
