require "set"

module Coplan
  # Browser-ready ES modules. Registered source is intentionally discoverable
  # in the host's authoring guide. Keep secrets and server code out of it.
  class ComponentCatalog
    ROOT_GUIDE = "You write regular browser JavaScript here. root is the <main> element inside this component’s frame. Use root.style to change its appearance and root.append(element) to add a child.".freeze
    DOM_REFERENCE_URL = "https://developer.mozilla.org/en-US/docs/Web/API/Document_Object_Model/Introduction".freeze
    BASE_EXAMPLE = <<~JS.chomp.freeze
      root.style.backgroundColor = "var(--coplan-surface-muted)";
      root.textContent = "Hello!";
    JS

    attr_reader :libraries, :types, :references

    def initialize
      @libraries = {}
      @types = {}
      @guides = {}
      @references = {}
      @internal = Set.new
    end

    NAME = /\A[a-z][a-z0-9-]*\z/
    VERSIONED = /\A[a-z][a-z0-9-]*@[a-z0-9][a-z0-9.\-]*\z/

    def library(name, source:, example:, uses: [], internal: false, reference: nil)
      raise ArgumentError, "Expected a versioned library name" unless VERSIONED.match?(name)
      raise ArgumentError, "Invalid module dependencies" unless uses.all? { |key| VERSIONED.match?(key) }
      internal ? @internal.add(name) : @internal.delete(name)
      @references[name] = reference
      libraries[name] = entry(source, example)
      libraries[name]["uses"] = uses if uses.any?
      libraries[name]
    end

    def public_libraries
      libraries.except(*@internal)
    end

    def type(name, source:, bindings:, example:, uses: [], text_comments: true, guide: nil, reference: nil)
      raise ArgumentError, "Invalid component type" unless NAME.match?(name)
      raise ArgumentError, "Invalid type bindings" unless bindings.uniq == bindings && bindings.all? { |key| key.match?(/\A[a-zA-Z_$][\w$]*\z/) && key != "root" }
      raise ArgumentError, "Invalid type dependencies" unless uses.all? { |key| VERSIONED.match?(key) }
      raise ArgumentError, "Expected a boolean for text_comments" unless [ true, false ].include?(text_comments)
      @references[name] = reference
      @guides[name] = guide
      types[name] = entry(source, example).merge("bindings" => bindings, "uses" => uses, "text_comments" => text_comments)
    end

    # The empty key represents a component with no type attribute in Markdown.
    # Authoring help and starter code follow the host's currently installed types.
    def authoring_types
      base = {
        "label" => "Base", "bindings" => [], "uses" => [], "example" => BASE_EXAMPLE,
        "guide" => 'Set the background to a theme color as shown below, or try a CSS color such as "lavender". Use root.textContent for plain text.'
      }
      types.each_with_object({ "" => base }) do |(name, type), choices|
        choices[name] = type.slice("bindings", "uses").merge("label" => name == "base" ? "Base (host type)" : name.tr("-", " ").capitalize, "guide" => @guides[name],
          "example" => type["example"].presence || BASE_EXAMPLE)
      end
    end

    def built_in_diagram?
      types.dig("diagram", "source") == DiagramComponent::WRAPPER && libraries.dig("diagrams@1", "source") == DiagramComponent::SOURCE
    end

    # Store only entries used by this revision. A missing entry stays missing
    # when that revision is reopened after a later host configuration change.
    def snapshot(regions)
      selected = types.slice(*regions.filter_map { |region| region.attributes["type"] })
      keys = regions.flat_map { |region| region.attributes.fetch("uses", "").split } + selected.values.flat_map { |type| type.fetch("uses") }
      { "types" => selected, "libraries" => libraries.slice(*self.class.dependencies(keys, libraries)) }
    end

    def pin(regions)
      catalog = snapshot(regions)
      ComponentBundle.pin(catalog.values.flat_map(&:values))
      catalog.transform_values { |entries| entries.transform_values { |entry| entry.except("source", "example") } }
    end

    # Draft previews and older saved revisions carry inline source. New
    # revisions pin digests. Load the bundle sources together for the whole render.
    def self.sources(catalog)
      entries = catalog.values.flat_map(&:values)
      inline, pinned = entries.partition { |entry| entry.key?("source") }
      inline.to_h { |entry| entry.values_at("sha256", "source") }
        .merge(ComponentBundle.sources_for(pinned.pluck("sha256").uniq))
    end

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
      return { error: I18n.t("coplan.client.components.unknown_type", name: name) } if name && !wrapper

      keys = (attributes.fetch("uses", "").split + Array(wrapper&.fetch("uses"))).uniq
      modules = {}
      dependencies(keys, snapshot.fetch("libraries")).each do |key|
        entry = snapshot.fetch("libraries")[key]
        return { error: I18n.t("coplan.client.components.unknown_library", name: key) } unless entry
        specifier = key.split("@").first
        return { error: I18n.t("coplan.client.components.conflict", name: specifier) } if modules.key?(specifier)
        modules[specifier] = entry.fetch("sha256")
      end
      { libraries: modules, wrapper: wrapper&.slice("sha256", "bindings") }
    end

    private

    def entry(source, example)
      { "source" => source, "sha256" => Digest::SHA256.hexdigest(source), "example" => example }
    end
  end
end
