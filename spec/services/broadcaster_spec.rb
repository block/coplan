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

      expect(payloads.size).to eq(2)
      updates = Nokogiri::HTML.fragment(payloads.last).css("turbo-stream")
      expect(updates.map { |update| update["target"] }).to match_array(threads.map { |thread| ActionView::RecordIdentifier.dom_id(thread) })
      expect(updates.map { |update| update["action"] }).to all(eq("replace"))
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

    it "localizes attribution across a delayed burst and revision-fences its discussions" do
      allow(Coplan.configuration).to receive(:ui_locales).and_return(%i[en es])
      thread = create(:comment_thread, plan: plan, anchor_text: "Some content")
      thread.update_column(:anchor_kind, "table_cell")
      create(:comment, comment_thread: thread, author_id: author.id)
      payloads = Hash.new { |hash, key| hash[key] = [] }
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |stream, content:| payloads[stream] << content.to_s }
      changes = Coplan::Plans::ChangedSections::Result.new(keys: [ "design" ], rewritten: false)

      described_class.replace_plan_content(plan, immediate: true, changed_sections: changes,
        section_versions: { "design" => plan.current_plan_version })

      %i[en es].each do |locale|
        body, discussions = payloads.fetch([ plan, "ui-#{locale}" ])
        stream = Nokogiri::HTML.fragment(body).at_css("turbo-stream")
        expect(JSON.parse(stream["data-changed-sections"])["keys"]).to eq([ "design" ])
        attribution = JSON.parse(stream["data-section-update"])["updates"]["design"]
        expected = I18n.with_locale(locale) { Coplan::ApplicationController.helpers.section_update_details(plan.current_plan_version) }
        expect(attribution).to eq(expected.stringify_keys)
        projection = Nokogiri::HTML.fragment(discussions).at_css("turbo-stream")
        expect(projection["action"]).to eq("coplan-replace-projection")
        expect(projection["data-revision"]).to eq(plan.current_revision.to_s)
      end
    end

    it "discards a delayed render if a save commits while its projections are being read" do
      allow(described_class).to receive(:render).and_wrap_original do |method, **args|
        html = method.call(**args)
        Coplan::Plan.where(id: plan.id).update_all(current_revision: 2)
        html
      end
      expect(Turbo::StreamsChannel).not_to receive(:broadcast_stream_to)
      described_class.replace_plan_content(plan, immediate: true)
    end

    it "holds citation and provenance projections for the matching displayed revision" do
      allow(Coplan.configuration).to receive(:async_document_updates).and_return(true)
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |_, content:| payloads << content.to_s }
      described_class.replace_plan_references(plan)
      described_class.replace_to(plan, target: "plan-header", partial: "coplan/plans/header", locals: { plan: })
      described_class.replace_to(plan, target: "writing-provenance", partial: "coplan/plans/writing_provenance", locals: { plan: })
      streams = payloads.flat_map { |html| Nokogiri::HTML.fragment(html).css("turbo-stream") }
      expect(streams.map { |stream| stream["action"] }).to all(eq("coplan-replace-projection"))
      expect(streams.map { |stream| stream["data-revision"] }).to all(eq("1"))
      expect(streams.map { |stream| stream["target"] }).to include("plan-header")
      expect(streams.first["data-projection-update"]).to eq("true")
      expect(streams.last["data-projection-update"]).to be_nil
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

RSpec.describe "Delayed document refresh", type: :model do
  self.use_transactional_tests = false

  before do
    @plan = create(:plan)
    @author = @plan.created_by_user
    Coplan.configuration.async_document_updates = true
  end

  after do
    Coplan.configuration.async_document_updates = false
    @plan.update_columns(current_plan_version_id: nil)
    @plan.destroy!
    @author.destroy!
  end

  it "waits ten seconds after commit and does not render during the save" do
    expect(Coplan::Broadcaster).not_to receive(:render)
    scheduled = instance_double(ActiveJob::ConfiguredJob)
    expect(Coplan::DocumentUpdateJob).to receive(:set).with(wait: 10.seconds).and_return(scheduled)
    expect(scheduled).to receive(:perform_later).with(@plan.id, @plan.current_revision) do
      expect(ActiveRecord::Base.connection.transaction_open?).to be(false)
    end
    Coplan::Plan.transaction { Coplan::Broadcaster.replace_plan_content(@plan) }
  end

  it "does not deliver a rolled-back save" do
    expect(Coplan::DocumentUpdateJob).not_to receive(:set)
    Coplan::Plan.transaction do
      Coplan::Broadcaster.replace_plan_content(@plan)
      raise ActiveRecord::Rollback
    end
  end

  it "does not fail a committed save when the queue is unavailable" do
    allow(Coplan::DocumentUpdateJob).to receive(:set).and_raise("queue unavailable")
    allow(Rails.error).to receive(:report)
    expect {
      Coplan::Plan.transaction { Coplan::Broadcaster.replace_plan_content(@plan) }
    }.not_to raise_error
    expect(Rails.error).to have_received(:report)
  end
end
