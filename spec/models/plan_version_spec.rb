require "rails_helper"

RSpec.describe Coplan::PlanVersion, type: :model do
  it "is valid with valid attributes" do
    plan = create(:plan)
    version = plan.current_plan_version
    expect(version).to be_valid
  end

  it "computes sha256 automatically" do
    version = build(:plan_version, content_markdown: "test content", content_sha256: nil)
    expect(version).to be_valid
    expect(version.content_sha256).to eq(Digest::SHA256.hexdigest("test content"))
  end

  it "protects persisted body, hash and version identity while allowing provenance backfills" do
    version = create(:plan).current_plan_version
    { content_markdown: "changed", content_sha256: "bad", revision: 9, plan_id: SecureRandom.uuid, id: SecureRandom.uuid }.each do |field, value|
      expect { version.update_columns(field => value) }.to raise_error(ActiveRecord::ActiveRecordError)
    end
    expect { version.update!(content_markdown: "changed") }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    version.reload.update!(writing_provenance: { "backfill" => true })
    expect(version.reload.writing_provenance).to eq("backfill" => true)
  end

  it "rejects a supplied hash that differs from the stored bytes and fails closed on corrupt legacy data" do
    expect(build(:plan_version, content_markdown: "body", content_sha256: "wrong")).not_to be_valid
    version = create(:plan).current_plan_version
    Coplan::PlanVersion.where(id: version.id).update_all(content_markdown: "tampered")
    expect { version.reload.verified_content! }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "validates revision uniqueness per plan" do
    plan = create(:plan)
    existing_version = plan.current_plan_version
    version = build(:plan_version, plan: plan, revision: existing_version.revision)
    expect(version).not_to be_valid
    expect(version.errors[:revision]).to include("has already been taken")
  end

  it "validates actor_type inclusion" do
    version = build(:plan_version, actor_type: "robot")
    expect(version).not_to be_valid
  end

  describe "#history_line_changes" do
    let(:plan) { create(:plan) }

    def add_version(revision, content, diff: nil)
      create(:plan_version, plan: plan, revision: revision, content_markdown: content, diff_unified: diff)
    end

    it "stores each line in the initial snapshot as an addition" do
      expect(plan.current_plan_version.content_markdown.lines.size).to eq(3)
      expect(plan.current_plan_version.reload.history_line_changes).to eq([ 3, 0 ])
    end

    it "stores additions and removals in the stored text diff" do
      version = add_version(2, "# Plan\n\nnew\nanother\n", diff: " unchanged\n-old\n+new\n+another\n")

      expect(version.reload.history_line_changes).to eq([ 2, 1 ])
    end

    it "compares imported snapshots without a stored diff" do
      set_version_fixture(plan.current_plan_version, content_markdown: "# Plan\n\nBefore\n")
      version = add_version(2, "# Plan\n\nAfter\n")

      expect(version.reload.history_line_changes).to eq([ 1, 1 ])
    end

    it "records no change for a version identical to the previous revision" do
      version = add_version(2, plan.current_content)

      expect(version.reload.history_line_changes).to eq([ 0, 0 ])
    end

    it "has no counts when the previous revision is missing" do
      version = add_version(3, "# Plan\n\nAfter a gap\n")

      expect(version.reload.history_line_changes).to be_nil
    end
  end

  describe ".fill_line_counts" do
    let(:plan) { create(:plan) }

    it "counts versions saved before counts were stored, once, as creation would have" do
      create(:plan_version, plan: plan, revision: 2, content_markdown: "A\nB\n", diff_unified: " A\n+B\n")
      create(:plan_version, plan: plan, revision: 3, content_markdown: "A\nC\nD\n")
      create(:plan_version, plan: plan, revision: 4, content_markdown: "A\nC\nD\n")
      expected = [ [ 3, 0 ], [ 1, 0 ], [ 2, 1 ], [ 0, 0 ] ]
      expect(plan.plan_versions.map(&:history_line_changes)).to eq(expected)
      described_class.where(plan_id: plan.id).update_all(lines_added: nil, lines_removed: nil)

      listed = plan.plan_versions.for_list.to_a
      described_class.fill_line_counts(listed)

      expect(listed.map(&:history_line_changes)).to eq(expected)
      expect(plan.plan_versions.reload.map(&:history_line_changes)).to eq(expected)
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] }
      described_class.fill_line_counts(plan.plan_versions.for_list.to_a.tap { queries.clear })
      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty
    end
  end
end
