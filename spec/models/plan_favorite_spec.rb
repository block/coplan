require "rails_helper"

RSpec.describe Coplan::PlanFavorite, type: :model do
  it "advances only the viewing user's bookmark and does not create one on a view" do
    plan = create(:plan)
    reader = create(:coplan_user)
    first = described_class.create!(plan: plan, user: reader, last_viewed_at: 1.day.ago)
    other_viewed_at = 2.days.ago.change(usec: 0)
    other = described_class.create!(plan: plan, user: plan.created_by_user, last_viewed_at: other_viewed_at)

    freeze_time do
      described_class.record_view(plan: plan, user: reader)
      expect(first.reload.last_viewed_at).to eq(Time.current)
      expect(other.reload.last_viewed_at).to eq(other_viewed_at)
    end

    expect { described_class.record_view(plan: plan, user: create(:coplan_user)) }
      .not_to change(described_class, :count)
  end
end
