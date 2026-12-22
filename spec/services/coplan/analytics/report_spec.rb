require "rails_helper"

RSpec.describe Coplan::Analytics::Report do
  let(:today) { Date.new(2026, 12, 9) }
  let(:report) { described_class.new(days: 7, today: today) }
  let(:plan) { create(:plan) }

  def revision(n, type, day: today, **attrs)
    create(:plan_version, plan: plan, revision: n, actor_type: type, created_at: day.to_time(:utc), **attrs)
  end

  it "counts saved edits, historical identities and missing tool names by UTC date" do
    token = create(:api_token, metadata: { harness: "codex" })
    revision(2, "human", day: today - 6)
    revision(3, "local_agent", api_token: token, agent_name: "My assistant")
    revision(4, "cloud_persona")
    revision(5, "human", agent_name: "Claude Code")
    revision(6, "human").update_column(:writing_provenance, { write_source: { kind: "ai", harness: "goose" } })
    revision(7, "system")
    revision(8, "local_agent", day: today - 7)
    revision(9, "human", day: today + 1)

    expect(report.editors[:human]).to eq(today - 6 => 1)
    expect(report.totals(report.editors)).to eq(human: 1, local_agent: 3, cloud_persona: 1, unknown: 0)
    expect(report.totals(report.tools)).to eq("Codex" => 1, "Claude" => 1, "Goose" => 1, :unspecified => 1)
  end

  it "uses the preserved agent name when the revision has no name or harness" do
    revision(2, "human").update_column(:writing_provenance, { write_source: { kind: "ai", agent_name: "Claude Code" } })
    expect(report.totals(report.tools)).to eq("Claude" => 1)
    expect(report.totals(report.editors)).to include(human: 0, local_agent: 1)
  end

  it "counts both edit breakdowns in one query after attribution repairs" do
    version = revision(2, "human")
    expect(described_class.new(today: today).editors[:human]).to eq(today => 1)
    # A history backfill can replace the attribution after the version was saved.
    version.update_column(:writing_provenance, {
      write_source: { kind: "ai", harness: "codex" }, runs: [ [ 10, "source" ] ] * 4_000
    })

    queries = []
    capture = lambda do |*, payload|
      queries << payload[:sql] if payload[:sql].match?(/\bFROM [`"]coplan_plan_versions[`"]/i)
    end
    ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
      expect(report.editors[:local_agent]).to eq(today => 1)
      expect(report.tools).to eq("Codex" => { today => 1 })
    end
    expect(queries.size).to eq(1)
    next unless Coplan::PlanVersion.connection.adapter_name.match?(/mysql|trilogy/i)

    expect(queries.first).not_to match(/writing_provenance|content_markdown|diff_unified/i)

    # MySQL computes virtual columns from the full map on a table scan.
    # Keep every filter and grouping column in a single date-led index.
    indexes = Coplan::PlanVersion.connection.indexes(:coplan_plan_versions)
    date_indexes = indexes.map(&:columns).select { |columns| columns.first == "created_at" }
    expect(date_indexes).to include(a_collection_including(
      "revision", "analytics_actor_type", "analytics_named_agent", "api_token_id", "source_kind", "source_harness", "source_agent_name"
    ))
  end

  it "preserves full saved tool identities across the host migration" do
    long_name = "x" * 243 + " Claude Code"
    revision(2, "human").update_column(:writing_provenance, { write_source: { kind: "ai", agent_name: long_name } })
    revision(3, "local_agent", agent_name: "Goose").update_column(:writing_provenance,
      { write_source: { kind: "ai", agent_name: " \t", harness: " " } })
    revision(4, "human", agent_name: " ").update_column(:writing_provenance, nil)
    expect(report.editors[:human]).to eq(today => 1)
    expect(report.tools).to eq("Claude" => { today => 1 }, "Goose" => { today => 1 })

    columns = Coplan::PlanVersion.column_names - %w[analytics_actor_type analytics_named_agent source_kind source_harness source_agent_name]
    allow(Coplan::PlanVersion).to receive(:column_names).and_return(columns)
    legacy = described_class.new(days: 7, today: today)
    expect(legacy.tools).to eq(report.tools)
    expect(legacy.editors).to eq(report.editors)
  end

  it "keeps ambiguous legacy editor labels out of human share" do
    day = Date.new(2026, 8, 14)
    revision(2, "human", day: day)
    revision(3, "human", day: day, agent_name: "Codex")
    history = described_class.new(ending: day, days: 7, today: today)
    expect(history.totals(history.editors)).to include(unknown: 1, human: 0, local_agent: 1)
  end

  it "counts plans by their current type and includes soft-deleted comments" do
    plan.update_columns(created_at: today.to_time(:utc))
    comment = create(:comment, comment_thread: create(:comment_thread, plan: plan), created_at: today.to_time(:utc))
    comment.soft_delete!
    expect(report.plans).to eq(plan.plan_type.name => { today => 1 })
    expect(report.comments).to eq(comments: { today => 1 })
  end

  it "distinguishes unrecorded traffic from zero and deduplicates active users" do
    expect(report.tracked_days).to eq(0)
    at = (today - 2).to_time(:utc)
    2.times { Coplan::Analytics::DailyActivity.record("page_view", user_id: "one", at: at) }
    Coplan::Analytics::DailyActivity.record("plan_created", user_id: "two", at: at)
    measured = described_class.new(days: 7, today: today)
    expect(measured.tracked_days).to eq(3)
    expect(measured.page_views[:page_views]).to eq(today - 2 => 2)
    expect(measured.active_users[:active_users]).to eq(today - 2 => 2)
  end

  it "uses the UTC boundary for hosts storing local timestamps" do
    original_tz = ENV["TZ"]
    previous = ActiveRecord.default_timezone
    ENV["TZ"] = "America/Chicago"
    ActiveRecord.default_timezone = :local
    revision(2, "human", day: today - 6)
    plan.update_columns(created_at: today.to_time(:utc))
    expect(report.editors[:human]).to eq(today - 6 => 1)
    expect(report.plans).to eq(plan.plan_type.name => { today => 1 })
  ensure
    ActiveRecord.default_timezone = previous
    ENV["TZ"] = original_tz
  end

  it "bounds the window and handles invalid and future periods" do
    expect(described_class.new(days: "99999", ending: "invalid", today: today).dates).to eq(((today - 29)..today).to_a)
    expect(described_class.new(ending: "9" * 129, today: today).dates.last).to eq(today)
    expect(described_class.new(days: 90, ending: today + 2, today: today).dates.last).to eq(today)
  end
end
