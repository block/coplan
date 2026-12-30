module Coplan
  # Public GET assets, independent of host authentication, sessions and plan
  # data. Only the JavaScript response may be embedded across origins.
  class ComponentAssets
    TOOLS = File.expand_path("../../agent_tools", __dir__)
    BUTTON = File.read(File.join(TOOLS, "button.html")).freeze
    RETRY = File.read(File.join(TOOLS, "payment-retry.html")).freeze
    LOADER = File.read(File.join(TOOLS, "components.js")).freeze
    SCRIPT_TAG = '<script src="./components.js"></script>'.freeze
    RETRY_PARAMS = { "type" => "diagram", "uses" => "diagram-script@1" }.freeze
    HEADERS = { "cache-control" => "no-store", "x-content-type-options" => "nosniff" }.freeze

    def self.call(env)
      return error(404) unless Coplan.configuration.components_enabled

      request = ActionDispatch::Request.new(env)
      case request.path_parameters[:tool]
      when "button.html"
        example("button.html", BUTTON)
      when "payment-retry.html"
        return error(404) unless DiagramComponent.available?(Coplan.configuration.component_catalog, "diagrams/script")

        bundle(RETRY_PARAMS) do |script|
          example("payment-retry.html", RETRY.sub(SCRIPT_TAG) { "<script>#{script}</script>" })
        end
      when "components.js"
        bundle(request.query_parameters.slice("type", "uses")) do |script|
          headers = HEADERS.merge("content-type" => "text/javascript; charset=utf-8",
            "access-control-allow-origin" => "*", "cross-origin-resource-policy" => "cross-origin")
          [ 200, headers, [ script ] ]
        end
      else
        error(404)
      end
    end

    def self.bundle(attributes)
      return error(400) unless attributes.values.all?(String)

      catalog = Coplan.configuration.component_catalog
      snapshot = { "types" => catalog.types, "libraries" => catalog.libraries }
      program = ComponentCatalog.resolve(attributes, snapshot)
      return error(422, program[:error]) if program[:error]

      sources = catalog.libraries.values.to_h { |entry| entry.values_at("sha256", "source") }
      libraries = program[:libraries].transform_values { |digest| sources.fetch(digest) }
      wrapper = catalog.types[attributes["type"]]&.slice("source", "bindings")
      data = ERB::Util.json_escape(JSON.generate(libraries:, wrapper:, css: ComponentFrame::ROOT_STYLES))
      yield LOADER.sub("/* COPLAN_MODULES */") { data }
    end

    def self.example(filename, html)
      headers = HEADERS.merge("content-type" => "text/html; charset=utf-8",
        "content-disposition" => %(attachment; filename="#{filename}"), "content-security-policy" => "sandbox; default-src 'none'")
      [ 200, headers, [ html ] ]
    end

    def self.error(status, message = "")
      [ status, HEADERS.merge("content-type" => "text/plain; charset=utf-8"), [ message ] ]
    end
  end
end
