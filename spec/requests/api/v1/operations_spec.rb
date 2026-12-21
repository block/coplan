require "rails_helper"

RSpec.describe "Api::V1::Operations", type: :request do
  let(:alice) { create(:coplan_user, :admin) }
  let(:alice_token) { create(:api_token, user: alice, raw_token: "test-token-alice") }
  let(:headers) { { "Authorization" => "Bearer test-token-alice" } }
  let(:plan) { create(:plan, :considering, created_by_user: alice) }
  let(:lease_token) { SecureRandom.hex(32) }

  before do
    alice_token # ensure token exists
    # Revision 1 is a human version, so the agent has to have read the plan
    # before it may write (Coplan::Plans::HumanEditGuard).
    agent_has_read(plan, alice_token)
    Coplan::EditLease.acquire!(
      plan: plan,
      holder_type: "local_agent",
      holder_id: alice_token.id,
      lease_token: lease_token
    )
  end

  [ true, false ].each do |reset|
    it "honors reset_reviews_on_change=#{reset} for direct operations" do
      plan.update!(reset_reviews_on_change: reset)
      task = Coplan::Reviews::Request.call(plan: plan, reviewer: alice, actor: alice)
      receipt = Coplan::Reviews::Respond.call(request: task, actor: alice, revision: 1, generation: task.generation, decision: "approved")
      post api_v1_plan_operations_path(plan), params: { lease_token: lease_token, base_revision: 1,
        operations: [ { op: "replace_exact", old_text: "Some content here.", new_text: "Updated content.", count: 1 } ] },
        headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(task.reload.review_status).to eq(reset ? "pending" : "approved")
      expect(task.recorded_response).to eq(reset ? nil : receipt)
      expect(task.effective_human_decision).to be_nil
    end
  end

  it "apply operations creates new version" do
    expect {
      post api_v1_plan_operations_path(plan),
        params: {
          lease_token: lease_token,
          base_revision: plan.current_revision,
          operations: [
            { op: "replace_exact", old_text: "Some content here.", new_text: "Updated content.", count: 1 }
          ]
        },
        headers: headers,
        as: :json
    }.to change(Coplan::PlanVersion, :count).by(1)
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["revision"]).to eq(plan.current_revision + 1)
  end

  it "applies content containing a URL longer than a database string" do
    url = "https://example.com/?query=#{"x" * 500}"

    post api_v1_plan_operations_path(plan),
      params: {
        lease_token: lease_token,
        base_revision: plan.current_revision,
        operations: [
          { op: "replace_exact", old_text: "Some content here.", new_text: "Read [the report](#{url}).", count: 1 }
        ]
      },
      headers: headers,
      as: :json

    expect(response).to have_http_status(:created)
    expect(plan.references.find_by!(url: url).source).to eq("extracted")
  end

  it "apply operations fails without lease" do
    Coplan::EditLease.find_by(plan_id: plan.id)&.destroy

    post api_v1_plan_operations_path(plan),
      params: {
        lease_token: "no-lease",
        base_revision: plan.current_revision,
        operations: [ { op: "replace_exact", old_text: "x", new_text: "y", count: 1 } ]
      },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:conflict)
  end

  it "apply operations fails on stale revision" do
    post api_v1_plan_operations_path(plan),
      params: {
        lease_token: lease_token,
        base_revision: 999,
        operations: [ { op: "replace_exact", old_text: "x", new_text: "y", count: 1 } ]
      },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:conflict)
  end

  it "apply operations fails on invalid operation" do
    post api_v1_plan_operations_path(plan),
      params: {
        lease_token: lease_token,
        base_revision: plan.current_revision,
        operations: [ { op: "replace_exact", old_text: "nonexistent text", new_text: "y", count: 1 } ]
      },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "apply replace_section operation creates new version" do
    set_version_fixture(plan.current_plan_version, content_markdown: "# Title\n\n## Goals\n\nGoal 1.\n\n## Timeline\n\nQ1.")
    expect {
      post api_v1_plan_operations_path(plan),
        params: {
          lease_token: lease_token,
          base_revision: plan.current_revision,
          operations: [
            { op: "replace_section", heading: "## Goals", new_content: "## Goals\n\nNew goals." }
          ]
        },
        headers: headers,
        as: :json
    }.to change(Coplan::PlanVersion, :count).by(1)
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["applied"]).to eq(1)
  end

  it "replace_section fails with heading_not_found" do
    post api_v1_plan_operations_path(plan),
      params: {
        lease_token: lease_token,
        base_revision: plan.current_revision,
        operations: [ { op: "replace_section", heading: "## Missing", new_content: "x" } ]
      },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(JSON.parse(response.body)["error"]).to match(/heading_not_found/)
  end

  it "allows direct mode after the lease is released" do
    plan.edit_lease.release!(lease_token: lease_token)
    post api_v1_plan_operations_path(plan),
      params: { base_revision: plan.current_revision,
        operations: [ { op: "replace_exact", old_text: "Some content here.", new_text: "Direct edit.", count: 1 } ] },
      headers: headers, as: :json
    expect(response).to have_http_status(:created)
  end

  it "rejects bypassing an active lease by omitting its token" do
    post api_v1_plan_operations_path(plan),
      params: {
        base_revision: plan.current_revision,
        operations: [ { op: "replace_exact", old_text: "Some content here.", new_text: "Direct edit.", count: 1 } ]
      },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:conflict)
    expect(response.parsed_body["code"]).to eq("edit_locked")
  end

  [ false, true ].each do |use_session|
    it "returns 422 for non-string empty-section content (session: #{use_session})" do
      document = Coplan::Plan.create!(title: "Invalid section", created_by_user: alice)
      version = Coplan::PlanVersion.create!(plan: document, revision: 1, content_markdown: "# H", actor_type: "human", actor_id: alice.id)
      document.update!(current_revision: 1, current_plan_version: version)
      agent_has_read(document, alice_token)
      session = create(:edit_session, plan: document, actor_id: alice_token.id) if use_session
      expect {
        post api_v1_plan_operations_path(document), params: { base_revision: 1, session_id: session&.id,
          operations: [ { op: "replace_section", heading: "# H", include_heading: false, new_content: 3 } ] }, headers: headers, as: :json
      }.not_to change { document.plan_versions.count }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("new_content", "string")
      expect(session.reload.operations_json).to be_empty if use_session
    end
  end

  [ false, true ].each do |use_session|
    it "rebases empty-section padding without changing the wrong occurrence (session: #{use_session})" do
      document = Coplan::Plan.create!(title: "Padding", created_by_user: alice)
      version = Coplan::PlanVersion.create!(plan: document, revision: 1,
        content_markdown: "# H\n# Next\n\naaa", actor_type: "human", actor_id: alice.id)
      document.update!(current_revision: 1, current_plan_version: version)
      agent_has_read(document, alice_token)
      operations = [
        { op: "replace_section", heading: "# H", include_heading: false, new_content: "body" },
        { op: "replace_exact", old_text: "a", new_text: "Z", occurrence: 2 }
      ]
      if use_session
        post api_v1_plan_sessions_path(document), headers: headers, as: :json
        expect(response).to have_http_status(:created)
        session_id = response.parsed_body.fetch("id")
        post api_v1_plan_operations_path(document), params: { base_revision: 1, session_id: session_id, operations: operations }, headers: headers, as: :json
        expect(response).to have_http_status(:created)
      end

      post api_v1_plan_operations_path(document), params: { base_revision: 1,
        operations: [ { op: "replace_exact", old_text: "# H\n", new_text: "# H" } ] }, headers: headers, as: :json
      expect(response).to have_http_status(:created)

      if use_session
        post commit_api_v1_plan_session_path(document, session_id), headers: headers, as: :json
        expect(response).to have_http_status(:ok)
      else
        post api_v1_plan_operations_path(document), params: { base_revision: 1, operations: operations }, headers: headers, as: :json
        expect(response).to have_http_status(:created)
      end
      expect(document.reload.current_revision).to eq(3)
      expect(document.current_content).to eq("# H\nbody\n# Next\n\naZa")
      expect(document.current_plan_version.api_token_id).to eq(alice_token.id)
      expect(document.current_plan_version.base_revision).to eq(1)
    end
  end

  # A stale request whose first operation changes the document's length
  # before an intervening edit. The second operation must still delete
  # its own paragraph, and the intervening edit must survive.
  describe "a stale request after an earlier operation changes the length" do
    let(:expanded) { "AAAA expanded into a forty-char sentence" }
    let(:stale_plan) do
      p = Coplan::Plan.create!(title: "Stale Plan", created_by_user: alice)
      v = Coplan::PlanVersion.create!(plan: p, revision: 1, content_markdown: "# Stale\n\nAAAA\n\nBBBB\n\nCCCC", actor_type: "human", actor_id: alice.id)
      p.update!(current_plan_version: v, current_revision: 1)
      agent_has_read(p, alice_token)
      # Another agent inserts "XX" inside CCCC.
      v2 = Coplan::PlanVersion.create!(
        plan: p, revision: 2, content_markdown: "# Stale\n\nAAAA\n\nBBBB\n\nCCXXCC", actor_type: "local_agent", actor_id: alice.id,
        operations_json: [ { "op" => "replace_exact", "old_text" => "", "new_text" => "XX",
          "resolved_range" => [ 23, 23 ], "new_range" => [ 23, 25 ], "delta" => 2 } ]
      )
      p.update!(current_plan_version: v2, current_revision: 2)
      p
    end

    # "BB" also occurs in a span shifted by the wrong amount, which used to
    # delete the wrong text; "BBBB" does not, which used to be refused.
    %w[BBBB BB].each do |needle|
      it "deletes the paragraph it targeted (needle #{needle})" do
        post api_v1_plan_operations_path(stale_plan),
          params: {
            base_revision: 1,
            operations: [
              { op: "replace_exact", old_text: "AAAA", new_text: expanded },
              { op: "delete_paragraph_containing", needle: needle }
            ]
          },
          headers: headers, as: :json

        expect(response).to have_http_status(:created)
        stale_plan.reload
        expect(stale_plan.current_revision).to eq(3)
        expect(stale_plan.current_content).to eq("# Stale\n\n#{expanded}\n\nCCXXCC")
      end
    end
  end
end

RSpec.describe "Operations publication after commit", type: :request do
  self.use_transactional_tests = false

  let(:user) { create(:coplan_user, :admin) }
  let(:token) { create(:api_token, user: user, raw_token: "operations-publication-token") }
  let(:headers) { { "Authorization" => "Bearer operations-publication-token" } }
  let(:plan) { Coplan::Plans::Create.call(content: "# Operations\n\nOriginal Café 雪", user: user) }
  let(:operations) { [ { op: "replace_exact", old_text: "Original", new_text: "Updated", count: 1 } ] }

  before { agent_has_read(plan, token) }
  after { truncate_tables(*(ActiveRecord::Base.connection.tables - %w[schema_migrations ar_internal_metadata])) }

  def publication_params(leased)
    params = { base_revision: 1, operations: operations }
    if leased
      params[:lease_token] = SecureRandom.hex(32)
      Coplan::EditLease.acquire!(plan: plan, holder_type: "local_agent", holder_id: token.id, lease_token: params[:lease_token])
    end
    params
  end

  [ false, true ].each do |leased|
    it "renders after commit and retries a concurrent reply edit (leased: #{leased})" do
      skip "MySQL consistent-read regression" unless ActiveRecord::Base.connection.adapter_name.match?(/mysql/i)
      thread = create(:comment_thread, plan: plan, created_by_user: user, anchor_text: "Café 雪",
        anchor_kind: "table_cell", anchor_revision: 1, anchor_start: plan.current_content.index("Café"), anchor_end: plan.current_content.length)
      comment = create(:comment, comment_thread: thread, author_id: user.id, body_markdown: "Original reply")
      params = publication_params(leased)
      payloads, rendering_transactions = [], []
      changed = false
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      allow(Coplan::Broadcaster).to receive(:render).and_wrap_original do |original, **options|
        rendering_transactions << ActiveRecord::Base.connection.transaction_open?
        html = original.call(**options)
        if options[:partial] == "coplan/comment_threads/thread_popover" && !changed
          changed = true
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              Coplan::Comment.find(comment.id).update_column(:body_markdown, "Concurrent reply edit")
            end
          end.value
        end
        html
      end

      post api_v1_plan_operations_path(plan), params: params, headers: headers, as: :json

      expect(response).to have_http_status(:created)
      expect(plan.reload.current_revision).to eq(2)
      expect(payloads.join).to include('target="plan-content-body"', "Concurrent reply edit")
      expect(rendering_transactions).not_to be_empty
      expect(rendering_transactions).to all(be(false))
    end

    it "keeps the committed operation successful if reader rendering fails (leased: #{leased})" do
      params = publication_params(leased)
      error = RuntimeError.new("Reader rendering failed")
      allow(Coplan::Broadcaster).to receive(:replace_plan_content).and_raise(error)
      expect(Rails.error).to receive(:report).with(error)

      post api_v1_plan_operations_path(plan), params: params, headers: headers, as: :json

      expect(response).to have_http_status(:created)
      expect(plan.reload.current_content).to eq("# Operations\n\nUpdated Café 雪")
      expect(plan.current_revision).to eq(2)
    end
  end
end
