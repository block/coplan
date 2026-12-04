require "rails_helper"

RSpec.describe Coplan::DocumentUpdateJob do
  let!(:plan) { create(:plan) }

  after { Coplan.configuration.async_document_updates = false }

  it "renders the latest committed document when an update was delayed" do
    version = create(:plan_version, plan:, revision: 2)
    plan.update!(current_plan_version: version, current_revision: 2)
    allow(Coplan::Broadcaster).to receive(:replace_plan_content)
    described_class.new.perform(plan.id, 1)
    expect(Coplan::Broadcaster).not_to have_received(:replace_plan_content)
    expect(Coplan::Broadcaster).to receive(:replace_plan_content).with(plan, immediate: true, changed_sections: kind_of(Coplan::Plans::ChangedSections::Result), section_versions: kind_of(Hash)) do |snapshot|
      expect(snapshot.current_revision).to eq(2)
      expect(snapshot.current_plan_version.id).to eq(version.id)
    end
    described_class.new.perform(plan.id, 2)
  end

  it "tolerates deleted plans and failed broadcasts" do
    expect(Coplan::Broadcaster).not_to receive(:replace_plan_content)
    described_class.new.perform("missing", 1)
  end

  it "reports delivery failure without changing the saved version" do
    allow(Coplan::Broadcaster).to receive(:replace_plan_content).and_raise("cable unavailable")
    allow(Rails.error).to receive(:report)
    expect { described_class.new.perform(plan.id, 1) }.not_to change(Coplan::PlanVersion, :count)
    expect(Rails.error).to have_received(:report).with(kind_of(RuntimeError), context: { plan_id: plan.id })
  end
end
