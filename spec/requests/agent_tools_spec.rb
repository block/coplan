require "open3"
require "rails_helper"

RSpec.describe "Agent tools", type: :request do
  # The scripts are the front door for a new agent: downloadable with
  # nothing but curl, no auth — same posture as /agent-instructions.
  describe "GET /agent-tools/:tool" do
    describe "coplan-preview" do
      def preview(*args, input: "")
        Tempfile.create("coplan-preview") do |tool|
          tool.write(response.body)
          tool.close
          Open3.capture3(RbConfig.ruby, tool.path, *args, stdin_data: input)
        end
      end

      it "downloads the host's current wrappers, JavaScript and dependencies without any plan" do
        get "/agent-tools/coplan-preview"
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/plain")
        expect(response.body).to start_with("#!/usr/bin/env ruby")
        source, _, status = preview("--source", "diagrams@1")
        expect(status).to be_success
        expect(source).to eq(Coplan::DiagramComponent::SOURCE)
        expect(preview("--source", "diagram").first).to eq(Coplan::DiagramComponent::WRAPPER)
        expect(preview("--list").first).to include("diagrams@1 #{Digest::SHA256.hexdigest(source)}")
        expect(preview("--source", "../config/routes.rb").last).not_to be_success
        allow(Coplan.configuration).to receive(:components_enabled).and_return(false)
        get "/agent-tools/coplan-preview"
        expect(response).to have_http_status(:not_found)
        expect(response.body).to be_empty
      end

      it "limits output to selected regions and their dependencies, skipping fenced examples and slide decks" do
        get "/agent-tools/coplan-preview"
        draft = <<~'MD'
          Private prose

          ```markdown
          ::: {.component #example type="not-installed"}

          :::
          ```

          ::: {.presentation}

          ```markdown
          ::: {.component #example-in-slide}

          :::
          ```

          ::: {.component #in-slide type="not-installed"}

          :::

          ::: {.component #sample type="diagram"}

          const example = `
          ~~~
          `
          diagram({nodes:{a:"<script>hi</script>"}})

          :::

          ::: {.component #other}

          root.append("ignored")

          :::
        MD
        check, _, status = preview("--check", "-", input: draft)
        expect(status).to be_success
        expect(check.lines.length).to eq(2)
        expect(check).to include("diagram-drawing")
        html, _, status = preview("--id", "sample", "-", input: draft)
        expect(status).to be_success
        expect(html).to include("\\u003cscript>", "diagram-drawing", "allow-scripts")
        expect(html).not_to include("Private prose", "ignored", "diagram-explore", "<script>hi", "allow-same-origin")
        expect(preview("--id", "missing", "-", input: draft).last).not_to be_success
      end

      it "reports broken markers and imports with their Markdown line" do
        get "/agent-tools/coplan-preview"
        {
          'type="missing"' => "Unknown component type",
          'uses="missing@2"' => "Unknown JavaScript module",
          'type="diagram" type="diagram"' => "duplicate attribute",
          'typo="demo"' => "invalid component marker"
        }.each do |attribute, issue|
          _, error, status = preview("--check", "-", input: "# Draft\n\n::: {.component #{attribute}}\n\n:::\n")
          expect(status).not_to be_success
          expect(error).to include("Line 3", issue)
        end
        expect(preview("--check", "-", input: "::: {.component}\n\n").last).not_to be_success
      end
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
