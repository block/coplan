require "rails_helper"

RSpec.describe Coplan::Broadcaster do
  let(:author) { create(:coplan_user) }
  let(:plan) do
    p = Coplan::Plan.create!(title: "Test Plan", created_by_user: author)
    version = Coplan::PlanVersion.create!(
      plan: p, revision: 1,
      content_markdown: "# Hello world\n\nSome content here. [Source](https://example.com/evidence)",
      actor_type: "human", actor_id: author.id
    )
    p.update!(current_plan_version: version, current_revision: 1)
    p
  end

  describe ".replace_plan_after_commit" do
    it "still delivers content if the header broadcast fails" do
      current = plan
      error = RuntimeError.new("Header unavailable")
      allow(described_class).to receive(:render).with(partial: "coplan/plans/header", locals: { plan: current }).and_raise(error)
      expect(Rails.error).to receive(:report).with(error)
      expect(described_class).to receive(:replace_plan_content).with(current, changed_sections: nil)
      described_class.replace_plan_after_commit(current)
    end

    it "does not publish an obsolete render to readers without client ordering guards" do
      current = plan
      newer = create(:plan_version, plan: current, revision: 2)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      allow(described_class).to receive(:render).and_wrap_original do |original, **options|
        html = original.call(**options)
        Coplan::Plan.find(current.id).update!(current_plan_version: newer, current_revision: 2)
        html
      end
      described_class.replace_plan_after_commit(current)
      expect(payloads).to be_empty
    end

    it "reloads content revisions when rendering a metadata-only header change" do
      current = plan
      newer = create(:plan_version, plan: current, revision: 2)
      Coplan::Plan.find(current.id).update!(current_plan_version: newer, current_revision: 2)
      current.update!(visibility: "published")
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      described_class.replace_to(current, target: "plan-header", partial: "coplan/plans/header", locals: { plan: current })
      expect(payloads.join).to include('data-plan-revision="2"', 'data-visibility="published"')
    end

    it "does not restore discussion state captured before a slow body render" do
      current = plan
      thread = create(:comment_thread, plan: current, anchor_text: "Some content", anchor_kind: "table_cell", anchor_revision: 1)
      create(:comment, comment_thread: thread, author_id: author.id)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      allow(described_class).to receive(:render).and_wrap_original do |original, **options|
        html = original.call(**options)
        thread.update!(status: "resolved") if options[:partial] == "coplan/plans/content_body"
        html
      end
      described_class.replace_plan_after_commit(current)
      updates = Nokogiri::HTML.fragment(payloads.join).css("[data-thread-id]")
      expect(updates).not_to be_empty
      expect(updates.map { |node| node["data-thread-status"] }).to all(eq("resolved"))
    end

    it "re-renders a changed discussion so its new anchors and reply reach readers together" do
      current = plan
      thread = create(:comment_thread, plan: current, anchor_text: "Some content", anchor_kind: "table_cell", anchor_revision: 1)
      create(:comment, comment_thread: thread, author_id: author.id)
      newer = create(:plan_version, plan: current, revision: 2, content_markdown: "# Updated\n\nSome content")
      current.update!(current_plan_version: newer, current_revision: 2)
      thread.update_columns(anchor_revision: 2, anchor_start: 12, anchor_end: 24)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      changed = false
      allow(described_class).to receive(:render).and_wrap_original do |original, **options|
        html = original.call(**options)
        if options[:partial] == "coplan/comment_threads/thread_popover" && !changed
          changed = true
          create(:comment, comment_thread: Coplan::CommentThread.find(thread.id), author_id: author.id, body_markdown: "New reply")
        end
        html
      end
      described_class.replace_plan_after_commit(current)
      fragment = Nokogiri::HTML.fragment(payloads.join)
      expect(fragment.at_css('turbo-stream[target="plan-content-body"]')).to be_present
      update = fragment.at_css("[data-thread-id='#{thread.id}']")
      expect(update).to be_present
      expect(update["data-anchor-digest"]).to eq(Digest::SHA256.hexdigest(newer.content_markdown))
      expect(update["data-anchor-start"]).to eq("12")
      expect(update["data-anchor-end"]).to eq("24")
      expect(update.text).to include("New reply")
      expect(thread.comments.count).to eq(2)
    end

    it "leaves body and anchors together when a discussion changes on every render" do
      current = plan
      thread = create(:comment_thread, plan: current, anchor_text: "Some content", anchor_kind: "table_cell", anchor_revision: 1)
      comment = create(:comment, comment_thread: thread, author_id: author.id)
      payloads = []
      renders = 0
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      allow(described_class).to receive(:render).and_wrap_original do |original, **options|
        html = original.call(**options)
        if options[:partial] == "coplan/comment_threads/thread_popover"
          renders += 1
          comment.update_column(:body_markdown, "Reply edit #{renders}")
        end
        html
      end
      described_class.replace_plan_after_commit(current)
      expect(renders).to be_between(1, 3)
      expect(payloads.join).not_to include('target="plan-content-body"', %(target="#{ActionView::RecordIdentifier.dom_id(thread)}"))
    end

    it "does not overwrite provenance backfilled during header rendering" do
      current = plan
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      allow(described_class).to receive(:render).and_wrap_original do |original, **options|
        html = original.call(**options)
        if options[:partial] == "coplan/plans/header"
          Coplan::Plan.find(current.id).update_columns(writing_provenance_summary: { "backfilled" => true })
        end
        html
      end
      described_class.replace_plan_after_commit(current)
      expect(payloads.join).not_to include('target="plan-header"')
      expect(payloads.join).to include('target="plan-content-body"')
    end

    it "uses stream actions understood by already-open readers" do
      current = plan
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      described_class.replace_plan_after_commit(current)
      actions = Nokogiri::HTML.fragment(payloads.join).css("turbo-stream").map { |stream| stream["action"] }
      expect(actions).to include("replace", "coplan-replace-if-clean")
      expect(actions - %w[replace coplan-replace-if-clean]).to be_empty
    end

    it "skips a version superseded before the outer transaction commits" do
      current = plan
      expect(described_class).not_to receive(:replace_plan_content)
      ActiveRecord::Base.transaction(requires_new: true) do
        described_class.replace_plan_after_commit(current)
        newer = create(:plan_version, plan: current, revision: 2)
        current.update!(current_plan_version: newer, current_revision: 2)
      end
    end
  end

  it "uses the configured locale on a single-language host" do
    thread = create(:comment_thread, plan: plan)
    comment = create(:comment, comment_thread: thread, author_id: author.id, created_at: 2.days.ago)
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to)

    I18n.with_locale(:es) do
      described_class.append_to(plan, target: "comments", partial: "coplan/comments/comment", locals: { comment: comment })
      expect(I18n.locale).to eq(:es)
    end

    expect(Turbo::StreamsChannel).to have_received(:broadcast_append_to).with(plan, target: "comments", html: a_string_including("2 days ago"))
  end

  it "sends the same discussion to English and Spanish viewers with localized controls" do
    allow(Coplan.configuration).to receive(:ui_locales).and_return(%i[en es])
    thread = create(:comment_thread, plan: plan)
    comment = create(:comment, comment_thread: thread, author_id: author.id,
      body_markdown: "Keep this authored comment.", created_at: 2.days.ago)
    payloads = {}
    allow(Turbo::StreamsChannel).to receive(:broadcast_append_to) do |stream, target:, html:|
      payloads[stream] = [ target, Nokogiri::HTML.fragment(html).text.squish ]
    end

    I18n.with_locale(:es) do
      described_class.append_to(plan, target: "comments", partial: "coplan/comments/comment", locals: { comment: comment })
      expect(I18n.locale).to eq(:es)
    end

    expect(payloads.keys).to match_array([ [ plan, "ui-en" ], [ plan, "ui-es" ] ])
    expect(payloads.fetch([ plan, "ui-en" ])).to match([ "comments",
      a_string_including("2 days ago", "Keep this authored comment.") ])
    expect(payloads.fetch([ plan, "ui-es" ])).to match([ "comments",
      a_string_including("hace 2 días", "Keep this authored comment.") ])
  end

  describe ".replace_plan_content" do
    # Ensure plan is built BEFORE we start spying, so setup-time broadcasts
    # (from Coplan::Plan.create! / Coplan::PlanVersion.create!) don't pollute
    # the captured payloads.
    before { plan }

    it "broadcasts the document body" do
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_streamable, content:|
        payloads << content.to_s
      end

      described_class.replace_plan_content(plan)

      expect(payloads.size).to eq(1)
      expect(payloads.first).to include('action="coplan-replace-if-clean"')
      expect(payloads.first).to include('target="plan-content-body"')
      expect(payloads.first).to include('data-revision="1"')
      # The fresh markdown render is wrapped in a <template>
      expect(payloads.first).to include("<template>")
      expect(payloads.first).to include("Hello world")
    end

    it "includes section attribution with a live content update" do
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_streamable, content:|
        payloads << content.to_s
      end
      changes = Coplan::Plans::ChangedSections::Result.new(keys: [ "plan-content" ], rewritten: false)

      I18n.with_locale(:es) do
        described_class.replace_plan_content(plan, changed_sections: changes)
      end

      stream = Nokogiri::HTML.fragment(payloads.first).at_css("turbo-stream")
      update = JSON.parse(stream["data-section-update"])
      expect(update).to include("by" => author.name, "at" => plan.current_plan_version.created_at.iso8601,
        "revision" => plan.current_revision, "ago" => "less than a minute ago")
    end

    it "refreshes attribution for writes without a diff flash, without crediting untouched sections" do
      original = "## Design\n\nKeep the design.\n\n## Rollout\n\nOriginal rollout.\n"
      set_version_fixture(plan.current_plan_version, content_markdown: original)
      version = create(:plan_version, plan: plan, revision: 2, actor_id: author.id,
        content_markdown: original.sub("Original rollout", "New rollout"))
      plan.update!(current_plan_version: version, current_revision: 2)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_streamable, content:|
        payloads << content.to_s
      end

      described_class.replace_plan_content(plan)

      stream = Nokogiri::HTML.fragment(payloads.first).at_css("turbo-stream")
      update = JSON.parse(stream["data-section-update"])
      expect(update["keys"]).to eq([ "rollout" ])
      expect(stream["data-changed-sections"]).to be_nil
    end

    it "preserves extensive rewrite metadata even without a diff flash" do
      original = %w[Design Data Rollout Testing].map { |title| "## #{title}\n\nOriginal #{title} body.\n" }.join("\n")
      set_version_fixture(plan.current_plan_version, content_markdown: original)
      version = create(:plan_version, plan: plan, revision: 2, actor_id: author.id,
        content_markdown: original.gsub("Original", "Entirely new"))
      plan.update!(current_plan_version: version, current_revision: 2)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_streamable, content:|
        payloads << content.to_s
      end

      described_class.replace_plan_content(plan)

      update = JSON.parse(Nokogiri::HTML.fragment(payloads.first).at_css("turbo-stream")["data-section-update"])
      expect(update).to include("keys" => [], "rewritten" => true, "revision" => 2)
    end

    it "batches structured source refreshes without replacing prose threads or leaking session tokens" do
      threads = 3.times.map do
        thread = create(:comment_thread, plan: plan, anchor_text: "Some content")
        thread.update_column(:anchor_kind, "table_cell")
        create(:comment, comment_thread: thread, author_id: author.id)
        thread
      end
      prose = create(:comment_thread, plan: plan, anchor_text: "Hello world")
      create(:comment, comment_thread: prose, author_id: author.id)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_streamable, content:|
        payloads << content.to_s
      end

      described_class.replace_plan_content(plan)

      expect(payloads.size).to eq(1)
      updates = Nokogiri::HTML.fragment(payloads.last).css('turbo-stream[action="replace"]')
      expect(updates.map { |update| update["target"] }).to match_array(threads.map { |thread| ActionView::RecordIdentifier.dom_id(thread) })
      expect(updates.map { |update| update["action"] }).to all(eq("replace"))
      expect(updates.map { |update| update["data-revision"] }).to all(eq(plan.current_revision.to_s))
      threads.each do |thread|
        expect(payloads.last).to include(%(data-thread-id="#{thread.id}"))
      end
      expect(payloads.last).not_to include(prose.id, 'name="authenticity_token"')
    end

    it "reflects the latest revision so stale-tab clients can ignore self-broadcasts" do
      version2 = Coplan::PlanVersion.create!(
        plan: plan, revision: 2,
        content_markdown: "# Updated\n\nMore content.",
        actor_type: "local_agent", actor_id: author.id
      )
      plan.update!(current_plan_version: version2, current_revision: 2)

      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_, content:|
        payloads << content.to_s
      end

      described_class.replace_plan_content(plan.reload)

      expect(payloads.first).to include('data-revision="2"')
      expect(payloads.first).to include("Updated")
    end
  end

  describe ".replace_plan_references" do
    before { plan }

    it "preserves citation edit controls in live replacements" do
      allow(Coplan::ApplicationController.helpers).to receive(:plan_citation_back_matter).and_return(
        { html: '<section data-footnotes><ol><li id="fn-catalog"><p>Catalog source.</p></li></ol></section>', cited_urls: [], count: 1 })
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |_streamable, content:| payloads << content.to_s }
      described_class.replace_plan_references(plan)
      expect(payloads.first).to include('data-citation-label="catalog"', 'coplan--inline-editor#editCitation')
    end

    it "broadcasts unified back matter after extracted references exist" do
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) do |_streamable, content:|
        payloads << content.to_s
      end

      described_class.replace_plan_references(plan)

      expect(payloads.size).to eq(4)
      expect(payloads.first).to include('action="coplan-replace-if-clean"')
      expect(payloads.first).to include('target="plan-citations"')
      expect(payloads.first).to include('data-revision="1"')
      expect(payloads.second).to include('target="plan-extracted-references"')
      expect(payloads.second).to include("Source")
      expect(payloads.third).to include('target="references-count"')
      expect(payloads.fourth).to include('target="nav-references-count"')
      expect(payloads.join).not_to include("authenticity_token")
    end
  end
end
