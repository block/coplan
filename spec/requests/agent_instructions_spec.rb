require "rails_helper"

RSpec.describe "Agent Instructions", type: :request do
  # These examples configure their own catalog. Seeded reference data must
  # not determine their fixtures or the order in which they pass.
  before { Coplan::PlanType.delete_all }

  describe "GET /agent-instructions" do
    it "returns markdown content" do
      get agent_instructions_path
      expect(response).to have_http_status(:success)
      expect(response.content_type).to include("text/markdown")
      expect(response.body).to include("# Coplan for Agents")
    end

    it "covers the basics every agent needs, in order" do
      get agent_instructions_path
      body = response.body

      steps = [ "## 1. Mint a session token", "## 2. Read a plan", "## 3. Edit a plan",
                "## 4. Answer comments", "## 5. Create a plan" ]
      positions = steps.map { |step| body.index(step) }
      expect(positions).to all(be_present)
      expect(positions).to eq(positions.sort)
      expect(body).to include("/api/v1/tokens")
      expect(body).to include("human_edit_pending")
    end

    it "links every topic guide, and nothing it doesn't serve" do
      get agent_instructions_path

      linked = response.body.scan(%r{http://www\.example\.com/agent-instructions/([a-z/-]+)}).flatten.uniq
      expect(linked).to match_array(Coplan::AgentInstructionsController::GUIDES.keys)
    end

    it "only advertises interactive components when enabled" do
      allow(Coplan.configuration).to receive(:components_enabled).and_return(false)
      [ agent_instructions_path, agent_instructions_guide_path(guide: "markdown"),
        agent_instructions_guide_path(guide: "comments") ].each do |path|
        get path
        expect(response.body).not_to include("agent-instructions/components", "component_snapshot", "Interactive JavaScript components",
          "/agent-instructions/diagrams", "Diagram Script")
      end
      [ :md, :html ].each do |format|
        get agent_instructions_guide_path(guide: "components", format: format)
        expect(response).to have_http_status(:not_found)
      end
    end

    it "helps authors choose a diagram before they copy an example" do
      get agent_instructions_path
      rules = response.body.split("## Writing rules").last.split("## Guides").first
      expect(rules).to include("Mermaid", "Diagram Script", "/agent-instructions/diagrams/script")

      get agent_instructions_guide_path(guide: "markdown")
      components, diagrams = response.body.split("## Diagrams", 2)
      expect(components).to include("## Interactive JavaScript components", "plain JavaScript", "/agent-instructions/components",
        "/agent-instructions/diagrams", "/agent-instructions/components/preview")
      expect(diagrams).to include("Keep an existing diagram", "a node or an edge", "```mermaid")

      get agent_instructions_guide_path(guide: "diagrams")
      advice, example = response.body.split("````markdown", 2)
      expect(advice).to include("Start with [Diagram Script]", "`flow`", "`sequence`", "`radial`")
      expect(example.lines.second).to include('type="diagram"', 'uses="diagram-script@1"')
      expect(example).to include("diagram(sequence(", "`scenarios`", "`choices`", "missing interaction")
    end

    it "falls back to the core diagram API when the host replaces Diagram Script" do
      catalog = Coplan::ComponentCatalog.new
      Coplan::DiagramComponent.install(catalog)
      catalog.library("diagram-script@1", source: "export const version = 2", example: "version")
      allow(Coplan.configuration).to receive(:component_catalog).and_return(catalog)

      [ agent_instructions_path, agent_instructions_guide_path(guide: "markdown"),
        agent_instructions_guide_path(guide: "diagrams") ].each do |path|
        get path
        expect(response.body).to include("/agent-instructions/diagrams")
        expect(response.body).not_to include("Diagram Script", "diagram-script@1", "/agent-instructions/diagrams/script")
      end
      expect(response.body).to include('type="diagram"', "diagram({")
      get agent_instructions_guide_path(guide: "diagrams/script")
      expect(response).to have_http_status(:not_found)
    end

    it "points component and diagram authors to an offline preview only on enabled hosts" do
      %w[components diagrams api].each do |guide|
        get agent_instructions_guide_path(guide:)
        expect(response.body).to include("/agent-instructions/components/preview")
      end
      get agent_instructions_guide_path(guide: "components/preview")
      expect(response.body).to include("/agent-tools/components.js?type=diagram&uses=diagram-script@1", "Coplan.run", "browser console")
      expect(response.body).to include("/agent-tools/button.html", "/agent-tools/payment-retry.html", 'crossorigin="anonymous"')
      expect(response.body).not_to include("coplan-preview", "plan.md", "selenium", "ruby")
      allow(Coplan.configuration).to receive(:component_catalog).and_return(Coplan::ComponentCatalog.new)
      get agent_instructions_guide_path(guide: "components/preview")
      expect(response.body).to include("/agent-tools/button.html", "/agent-tools/components.js")
      expect(response.body).not_to include("payment-retry.html", "diagram-script@1")
      allow(Coplan.configuration).to receive(:components_enabled).and_return(false)
      get agent_instructions_guide_path(guide: "components/preview")
      expect(response).to have_http_status(:not_found)
      get agent_instructions_guide_path(guide: "api")
      expect(response.body).not_to include("/agent-tools/components.js")
    end

    it "links the installed modules without embedding their API or source in the component guide" do
      get agent_instructions_guide_path(guide: "components")
      expect(response.body.split("::: {.component}").first).to include("Available component types", "installed modules")
      expect(response.body).to include("/agent-instructions/diagrams)", "diagrams@1", "diagram-models@1", "/agent-instructions/diagrams/states)")
      expect(response.body).not_to include("## Technical diagrams", "Diagram Script", "diagram-drawing", "diagram-layouts", "diagram-playback",
        Coplan::DiagramComponent::SOURCE, Coplan::DiagramComponent::EXAMPLE, "diagram({")
    end

    it "serves the core and each topic independently in Markdown and HTML" do
      Coplan::DiagramComponent::GUIDES.each do |guide|
        get agent_instructions_guide_path(guide:, format: :md)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('type="diagram"', "diagram(")
        heading = response.body.lines.first.delete_prefix("# ").strip
        if guide == "diagrams"
          expect(response.body).to include('layout: "trace"', 'layout: "sequence"', 'layout: "radial"', "seek(index)", "Object.keys(icons)", "draw({")
        end
        get agent_instructions_guide_path(guide:, format: :html)
        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).css("h1").map { |h| h.text.strip }).to include(heading)
      end
    end

    it "does not advertise unavailable guides after a host override or when execution is disabled" do
      catalog = Coplan::ComponentCatalog.new
      Coplan::DiagramComponent.install(catalog)
      allow(Coplan.configuration).to receive(:component_catalog).and_return(catalog)
      catalog.library("diagram-states@1", source: "export const version = 2", example: "version")
      get agent_instructions_guide_path(guide: "diagrams")
      expect(response.body).not_to include("/agent-instructions/diagrams/states")
      get agent_instructions_guide_path(guide: "diagrams/states")
      expect(response).to have_http_status(:not_found)
      catalog.type("diagram", source: "", bindings: [], example: "root.append(1)")
      get agent_instructions_guide_path(guide: "components")
      expect(response.body).to include("root.append(1)")
      expect(response.body).not_to include("/agent-instructions/diagrams")
      get agent_instructions_path
      expect(response.body).not_to include("/agent-instructions/diagrams")
      get agent_instructions_guide_path(guide: "markdown")
      expect(response.body).to include("```mermaid")
      expect(response.body).not_to include("/agent-instructions/diagrams", "Diagram Script")
      get agent_instructions_guide_path(guide: "diagrams")
      expect(response).to have_http_status(:not_found)
      Coplan::DiagramComponent.install(catalog)
      allow(Coplan.configuration).to receive(:components_enabled).and_return(false)
      Coplan::DiagramComponent::GUIDES.each do |guide|
        get agent_instructions_guide_path(guide:)
        expect(response).to have_http_status(:not_found)
      end
    end

    it "lists registered types, their bindings, and importable modules after the plain JavaScript example" do
      catalog = Coplan::ComponentCatalog.new
      catalog.library("plot@2", source: "export const scale = 2", example: "scale")
      guidance = "Draw a series with plot.draw().\n# Keep ```` as text"
      catalog.type("chart", source: "", bindings: [ "plot" ], uses: [ "plot@2" ], example: "plot.draw()", guide: guidance)
      allow(Coplan.configuration).to receive(:component_catalog).and_return(catalog)
      get agent_instructions_guide_path(guide: "components")
      body = response.body
      expect(body).not_to include("## Technical diagrams", "diagrams@1")
      expect(body).to include("Chart quick guide", "`````text\n#{guidance}\n`````", Coplan::ComponentCatalog::BASE_EXAMPLE)
      expect(body.index("::: {.component}")).to be < body.index('::: {.component type="chart"}')
      expect(body).to include("| `chart` | `root`, `plot` | `plot@2` |", '| `plot@2` | `"plot"` |')
      get agent_instructions_guide_path(guide: "components", format: :html)
      expect(Nokogiri::HTML(response.body).css("pre code").map(&:text).map(&:strip)).to include(guidance)
    end

    it "keeps the long-lived token when minting fails" do
      get agent_instructions_path

      expect(response.body).to include(%q{jq -er '.token // error(.error // "mint failed")') && TOKEN=$SESSION})
      expect(response.body).not_to include("jq -r .token)")
    end

    it "documents URL resolution in the primer and API reference" do
      get agent_instructions_path
      expect(response.body).to include('/api/v1/plans/resolve')
      get agent_instructions_guide_path(guide: "api")
      expect(response.body).to include('/api/v1/plans/resolve?url=')
      expect(response.body).to include('This does not record a content read')
    end

    it "declares identity once through the session token" do
      get agent_instructions_path

      expect(response.body).to include("You declare who you are once, here.")
      expect(response.body).to include("Do not send `agent_name` or other attribution fields on later calls")
      expect(response.body).to include(%("harness": "claude-code"))
    end

    it "only sets up live sessions where something can wake the agent" do
      get agent_instructions_path
      body = response.body

      expect(body).to include("## 6. Stay for feedback")
      expect(body).to include("Show yourself as present only if something can wake you.")
      expect(body).to include("Do not run a wait in the foreground unless your principal asked you to watch the plan.")
      expect(body).to include("An environment name is a hint, not proof.")
      expect(body).not_to include("coplan-bridge --acp")
    end

    it "sets writing-style ground rules with a type-level override" do
      get agent_instructions_path

      expect(response.body).to include("## Writing rules")
      expect(response.body).to include("Do not write metadata in the body.")
      expect(response.body).to include("the type wins")
      expect(response.body).to include("Write like a runbook, not a keynote.")
    end

    it "walks agents through folder, type, and template before creating" do
      get agent_instructions_path

      expect(response.body).to include("/api/v1/library")
      expect(response.body).to include("/api/v1/plan_types")
      expect(response.body).to include("template_content")
      expect(response.body).to include('"folder_path"')
    end

    it "uses a real configured type (not General) in the create example" do
      create(:plan_type, name: "General", description: "Catch-all")
      create(:plan_type, name: "Design Doc", description: "For design documents")

      get agent_instructions_path

      expect(response.body).to include('"plan_type": "Design Doc"')
    end

    # Type names are admin-controlled free text; the example must survive a
    # name that would break JSON quoting or the surrounding shell quoting.
    it "keeps the create example valid for hostile plan type names" do
      create(:plan_type, name: %q(Bob's "Special" Doc))

      get agent_instructions_path

      # JSON-escaped double quotes, shell-escaped single quote.
      expect(response.body).to include('\"Special\"')
      expect(response.body).to include(%q(Bob'\''s))
    end

    it "uses request authentication for the first token mint when the host provides it" do
      allow(Coplan.configuration).to receive(:api_authenticate).and_return(->(_request) { nil })

      get agent_instructions_path

      mint_example = response.body[/^SESSION=\$\(.*?&& TOKEN=\$SESSION$/m]
      expect(response.body).to include("you do not need a token from Settings")
      expect(mint_example).to include("curl -s -X POST")
      expect(mint_example).not_to include("Authorization: Bearer")
      expect(response.body).to include("run the mint command again")
      expect(response.body).not_to include("load the long-lived token")
    end

    it "uses the host's authenticated mint command when configured" do
      allow(Coplan.configuration).to receive(:api_authenticate).and_return(->(_request) { nil })
      allow(Coplan.configuration).to receive(:agent_mint_curl_prefix).and_return("sq curl -s")

      get agent_instructions_path
      expect(response.body).to include("SESSION=$(sq curl -s -X POST")

      get agent_instructions_guide_path(guide: "live/bridge")
      expect(response.body).to include("COPLAN_TOKEN=$(sq curl -s -X POST \\\n  -H \"Content-Type: application/json\"")
      expect(response.body).not_to include("credentials.json")
    end

    it "includes the host's auth instructions" do
      get agent_instructions_path
      expect(response.body).to include(Coplan.configuration.agent_auth_instructions.lines.first.strip)
    end

    it "builds example URLs from the request base (root mount)" do
      get agent_instructions_path
      expect(response.body).to include("http://www.example.com/api/v1/plans")
      expect(response.body).not_to include("example.com//api")
    end

    it "includes the engine mount prefix in example URLs" do
      # Host apps may mount the engine under a prefix (HOST_APP_GUIDE
      # documents mount at "/coplan"); examples must include it or agents
      # 404 on their first read.
      get agent_instructions_path, env: { "SCRIPT_NAME" => "/coplan" }
      expect(response.body).to include("http://www.example.com/coplan/api/v1/plans")
      expect(response.body).to include("http://www.example.com/coplan/agent-instructions/editing")
    end
  end

  describe "GET /agent-instructions/:guide" do
    Coplan::AgentInstructionsController::GUIDES.each_key do |guide|
      it "serves the #{guide} guide as markdown" do
        get agent_instructions_guide_path(guide: guide)

        expect(response).to have_http_status(:success)
        expect(response.content_type).to include("text/markdown")
        expect(response.body).to start_with("# ")
        expect(response.body).not_to include("http://www.example.com//")
      end
    end

    it "404s an unknown guide with a pointer back to the primer" do
      get agent_instructions_guide_path(guide: "nope")

      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("http://www.example.com/agent-instructions")
    end

    it "keeps the organizing guide at its published path" do
      get agent_instructions_organizing_path

      expect(response).to have_http_status(:success)
      expect(response.body).to include("# Organizing a Library")
      expect(response.body).to include("up to #{Coplan::Folder::MAX_DEPTH} levels deep")
    end

    describe "comments" do
      it "uses the open/resolved lifecycle" do
        get agent_instructions_guide_path(guide: "comments")
        threads, reviews = response.body.split("## Review requests and decisions", 2)

        expect(threads).to include("A thread is `open` until someone resolves it.")
        expect(threads).not_to match(/pending|todo|discard|dismiss/)
        expect(reviews).to include("does not withdraw pending reviews")
      end
    end

    describe "editing" do
      it "describes section dots without the removed banner or Dismiss action" do
        get agent_instructions_guide_path(guide: "editing")

        expect(response.body).to include("Dots clear after a short reading pause", "There is no update banner.")
        expect(response.body).not_to match(/dismiss/i)
      end

      it "explains the edit lock that blocks every write" do
        get agent_instructions_guide_path(guide: "editing")
        expect(response.body).to include(%("code": "edit_locked"))
        expect(response.body).to include("including content replacement and operations")
      end
    end

    describe "creating" do
      it "lists plan types with template markers" do
        create(:plan_type, name: "RFC", description: "For proposals", template_content: "# RFC")
        create(:plan_type, name: "Bare", template_content: nil)

        get agent_instructions_guide_path(guide: "creating")
        body = response.body

        expect(body).to include("## Plan types")
        expect(body).to match(/`RFC` \| For proposals \| yes — fetch and follow it/)
        expect(body).to match(/`Bare` .*\| — \|/)
        expect(body.index("`Bare`")).to be < body.index("`RFC`")
      end

      it "advertises the configured folder depth" do
        get agent_instructions_guide_path(guide: "creating")
        expect(response.body).to include("up to #{Coplan::Folder::MAX_DEPTH} levels deep")
      end

      it "says so when no plan types are configured" do
        get agent_instructions_guide_path(guide: "creating")
        expect(response.body).to include("No plan types are currently configured")
      end
    end

    describe "markdown" do
      it "covers diagrams, tables, and the three kinds of links" do
        get agent_instructions_guide_path(guide: "markdown")
        body = response.body

        expect(body).to include("```mermaid")
        expect(body).to include("## Tables")
        expect(body).to include("[§3.1](#section-3-1)")
        expect(body).to include("[^queue-depth]")
        expect(body).to include("Each selection is a hand edit.")
      end
    end

    describe "presentations" do
      it "documents inline deck regions, not a deck plan type" do
        get agent_instructions_guide_path(guide: "presentations")
        body = response.body

        expect(body).to include("::: {.presentation #q3-review theme=\"coplan\"}")
        expect(body).to include("Outside a region, `---` is a horizontal rule.")
        expect(body).not_to include("behavior")
      end
    end

    describe "live" do
      it "gives Amp a wake that works between turns" do
        get agent_instructions_guide_path(guide: "live/amp")
        expect(response.body).to include("coplan-bridge --adapter amp --session")
        expect(response.body).to include("events?wait=0")
      end

      it "gives Codex desktop a scheduled follow-up instead of a held connection" do
        get agent_instructions_guide_path(guide: "live/codex")
        expect(response.body).to include("scheduled follow-up")
        expect(response.body).to include("Do not hold a request open between runs.")
      end

      it "keeps ACP agents out of attachment" do
        get agent_instructions_guide_path(guide: "live/bridge")
        expect(response.body).to include("It is not the conversation that wrote the plan")
        expect(response.body.index("--adapter claude")).to be < response.body.index("--acp")
      end

      it "never sends per-request agent names" do
        %w[live live/claude-code live/amp live/codex live/hosted].each do |guide|
          get agent_instructions_guide_path(guide: guide)
          expect(response.body).not_to include(%("agent_name":)), guide
        end
      end

      it "documents the authority contract" do
        get agent_instructions_guide_path(guide: "live")
        expect(response.body).to include(%(authority: "principal"))
        expect(response.body).to include(%(authority: "collaborator"))
      end
    end
  end

  describe "content negotiation" do
    # What Chrome/Firefox/Safari actually send.
    let(:browser_accept) { "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8" }

    context "non-browser clients (agents, curl)" do
      it "serves raw markdown for curl's default Accept: */*" do
        get agent_instructions_path, headers: { "Accept" => "*/*" }

        expect(response).to have_http_status(:success)
        expect(response.content_type).to include("text/markdown")
        expect(response.body).to include("# Coplan for Agents")
        expect(response.body).not_to include("<html")
      end

      it "serves raw markdown for Accept: text/markdown" do
        get agent_instructions_path, headers: { "Accept" => "text/markdown" }

        expect(response.content_type).to include("text/markdown")
        expect(response.body).to include("# Coplan for Agents")
      end

      it "serves byte-identical markdown regardless of non-HTML Accept header" do
        get agent_instructions_path
        baseline = response.body

        get agent_instructions_path, headers: { "Accept" => "*/*" }
        expect(response.body).to eq(baseline)

        get agent_instructions_path, headers: { "Accept" => "text/markdown" }
        expect(response.body).to eq(baseline)
      end
    end

    context "browsers (Accept header includes text/html)" do
      it "redirects the primer to the human setup page" do
        get agent_instructions_path, headers: { "Accept" => browser_accept }

        expect(response).to redirect_to(agent_setup_path)
      end

      it "keeps the engine mount point in the redirect" do
        get agent_instructions_path, headers: { "Accept" => browser_accept }, env: { "SCRIPT_NAME" => "/coplan" }

        expect(response).to redirect_to("/coplan/_/agent/setup")
      end

      it "still serves raw markdown at .md even when the client accepts HTML" do
        get agent_instructions_path(format: :md), headers: { "Accept" => browser_accept }

        expect(response.content_type).to include("text/markdown")
        expect(response.body).to include("# Coplan for Agents")
        expect(response.body).not_to include("<html")
      end

      it "redirects .html to setup regardless of the Accept header" do
        get agent_instructions_path(format: :html), headers: { "Accept" => "*/*" }

        expect(response).to redirect_to(agent_setup_path)
      end

      it "renders guides as HTML, so links from the reference page stay browsable" do
        get agent_instructions_guide_path(guide: "live/claude-code"), headers: { "Accept" => browser_accept }

        expect(response.content_type).to include("text/html")
        expect(response.body).to include("<title>Live Sessions in Claude Code — Coplan</title>")
        expect(response.body).to include("markdown-rendered")
        expect(response.body).to include(%(href="#{agent_instructions_reference_path}"))
        expect(response.body).to include("/agent-instructions/live/claude-code.md")
        expect(response.body).to include(%(data-coplan--clipboard-text-value="http://www.example.com/agent-instructions/live/claude-code"))
      end

      it "renders the signed-in nav chrome on guide pages" do
        user = create(:coplan_user, name: "Naveen Chrome")
        sign_in_as(user)

        get agent_instructions_guide_path(guide: "editing"), headers: { "Accept" => browser_accept }

        expect(response.body).to include("Naveen Chrome")
      end
    end
  end

  describe "GET /_/agent/instructions" do
    it "shows the primer as a separate human-readable page" do
      get agent_instructions_reference_path

      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
      expect(response.body).to include("Agent instructions")
      expect(response.body).to include("Coplan for Agents")
      expect(response.body).to include(%(href="#{agent_setup_path}"))
    end

    it "serves the raw primer for .md even with a browser Accept header" do
      get agent_instructions_path, headers: { "Accept" => "text/markdown" }
      primer = response.body

      get agent_instructions_reference_path(format: :md), headers: { "Accept" => "text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.body).to start_with("# Coplan for Agents\n")
      expect(response.body).to eq(primer)
    end

    it "renders with host request authentication and configured plan types" do
      allow(Coplan.configuration).to receive(:api_authenticate).and_return(->(_request) { nil })
      create(:plan_type, name: "Design Doc", description: "For design documents")

      get agent_instructions_reference_path, headers: { "Accept" => "text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("you do not need a token from Settings")
      expect(response.body).to include("Design Doc")
    end

    it "renders when the engine is mounted under a prefix" do
      get agent_instructions_reference_path, env: { "SCRIPT_NAME" => "/coplan" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("http://www.example.com/coplan/api/v1/plans")
    end
  end
end
