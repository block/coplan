require "rails_helper"

RSpec.describe "CommentThreads", type: :request do
  let(:alice) { create(:coplan_user, :admin) }
  let(:bob) { create(:coplan_user) }

  # Threads refuse anchors that don't resolve, so the plan has to actually
  # say the thing these specs anchor to.
  let(:plan) do
    create(:plan, :considering, created_by_user: alice).tap do |p|
      version = create(:plan_version, plan: p, revision: 2, actor_id: alice.id,
        content_markdown: "## Ambition\n\nOur goal is world domination by Q3.\n")
      p.update_columns(current_plan_version_id: version.id, current_revision: 2)
    end
  end

  before { sign_in_as(alice) }

  it "create comment thread with anchor text" do
    expect {
      post plan_comment_threads_path(plan), params: {
        comment_thread: {
          anchor_text: "world domination",
          body_markdown: "This needs work."
        }
      }
    }.to change(Coplan::CommentThread, :count).by(1).and change(Coplan::Comment, :count).by(1)
    expect(response).to redirect_to(plan_page_path(plan))
    thread = Coplan::CommentThread.last
    expect(thread.anchor_text).to eq("world domination")
    expect(thread.anchor_start).to be_present # resolved at the door
    expect(thread.status).to eq("open")
    expect(thread.plan_version_id).to eq(plan.current_plan_version_id)
  end

  describe "drafts from an earlier revision" do
    def submit_draft(revision)
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "world domination", anchor_occurrence: 1, anchor_occurrence_source: "rendered",
                          selection_revision: revision, body_markdown: "This needs work." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end

    it "follows the selected occurrence through two edits even when a new copy appears first" do
      original = plan.current_content
      prefix = "world domination\n\n"
      Coplan::Plans::ReplaceContent.call(plan:, new_content: prefix + original,
        base_revision: 2, actor_type: "human", actor_id: alice.id)
      updated = (prefix + original).sub("Our goal is", "The first objective is")
      Coplan::Plans::ReplaceContent.call(plan:, new_content: updated,
        base_revision: 3, actor_type: "human", actor_id: alice.id)

      submit_draft(2)

      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last).to have_attributes(
        anchor_start: plan.reload.current_content.rindex("world domination"), anchor_revision: 4)
    end

    it "keeps the draft out of a different occurrence when the original quote is edited" do
      updated = plan.current_content.sub("world domination", "a world tour") + "\nworld domination\n"
      Coplan::Plans::ReplaceContent.call(plan:, new_content: updated,
        base_revision: 2, actor_type: "human", actor_id: alice.id)

      expect { submit_draft(2) }.not_to change(Coplan::CommentThread, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('target="new-comment-form-error"', 'data-selection-changed="true"')
    end

    it "keeps the draft when its original quote becomes hidden and a visible copy remains" do
      # The visible copy renders identically but has no exact source match.
      original = plan.current_content + <<~'MARKDOWN'

        | Aim |
        | --- |
        | A\|B: world dominatio&#110; |
      MARKDOWN
      Coplan::Plans::ReplaceContent.call(plan:, new_content: original,
        base_revision: 2, actor_type: "human", actor_id: alice.id)
      hidden = original.sub("Our goal is world domination by Q3.", "<!-- Our goal is world domination by Q3. -->")
      Coplan::Plans::ReplaceContent.call(plan:, new_content: hidden,
        base_revision: 3, actor_type: "human", actor_id: alice.id, granularity: :character)

      expect { submit_draft(3) }.not_to change(Coplan::CommentThread, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('data-selection-changed="true"')
    end

    it "posts when formatting changes but the original quote is still visible" do
      Coplan::Plans::ReplaceContent.call(plan:, new_content: plan.current_content.sub("world domination", "**world domination**"),
        base_revision: 2, actor_type: "human", actor_id: alice.id, granularity: :character)

      submit_draft(2)

      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last).to have_attributes(
        anchor_start: plan.reload.current_content.index("world domination"), anchor_revision: 3)
    end

    it "posts a visible quote in an unmapped table cell after an unrelated edit" do
      original = "# Ambition\n\n| Aim |\n| --- |\n| A\\|B: world domination |\n"
      Coplan::Plans::ReplaceContent.call(plan:, new_content: original,
        base_revision: 2, actor_type: "human", actor_id: alice.id)
      updated = original + "\nAn unrelated paragraph.\n"
      Coplan::Plans::ReplaceContent.call(plan:, new_content: updated,
        base_revision: 3, actor_type: "human", actor_id: alice.id)

      submit_draft(3)

      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last).to have_attributes(
        anchor_start: updated.index("world domination"), anchor_revision: 4)
    end

    it "asks for a fresh selection when the draft is older than the replay limit" do
      stub_const("Coplan::CommentThread::MAX_SELECTION_REVISION_DISTANCE", 1)
      2.times do
        Coplan::Plans::ReplaceContent.call(plan:, new_content: plan.current_content + "\nAn unrelated update.\n",
          base_revision: plan.current_revision, actor_type: "human", actor_id: alice.id)
      end

      expect { submit_draft(2) }.not_to change(Coplan::CommentThread, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('data-selection-changed="true"')

      submit_draft(3)
      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last.anchor_revision).to eq(4)
    end
  end

  describe "repeated text selected in the reader" do
    let(:content) do
      <<~MARKDOWN
        # Repeated words

        <!-- notes: the hidden speaker notes mention the old diagram. -->

        [Background](https://example.com/the)

        Read **the** foundations.

        Read the carts.
      MARKDOWN
    end

    before do
      version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
      plan.update!(current_plan_version: version, current_revision: 3)
    end

    it "counts rendered matches rather than hidden notes and link destinations" do
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "the", anchor_occurrence: 2, anchor_occurrence_source: "rendered", body_markdown: "About the carts." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response).to have_http_status(:ok)
      thread = plan.comment_threads.last
      expect(thread.anchor_start).to eq(content.index("the carts"))
      expect(thread.anchor_end).to eq(thread.anchor_start + 3)
      expect(thread.anchor_revision).to eq(plan.current_revision)
      expect(thread.anchor_occurrence_index).to eq(1)
      expect(response.body).to include('data-anchor-occurrence="1"')
    end

    it "refuses a missing rendered occurrence instead of matching hidden source" do
      expect {
        post plan_comment_threads_path(plan), params: {
          comment_thread: { anchor_text: "the", anchor_occurrence: 3, anchor_occurrence_source: "rendered", body_markdown: "No third visible match." }
        }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      }.not_to change(Coplan::CommentThread, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "keeps editor-preview occurrences relative to Markdown source" do
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "the", anchor_occurrence: 5, anchor_occurrence_source: "source", body_markdown: "Preview selection." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last.anchor_start).to eq(content.index("the carts"))
    end

    it "preserves source matching for clients without occurrence metadata" do
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "the", anchor_occurrence: 5, body_markdown: "Legacy source selection." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last.anchor_start).to eq(content.index("the carts"))
    end
  end

  [
    [ "> <div>Hel<b>lo</b><section data-footnotes=\"\">Hello</section></div>", "Hello", "Hel<b>lo" ],
    [ "> <div>repeat</div>\n\nrepeat", "repeat", "repeat" ],
    [ "<div>Hello world</div>\n", "Hello world", "Hello world" ],
    [ "Tom &amp; Jerry walk home.\n", "Jerry", "Jerry" ],
    [ "Tom &amp; Jerry walk home.\n", "Tom &", "Tom &amp;" ],
    [ "A \\*literal\\* label.\n", "label", "label" ],
    [ "| A | B |\n|---|---|\n| foo\\|bar | baz |", "foo", "foo" ],
    [ "Before.\n\n> <div>Hello</div>\n\nAfter.", "Hello", "Hello" ]
  ].each do |content, selection, source|
    it "maps the rendered selection #{selection.inspect} to source in #{content.inspect}" do
      version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
      plan.update!(current_plan_version: version, current_revision: 3)

      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: selection, anchor_occurrence_source: "rendered", body_markdown: "Rendered text feedback." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response).to have_http_status(:ok)
      thread = plan.comment_threads.last
      expect(thread.anchor_start).to eq(content.index(source))
      expect(content[thread.anchor_start...thread.anchor_end]).to eq(source)
      expect(thread.anchor_occurrence_index).to eq(0)
    end
  end

  [ "<!-- Hello -->\n\nBefore.\n\n> <div>Hello</div>\n\nAfter.",
    "> <section data-footnotes=\"\">Hello</section>\n\nHello" ].each do |content|
    it "targets the visible occurrence in #{content.inspect}" do
      version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
      plan.update!(current_plan_version: version, current_revision: 3)
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "Hello", anchor_occurrence_source: "rendered", body_markdown: "Visible text." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      expect(response).to have_http_status(:ok)
      expect(plan.comment_threads.last.anchor_start).to eq(content.rindex("Hello"))
    end
  end

  it "refuses an ambiguous unmapped selection instead of moving it to neighboring text" do
    content = "<!-- Hello -->\n\nBefore.\n\n> <div>Hello\n> </div>\n\nAfter."
    version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
    plan.update!(current_plan_version: version, current_revision: 3)
    expect {
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "Hello", anchor_occurrence_source: "rendered", body_markdown: "Do not guess." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    }.not_to change(Coplan::CommentThread, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "refuses a partially unmapped table selection instead of truncating its saved range" do
    content = "| A | B |\n|---|---|\n| foo\\|bar | baz |"
    version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
    plan.update!(current_plan_version: version, current_revision: 3)
    expect {
      post plan_comment_threads_path(plan), params: {
        comment_thread: { anchor_text: "foo|bar baz", anchor_occurrence_source: "rendered", body_markdown: "Both cells." }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    }.not_to change(Coplan::CommentThread, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "leaves image alt text out of rendered occurrence counts" do
    content = "![repeat **word**](https://example.com/image.png)\n\nrepeat word\n"
    version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
    plan.update!(current_plan_version: version, current_revision: 3)
    post plan_comment_threads_path(plan), params: {
      comment_thread: { anchor_text: "repeat word", anchor_occurrence: 1, anchor_occurrence_source: "rendered", body_markdown: "About the paragraph." }
    }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    expect(response).to have_http_status(:ok)
    thread = plan.comment_threads.last
    expect(thread.anchor_start).to eq(content.rindex("repeat word"))
    expect(thread.anchor_end).to eq(thread.anchor_start + "repeat word".length)
    expect(thread.anchor_occurrence_index).to eq(0)
  end

  it "does not concatenate separate HTML and paragraph blocks into a false match" do
    content = "<div>some</div>\n\nthing\n\nsomething\n"
    version = create(:plan_version, plan: plan, revision: 3, actor_id: alice.id, content_markdown: content)
    plan.update!(current_plan_version: version, current_revision: 3)
    post plan_comment_threads_path(plan), params: {
      comment_thread: { anchor_text: "something", anchor_occurrence_source: "rendered", body_markdown: "Last paragraph." }
    }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    expect(response).to have_http_status(:ok)
    thread = plan.comment_threads.last
    expect(thread.anchor_start).to eq(content.rindex("something"))
    expect(thread.anchor_end).to eq(thread.anchor_start + "something".length)
    expect(thread.anchor_occurrence_index).to eq(0)
  end

  # A thread whose anchor never resolved renders nowhere — no highlight, no
  # popover, no way to reach it. "Comment posted" followed by nothing
  # visible is worse than a refusal.
  describe "when the anchor doesn't resolve against the plan" do
    it "refuses to create the thread" do
      expect {
        post plan_comment_threads_path(plan), params: {
          comment_thread: { anchor_text: "text the plan never says", body_markdown: "Lost forever." }
        }
      }.not_to change { [ Coplan::CommentThread.count, Coplan::Comment.count ] }

      expect(response).to redirect_to(plan_page_path(plan))
      expect(flash[:alert]).to include("nowhere to appear")
    end

    it "tells a turbo-stream client with a 422 so it can fall back" do
      post plan_comment_threads_path(plan),
        params: { comment_thread: { anchor_text: "text the plan never says", body_markdown: "Lost." } },
        headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("new-comment-form-error")
      expect(response.body).to include("nowhere to appear")
    end
  end

  it "broadcasts the popover via requestless partial render, never request-scoped HTML" do
    # The popover contains reply/action forms; request-rendered HTML embeds
    # the actor's session authenticity token, which must not be broadcast.
    expect(Coplan::Broadcaster).to receive(:append_to) do |_streamable, **kwargs|
      expect(kwargs[:partial]).to eq("coplan/comment_threads/thread_popover")
      expect(kwargs[:html]).to be_nil
    end

    post plan_comment_threads_path(plan), params: {
      comment_thread: { anchor_text: "world domination", body_markdown: "Broadcast safely." }
    }
  end

  it "broadcasts thread status changes via requestless partial render" do
    thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: alice)
    partials = []
    expect(Coplan::Broadcaster).to receive(:replace_to).twice do |_streamable, **kwargs|
      partials << kwargs[:partial]
      expect(kwargs[:html]).to be_nil
    end

    patch resolve_plan_comment_thread_path(plan, thread)
    expect(partials).to contain_exactly("coplan/comment_threads/thread_popover", "coplan/plans/general_comment_list")
  end

  it "updates the earlier-text list when its last open discussion is resolved or reopened" do
    thread = create(:comment_thread, plan: plan, created_by_user: alice, anchor_text: "world domination")
    thread.comments.create!(author_type: "human", author_id: alice.id, body_markdown: "Old passage feedback")
    thread.update_columns(out_of_date: true)
    headers = { "Accept" => "text/vnd.turbo-stream.html" }

    patch resolve_plan_comment_thread_path(plan, thread), headers: headers
    expect(response.body).to include('target="plan-detached-comments"', "detached-comments--all-resolved")

    patch reopen_plan_comment_thread_path(plan, thread), headers: headers
    expect(response.body).to include('target="plan-detached-comments"')
    expect(response.body).not_to include("detached-comments--all-resolved")
  end

  it "create general comment thread" do
    expect {
      post plan_comment_threads_path(plan),
        params: { comment_thread: { body_markdown: "General feedback." } },
        headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }
    }.to change(Coplan::CommentThread, :count).by(1)
    thread = Coplan::CommentThread.last
    expect(thread.anchor_text).to be_nil
    expect(response.body).to include("plan-general-comment-list", "General feedback.", "comment_thread_#{thread.id}_popover")

    get plan_page_path(plan)
    expect(response.body).to include("plan-general-comment-list", "General feedback.", "comment_thread_#{thread.id}_popover")
  end

  it "resolve thread" do
    thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: alice)
    patch resolve_plan_comment_thread_path(plan, thread)
    expect(response).to redirect_to(plan_page_path(plan))
    thread.reload
    expect(thread.status).to eq("resolved")
  end

  it "resolving a thread clears its unread notifications" do
    thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: bob)
    notification = create(:notification, user: bob, plan: plan, comment_thread: thread, reason: "agent_response")

    patch resolve_plan_comment_thread_path(plan, thread)

    expect(notification.reload.read_at).to be_present
  end

  it "reopen resolved thread" do
    thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: alice)
    thread.resolve!(alice)
    patch reopen_plan_comment_thread_path(plan, thread)
    thread.reload
    expect(thread.status).to eq("open")
    expect(thread.resolved_by_user_id).to be_nil
  end

  it "non-creator, non-plan-author cannot resolve thread" do
    carol = create(:coplan_user)
    sign_in_as(carol)
    thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: bob)
    patch resolve_plan_comment_thread_path(plan, thread)
    expect(response).to have_http_status(:not_found)
    thread.reload
    expect(thread.status).to eq("open")
  end
end

RSpec.describe "Source-backed element comments", type: :request do
  let(:user) { create(:coplan_user) }
  let(:content) { "| A | B |\n|---|---|\n| same | same |\n|||\n" }
  let(:plan) do
    create(:plan, created_by_user: user).tap do |p|
      version = create(:plan_version, plan: p, revision: 2, content_markdown: content)
      p.update!(current_plan_version: version, current_revision: 2)
    end
  end
  let(:targets) do
    html = Commonmarker.to_html(content, options: { render: { sourcepos: true } }, plugins: { syntax_highlighter: nil })
    Coplan::Plans::SourceTargets.new(content).annotate(Nokogiri::HTML.fragment(html))
      .css("[data-source-target]").map { |cell| JSON.parse(cell["data-source-target"]) }
  end

  before { sign_in_as(user) }

  def post_target(token, body: "Please update this cell", **selection)
    post plan_comment_threads_path(plan), params: {
      comment_thread: { source_token: token, anchor_text: "same", anchor_occurrence: 1, body_markdown: body, **selection }
    }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
  end

  it "anchors the selected duplicate, ignoring caller-supplied text and occurrence" do
    target = targets[3]
    post_target(target["token"])
    expect(response).to have_http_status(:ok)
    thread = plan.comment_threads.last
    expect(thread).to have_attributes(anchor_start: target["start"], anchor_end: target["end"],
      anchor_text: " same ", anchor_kind: "table_cell", anchor_revision: 2, plan_version: plan.current_plan_version)
    expect(response.body).to include("data-anchor-kind=\"table_cell\"")
    expect(thread.anchor_context_with_highlight).to include("** same **")
  end

  it "creates an empty-cell comment with an editable source fence" do
    post_target(targets.last["token"])
    expect(response).to have_http_status(:ok)
    expect(plan.comment_threads.last).to have_attributes(anchor_text: "||", anchor_kind: "table_cell")
  end

  it "rejects stale source instead of moving onto identical text in another revision" do
    old_token = targets[3]["token"]
    version = create(:plan_version, plan: plan, revision: 3, content_markdown: "prefix\n\n#{content}")
    plan.update!(current_plan_version: version, current_revision: 3)
    expect { post_target(old_token) }.not_to change(Coplan::CommentThread, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include("source-comment-error", "no longer valid")
  end

  it "rebases a draft on a signed cell selection through an unrelated edit" do
    target = targets[3]
    prefix = "A new introduction.\n\n"
    Coplan::Plans::ReplaceContent.call(plan: plan, new_content: prefix + content,
      base_revision: 2, actor_type: "human", actor_id: user.id)

    post_target(target["token"], selection_revision: 2)

    expect(response).to have_http_status(:ok)
    expect(plan.comment_threads.last).to have_attributes(anchor_start: plan.reload.current_content.rindex(" same "),
      anchor_revision: 3, anchor_kind: "table_cell")
  end

  it "keeps a signed cell draft attached to that cell when the duplicate remains" do
    target = targets[3]
    updated = content.sub("| same | same |", "| same | changed |")
    Coplan::Plans::ReplaceContent.call(plan:, new_content: updated,
      base_revision: 2, actor_type: "human", actor_id: user.id)

    expect { post_target(target["token"], selection_revision: 2) }.not_to change(Coplan::CommentThread, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include('target="source-comment-error"', 'data-selection-changed="true"')
  end

  it "rejects tampered tokens and rolls back empty comments" do
    expect { post_target(targets.last["token"] + "x") }.not_to change(Coplan::CommentThread, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect { post_target(targets.last["token"], body: "") }.not_to change(Coplan::CommentThread, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end
end
