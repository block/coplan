require "rails_helper"

RSpec.describe Coplan::Notifications::Create do
  let(:plan_author) { create(:coplan_user) }
  let(:reviewer) { create(:coplan_user) }
  let(:commenter) { create(:coplan_user) }
  let(:plan) { create(:plan, created_by_user: plan_author) }
  let(:thread) { create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: commenter) }

  before do
    allow(Coplan::Broadcaster).to receive(:update_to)
  end

  describe "new_comment" do
    it "notifies the plan author" do
      expect {
        described_class.call(comment_thread: thread, actor_id: commenter.id, reason: "new_comment")
      }.to change(Coplan::Notification, :count).by(1)

      notification = Coplan::Notification.last
      expect(notification.user_id).to eq(plan_author.id)
      expect(notification.reason).to eq("new_comment")
    end

    it "does not notify the actor" do
      own_thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: plan_author)
      result = described_class.call(comment_thread: own_thread, actor_id: plan_author.id, reason: "new_comment")
      expect(result).to be_nil
    end

    it "notifies plan collaborators with author role" do
      co_author = create(:coplan_user)
      create(:plan_collaborator, plan: plan, user: co_author, role: "author")

      expect {
        described_class.call(comment_thread: thread, actor_id: commenter.id, reason: "new_comment")
      }.to change(Coplan::Notification, :count).by(2)

      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).to contain_exactly(plan_author.id, co_author.id)
    end

    it "does not notify reviewer collaborators" do
      create(:plan_collaborator, plan: plan, user: reviewer, role: "reviewer")

      described_class.call(comment_thread: thread, actor_id: commenter.id, reason: "new_comment")
      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).not_to include(reviewer.id)
    end

    it "does not notify viewer collaborators" do
      viewer = create(:coplan_user)
      create(:plan_collaborator, plan: plan, user: viewer, role: "viewer")

      described_class.call(comment_thread: thread, actor_id: commenter.id, reason: "new_comment")
      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).not_to include(viewer.id)
    end
  end

  describe "reply" do
    it "notifies thread creator and plan author" do
      expect {
        described_class.call(comment_thread: thread, actor_id: create(:coplan_user).id, reason: "reply")
      }.to change(Coplan::Notification, :count).by(2)

      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).to contain_exactly(plan_author.id, commenter.id)
    end

    it "does not notify reviewer collaborators who are not thread participants" do
      other_reviewer = create(:coplan_user)
      create(:plan_collaborator, plan: plan, user: other_reviewer, role: "reviewer")

      described_class.call(comment_thread: thread, actor_id: create(:coplan_user).id, reason: "reply")
      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).not_to include(other_reviewer.id)
    end

    it "notifies prior human commenters in the thread" do
      prior_commenter = create(:coplan_user)
      create(:comment, comment_thread: thread, author_type: "human", author_id: prior_commenter.id)

      new_replier = create(:coplan_user)
      described_class.call(comment_thread: thread, actor_id: new_replier.id, reason: "reply")

      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).to include(prior_commenter.id)
    end
  end

  describe "agent_response" do
    it "notifies thread creator and plan author" do
      agent_user = create(:coplan_user)
      expect {
        described_class.call(comment_thread: thread, actor_id: agent_user.id, reason: "agent_response")
      }.to change(Coplan::Notification, :count).by(2)

      notified_user_ids = Coplan::Notification.pluck(:user_id)
      expect(notified_user_ids).to contain_exactly(plan_author.id, commenter.id)
    end
  end

  describe "deadlocks during inbox writes" do
    self.use_transactional_tests = false

    after { truncate_tables(*(ActiveRecord::Base.connection.tables - %w[schema_migrations ar_internal_metadata])) }

    def notify_of_agent_response
      described_class.call(comment_thread: thread, actor_id: reviewer.id, reason: "agent_response")
    end

    it "retries the rolled-back batch without duplicating agent events or delivery jobs" do
      expect(Coplan::AgentEvents::Publish).to receive(:call).once.and_call_original
      allow(Coplan.configuration).to receive(:notification_delivery_handlers).and_return([ ->(_) { nil } ])
      allow(Coplan::DispatchNotificationJob).to receive(:perform_later)
      inserts = 0
      allow(Coplan::Notification).to receive(:create!).and_wrap_original do |create_notification, **attrs|
        inserts += 1
        raise ActiveRecord::Deadlocked if inserts == 2

        create_notification.call(**attrs)
      end

      notify_of_agent_response

      notifications = Coplan::Notification.where(comment_thread: thread)
      expect(notifications.pluck(:user_id)).to contain_exactly(plan_author.id, commenter.id)
      notifications.each do |notification|
        expect(Coplan::DispatchNotificationJob).to have_received(:perform_later).with(notification.id).once
      end
      expect(Coplan::DispatchNotificationJob).to have_received(:perform_later).twice
    end

    it "propagates a second deadlock after one retry" do
      expect(Coplan::Notification).to receive(:create!).twice.and_raise(ActiveRecord::Deadlocked)

      expect { notify_of_agent_response }.to raise_error(ActiveRecord::Deadlocked)
      expect(Coplan::Notification.where(comment_thread: thread)).to be_empty
    end

    it "does not retry a deadlock after the notifications commit" do
      allow(Coplan.configuration).to receive(:notification_delivery_handlers).and_return([ ->(_) { nil } ])
      expect(Coplan::DispatchNotificationJob).to receive(:perform_later).once.and_raise(ActiveRecord::Deadlocked)

      expect { notify_of_agent_response }.to raise_error(ActiveRecord::Deadlocked)
      expect(Coplan::Notification.where(comment_thread: thread).pluck(:user_id)).to contain_exactly(plan_author.id, commenter.id)
    end

    it "leaves an outer transaction to handle its own deadlock" do
      expect(Coplan::Notification).to receive(:create!).once.and_raise(ActiveRecord::Deadlocked)

      expect {
        Coplan::CommentThread.transaction { notify_of_agent_response }
      }.to raise_error(ActiveRecord::Deadlocked)
    end
  end

  describe "status_change" do
    it "notifies thread creator" do
      expect {
        described_class.call(comment_thread: thread, actor_id: plan_author.id, reason: "status_change")
      }.to change(Coplan::Notification, :count).by(1)

      notification = Coplan::Notification.last
      expect(notification.user_id).to eq(commenter.id)
    end

    it "does not notify if the actor is the thread creator" do
      result = described_class.call(comment_thread: thread, actor_id: commenter.id, reason: "status_change")
      expect(result).to be_nil
    end
  end

  describe "closed threads" do
    let(:resolved_thread) do
      thread.tap { |t| t.update!(status: "resolved", resolved_by_user: plan_author) }
    end

    it "does not notify about an agent response on a resolved thread" do
      expect {
        described_class.call(comment_thread: resolved_thread, actor_id: create(:coplan_user).id, reason: "agent_response")
      }.not_to change(Coplan::Notification, :count)
    end

    it "does not notify about a status change into a closed status" do
      expect {
        described_class.call(comment_thread: resolved_thread, actor_id: plan_author.id, reason: "status_change")
      }.not_to change(Coplan::Notification, :count)
    end

    it "still notifies about a human reply — somebody reopening the conversation is news" do
      expect {
        described_class.call(comment_thread: resolved_thread, actor_id: create(:coplan_user).id, reason: "reply")
      }.to change(Coplan::Notification, :count).by(2)
    end

    # The reply-then-resolve race: the job is holding a thread it loaded
    # while it was open, and the resolve has already committed (and swept)
    # by the time it gets here. A row created now would never be swept —
    # and would push. The lock reloads, so nothing is created.
    it "sees a close that committed after the job loaded the thread" do
      stale = Coplan::CommentThread.find(thread.id)
      Coplan::CommentThread.find(thread.id).resolve!(plan_author)
      expect(stale.status).to eq("open") # in-memory copy is behind

      expect {
        described_class.call(comment_thread: stale, actor_id: create(:coplan_user).id, reason: "agent_response")
      }.not_to change(Coplan::Notification, :count)
    end

    it "still notifies about a status change when the thread was reopened" do
      resolved_thread.update!(status: "open", resolved_by_user: nil)

      expect {
        described_class.call(comment_thread: resolved_thread, actor_id: plan_author.id, reason: "status_change")
      }.to change(Coplan::Notification, :count).by(1)
    end
  end

  describe "broadcasting" do
    it "broadcasts badge updates to each notified user" do
      expect(Coplan::Broadcaster).to receive(:update_to).with(
        "coplan_notifications:#{plan_author.id}",
        target: "inbox-badge",
        html: anything
      )

      described_class.call(comment_thread: thread, actor_id: commenter.id, reason: "new_comment")
    end
  end
end
