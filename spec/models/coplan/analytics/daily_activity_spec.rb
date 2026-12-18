require "rails_helper"

RSpec.describe Coplan::Analytics::DailyActivity do
  it "rotates visitor keys at UTC midnight and keeps page counts separate from other events" do
    at = Time.iso8601("2026-12-09T18:59:59-05:00")
    described_class.record("page_view", user_id: "visitor", at: at)
    described_class.record("plan_created", user_id: "visitor", at: at + 1.second)
    rows = described_class.where(day: at.utc.to_date..(at + 1.second).utc.to_date).order(:day)
    expect(rows.pluck(:day)).to eq([ Date.new(2026, 12, 9), Date.new(2026, 12, 10) ])
    expect(rows.first.visitor_key).not_to eq(Digest::SHA256.hexdigest("2026-12-09/visitor"))
    expect(rows.pluck(:visitor_key).uniq.size).to eq(2)
    expect(rows.pluck(:page_views)).to eq([ 1, 0 ])
  end
end
