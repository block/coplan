require "rails_helper"

RSpec.describe "Content rendering after the write transaction" do
  self.use_transactional_tests = false

  before do
    @user = create(:coplan_user)
    @plan = Coplan::Plans::Create.call(content: "# Lock trial\n\nOriginal Café 雪", user: @user)
    @token, @raw_token = Coplan::ApiToken.create_with_raw_token(user: @user, name: "Lock trial")
  end

  after do
    @user.created_plans.each do |plan|
      plan.comment_threads.destroy_all
      plan.update_columns(current_plan_version_id: nil)
      plan.destroy!
    end
    @user.library.destroy!
    @user.destroy!
  end

  def replace_content
    Coplan::Plans::ReplaceContent.call(plan: Coplan::Plan.find(@plan.id),
      new_content: "# Lock trial\n\nUpdated Café 雪", base_revision: 1,
      actor_type: "local_agent", actor_id: @user.id, api_token_id: @token.id)
  end

  [ false, true ].each do |outer_transaction|
    it "allows authentication, receipts, and sibling creation during rendering (outer transaction: #{outer_transaction})" do
      skip "MySQL foreign-key lock regression" unless ActiveRecord::Base.connection.adapter_name.match?(/mysql/i)
      ready, release = Queue.new, Queue.new
      allow(Coplan::Broadcaster).to receive(:replace_plan_content) do
        ready << ActiveRecord::Base.connection.transaction_open?
        release.pop
      end
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          if outer_transaction
            ActiveRecord::Base.transaction { replace_content }
          else
            replace_content
          end
        end
      end
      rendering_in_transaction = Timeout.timeout(10) { ready.pop }
      connection = ActiveRecord::Base.connection
      original_timeout = connection.select_value("SELECT @@innodb_lock_wait_timeout")
      connection.execute("SET SESSION innodb_lock_wait_timeout = 1")
      failures = {}
      {
        authentication: -> { Coplan::ApiToken.authenticate(@raw_token) },
        receipt: -> { Coplan::PlanRead.record!(plan: @plan.reload, reader_type: "api_token", reader_id: @token.id, revision: @plan.current_revision) },
        create: -> { Coplan::Plans::Create.call(content: "# Sibling trial\n\nReady", user: @user) }
      }.each do |name, operation|
        operation.call
      rescue ActiveRecord::LockWaitTimeout => error
        failures[name] = error.class.name
      end
      release << true
      expect(worker.join(10)).to be_present
      worker.value

      expect(failures).to eq({})
      expect(rendering_in_transaction).to be(false)
      expect(@plan.reload.current_revision).to eq(2)
      expect(Coplan::PlanRead.revision_for(plan: @plan, reader_type: "api_token", reader_id: @token.id)).to eq(2)
    ensure
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{Integer(original_timeout)}") if original_timeout
      release << true if release
      if worker
        worker.kill if worker.alive?
        worker.join
      end
    end
  end

  [ [ :thread, nil ], [ :comment, nil ], [ :reaction, nil ], [ :comment, "Trilogy" ] ].each do |locked_kind, adapter|
    it "backs off publication while a #{locked_kind} writer holds a child row#{" (#{adapter})" if adapter}" do
      skip "MySQL foreign-key lock regression" unless ActiveRecord::Base.connection.adapter_name.match?(/mysql/i)
      thread = create(:comment_thread, plan: @plan, created_by_user: @user,
        anchor_text: "Original", anchor_kind: "table_cell", anchor_revision: 1)
      comment = create(:comment, comment_thread: thread, author_id: @user.id)
      reaction = create(:comment_reaction, comment: comment, user: @user)
      locked = { thread: thread, comment: comment, reaction: reaction }.fetch(locked_kind)
      ready, release = Queue.new, Queue.new
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          locked.class.find(locked.id).with_lock do
            ready << true
            release.pop
            # A child writer may subsequently need the plan's FK lock.
            Coplan::AgentEvent.create!(plan: @plan, api_token: @token, comment_thread_id: thread.id,
              comment_id: comment.id, event_type: "comment.replied", payload: {})
          end
        end
      end
      Timeout.timeout(10) { ready.pop }
      connection = ActiveRecord::Base.connection
      original_timeout = connection.select_value("SELECT @@innodb_lock_wait_timeout")
      connection.execute("SET SESSION innodb_lock_wait_timeout = 1")
      payloads = []
      allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
      if adapter
        allow(connection).to receive(:adapter_name).and_return(adapter)
        # Exercise the same real MySQL lock, but expose Trilogy's driver API.
        allow(connection).to receive(:select_all).and_wrap_original do |original, *args, **kwargs|
          original.call(*args, **kwargs)
        rescue ActiveRecord::StatementInvalid => error
          raise unless error.cause.respond_to?(:error_number) && error.cause.error_number == 3572

          driver_error = Class.new(StandardError) { def error_code = 3572 }.new("NOWAIT")
          raise ActiveRecord::StatementInvalid.new("NOWAIT"), cause: driver_error
        end
      end
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { Coplan::Broadcaster.replace_plan_content(@plan) }.not_to raise_error
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
      expect(payloads).to be_empty
      release << true
      expect(worker.join(10)).to be_present
      worker.value
      expect(Coplan::AgentEvent.where(plan: @plan).count).to eq(1)
      Coplan::Broadcaster.replace_plan_content(@plan)
      expect(payloads.join).to include('target="plan-content-body"', %(target="#{ActionView::RecordIdentifier.dom_id(thread)}"))
    ensure
      connection.execute("SET SESSION innodb_lock_wait_timeout = #{Integer(original_timeout)}") if original_timeout
      release << true if release
      if worker
        worker.kill if worker.alive?
        worker.join
      end
    end
  end

  it "refreshes a discussion changed by another connection despite request query caching" do
    thread = create(:comment_thread, plan: @plan, created_by_user: @user,
      anchor_text: "Original", anchor_kind: "table_cell", anchor_revision: 1)
    comment = create(:comment, comment_thread: thread, author_id: @user.id, body_markdown: "Original reply")
    payloads = []
    renders = 0
    allow(Turbo::StreamsChannel).to receive(:broadcast_stream_to) { |*, content:| payloads << content.to_s }
    allow(Coplan::Broadcaster).to receive(:render).and_wrap_original do |original, **options|
      html = original.call(**options)
      if options[:partial] == "coplan/comment_threads/thread_popover"
        renders += 1
        if renders == 1
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              Coplan::Comment.find(comment.id).update!(body_markdown: "Changed on another connection")
            end
          end.value
        end
      end
      html
    end

    ActiveRecord::Base.cache { Coplan::Broadcaster.replace_plan_content(@plan) }

    expect(payloads.join).to include("Changed on another connection", 'target="plan-content-body"')
    expect(renders).to eq(2)
  end

  it "keeps the committed version successful when reader rendering fails" do
    error = RuntimeError.new("Reader render unavailable")
    allow(Coplan::Broadcaster).to receive(:replace_plan_content).and_raise(error)
    expect(Rails.error).to receive(:report).with(error)

    result = replace_content

    expect(result[:version].revision).to eq(2)
    expect(@plan.reload.current_content).to eq("# Lock trial\n\nUpdated Café 雪")
  end

  it "does not render an update for a write rolled back by its caller" do
    expect(Coplan::Broadcaster).not_to receive(:replace_plan_content)
    ActiveRecord::Base.transaction do
      replace_content
      raise ActiveRecord::Rollback
    end
    expect(@plan.reload.current_revision).to eq(1)
    expect(@plan.plan_versions.count).to eq(1)
  end
end
