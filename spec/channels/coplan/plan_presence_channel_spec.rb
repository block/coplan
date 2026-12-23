require "rails_helper"

RSpec.describe Coplan::PlanPresenceChannel, type: :channel do
  let(:user) { create(:coplan_user) }
  let(:plan) { create(:plan, created_by_user: user) }

  before do
    stub_connection(current_user: user)
  end

  describe "#subscribed" do
    it "tracks the user as a viewer" do
      subscribe(plan_id: plan.id)

      expect(subscription).to be_confirmed
      expect(Coplan::PlanViewer.where(plan: plan, user: user)).to exist
    end

    # The page being open is the real "you looked at it" signal: the GET can
    # be a hover prefetch, and a prefetched click never reaches the server.
    it "clears the plan's unread notifications for the viewer" do
      thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: create(:coplan_user))
      mine = create(:notification, user: user, plan: plan, comment_thread: thread)
      other_plan = create(:plan, created_by_user: user)
      other_thread = create(:comment_thread, plan: other_plan, plan_version: other_plan.current_plan_version, created_by_user: user)
      elsewhere = create(:notification, user: user, plan: other_plan, comment_thread: other_thread)

      subscribe(plan_id: plan.id)

      expect(mine.reload.read_at).to be_present
      expect(elsewhere.reload.read_at).to be_nil
    end

    it "clears nothing when the subscription is rejected" do
      thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: user)
      stale = create(:notification, user: user, plan: plan, comment_thread: thread)

      subscribe(plan_id: "does-not-exist")

      expect(subscription).to be_rejected
      expect(stale.reload.read_at).to be_nil
    end

    it "authenticates through the engine callback when the connection has no current_user" do
      stub_connection(request: ActionDispatch::Request.empty)
      allow(Coplan.configuration).to receive(:authenticate).and_return(
        ->(_request) { { external_id: "websocket-user", name: "Websocket User" } }
      )
      plan = create(:plan, created_by_user: user)

      subscribe(plan_id: plan.id)

      websocket_user = Coplan::User.find_by!(external_id: "websocket-user")
      expect(subscription).to be_confirmed
      expect(Coplan::PlanViewer.where(plan: plan, user: websocket_user)).to exist
    end

    it "authenticates through the engine callback when ActionCable keeps the request private" do
      request = ActionDispatch::Request.empty
      private_request_connection = Class.new do
        def initialize(request)
          @request = request
        end

        private

        attr_reader :request
      end.new(request)
      channel = described_class.allocate
      allow(channel).to receive(:connection).and_return(private_request_connection)
      allow(Coplan.configuration).to receive(:authenticate).and_return(
        ->(received_request) { { external_id: "private-request-user", name: received_request.object_id.to_s } }
      )

      websocket_user = channel.send(:resolve_current_user)

      expect(websocket_user.external_id).to eq("private-request-user")
      expect(websocket_user.name).to eq(request.object_id.to_s)
    end

    it "updates the masthead and sticky-nav viewer lists from one render" do
      expect { subscribe(plan_id: plan.id) }
        .to have_broadcasted_to(plan.to_gid_param).with { |content|
          stream = Nokogiri::HTML.fragment(content).at_css("turbo-stream")
          expect(stream["action"]).to eq("update")
          expect(stream["targets"]).to eq("#plan-viewers, #plan-nav-viewers")
          expect(stream.at_css("template").inner_html).to include("1 viewing")
        }
    end

    it "rejects when plan does not exist" do
      subscribe(plan_id: "nonexistent")
      expect(subscription).to be_rejected
    end

    it "rejects when user is not authorized to view the plan" do
      allow_any_instance_of(Coplan::PlanPolicy).to receive(:show?).and_return(false)
      subscribe(plan_id: plan.id)
      expect(subscription).to be_rejected
    end
  end

  describe "#unsubscribed" do
    it "expires the viewer record so they disappear immediately" do
      subscribe(plan_id: plan.id)
      expect(Coplan::PlanViewer.active.where(plan: plan, user: user)).to exist

      subscription.unsubscribe_from_channel

      # Record still exists but is expired (not active)
      expect(Coplan::PlanViewer.where(plan: plan, user: user)).to exist
      expect(Coplan::PlanViewer.active.where(plan: plan, user: user)).not_to exist
    end
  end

  describe "#ping" do
    it "updates last_seen_at" do
      subscribe(plan_id: plan.id)
      viewer = Coplan::PlanViewer.find_by(plan: plan, user: user)
      original_seen_at = viewer.last_seen_at

      travel 1.minute do
        perform :ping
        viewer.reload
        expect(viewer.last_seen_at).to be > original_seen_at
      end
    end
  end

  describe "#viewed" do
    it "records a prefetched page opening, while subscribing and pinging leave favorite order alone" do
      favorite = user.plan_favorites.create!(plan: plan, last_viewed_at: 1.day.ago)
      expect {
        subscribe(plan_id: plan.id)
        perform :ping
      }.not_to change { favorite.reload.last_viewed_at }

      freeze_time do
        perform :viewed
        expect(favorite.reload.last_viewed_at).to eq(Time.current)
      end
    end

    it "keeps a delayed prefetched view behind a document opened later" do
      favorite = user.plan_favorites.create!(plan: plan, last_viewed_at: 1.day.ago)
      other_plan = create(:plan, created_by_user: user)
      other_favorite = user.plan_favorites.create!(plan: other_plan, last_viewed_at: 1.day.ago)

      freeze_time do
        opened_at = Time.current - 10.seconds
        other_favorite.update!(last_viewed_at: Time.current - 2.seconds)
        subscribe(plan_id: plan.id)
        expect(subscription).to have_stream_from(Coplan::PlanFavorite.button_stream_name(user.id, plan.id))
        expect(transmissions).to include("favorited" => true)
        perform :viewed, elapsed_ms: 10_000

        expect(favorite.reload.last_viewed_at).to eq(opened_at)
        expect(user.plan_favorites.recently_viewed.first).to eq(other_favorite)
      end
    end

    it "records the revision rendered by a prefetched page without undoing a newer read" do
      favorite = user.plan_favorites.create!(plan: plan, last_viewed_at: 1.day.ago, last_viewed_revision: 1)
      edit = Coplan::Plans::ReplaceContent.call(plan: plan,
        new_content: "#{plan.current_content}\n\nLatest changes.\n",
        base_revision: plan.current_revision, actor_id: user.id, actor_type: "human")
      expect(edit[:version]).to be_present
      latest_revision = plan.reload.current_revision

      subscribe(plan_id: plan.id)
      perform :viewed, revision: 1
      expect(favorite.reload.last_viewed_revision).to eq(1)

      perform :viewed, revision: latest_revision
      perform :viewed, revision: 1
      expect(favorite.reload.last_viewed_revision).to eq(latest_revision)
    end
  end
end
