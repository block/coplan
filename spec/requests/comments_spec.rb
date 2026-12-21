require "rails_helper"

RSpec.describe "Comments", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  after { travel_back }

  let(:alice) { create(:coplan_user, :admin) }
  let(:plan) { create(:plan, :considering, created_by_user: alice) }
  let(:thread_record) { create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: alice) }

  before { sign_in_as(alice) }

  it "create reply" do
    expect {
      post plan_comment_thread_comments_path(plan, thread_record), params: {
        comment: { body_markdown: "I agree with this." }
      }
    }.to change(Coplan::Comment, :count).by(1)
    expect(response).to redirect_to(plan_page_path(plan))
    comment = Coplan::Comment.last
    expect(comment.author_type).to eq("human")
    expect(comment.author_id).to eq(alice.id)
  end

  it "returns the appended comment inline in the turbo_stream response" do
    post plan_comment_thread_comments_path(plan, thread_record),
      params: { comment: { body_markdown: "Inline, no cable round-trip." } },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    expect(response).to have_http_status(:ok)
    comment = Coplan::Comment.last
    expect(response.body).to include(%(action="append"))
    expect(response.body).to include("comments_comment_thread_#{thread_record.id}")
    expect(response.body).to include(ActionView::RecordIdentifier.dom_id(comment))
    expect(response.body).to include("Inline, no cable round-trip.")
  end

  it "broadcasts via requestless partial render, never the request-scoped HTML" do
    # Request-rendered HTML embeds the actor's session authenticity token in
    # any forms; broadcasting it would send that secret to every viewer.
    expect(Coplan::Broadcaster).to receive(:append_to) do |_streamable, **kwargs|
      expect(kwargs[:partial]).to eq("coplan/comments/comment")
      expect(kwargs[:html]).to be_nil
    end

    post plan_comment_thread_comments_path(plan, thread_record), params: {
      comment: { body_markdown: "Broadcast me safely." }
    }
  end

  it "does not calculate a template digest while broadcasting a reply" do
    original_perform_caching = ActionController::Base.perform_caching
    ActionController::Base.perform_caching = true
    allow(ActionView::Digestor).to receive(:digest).and_call_original
    allow(Rails.cache).to receive(:read).and_call_original

    post plan_comment_thread_comments_path(plan, thread_record), params: {
      comment: { body_markdown: "This should return without digesting the partial." }
    }

    expect(Rails.cache).to have_received(:read)
    expect(ActionView::Digestor).not_to have_received(:digest)
  ensure
    ActionController::Base.perform_caching = original_perform_caching
  end

  it "refreshes cached comment links after 15 minutes" do
    comment = create(:comment, comment_thread: thread_record, author_id: alice.id,
      body_markdown: "[Open chat](codex://threads/123)")
    original_caching = Coplan::ApplicationController.perform_caching
    Coplan::ApplicationController.perform_caching = true
    memory = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(memory)
    allow_any_instance_of(Coplan::ApplicationController).to receive(:cache_store).and_return(memory)
    link_scrubber = Coplan::LinkScrubber
    render_comment = -> { Coplan::ApplicationController.render(partial: "coplan/comments/comment", locals: { comment: comment }) }

    stub_const("Coplan::LinkScrubber", Rails::HTML::PermitScrubber)
    expect(render_comment.call).not_to include('href="codex://threads/123"')
    stub_const("Coplan::LinkScrubber", link_scrubber)
    # The old renderer's cached fragment really is still being served.
    expect(render_comment.call).not_to include('href="codex://threads/123"')

    if Coplan::Documents.native?
      Coplan::Current.set(document_processor: :ruby) do
        expect(render_comment.call).to include('href="codex://threads/123"')
      end
    end

    travel 15.minutes + 1.second
    expect(render_comment.call).to include('href="codex://threads/123"')
  ensure
    Coplan::ApplicationController.perform_caching = original_caching
  end

  it "refreshes public comment previews after a reply without sharing request HTML" do
    expect(Coplan::Broadcaster).to receive(:replace_to).with(plan,
      target: "plan-general-comment-list", partial: "coplan/plans/general_comment_list", locals: anything)
    post plan_comment_thread_comments_path(plan, thread_record),
      params: { comment: { body_markdown: "New public reply" } },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }
    expect(response.body).to include('target="plan-general-comment-list"', "New public reply")
  end

  describe "PATCH update" do
    let!(:comment) { create(:comment, comment_thread: thread_record, author_id: alice.id, body_markdown: "Original") }

    def update_comment(body = "Revised **answer**")
      patch plan_comment_thread_comment_path(plan, thread_record, comment),
        params: { comment: { body_markdown: body, author_id: "forged" } },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end

    it "updates the author's cached comment and broadcasts a requestless replacement" do
      allow_any_instance_of(Coplan::ApplicationController).to receive(:perform_caching).and_return(true)
      allow_any_instance_of(Coplan::ApplicationController).to receive(:cache_store).and_return(ActiveSupport::Cache::MemoryStore.new)
      expect(Coplan::ApplicationController.render(partial: "coplan/comments/comment", locals: { comment: comment })).to include("Original")
      allow(Coplan::Broadcaster).to receive(:replace_to)
      expect(Coplan::Broadcaster).to receive(:replace_to).with(plan,
        target: ActionView::RecordIdentifier.dom_id(comment), partial: "coplan/comments/comment", locals: { comment: comment })
      update_comment
      expect(response).to have_http_status(:ok)
      expect(comment.reload.body_markdown).to eq("Revised **answer**")
      expect(comment.author_id).to eq(alice.id)
      expect(response.body).to include('action="replace"', '<strong>answer</strong>')
    end

    it "keeps the stored comment and returns an inline error for an empty edit" do
      update_comment(" ")
      expect(response).to have_http_status(:unprocessable_content)
      expect(comment.reload.body_markdown).to eq("Original")
      expect(response.body).to include("edit_error_comment_#{comment.id}", "can't be blank")
    end

    it "rejects another person's comment even for an admin" do
      comment.update!(author_id: create(:coplan_user).id)
      update_comment
      expect(response).to have_http_status(:not_found)
      expect(comment.reload.body_markdown).to eq("Original")
    end

    it "rejects an agent-authored comment owned by the same user" do
      comment.update!(author_type: "local_agent", agent_name: "Codex")
      update_comment
      expect(response).to have_http_status(:not_found)
      expect(comment.reload.body_markdown).to eq("Original")
    end

    it "does not restore or edit a deleted comment" do
      comment.soft_delete!
      update_comment
      expect(response).to have_http_status(:not_found)
      expect(comment.reload.body_markdown).to eq("Original")
    end

    it "rejects a comment nested under a different thread" do
      other_thread = create(:comment_thread, plan: plan)
      patch plan_comment_thread_comment_path(plan, other_thread, comment),
        params: { comment: { body_markdown: "Changed" } }
      expect(response).to have_http_status(:not_found)
      expect(comment.reload.body_markdown).to eq("Original")
    end
  end

  describe "DELETE destroy" do
    let!(:comment) do
      create(:comment, comment_thread: thread_record, author_type: "human", author_id: alice.id, body_markdown: "to be deleted")
    end

    it "soft-deletes the author's own comment" do
      expect {
        delete plan_comment_thread_comment_path(plan, thread_record, comment)
      }.to change { comment.reload.deleted_at }.from(nil)
      expect(response).to redirect_to(plan_page_path(plan))
    end

    it "redirects with alert when the user is not the comment author" do
      bob = create(:coplan_user)
      bobs_comment = create(:comment, comment_thread: thread_record, author_type: "human", author_id: bob.id, body_markdown: "alice can't touch this")

      delete plan_comment_thread_comment_path(plan, thread_record, bobs_comment)
      expect(bobs_comment.reload.deleted_at).to be_nil
      expect(flash[:alert]).to be_present
    end

    it "empties the thread when the last kept comment is deleted" do
      delete plan_comment_thread_comment_path(plan, thread_record, comment)
      expect(thread_record.reload).to be_empty
    end

    it "leaves the thread populated when a reply remains" do
      create(:comment, comment_thread: thread_record, author_type: "human", author_id: alice.id, body_markdown: "reply")
      delete plan_comment_thread_comment_path(plan, thread_record, comment)
      expect(thread_record.reload).not_to be_empty
    end
  end
end
