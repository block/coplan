// Load this classic script once, before any module scripts on the local page.
window.Coplan = (({ libraries, wrapper, css }) => {
  // The frame normally gets these colors from the host. Use the standard
  // Coplan palette locally and let the author override it on the root.
  const style = document.createElement("style")
  style.textContent = css + `
    :where([data-coplan-root]) {
      color-scheme: light dark;
      --coplan-text: light-dark(#1a1a1a, #e5eefc);
      --coplan-text-muted: light-dark(#646b78, #99a7bf);
      --coplan-surface: light-dark(#ffffff, #152033);
      --coplan-surface-muted: light-dark(#f9fafb, #111a2b);
      --coplan-border: light-dark(#e5e7eb, #243145);
      --coplan-primary: light-dark(#2563eb, #60a5fa);
      background: var(--coplan-surface);
    }
  `
  document.head.append(style)

  const moduleURL = source => URL.createObjectURL(new Blob([source], { type: "text/javascript" }))
  const imports = Object.fromEntries(Object.entries(libraries).map(([name, source]) => [name, moduleURL(source)]))
  const map = document.createElement("script")
  map.type = "importmap"
  map.textContent = JSON.stringify({ imports })
  document.head.append(map)

  const typeURL = wrapper && moduleURL(wrapper.source)
  return {
    async run(root, component, title = document.title) {
      root.setAttribute("data-coplan-root", "")
      const type = typeURL && await import(typeURL)
      const context = { ...await type?.setup?.({ root, title }), root }
      const bindings = Object.fromEntries((wrapper?.bindings || []).map(name => [name, context[name]]))
      await component({ ...bindings, root })
      await type?.mount?.(context)
    }
  }
})(/* COPLAN_MODULES */)
