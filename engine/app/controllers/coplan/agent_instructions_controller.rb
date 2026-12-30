require "shellwords"

module Coplan
  # Serves the agent instructions: a short primer at /agent-instructions,
  # plus topic guides at /agent-instructions/<guide> that agents fetch only
  # when a task needs them. The split keeps every agent's first read small —
  # most never need the live-session protocol or the slide-deck rules.
  #
  # Two audiences:
  #
  # * **Agents and CLIs** (curl, HTTP libraries, coding agents) fetch raw
  #   Markdown. Every API response points at the primer via the
  #   `X-Agent-Instructions` header, so the raw behavior is load-bearing: any
  #   client that does not explicitly ask for HTML gets `text/markdown`.
  # * **Humans in a browser** who land on the primer go to the short setup
  #   page; they should not have to read the API reference themselves. The
  #   rendered primer lives at /_/agent/instructions, and guides render as
  #   HTML in place so links from it stay browsable.
  #
  # For the primer and guides, we only serve HTML when the
  # Accept header *leads* with `text/html`, which is exactly what every
  # browser sends (`Accept: text/html,application/xhtml+xml,…`) and what
  # Turbo Drive sends on navigation (`Accept: text/html, application/xhtml+xml`).
  # curl's default `Accept: */*`, an absent Accept header, or
  # `Accept: text/markdown` all fall through to raw Markdown. An explicit
  # suffix wins: `.md` serves raw Markdown, and `.html` serves HTML (the setup
  # page, for the primer).
  # The separate reference defaults to HTML. Its `.md` URL serves the raw primer.
  class AgentInstructionsController < ApplicationController
    skip_before_action :authenticate_coplan_user!
    before_action :prepare_instructions

    # URL segment => template under agent_instructions/guides/. The primer
    # links every entry; a spec holds it to that.
    GUIDES = {
      "connecting" => "connecting",
      "markdown" => "markdown",
      "presentations" => "presentations",
      "embeds" => "embeds",
      "components" => "components",
      "components/preview" => "components_preview",
      **DiagramComponent::GUIDES.index_with { |guide| guide.tr("/", "_") },
      "creating" => "creating",
      "editing" => "editing",
      "comments" => "comments",
      "live" => "live",
      "live/claude-code" => "live_claude_code",
      "live/amp" => "live_amp",
      "live/codex" => "live_codex",
      "live/hosted" => "live_hosted",
      "live/bridge" => "live_bridge",
      "organizing" => "organizing",
      "api" => "api"
    }.freeze

    def show
      return redirect_to(agent_setup_path) if prefers_html?

      render_primer_markdown
    end

    def reference
      return render_primer_markdown if params[:format] == "md"

      resolve_viewer
      @instructions_markdown = render_to_string(:show, formats: [ :text ], layout: false)
      render :reference, formats: [ :html ]
    end

    def guide
      key = params[:guide].to_s
      template = GUIDES[key]
      if key == "components"
        catalog = Coplan.configuration.component_catalog
        @component_references = catalog.references.compact.select { |_, guide| @diagram_guides.include?(guide) }
      elsif DiagramComponent::GUIDES.include?(key)
        template = nil unless @diagram_guides.include?(key)
      end
      unless template && (!%w[components components/preview].include?(key) || Coplan.configuration.components_enabled)
        return render plain: "# Unknown guide\n\nThe guide list is at #{@base}/agent-instructions\n",
          status: :not_found, content_type: "text/markdown"
      end

      template = "coplan/agent_instructions/guides/#{template}"
      if prefers_html?
        resolve_viewer
        @instructions_url = coplan.agent_instructions_guide_url(guide: params[:guide])
        @raw_path = coplan.agent_instructions_guide_path(guide: params[:guide], format: :md)
        @instructions_markdown = render_to_string(template, formats: [ :text ], layout: false)
        render :guide, formats: [ :html ]
      else
        render template, layout: false, content_type: "text/markdown", formats: [ :text ]
      end
    end

    private

    def render_primer_markdown
      render :show, layout: false, content_type: "text/markdown", formats: [ :text ]
    end

    def prepare_instructions
      @diagram_guides = DiagramComponent::GUIDES.select do |guide|
        Coplan.configuration.components_enabled && DiagramComponent.available?(Coplan.configuration.component_catalog, guide)
      end
      @auth_instructions = Coplan.configuration.agent_auth_instructions
      @curl = Coplan.configuration.agent_curl_prefix
      @request_auth_available = Coplan.configuration.api_authenticate.present?
      @mint_curl = Coplan.configuration.agent_mint_curl_prefix.presence ||
        (@request_auth_available ? "curl -s" : @curl)
      # Includes the engine's mount point — host apps may mount Coplan under
      # a prefix (e.g. /coplan), and request.base_url alone would point every
      # curl example at the wrong path. root_path here is the engine's, which
      # carries the request's SCRIPT_NAME.
      @base = "#{request.base_url}#{root_path.chomp("/")}"
      @plan_types = PlanType.order(:name)
      @create_example_json = create_example_json
    end

    # The pages are public, but signed-in visitors should still see their
    # normal nav chrome (search, inbox, sign-out) in the shared layout —
    # same optional-resolve approach as WelcomeController.
    def resolve_viewer
      @current_coplan_user = Coplan::Authentication.user_from_request(request)
      Coplan::Current.user = current_user
    end

    # The Create Plan curl example, with a real configured plan type so
    # agents copy an instance-accurate command. Names are admin-controlled
    # free text, so the payload is JSON-serialized (never hand-interpolated)
    # and single quotes are escaped for the surrounding shell quoting.
    def create_example_json
      example_type = @plan_types.reject { |t| t.name.casecmp?(PlanType::GENERAL_NAME) }.first
      JSON.generate(
        {
          content: "# My Plan\n\n## Summary\n\nContent following the type template.",
          plan_type: example_type&.name || "general",
          folder_path: "Team EBT/Q3"
        },
        space: " "
      ).gsub("'", "'\\\\''")
    end

    def prefers_html?
      return true if params[:format] == "html"
      return false if params[:format].present?

      # Intentionally a string check on the raw header rather than
      # `request.format`/`request.accepts`: Rails maps curl's `*/*` to HTML,
      # which would break every agent that follows X-Agent-Instructions here.
      # Requiring the header to lead with text/html matches browsers exactly
      # and nothing else.
      request.headers["Accept"].to_s.strip.start_with?("text/html")
    end
  end
end
