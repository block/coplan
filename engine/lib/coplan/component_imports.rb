require "set"

module Coplan
  # This resolver runs in both the Rails host and the downloadable offline tool.
  module ComponentImports
    # Walk dependencies from the same snapshot as the requesting region.
    # Old revisions have no "uses" on libraries. Missing keys still reach resolve.
    def self.dependencies(keys, libraries)
      names = keys.to_set
      queue = names.to_a
      queue.each do |key|
        Array(libraries.dig(key, "uses")).each { |child| queue << child if names.add?(child) }
      end
      queue
    end

    def self.resolve(attributes, snapshot)
      name = attributes["type"]
      wrapper = snapshot.fetch("types")[name]
      return { error: yield(:unknown_type, name) } if name && !wrapper

      keys = (attributes.fetch("uses", "").split + Array(wrapper&.fetch("uses"))).uniq
      modules = {}
      dependencies(keys, snapshot.fetch("libraries")).each do |key|
        entry = snapshot.fetch("libraries")[key]
        return { error: yield(:unknown_library, key) } unless entry
        specifier = key.split("@").first
        return { error: yield(:conflict, specifier) } if modules.key?(specifier)
        modules[specifier] = entry.fetch("sha256")
      end
      { libraries: modules, wrapper: wrapper&.slice("sha256", "bindings") }
    end
  end
end
