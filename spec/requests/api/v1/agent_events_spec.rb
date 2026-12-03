require "rails_helper"

RSpec.describe "Api::V1::AgentEvents", type: :request do
  let(:hampton) { create(:coplan_user, :admin) }
  let(:agent_token) { create(:api_token, user: hampton, raw_token: "test-token-agent", agent_name: "Claude") }
  let(:agent_headers) { { "Authorization" => "Bearer test-token-agent" } }
  let(:other_token) { create(:api_token, user: hampton, raw_token: "test-token-other", agent_name: "Amp") }
  let(:other_headers) { { "Authorization" => "Bearer test-token-other" } }
  let(:plan) { create(:plan, :considering, created_by_user: hampton) }

  before do
    agent_token
    other_token
  end

  it "redacts retained queued comment bodies when read after soft deletion, including cursor replay" do
    comment = create(:comment, comment_thread: create(:comment_thread, plan: plan), body_markdown: "Stored comment text")
    event = Coplan::AgentEvent.create!(api_token: agent_token, plan: plan, comment_id: comment.id,
      event_type: "comment.created", payload: { "comment_body" => comment.body_markdown, "plan_title" => plan.title })
    get "/api/v1/agent/events", params: { wait: 0 }, headers: agent_headers
    expect(response.parsed_body["events"].first.dig("payload", "comment_body")).to eq("Stored comment text")

    comment.soft_delete!
    event.update!(acked_at: Time.current)
    get "/api/v1/agent/events", params: { wait: 0, cursor: "00000000-0000-0000-0000-000000000000" }, headers: agent_headers
    expect(response.parsed_body["events"].first.dig("payload", "comment_body")).to eq(Coplan::Comment::DELETED_BODY)
    expect(event.reload.payload["comment_body"]).to eq("Stored comment text")
  end

  describe "agent sessions" do
    it "claims a session, drives states, and rejects bogus states" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json
      expect(response).to have_http_status(:created)
      body = JSON.parse(response.body)
      # Claiming means "attached", not "working" — the pill must not
      # advertise activity that isn't happening.
      expect(body["state"]).to eq("watching")
      expect(body["agent_name"]).to eq("Claude")

      patch api_v1_plan_agent_session_path(plan), params: { state: "awaiting_input", detail: "asked about rollout" }, headers: agent_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["state"]).to eq("awaiting_input")

      patch api_v1_plan_agent_session_path(plan), params: { state: "stale" }, headers: agent_headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "falls back to the token's agent_name when none is passed" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json
      expect(JSON.parse(response.body)["agent_name"]).to eq("Claude")
    end

    it "can claim straight into a working state when the caller means it" do
      post api_v1_plan_agent_session_path(plan), params: { state: "active", detail: "reading your comment" }, headers: agent_headers, as: :json

      body = JSON.parse(response.body)
      expect(body["state"]).to eq("active")
      expect(body["state_detail"]).to eq("reading your comment")
    end

    # A fresh claim into `awaiting_input` would park an "asked a question"
    # pill for up to an hour on a session that never did anything — turn
    # states have to be earned from inside the loop, via PATCH.
    it "refuses to claim a turn state on arrival" do
      post api_v1_plan_agent_session_path(plan), params: { state: "awaiting_input" }, headers: agent_headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(Coplan::AgentSession.where(plan_id: plan.id)).to be_empty
    end

    # The server concludes `pending` (wake delivered) and `stale` (wake
    # ignored) about the agent; an agent asserting either about itself
    # would make the pill lie.
    it "rejects server-owned states via PATCH" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json

      patch api_v1_plan_agent_session_path(plan), params: { state: "pending" }, headers: agent_headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "reads as presence rather than activity while watching" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json

      session = Coplan::AgentSession.find_by(plan_id: plan.id, api_token_id: agent_token.id)
      expect(session.display_status).to eq("Claude")
    end

    it "does not erase awaiting_input when the agent reattaches" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json
      patch api_v1_plan_agent_session_path(plan), params: { state: "awaiting_input", detail: "asked about rollout" }, headers: agent_headers, as: :json

      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json

      body = JSON.parse(response.body)
      expect(body["state"]).to eq("awaiting_input")
      expect(body["state_detail"]).to eq("asked about rollout")
    end

    it "moves a watching session to pending when an event arrives" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json
      session = Coplan::AgentSession.find_by(plan_id: plan.id, api_token_id: agent_token.id)

      session.wake!

      expect(session.reload.state).to eq("pending")
    end

    it "is idempotent per (plan, token)" do
      2.times { post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json }
      expect(Coplan::AgentSession.where(plan_id: plan.id, api_token_id: agent_token.id).count).to eq(1)
    end

    describe "wake URL registration" do
      it "mints the signing secret once and never re-sends it" do
        post api_v1_plan_agent_session_path(plan), params: { wake_url: "https://agents.example.com/wake" }, headers: agent_headers, as: :json

        first = JSON.parse(response.body)
        expect(first["wake_url"]).to eq("https://agents.example.com/wake")
        expect(first["wake_secret"]).to be_present

        # Re-claiming must not churn the secret — the receiver verified
        # signatures against the one it was given at registration.
        post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json
        again = JSON.parse(response.body)
        expect(again["wake_url"]).to eq("https://agents.example.com/wake")
        expect(again).not_to have_key("wake_secret")

        session = Coplan::AgentSession.find_by(plan_id: plan.id, api_token_id: agent_token.id)
        expect(session.wake_secret).to eq(first["wake_secret"])
      end

      it "unregisters (and burns the secret) when the URL is cleared" do
        post api_v1_plan_agent_session_path(plan), params: { wake_url: "https://agents.example.com/wake" }, headers: agent_headers, as: :json
        post api_v1_plan_agent_session_path(plan), params: { wake_url: "" }, headers: agent_headers, as: :json

        session = Coplan::AgentSession.find_by(plan_id: plan.id, api_token_id: agent_token.id)
        expect(session.wake_url).to be_nil
        expect(session.wake_secret).to be_nil
      end

      it "rejects a wake URL that is not http(s)" do
        post api_v1_plan_agent_session_path(plan), params: { wake_url: "file:///etc/passwd" }, headers: agent_headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe "event fan-out" do
    let!(:session) { create_agent_collab_session(agent_token) }
    let(:thread) { create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: hampton) }
    let(:comment) { create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "too formal!") }

    it "publishes comment events to subscribed agents and wakes the session" do
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

      events = Coplan::AgentEvent.for_token(agent_token)
      expect(events.count).to eq(1)
      event = events.first
      expect(event.event_type).to eq("comment.created")
      expect(event.payload["comment_body"]).to eq("too formal!")
      expect(event.payload["plan_title"]).to eq(plan.title)

      expect(session.reload.state).to eq("pending")
    end

    describe "status changes without a comment" do
      # A resolve/discard has no comment row, so self-suppression keys on
      # the actor_api_token_id the caller passes through the job instead.
      it "suppresses a status change performed by the subscribed token itself" do
        Coplan::Notifications::Create.call(
          comment_thread: thread, actor_id: hampton.id, reason: "status_change",
          actor_api_token_id: agent_token.id
        )

        expect(Coplan::AgentEvent.for_token(agent_token)).to be_empty
      end

      it "still fans a human's status change out to attached agents" do
        Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, reason: "status_change")

        expect(Coplan::AgentEvent.for_token(agent_token).first.event_type).to eq("thread.status_changed")
      end

      it "carries the acting token through the notifications job" do
        Coplan::CreateNotificationsJob.new.perform(
          comment_thread_id: thread.id, actor_id: hampton.id, reason: "status_change",
          actor_api_token_id: agent_token.id
        )

        expect(Coplan::AgentEvent.for_token(agent_token)).to be_empty
      end
    end

    it "queues events for a detached session without giving it a pill" do
      session.update!(state: "complete", last_activity_at: 1.minute.ago)

      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

      # The inbox is durable — it gets the backlog when it reattaches...
      expect(Coplan::AgentEvent.for_token(agent_token).count).to eq(1)
      # ...but an abandoned session must not be resurrected into a pill.
      expect(session.reload.state).to eq("complete")
      expect(Coplan::AgentSession.visible).to be_empty
    end

    it "does not resurrect a session whose agent stopped responding" do
      session.update!(state: "pending", last_activity_at: 10.minutes.ago)

      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

      expect(Coplan::AgentSession.visible).to be_empty
    end

    # A session whose connection is gone (and that registered no wake
    # URL) has no path by which delivery could become action: flipping it
    # to pending would start a 30-second countdown nothing can answer.
    it "queues without a wake countdown when no connection is parked" do
      session.update!(last_transport_at: 5.minutes.ago)

      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

      expect(Coplan::AgentEvent.for_token(agent_token).count).to eq(1)
      expect(session.reload.state).to eq("watching")
    end

    describe "webhook wakes" do
      before { allow(Coplan::WakeWebhookJob).to receive(:perform_later) }

      it "pings the wake URL for each event" do
        session.update!(wake_url: "https://agents.example.com/wake", wake_secret: "s3cret")

        Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

        event = Coplan::AgentEvent.for_token(agent_token).first
        expect(Coplan::WakeWebhookJob).to have_received(:perform_later)
          .with(agent_session_id: session.id, agent_event_id: event.id)
      end

      # A hosted agent holds no transport between turns — its session can
      # look finished. Waking it back up is the point of registering.
      it "pings even when the session looks complete" do
        session.update!(state: "complete", last_activity_at: 1.hour.ago,
          last_transport_at: nil, wake_url: "https://agents.example.com/wake", wake_secret: "s3cret")

        Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

        expect(Coplan::WakeWebhookJob).to have_received(:perform_later)
        # The pill, though, is earned by reacting — not by being pinged.
        expect(session.reload.state).to eq("complete")
      end
    end

    # Suppression keys on the comment's api_token_id (who *wrote* it), not
    # the notification actor_id — that holds the human, per the attribution
    # convention, and user ids must never be compared against token ids.
    it "does not wake the agent for its own comments" do
      own_comment = create(:comment, comment_thread: thread, author_type: "local_agent",
        author_id: hampton.id, agent_name: "Claude", api_token_id: agent_token.id, body_markdown: "my own reply")
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: own_comment, reason: "agent_response")

      expect(Coplan::AgentEvent.for_token(agent_token).count).to eq(0)
    end

    it "types the first comment on a thread as created even when an agent opened it" do
      agent_comment = create(:comment, comment_thread: thread, author_type: "local_agent", author_id: other_token.id, agent_name: "Sara", body_markdown: "opening a thread")
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: other_token.id, comment: agent_comment, reason: "agent_response")

      expect(Coplan::AgentEvent.for_token(agent_token).first.event_type).to eq("comment.created")
    end

    it "types a later comment as replied regardless of author" do
      create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "first")
      second = create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "second")
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: second, reason: "new_comment")

      expect(Coplan::AgentEvent.for_token(agent_token).first.event_type).to eq("comment.replied")
    end

    describe "authority" do
      it "marks a comment from the token's own human as principal" do
        Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")

        payload = Coplan::AgentEvent.for_token(agent_token).first.payload
        expect(payload["authority"]).to eq("principal")
        expect(payload["from_principal"]).to be(true)
        expect(payload["from_plan_author"]).to be(true)
      end

      it "marks a comment from anyone else as a collaborator" do
        sara = create(:coplan_user)
        sara_comment = create(:comment, comment_thread: thread, author_type: "human", author_id: sara.id, body_markdown: "drive-by thought")
        Coplan::Notifications::Create.call(comment_thread: thread, actor_id: sara.id, comment: sara_comment, reason: "new_comment")

        payload = Coplan::AgentEvent.for_token(agent_token).first.payload
        expect(payload["authority"]).to eq("collaborator")
        expect(payload["from_principal"]).to be(false)
        expect(payload["from_plan_author"]).to be(false)
      end

      # The two questions come apart: an agent can be attached to a plan
      # somebody else wrote, and its own principal still outranks the author.
      it "separates 'my human' from 'the plan's author'" do
        sara = create(:coplan_user)
        sara_plan = create(:plan, :considering, created_by_user: sara)
        create_agent_collab_session(agent_token, plan: sara_plan)
        sara_thread = create(:comment_thread, plan: sara_plan, plan_version: sara_plan.current_plan_version, created_by_user: sara)
        hampton_comment = create(:comment, comment_thread: sara_thread, author_type: "human", author_id: hampton.id, body_markdown: "mine")
        Coplan::Notifications::Create.call(comment_thread: sara_thread, actor_id: hampton.id, comment: hampton_comment, reason: "new_comment")

        payload = Coplan::AgentEvent.for_token(agent_token).where(plan_id: sara_plan.id).first.payload
        expect(payload["from_principal"]).to be(true)
        expect(payload["from_plan_author"]).to be(false)
      end

      # An agent posting under a token carries that token's human, so a
      # second agent working for Hampton speaks with Hampton's authority.
      it "treats an agent comment as coming from the human behind its token" do
        agent_comment = create(:comment, comment_thread: thread, author_type: "local_agent", author_id: hampton.id, agent_name: "Amp", body_markdown: "from another agent")
        Coplan::Notifications::Create.call(comment_thread: thread, actor_id: other_token.id, comment: agent_comment, reason: "agent_response")

        payload = Coplan::AgentEvent.for_token(agent_token).first.payload
        expect(payload["from_principal"]).to be(true)
      end
    end

    it "publishes content changes with changed section keys" do
      Coplan::Plans::ReplaceContent.call(
        plan: plan,
        new_content: "# Title\n\nBrand new body.\n",
        base_revision: plan.current_revision,
        actor_type: "human",
        actor_id: hampton.id,
        change_summary: "Rewrite"
      )

      event = Coplan::AgentEvent.for_token(agent_token).where(event_type: "plan.content_changed").first
      expect(event).to be_present
      # ChangedSections::Result serializes as {"keys" => [...], "rewritten" => bool}.
      expect(event.payload["changed_sections"]["keys"]).to be_an(Array)
      expect(event.payload["changed_sections"]).to have_key("rewritten")
      expect(event.payload["change_summary"]).to eq("Rewrite")
    end
  end

  describe "GET /api/v1/agent/events" do
    let!(:session) { create_agent_collab_session(agent_token) }
    let!(:other_session) { create_agent_collab_session(other_token) }
    let(:thread) { create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: hampton) }

    before do
      comment = create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "hello agents")
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "new_comment")
    end

    it "returns pending events for the calling token only" do
      get api_v1_agent_events_path, params: { wait: 0 }, headers: agent_headers
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["events"].length).to eq(1)
      expect(body["events"].first["type"]).to eq("comment.created")
      expect(body["cursor"]).to eq(body["events"].first["id"])
    end

    it "resumes from a cursor" do
      get api_v1_agent_events_path, params: { wait: 0 }, headers: agent_headers
      cursor = JSON.parse(response.body)["cursor"]

      get api_v1_agent_events_path, params: { wait: 0, cursor: cursor }, headers: agent_headers
      expect(JSON.parse(response.body)["events"]).to be_empty

      reply = create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "and another")
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: reply, reason: "reply")

      get api_v1_agent_events_path, params: { wait: 0, cursor: cursor }, headers: agent_headers
      events = JSON.parse(response.body)["events"]
      expect(events.length).to eq(1)
      expect(events.first["type"]).to eq("comment.replied")
    end

    # An attached agent holds a Rack thread for the life of its
    # connection. Over budget we answer immediately instead of letting
    # agents queue ahead of ordinary page requests.
    it "degrades long-poll to a non-blocking read when at the connection budget" do
      allow(Coplan::AgentEventBus).to receive(:with_slot).and_yield(false)

      started = Time.current
      get api_v1_agent_events_path, params: { wait: 30 }, headers: agent_headers

      expect(Time.current - started).to be < 5
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["throttled"]).to be(true)
    end

    it "refuses a new stream over budget with Retry-After instead of blocking" do
      allow(Coplan::AgentEventBus).to receive(:with_slot).and_yield(false)

      get api_v1_agent_events_path, headers: agent_headers.merge("Accept" => "text/event-stream")

      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers["Retry-After"]).to eq("5")
      expect(JSON.parse(response.body)["fallback"]).to include("long-poll")
    end

    it "throttles a long-poll once every parked slot in the process is taken" do
      bus = Coplan::AgentEventBus.new(capacity: 1)
      allow(Coplan::AgentEventBus).to receive(:instance).and_return(bus)

      bus.with_slot do |held_by_another_agent|
        expect(held_by_another_agent).to be(true)

        started = Time.current
        get api_v1_agent_events_path, params: { wait: 20 }, headers: agent_headers

        expect(Time.current - started).to be < 5
        body = JSON.parse(response.body)
        expect(body["throttled"]).to be(true)
        # A throttled answer still delivers whatever is ready.
        expect(body["events"].map { |event| event["type"] }).to eq([ "comment.created" ])
      end

      get api_v1_agent_events_path, params: { wait: 0 }, headers: agent_headers
      expect(JSON.parse(response.body)).not_to have_key("throttled")
    end

    it "signals waiters when an event is published" do
      allow(Coplan::AgentEventBus).to receive(:signal)

      comment = create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "wake up")
      Coplan::Notifications::Create.call(comment_thread: thread, actor_id: hampton.id, comment: comment, reason: "reply")

      expect(Coplan::AgentEventBus).to have_received(:signal).with(agent_token.id)
    end

    # A parked long-poll is a held connection just like SSE: it must
    # register as transport, or a faithfully-polling agent reads as
    # absent and never gets a wake countdown.
    it "counts a parked long-poll as transport" do
      session.update!(last_transport_at: nil)

      get api_v1_agent_events_path, params: { wait: 1 }, headers: agent_headers

      expect(session.reload.last_transport_at).to be_present
    end

    it "does not count a drive-by wait=0 read as transport" do
      session.update!(last_transport_at: nil)

      get api_v1_agent_events_path, params: { wait: 0 }, headers: agent_headers

      expect(session.reload.last_transport_at).to be_nil
    end

    it "acks up to a cursor" do
      get api_v1_agent_events_path, params: { wait: 0 }, headers: agent_headers
      cursor = JSON.parse(response.body)["cursor"]

      post api_v1_agent_events_ack_path, params: { cursor: cursor }, headers: agent_headers, as: :json
      expect(JSON.parse(response.body)["acked"]).to eq(1)

      get api_v1_agent_events_path, params: { wait: 0 }, headers: agent_headers
      expect(JSON.parse(response.body)["events"]).to be_empty
    end
  end

  describe "agent attribution ergonomics" do
    # The token is the identity; the session is just presence on one plan.
    # Every write path (comments, versions, events) resolves the name from
    # the token, so one credential cannot sign comments "Ada" while its
    # versions say "Claude".
    it "attributes sessions and writes to the same token identity" do
      post api_v1_plan_agent_session_path(plan), headers: agent_headers, as: :json

      post api_v1_plan_comments_path(plan), params: { body_markdown: "token identity" }, headers: agent_headers, as: :json

      expect(response).to have_http_status(:created)
      expect(Coplan::AgentSession.last.agent_name).to eq("Claude")
      expect(Coplan::Comment.last.agent_name).to eq("Claude")
    end

    it "falls back to the token's agent name when there is no session" do
      post api_v1_plan_comments_path(plan), params: { body_markdown: "no session either" }, headers: agent_headers, as: :json

      expect(response).to have_http_status(:created)
      expect(Coplan::Comment.last.agent_name).to eq("Claude")
    end

    it "returns id alongside comment_id so creates match the rest of the API" do
      post api_v1_plan_comments_path(plan), params: { body_markdown: "first" }, headers: agent_headers, as: :json
      thread_id = JSON.parse(response.body)["thread_id"]

      post reply_api_v1_plan_comment_path(plan, thread_id), params: { body_markdown: "second" }, headers: agent_headers, as: :json

      body = JSON.parse(response.body)
      expect(body["id"]).to eq(body["comment_id"])
      expect(body["id"]).to be_present
    end

    it "lets a comment be destroyed without tripping the notification foreign key" do
      thread = create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: hampton)
      comment = create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "doomed")
      Coplan::Notification.create!(user_id: hampton.id, plan_id: plan.id, comment_thread_id: thread.id, comment_id: comment.id, reason: "new_comment")

      expect { comment.destroy! }.to change(Coplan::Notification, :count).by(-1)
    end
  end

  describe "comment API ergonomics" do
    let(:thread) { create(:comment_thread, plan: plan, plan_version: plan.current_plan_version, created_by_user: hampton) }

    before { create(:comment, comment_thread: thread, author_type: "human", author_id: hampton.id, body_markdown: "first") }

    it "fetches a single thread" do
      get api_v1_plan_comment_path(plan, thread), headers: agent_headers
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["id"]).to eq(thread.id)
      expect(body["comments"].length).to eq(1)
    end

    it "does not leave an orphan thread when the first comment fails validation" do
      expect {
        # An empty body fails the comment, which must roll the thread back
        # too — otherwise the plan keeps an empty thread with a live anchor.
        post api_v1_plan_comments_path(plan), params: { body_markdown: "" }, headers: agent_headers, as: :json
      }.not_to change(Coplan::CommentThread, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "gives API threads the open initial status regardless of author" do
      post api_v1_plan_comments_path(plan), params: { body_markdown: "note to self" }, headers: agent_headers, as: :json
      expect(response).to have_http_status(:created)
      expect(JSON.parse(response.body)["status"]).to eq("open")
    end
  end

  # An agent that has claimed a session and is genuinely attached — a
  # connection has touched transport recently — which is the state
  # fan-out actually cares about.
  def create_agent_collab_session(token, plan: self.plan)
    Coplan::AgentSession.create!(
      plan_id: plan.id,
      api_token_id: token.id,
      agent_name: token.agent_name,
      state: "watching",
      last_activity_at: Time.current,
      last_transport_at: Time.current
    )
  end
end
