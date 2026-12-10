require "rails_helper"

RSpec.describe Coplan::Analytics do
  let(:received) { [] }
  let(:handler) { ->(event, payload) { received << [ event, payload ] } }
  let(:user) { create(:coplan_user) }

  around do |example|
    previous = Coplan.configuration.track_event
    Coplan.configuration.track_event = handler
    example.run
    Coplan.configuration.track_event = previous
  end

  it "accepts anonymous events when no external handler is configured" do
    Coplan.configuration.track_event = nil
    expect { described_class.track("foo") }.not_to raise_error
    expect(received).to be_empty
  end

  it "invokes the configured handler with event name and payload" do
    freeze_time do
      described_class.track("plan_created", user: user, plan_id: "abc", custom: "value")

      expect(received.length).to eq(1)
      event_name, payload = received.first
      expect(event_name).to eq("plan_created")
      expect(payload).to include(
        event: "plan_created",
        timestamp: Time.current.iso8601,
        user_id: user.id,
        properties: { plan_id: "abc", custom: "value" }
      )
    end
  end

  it "keeps delivering to the host if the built-in collection fails" do
    allow(Coplan::Analytics::DailyActivity).to receive(:record).and_raise(ActiveRecord::StatementInvalid, "missing table")
    expect { described_class.track("page_view", user: user) }.not_to raise_error
    expect(received.map(&:first)).to eq([ "page_view" ])
  end

  it "collects traffic without an external handler" do
    Coplan.configuration.track_event = nil
    expect { described_class.track("page_view", user: user) }.to change { Coplan::Analytics::DailyActivity.sum(:page_views) }.by(1)
  end

  it "accepts symbol event names and stringifies them" do
    described_class.track(:plan_published, user: user)
    expect(received.first.first).to eq("plan_published")
    expect(received.first.last[:event]).to eq("plan_published")
  end

  it "sends nil user_id when no user given" do
    described_class.track("page_view")
    expect(received.first.last[:user_id]).to be_nil
  end

  it "swallows handler errors and reports them via error_reporter" do
    reported = []
    previous_reporter = Coplan.configuration.error_reporter
    Coplan.configuration.error_reporter = ->(exception, context) { reported << [ exception, context ] }
    Coplan.configuration.track_event = ->(_event, _payload) { raise "boom" }

    expect { described_class.track("plan_created", user: user) }.not_to raise_error

    expect(reported.length).to eq(1)
    exception, context = reported.first
    expect(exception.message).to eq("boom")
    expect(context).to eq(coplan_analytics_event: "plan_created")
  ensure
    Coplan.configuration.error_reporter = previous_reporter
  end
end
