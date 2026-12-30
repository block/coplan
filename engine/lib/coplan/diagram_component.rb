module Coplan
  module DiagramComponent
    ROOT = File.join(__dir__, "components").freeze
    # Browser modules served from files use relative imports. Inside a sandbox
    # blob, the same dependencies resolve through the revision's import map.
    def self.source(file)
      File.read(File.join(ROOT, file)).gsub(%r{from "\./(?:diagrams/)?(drawing|layouts|playback)\.js"}) do
        %(from "diagram-#{Regexp.last_match(1)}")
      end
    end

    SOURCE = source("diagrams.js").freeze
    MODULES = %w[script architecture states explore models].freeze
    GUIDES = [ "diagrams", "diagrams/playback", *MODULES.map { |name| "diagrams/#{name}" } ].freeze

    def self.available?(catalog, guide)
      return false unless catalog.built_in_diagram?
      return true if guide == "diagrams" || guide == "diagrams/playback"

      catalog.references["diagram-#{guide.delete_prefix('diagrams/')}@1"] == guide
    end

    WRAPPER = <<~JS.freeze
      import { render, icon, icons } from "diagrams"
      export function setup({ root, title, messages }) {
        const diagram = spec => render(root, { title, ...spec }, messages?.diagram)
        return { diagram, icon, icons }
      }
    JS
    EXAMPLE = <<~JS.chomp.freeze
      diagram({
        animate: true,
        nodes: {
          client: { label: "Client", icon: "device" },
          api: { label: "API", icon: "gateway", color: "violet" },
          db: { label: "Store", icon: "database", color: "teal" }
        },
        edges: [["client", "api", "GET"], ["api", "db", "Read"]]
      })
    JS

    def self.install(catalog)
      %w[drawing layouts playback].each do |name|
        catalog.library("diagram-#{name}@1", source: source("diagrams/#{name}.js"), internal: true,
          uses: name == "drawing" ? [] : [ "diagram-drawing@1" ], example: "")
      end
      MODULES.each do |name|
        catalog.library("diagram-#{name}@1", source: source("diagrams/#{name}.js"), reference: "diagrams/#{name}",
          example: %(const helpers = await import("diagram-#{name}")))
      end
      catalog.library("diagrams@1", source: SOURCE, reference: "diagrams",
        uses: %w[diagram-drawing@1 diagram-layouts@1 diagram-playback@1],
        example: "const { render } = await import(\"diagrams\")\n" + EXAMPLE.sub("diagram({", "render(root, {"))
      catalog.type("diagram", source: WRAPPER, bindings: %w[diagram icon icons],
        uses: [ "diagrams@1" ], example: EXAMPLE, reference: "diagrams")
    end
  end
end
