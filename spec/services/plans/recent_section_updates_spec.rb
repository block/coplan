require "rails_helper"

RSpec.describe Coplan::Plans::RecentSectionUpdates do
  let(:plan) { create(:plan) }
  let(:original) { "## Design\n\nOriginal design.\n\n## Rollout\n\nOriginal rollout.\n" }

  def append(content, at: Time.current)
    version = create(:plan_version, plan:, revision: plan.current_revision + 1,
      content_markdown: content, actor_id: plan.created_by_user_id, created_at: at)
    plan.update!(current_plan_version: version, current_revision: version.revision)
    version
  end

  before { set_version_fixture(plan.current_plan_version, content_markdown: original, created_at: 1.hour.ago) }

  it "retains the latest author and timestamp for each section in a burst" do
    first = append(original.sub("Original design", "Updated design"), at: 5.seconds.ago)
    second = append(first.content_markdown.sub("Original rollout", "Updated rollout"))
    updates = described_class.call(plan:)
    expect(updates.changes.keys).to match_array(%w[design rollout])
    expect(updates.versions.transform_values(&:revision)).to eq("design" => 2, "rollout" => 3)
    expect(updates.versions["design"].created_at).to eq(first.created_at)
    expect(updates.versions["rollout"].actor_user).to eq(second.actor_user)
    expect(updates.versions.values).to all(satisfy { |version| !version.has_attribute?(:content_markdown) })
  end

  it "stops at a quiet gap and excludes an earlier editing burst" do
    first = append(original.sub("Original design", "Updated design"), at: 20.seconds.ago)
    append(first.content_markdown.sub("Original rollout", "Updated rollout"))
    expect(described_class.call(plan:).changes.keys).to eq([ "rollout" ])
  end

  it "credits the latest edit when a section changes more than once" do
    first = append(original.sub("Original design", "First design"), at: 5.seconds.ago)
    append(first.content_markdown.sub("First design", "Latest design"))
    expect(described_class.call(plan:).versions.transform_values(&:revision)).to eq("design" => 3)
  end

  it "keeps extensive rewrites flash-free even if another edit follows" do
    content = %w[Design Data Rollout Testing].map { |title| "## #{title}\n\nOriginal #{title} body.\n" }.join("\n")
    set_version_fixture(plan.current_plan_version, content_markdown: content)
    first = append(content.gsub("Original", "Entirely new"), at: 5.seconds.ago)
    append(first.content_markdown.sub("Entirely new Design", "Revised Design"))
    updates = described_class.call(plan:)
    expect(updates.changes).to be_rewritten
    expect(updates.changes.keys).to be_empty
    expect(updates.versions["design"].revision).to eq(3)
  end

  it "bounds full-document comparisons during a continuous autosave session" do
    (described_class::MAX_VERSIONS + 2).times do |index|
      append(original.sub("Original design", "Design #{index}"), at: Time.current + index.seconds)
    end
    expect(Coplan::Plans::ChangedSections).to receive(:call).exactly(described_class::MAX_VERSIONS).times.and_call_original
    updates = described_class.call(plan:)
    expect(updates.changes).to be_rewritten
    expect(updates.changes.keys).to be_empty
    expect(updates.versions).to be_empty
  end
end
