require "rails_helper"

RSpec.describe "Api::V1::Comments", type: :request do
  let(:alice) { create(:coplan_user, :admin) }
  let(:alice_token) { create(:api_token, user: alice, raw_token: "test-token-alice") }
  let(:headers) { { "Authorization" => "Bearer test-token-alice" } }
  let(:plan) { create(:plan, :considering, created_by_user: alice) }
  let(:thread_record) { create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: alice) }

  before do
    alice_token # ensure token exists
  end

  it "exposes exact source offsets and their revision to agents" do
    content = "| A | B |\n|---|---|\n| same | same |\n"
    version = create(:plan_version, plan: plan, revision: 2, content_markdown: content)
    plan.update!(current_plan_version: version, current_revision: 2)
    html = Commonmarker.to_html(content, options: { render: { sourcepos: true } }, plugins: { syntax_highlighter: nil })
    doc = Coplan::Plans::SourceTargets.new(content).annotate(Nokogiri::HTML.fragment(html))
    target = JSON.parse(doc.css("[data-source-target]").last["data-source-target"])
    thread = plan.comment_threads.create!(plan_version: version, created_by_user: alice, source_token: target["token"])
    get api_v1_plan_comment_path(plan, thread), headers: headers
    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body).to include("anchor_kind" => "table_cell", "anchor_start" => target["start"],
      "anchor_end" => target["end"], "anchor_revision" => 2, "anchor_text" => " same ")
    expect(body["anchor_context"]).to include("** same **")
  end

  describe "reactions" do
    let(:bob) { create(:coplan_user) }
    let(:comment) { create(:comment, comment_thread: thread_record, author_id: alice.id) }

    before do
      create(:comment_reaction, comment: comment, user: bob, kind: "rocket", created_at: 2.minutes.ago)
      create(:comment_reaction, comment: comment, user: alice, kind: "thumbs_up", created_at: 1.minute.ago)
      create(:comment_reaction, comment: comment, user: bob, kind: "thumbs_up", created_at: 3.minutes.ago)
    end

    it "lists each comment's reactions, read-only, in the thread" do
      get api_v1_plan_comment_path(plan, thread_record), headers: headers

      expect(response).to have_http_status(:ok)
      reactions = JSON.parse(response.body)["comments"].first["reactions"]
      expect(reactions).to eq([
        { "kind" => "thumbs_up", "emoji" => "👍", "count" => 2, "user_ids" => [ bob.id, alice.id ] },
        { "kind" => "rocket", "emoji" => "🚀", "count" => 1, "user_ids" => [ bob.id ] }
      ])
    end

    it "includes reactions in the plan's comment list and snapshot" do
      get comments_api_v1_plan_path(plan), headers: headers
      listed = JSON.parse(response.body).first["comments"].first["reactions"]
      expect(listed.map { |reaction| reaction["kind"] }).to eq(%w[thumbs_up rocket])

      get snapshot_api_v1_plan_path(plan), headers: headers
      snapshot = JSON.parse(response.body)["comment_threads"].first["comments"].first["reactions"]
      expect(snapshot).to eq(listed)
    end

    it "reports no reactions on a deleted comment" do
      comment.soft_delete!
      get api_v1_plan_comment_path(plan, thread_record), headers: headers
      expect(JSON.parse(response.body)["comments"].first["reactions"]).to eq([])
    end

    it "serves a deleted comment flagged and without its text" do
      comment.soft_delete!
      get api_v1_plan_comment_path(plan, thread_record), headers: headers
      served = JSON.parse(response.body)["comments"].first
      expect(served).to include("deleted" => true, "body_markdown" => Coplan::Comment::DELETED_BODY)

      get snapshot_api_v1_plan_path(plan), headers: headers
      snapshot = JSON.parse(response.body)["comment_threads"].first["comments"].first
      expect(snapshot).to include("deleted" => true, "body_markdown" => Coplan::Comment::DELETED_BODY)
    end
  end

  it "create comment thread" do
    expect {
      post api_v1_plan_comments_path(plan),
        params: {
          body_markdown: "API comment here",
          start_line: 1,
          end_line: 3
        },
        headers: headers,
        as: :json
    }.to change(Coplan::CommentThread, :count).by(1).and change(Coplan::Comment, :count).by(1)
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["thread_id"]).to be_present
    expect(body["comment_id"]).to be_present

    comment = Coplan::Comment.find(body["comment_id"])
    expect(comment.author_type).to eq("local_agent")
    expect(comment.author_id).to eq(alice.id)
    expect(comment.author_id).not_to eq(alice_token.id)
    expect(comment.author).to eq(alice)
    expect(comment.api_token_id).to eq(alice_token.id)
  end

  it "create general comment thread" do
    expect(Coplan::Broadcaster).to receive(:replace_to).with(plan,
      target: "plan-general-comment-list", partial: "coplan/plans/general_comment_list", locals: anything)
    expect {
      post api_v1_plan_comments_path(plan),
        params: { body_markdown: "General API feedback" },
        headers: headers,
        as: :json
    }.to change(Coplan::CommentThread, :count).by(1)
    expect(response).to have_http_status(:created)
  end

  it "keeps API occurrences relative to exact Markdown source" do
    content = "# Source quotes\n\n<!-- the hidden notes -->\n\nRead **the** foundations.\n\nRead the carts.\n"
    version = create(:plan_version, plan: plan, revision: 2, content_markdown: content)
    plan.update!(current_plan_version: version, current_revision: 2)

    post api_v1_plan_comments_path(plan), params: {
      anchor_text: "the", anchor_occurrence: 2, body_markdown: "Source quote."
    }, headers: headers, as: :json

    expect(response).to have_http_status(:created)
    thread = plan.comment_threads.last
    expect(thread.anchor_start).to eq(content.index("the** foundations"))
    expect(thread.anchor_occurrence_index).to eq(0)
  end

  it "anchors to the version saved by a write that commits while the thread is being built" do
    content = "# Race\n\nThe newer paragraph.\n"
    # Simulates a concurrent save committing after the request loaded the
    # plan but before the thread is persisted.
    allow(Coplan::CommentThread).to receive(:new).and_wrap_original do |original, *args, **kwargs, &block|
      thread = original.call(*args, **kwargs, &block)
      unless plan.reload.current_revision == 2
        version = create(:plan_version, plan: plan, revision: 2, content_markdown: content)
        Coplan::Plan.where(id: plan.id).update_all(current_plan_version_id: version.id, current_revision: 2)
      end
      thread
    end

    post api_v1_plan_comments_path(plan), params: {
      anchor_text: "newer paragraph", body_markdown: "Raced."
    }, headers: headers, as: :json

    expect(response).to have_http_status(:created)
    thread = plan.comment_threads.last
    expect(thread.plan_version.revision).to eq(2)
    expect(thread.anchor_revision).to eq(2)
    expect(thread.anchor_start).to eq(content.index("newer paragraph"))
  end

  it "reply to thread" do
    expect {
      post reply_api_v1_plan_comment_path(plan, thread_record),
        params: { body_markdown: "API reply" },
        headers: headers,
        as: :json
    }.to change(Coplan::Comment, :count).by(1)
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["thread_id"]).to eq(thread_record.id)

    comment = Coplan::Comment.find(body["comment_id"])
    expect(comment.author_id).to eq(alice.id)
    expect(comment.author_id).not_to eq(alice_token.id)
    expect(comment.api_token_id).to eq(alice_token.id)
  end

  it "reply to nonexistent thread" do
    post reply_api_v1_plan_comment_path(plan, "nonexistent-id"),
      params: { body_markdown: "Reply" },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:not_found)
  end

  describe "PATCH resolve" do
    it "resolves a thread" do
      patch resolve_api_v1_plan_comment_path(plan, thread_record),
        headers: headers,
        as: :json
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("resolved")
      expect(thread_record.reload.status).to eq("resolved")
    end

    it "returns 404 for nonexistent thread" do
      patch resolve_api_v1_plan_comment_path(plan, "nonexistent-id"),
        headers: headers,
        as: :json
      expect(response).to have_http_status(:not_found)
    end

    # The agent workflow that motivated this: reply to a batch of comments,
    # then resolve them. Each resolve settles the rows it just generated
    # instead of leaving a pile pointing at hidden highlights.
    it "clears the thread's unread notifications" do
      reviewer = create(:coplan_user)
      notification = create(:notification, user: reviewer, plan: plan, comment_thread: thread_record, reason: "agent_response")

      patch resolve_api_v1_plan_comment_path(plan, thread_record),
        headers: headers,
        as: :json

      expect(notification.reload.read_at).to be_present
    end
  end

  # The token always knows who it speaks for, so omitting agent_name is
  # no longer an error — it falls back to the token's agent_name, then
  # its name. (It used to 422, which punished exactly the callers who
  # had already identified themselves at mint time.)
  it "falls back to the token's name when a comment omits agent_name" do
    post api_v1_plan_comments_path(plan),
      params: { body_markdown: "No explicit agent name" },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:created)
    comment = Coplan::Comment.find(JSON.parse(response.body)["comment_id"])
    expect(comment.agent_name).to eq(alice_token.name)
  end

  it "falls back to the token's name when a reply omits agent_name" do
    create(:comment, comment_thread: thread_record, author_type: "human", author_id: alice.id, body_markdown: "start")

    post reply_api_v1_plan_comment_path(plan, thread_record),
      params: { body_markdown: "No explicit agent name" },
      headers: headers,
      as: :json
    expect(response).to have_http_status(:created)
    comment = Coplan::Comment.find(JSON.parse(response.body)["comment_id"])
    expect(comment.agent_name).to eq(alice_token.name)
  end

  describe "DELETE destroy" do
    let!(:comment) do
      create(:comment, comment_thread: thread_record, author_type: "human", author_id: alice.id, body_markdown: "to be deleted")
    end

    it "soft-deletes the human author's own comment via their token" do
      delete api_v1_plan_destroy_comment_path(plan, id: comment.id), headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(comment.reload.deleted_at).to be_present

      event = plan.plan_events.find_by!(event_type: "comment_deleted")
      expect(event).to have_attributes(
        actor_type: "local_agent",
        actor_id: alice.id,
        agent_name: alice_token.name,
        api_token_id: alice_token.id
      )
    end

    it "forbids agent (token auth) callers from deleting their own agent comment" do
      agent_comment = create(:comment,
        comment_thread: thread_record,
        author_type: "local_agent",
        author_id: alice_token.id,
        agent_name: "Amp",
        body_markdown: "agent output")

      delete api_v1_plan_destroy_comment_path(plan, id: agent_comment.id),
        headers: headers,
        as: :json
      expect(response).to have_http_status(:forbidden)
      expect(agent_comment.reload.deleted_at).to be_nil
    end

    it "forbids a different human from deleting" do
      bob = create(:coplan_user)
      create(:api_token, user: bob, raw_token: "test-token-bob")

      delete api_v1_plan_destroy_comment_path(plan, id: comment.id),
        headers: { "Authorization" => "Bearer test-token-bob" }, as: :json
      expect(response).to have_http_status(:forbidden)
      expect(comment.reload.deleted_at).to be_nil
    end

    it "returns 404 for a missing comment" do
      delete api_v1_plan_destroy_comment_path(plan, id: "nonexistent-id"), headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  it "create comment requires auth" do
    post api_v1_plan_comments_path(plan),
      params: { body_markdown: "No auth" },
      as: :json
    expect(response).to have_http_status(:unauthorized)
  end
end
