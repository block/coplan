require "rails_helper"

RSpec.describe Coplan::Plan, type: :model do
  it "is valid with valid attributes" do
    plan = create(:plan)
    expect(plan).to be_valid
  end

  it "requires title" do
    plan = build(:plan, title: nil)
    expect(plan).not_to be_valid
    expect(plan.errors[:title]).to include("can't be blank")
  end

  it "validates visibility inclusion" do
    plan = create(:plan)
    plan.visibility = "invalid"
    expect(plan).not_to be_valid
  end

  it "is born published" do
    plan = Coplan::Plan.new
    expect(plan.visibility).to eq("published")
  end

  # Untyped plans are unrepresentable: belongs_to presence + NOT NULL in
  # the schema. Creation stays type-optional — the General catch-all fills
  # in — so no caller is forced to pick a type.
  describe "plan type requirement" do
    it "defaults to the General type when created without one" do
      plan = create(:plan)
      expect(plan.plan_type.name).to eq("General")
    end

    it "keeps an explicitly chosen type" do
      rfc = create(:plan_type, name: "RFC")
      plan = create(:plan, plan_type: rfc)
      expect(plan.plan_type).to eq(rfc)
    end

    it "cannot have its type cleared after creation" do
      plan = create(:plan)
      plan.plan_type = nil
      expect(plan).not_to be_valid
      expect(plan.errors[:plan_type]).to be_present
    end
  end

  it "returns current content from version" do
    plan = create(:plan)
    expect(plan.current_content).to include(plan.title)
  end

  it "orders same-second history revisions newest first while retaining metadata events" do
    travel_to Time.current.change(usec: 0) do
      plan = create(:plan)
      create(:plan_version, plan: plan, revision: 2)
      create(:plan_version, plan: plan, revision: 3)
      create(:plan_event, plan: plan)

      items = plan.history_items
      expect(items.select { |item| item.history_kind == :version }.map(&:revision)).to eq([ 3, 2, 1 ])
      expect(items.select { |item| item.history_kind == :event }).not_to be_empty
    end
  end

  it "lists history versions without reading their bodies, diffs or payloads" do
    plan = create(:plan)
    create(:plan_version, plan: plan, revision: 2, content_markdown: "# Plan\n\nNext\n", diff_unified: "-old\n+new\n")
    create(:plan_version, plan: plan, revision: 3, content_markdown: "# Plan\n\nLast\n")

    items = nil
    expect(multi_row_version_body_reads { items = plan.history_items }).to be_empty
    versions = items.select { |item| item.history_kind == :version }
    expect(versions.map(&:history_line_changes)).to eq([ [ 1, 1 ], [ 1, 1 ], [ 3, 0 ] ])
    expect { versions.first.content_markdown }.to raise_error(ActiveModel::MissingAttributeError)
  end

  describe "where it lives" do
    let(:author) { create(:coplan_user) }

    it "is the folder it's filed in" do
      plan = create(:plan, :published, created_by_user: author)
      folder = create(:folder, created_by_user: author)
      placement = create(:plan_placement, plan: plan, folder: folder)

      expect(plan.placement).to eq(placement)
      expect(plan.folder).to eq(folder)
      expect(plan.library).to eq(author.library)
    end

    # Unfiled isn't homeless: the plan sits at the root of the library it
    # was written in, which is what /<handle>/<slug> addresses.
    it "falls back to the author's library when filed nowhere" do
      plan = create(:plan, :published, created_by_user: author)

      expect(plan.placement).to be_nil
      expect(plan.folder).to be_nil
      expect(plan.library).to eq(author.library)
    end
  end

  # THE discovery predicate (mirrored by PlanPolicy#listed?). Everything a
  # user can be shown in a list routes through one of these two scopes.
  describe ".visible_to" do
    let(:author) { create(:coplan_user) }
    let(:viewer) { create(:coplan_user) }

    it "is published plans plus the user's own drafts — nobody else's" do
      published = create(:plan, :published, created_by_user: author)
      own_draft = create(:plan, :draft, created_by_user: viewer)
      others_draft = create(:plan, :draft, created_by_user: author)

      visible = Coplan::Plan.visible_to(viewer)
      expect(visible).to include(published, own_draft)
      expect(visible).not_to include(others_draft)
    end
  end

  describe ".publicly_listed" do
    let(:author) { create(:coplan_user) }

    it "is published-and-active only: drafts and archived plans stay hidden" do
      published = create(:plan, :published, created_by_user: author)
      draft = create(:plan, :draft, created_by_user: author)
      archived = create(:plan, :archived, created_by_user: author)

      listed = Coplan::Plan.publicly_listed
      expect(listed).to include(published)
      expect(listed).not_to include(draft)
      expect(listed).not_to include(archived)
    end
  end

  describe "search_text denormalization (COPLAN-21)" do
    it "is populated from title, author name, tag names, and stripped current content" do
      author = create(:coplan_user, name: "Carmen Author")
      plan = create(:plan,
        :considering,
        created_by_user: author,
        title: "Quarterly Strategy Document")
      plan.tags = [ Coplan::Tag.find_or_create_by!(name: "strategy") ]
      plan.reload

      expect(plan.search_text).to include("Quarterly Strategy Document")
      expect(plan.search_text).to include("Carmen Author")
      expect(plan.search_text).to include("strategy")
      expect(plan.search_text).to include(plan.title)
    end

    it "refreshes when the title changes" do
      plan = create(:plan, :considering, title: "Original Title")
      retitle_plan(plan, "Renamed Plan")
      expect(plan.reload.search_text).to include("Renamed Plan")
      expect(plan.search_text).not_to include("Original Title")
    end

    it "refreshes when a tag is added" do
      plan = create(:plan, :considering)
      expect(plan.search_text).not_to include("infrastructure")
      plan.tags = [ Coplan::Tag.find_or_create_by!(name: "infrastructure") ]
      expect(plan.reload.search_text).to include("infrastructure")
    end

    it "refreshes every associated plan when a tag is renamed" do
      tag = Coplan::Tag.find_or_create_by!(name: "old-name")
      plan = create(:plan, :considering)
      plan.tags = [ tag ]
      expect(plan.reload.search_text).to include("old-name")

      tag.update!(name: "new-name")

      expect(plan.reload.search_text).to include("new-name")
      expect(plan.search_text).not_to include("old-name")
    end

    it "does not crash when the PlanTag callback fires after the parent plan is destroyed" do
      # Simulates the after_commit on PlanTag running when its parent Plan
      # row is already gone — this happens during dependent: :destroy cascade.
      plan = create(:plan, :considering)
      plan.tags = [ Coplan::Tag.find_or_create_by!(name: "platform") ]
      plan_tag = plan.plan_tags.first
      allow(plan_tag).to receive(:plan).and_return(plan)
      allow(plan).to receive(:destroyed?).and_return(true)
      expect { plan_tag.send(:refresh_plan_search_text) }.not_to raise_error
    end

    it "refreshes when current_plan_version_id changes (new content version)" do
      plan = create(:plan, :considering)
      new_version = create(:plan_version,
        plan: plan,
        revision: plan.current_revision + 1,
        content_markdown: "# Brand new content with marker_word_xyz",
        actor_id: plan.created_by_user_id)
      plan.update!(current_plan_version: new_version, current_revision: new_version.revision)
      expect(plan.reload.search_text).to include("marker_word_xyz")
    end
  end

  describe ".search (COPLAN-21)" do
    # InnoDB FULLTEXT writes are not visible to MATCH … AGAINST inside the
    # same transaction (the FTS index maintains its own visibility tracking).
    # The transactional-fixture wrapping would hide every row we insert, so
    # these examples manage cleanup manually.
    self.use_transactional_tests = false

    after do
      truncate_plan_tables
    end

    let!(:author) { create(:coplan_user, name: "Tessa Engineer") }
    let!(:other_author) { create(:coplan_user) }

    let!(:published) do
      create(:plan, :considering, created_by_user: author, title: "Sitewide Search Modal")
    end

    let!(:other_published) do
      create(:plan, :considering, created_by_user: other_author, title: "Sitewide Reporting Dashboard")
    end

    let!(:brainstorm) do
      create(:plan, :brainstorm, created_by_user: author, title: "Sitewide Brainstorm Notes")
    end

    it "matches whole words in the title" do
      results = Coplan::Plan.search("modal", user: author).to_a
      expect(results).to include(published)
      expect(results).not_to include(other_published)
    end

    it "supports prefix matching for search-as-you-type" do
      results = Coplan::Plan.search("repor", user: author).to_a
      expect(results).to include(other_published)
    end

    it "hides brainstorm plans from other users" do
      results = Coplan::Plan.search("sitewide", user: other_author).to_a
      expect(results).to include(published, other_published)
      expect(results).not_to include(brainstorm)
    end

    it "includes the author's own brainstorm plans" do
      results = Coplan::Plan.search("sitewide", user: author).to_a
      expect(results).to include(brainstorm)
    end

    it "returns no results for a blank query" do
      expect(Coplan::Plan.search("", user: author).to_a).to eq([])
    end

    it "ignores FULLTEXT boolean operators in user input" do
      expect {
        Coplan::Plan.search("+modal -reporting", user: author).to_a
      }.not_to raise_error
    end
  end
end
