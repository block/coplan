module Coplan
  # Serves the agent-side scripts (attach, bridge, and the session helper
  # they share) so a new agent's first encounter needs nothing but curl —
  # no repo checkout, no gem, no install step. The setup section of
  # /agent-instructions points here.
  #
  # Public for the same reason /agent-instructions is: this is the front
  # door, and the scripts themselves are not secrets — every credential
  # they use arrives via environment variables at run time.
  class AgentToolsController < ApplicationController
    skip_before_action :authenticate_coplan_user!

    TOOLS_DIR = Coplan::Engine.root.join("agent_tools")

    # Whitelist rather than glob: params must never pick a path.
    TOOLS = %w[coplan-connect coplan-attach coplan-bridge coplan_session.rb].freeze

    def show
      return component_javascript if params[:tool] == "components.js"
      return head :not_found unless TOOLS.include?(params[:tool])

      # Rendered inline rather than send_file for the same reason as the
      # service worker: the file lives inside the gem, where a reverse
      # proxy intercepting X-Sendfile can't reach it.
      render plain: TOOLS_DIR.join(params[:tool]).read, content_type: "text/plain"
    end

    private

    # A download for a local HTML page. Only registered host source enters the
    # script. The author supplies the callback in their own browser.
    def component_javascript
      response.headers["Cache-Control"] = "no-store"
      return head :not_found, content_type: "text/plain" unless Coplan.configuration.components_enabled
      return head :bad_request, content_type: "text/plain" unless params.slice(:type, :uses).values.all?(String)

      catalog = Coplan.configuration.component_catalog
      snapshot = { "types" => catalog.types, "libraries" => catalog.libraries }
      program = ComponentCatalog.resolve({ "type" => params[:type], "uses" => params.fetch(:uses, "") }, snapshot)
      return render plain: program[:error], status: :unprocessable_entity if program[:error]

      sources = catalog.libraries.values.to_h { |entry| entry.values_at("sha256", "source") }
      libraries = program[:libraries].transform_values { |digest| sources.fetch(digest) }
      wrapper = catalog.types[params[:type]]&.slice("source", "bindings")
      data = ERB::Util.json_escape(JSON.generate(libraries:, wrapper:, css: ComponentFrame::ROOT_STYLES))
      script = TOOLS_DIR.join("components.js").read.sub("/* COPLAN_MODULES */") { data }
      render plain: script, content_type: "text/plain"
    end
  end
end
