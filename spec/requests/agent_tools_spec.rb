require "rails_helper"

RSpec.describe "Agent tools", type: :request do
  # The scripts are the front door for a new agent: downloadable with
  # nothing but curl, no auth — same posture as /agent-instructions.
  describe "GET /agent-tools/:tool" do
    describe "components.js" do
      before { allow(Coplan::AgentToolsController).to receive(:allow_forgery_protection).and_return(true) }

      it "downloads only the selected host code and transitive imports" do
        get "/agent-tools/components.js", params: { type: "diagram", uses: "diagram-script@1 diagram-explore@1" },
          headers: { "Origin" => "https://docs.example.org" }
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/javascript")
        expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
        expect(response.headers["Cross-Origin-Resource-Policy"]).to eq("cross-origin")
        expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
        expect(response.headers["Set-Cookie"]).to be_nil
        expect(response.body).to include("window.Coplan")
        data = JSON.parse(response.body.partition("\n})(").last.delete_suffix(")\n"))
        expect(data.fetch("wrapper").fetch("source")).to eq(Coplan::DiagramComponent::WRAPPER)
        expect(data.fetch("libraries").keys).to match_array(%w[diagrams diagram-drawing diagram-layouts diagram-playback diagram-script diagram-explore])
        expect(data.dig("libraries", "diagrams")).to eq(Coplan::DiagramComponent::SOURCE)
      end

      it "handles Base, disabled execution, malformed parameters and missing or conflicting modules" do
        get "/agent-tools/components.js"
        expect(response.body).to include('"libraries":{}', '"wrapper":null')
        get "/agent-tools/components.js?uses%5B%5D=diagram-script@1"
        expect(response).to have_http_status(:bad_request)
        expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
        get "/agent-tools/components.js", params: { type: "unknown" }
        expect(response.status).to eq(422)
        expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
        expect(response.media_type).to eq("text/plain")
        expect(response.body).to include("unknown")
        get "/agent-tools/components.js", params: { uses: "missing@1" }
        expect(response.status).to eq(422)
        catalog = Coplan::ComponentCatalog.new
        %w[v1 v2].each { |version| catalog.library("plot@#{version}", source: "", example: "") }
        allow(Coplan.configuration).to receive(:component_catalog).and_return(catalog)
        get "/agent-tools/components.js", params: { uses: "plot@v1 plot@v2" }
        expect(response.status).to eq(422)
        allow(Coplan.configuration).to receive(:components_enabled).and_return(false)
        get "/agent-tools/components.js"
        expect(response).to have_http_status(:not_found)
        expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
        expect(response.body).to be_empty
      end
    end

    it "offers fixed HTML downloads with the diagram bundle embedded only on supported hosts" do
      get "/agent-tools/components.js", params: { type: "diagram", uses: "diagram-script@1" }
      script = response.body
      %w[button.html payment-retry.html].each do |file|
        get "/agent-tools/#{file}"
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/html")
        expect(response.headers["Content-Disposition"]).to eq(%(attachment; filename="#{file}"))
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.body).not_to include("script src=")
      end
      expect(response.body).to include("<script>#{script}</script>")

      allow(Coplan.configuration).to receive(:component_catalog).and_return(Coplan::ComponentCatalog.new)
      get "/agent-tools/payment-retry.html"
      expect(response).to have_http_status(:not_found)
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
      get "/agent-tools/button.html"
      expect(response).to have_http_status(:ok)
      allow(Coplan.configuration).to receive(:components_enabled).and_return(false)
      get "/agent-tools/button.html"
      expect(response).to have_http_status(:not_found)
    end

    it "serves the attach script" do
      get "/agent-tools/coplan-attach"

      expect(response).to have_http_status(:ok)
      expect(response.content_type).to start_with("text/plain")
      expect(response.body).to start_with("#!/usr/bin/env ruby")
      expect(response.body).to include("--once")
    end

    it "serves the session helper the attach script requires" do
      get "/agent-tools/coplan_session.rb"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("CoplanSession")
    end

    it "serves the bridge" do
      get "/agent-tools/coplan-bridge"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("--acp")
    end

    it "refuses anything off the whitelist" do
      get "/agent-tools/unknown-tool"

      expect(response).to have_http_status(:not_found)
    end

    it "never treats the tool name as a path" do
      # A bare ".." satisfies the route constraint, so it reaches the
      # controller — the whitelist is what stops it.
      get "/agent-tools/.."
      expect(response).to have_http_status(:not_found)

      # Encoded slashes knock the request out of the agent-tools route
      # entirely; the browse catchall picks it up like any garbage
      # address. All that matters is that no file leaves the server.
      get "/agent-tools/..%2F..%2Fconfig%2Froutes.rb"
      expect(response).not_to have_http_status(:ok)
      expect(response.body).not_to include("Engine.routes.draw")
    end
  end
end
