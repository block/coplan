require "rails_helper"

RSpec.describe "Toggle Checkbox", type: :request do
  let(:user) { create(:coplan_user) }
  let(:other_user) { create(:coplan_user) }
  let(:plan) { create(:plan, :considering, created_by_user: user) }

  before do
    sign_in_as(user)
    set_version_fixture(plan.current_plan_version, content_markdown: "# Tasks\n\n- [ ] Buy milk\n- [x] Write tests\n- [ ] Deploy")
  end

  describe "PATCH toggle_checkbox" do
    it "checks an unchecked checkbox and creates a new version" do
      expect {
        patch toggle_checkbox_plan_path(plan), params: {
          old_text: "- [ ] Buy milk",
          new_text: "- [x] Buy milk",
          base_revision: plan.current_revision
        }, as: :json
      }.to change(Coplan::PlanVersion, :count).by(1)

      expect(response).to have_http_status(:ok)
      data = response.parsed_body
      expect(data["revision"]).to eq(plan.current_revision + 1)

      plan.reload
      expect(plan.current_content).to include("- [x] Buy milk")
    end

    it "broadcasts the new revision after its transaction commits" do
      depth = Coplan::Plan.connection.open_transactions
      seen = []
      allow(Coplan::Broadcaster).to receive(:replace_plan_content) do |broadcast_plan|
        seen << [ broadcast_plan.current_revision, Coplan::Plan.connection.open_transactions ]
      end

      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Buy milk", new_text: "- [x] Buy milk", base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(seen).to eq([ [ plan.current_revision + 1, depth ] ])
    end

    it "unchecks a checked checkbox" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [x] Write tests",
        new_text: "- [ ] Write tests",
        base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:ok)
      plan.reload
      expect(plan.current_content).to include("- [ ] Write tests")
    end

    it "attributes the version to the current user" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Buy milk",
        new_text: "- [x] Buy milk",
        base_revision: plan.current_revision
      }, as: :json

      version = plan.reload.current_plan_version
      expect(version.actor_type).to eq("human")
      expect(version.actor_id).to eq(user.id)
      expect(version.change_summary).to eq("Toggle checkbox")
    end

    it "attributes repeated checkbox selections to the person while retaining the agent's task text" do
      agent_plan = Coplan::Plans::Create.call(title: "Agent tasks", content: "- [ ] Ship 😀\n", user: user, actor_type: "local_agent")
      5.times do |index|
        actor = index < 2 ? user : other_user
        sign_in_as(actor)
        checked = index.even?
        patch toggle_checkbox_plan_path(agent_plan), params: {
          old_text: checked ? "- [ ] Ship 😀" : "- [x] Ship 😀",
          new_text: checked ? "- [x] Ship 😀" : "- [ ] Ship 😀",
          base_revision: agent_plan.reload.current_revision
        }, as: :json
        expect(response).to have_http_status(:ok)
        snapshot = agent_plan.reload.current_plan_version.writing_provenance
        expect(snapshot.dig("summary", "counts", "unknown")).to eq(0)
        expect(snapshot.dig("summary", "counts", "ai")).to eq(19)
        marker_key = Coplan::Plans::WritingProvenance.slice(snapshot.fetch("runs"), agent_plan.current_content.index("[") + 1, agent_plan.current_content.index("[") + 2).first.last
        expect(snapshot.fetch("sources").fetch(marker_key)).to include("kind" => "human", "user_id" => actor.id, "origin_revision" => agent_plan.current_revision)
        expect(snapshot.dig("summary", "counts", "human")).to eq(checked ? 1 : 0)
      end
    end

    it "does not infer human typing when a task replacement changes more than its checkbox" do
      agent_plan = Coplan::Plans::Create.call(title: "Agent task", content: "- [ ] Original\n", user: user, actor_type: "local_agent")
      patch toggle_checkbox_plan_path(agent_plan), params: {
        old_text: "- [ ] Original", new_text: "- [x] Pasted task", base_revision: 1
      }, as: :json
      expect(response).to have_http_status(:ok)
      counts = agent_plan.reload.writing_provenance_summary.fetch("counts")
      expect(counts.fetch("human")).to eq(0)
      expect(counts.fetch("unknown")).to be_positive
    end

    it "returns 409 on stale base_revision" do
      stale_revision = plan.current_revision
      # Simulate a concurrent edit by bumping the revision
      new_version = create(:plan_version, plan: plan, revision: plan.current_revision + 1,
                           content_markdown: plan.current_content, actor_id: user.id)
      plan.update!(current_plan_version: new_version, current_revision: new_version.revision)

      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Buy milk",
        new_text: "- [x] Buy milk",
        base_revision: stale_revision
      }, as: :json

      expect(response).to have_http_status(:conflict)
    end

    it "returns 422 when old_text is missing" do
      patch toggle_checkbox_plan_path(plan), params: {
        new_text: "- [x] Buy milk",
        base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 when payload is not a checkbox toggle" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "arbitrary text to replace",
        new_text: "sneaky replacement",
        base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("task list")
    end

    it "returns 422 when old_text is not found in content" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Nonexistent task",
        new_text: "- [x] Nonexistent task",
        base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "allows toggle from non-author user" do
      sign_in_as(other_user)

      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Buy milk",
        new_text: "- [x] Buy milk",
        base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:ok)
    end
  end

  describe "PATCH toggle_checkbox with duplicate task lines" do
    before do
      set_version_fixture(plan.current_plan_version,
        content_markdown: "# Tasks\n\n- [ ] TODO\n- [ ] TODO\n- [ ] Deploy to staging\n- [ ] Deploy"
      )
    end

    it "toggles the checkbox on the given line, leaving its duplicate untouched" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] TODO",
        new_text: "- [x] TODO",
        base_revision: plan.current_revision,
        line: 4
      }, as: :json

      expect(response).to have_http_status(:ok)
      plan.reload
      expect(plan.current_content).to eq("# Tasks\n\n- [ ] TODO\n- [x] TODO\n- [ ] Deploy to staging\n- [ ] Deploy")
    end

    it "toggles a line whose text is a prefix of another task line" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Deploy",
        new_text: "- [x] Deploy",
        base_revision: plan.current_revision,
        line: 6
      }, as: :json

      expect(response).to have_http_status(:ok)
      plan.reload
      expect(plan.current_content).to eq("# Tasks\n\n- [ ] TODO\n- [ ] TODO\n- [ ] Deploy to staging\n- [x] Deploy")
    end

    it "returns 422 when the text is not on the given line" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] TODO",
        new_text: "- [x] TODO",
        base_revision: plan.current_revision,
        line: 5
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("does not match line 5")
      plan.reload
      expect(plan.current_content).not_to include("- [x] TODO")
    end

    it "returns 422 when the line is past the end of the document" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] TODO",
        new_text: "- [x] TODO",
        base_revision: plan.current_revision,
        line: 99
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 without a line param when duplicates exist (ambiguity preserved)" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] TODO",
        new_text: "- [x] TODO",
        base_revision: plan.current_revision
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 422 for a non-integer line param" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] TODO",
        new_text: "- [x] TODO",
        base_revision: plan.current_revision,
        line: "abc"
      }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("line must be a positive integer")
    end

    it "records a plain replace_exact with an occurrence ordinal in operations_json" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] TODO",
        new_text: "- [x] TODO",
        base_revision: plan.current_revision,
        line: 4
      }, as: :json

      expect(response).to have_http_status(:ok)
      op = plan.reload.current_plan_version.operations_json.first
      expect(op["op"]).to eq("replace_exact")
      expect(op["occurrence"]).to eq(2)
      expect(op).not_to have_key("lines")
      expect(op["resolved_range"]).to be_present
    end

    it "still toggles a unique line when line is provided" do
      patch toggle_checkbox_plan_path(plan), params: {
        old_text: "- [ ] Deploy to staging",
        new_text: "- [x] Deploy to staging",
        base_revision: plan.current_revision,
        line: 5
      }, as: :json

      expect(response).to have_http_status(:ok)
      plan.reload
      expect(plan.current_content).to include("- [x] Deploy to staging")
    end
  end
end
