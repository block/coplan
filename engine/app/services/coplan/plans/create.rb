module Coplan
  module Plans
    class Create
      # Plans are shared by default: they're created published unless the
      # caller explicitly asks for an unlisted draft.
      def self.call(
        title: nil, content:, user:, plan_type_id: nil, visibility: "published",
        actor_type: "human", actor_id: nil, agent_name: nil, api_token_id: nil, creation_key: nil, input_sources: nil,
        requested_by_user: nil, self_initiated: false
      )
        new(title:, content:, user:, plan_type_id:, visibility:, actor_type:, actor_id:, agent_name:, api_token_id:, creation_key:, input_sources:,
          requested_by_user:, self_initiated:).call
      end

      def initialize(
        title: nil, content:, user:, plan_type_id: nil, visibility: "published",
        actor_type: "human", actor_id: nil, agent_name: nil, api_token_id: nil, creation_key: nil, input_sources: nil,
        requested_by_user: nil, self_initiated: false
      )
        @title = title
        @content = content
        @user = user
        @plan_type_id = plan_type_id
        @visibility = visibility
        @actor_type = actor_type
        @actor_id = actor_id || user.id
        @agent_name = agent_name
        @api_token_id = api_token_id
        @creation_key = creation_key
        @input_sources = input_sources
        @requested_by_user = requested_by_user
        @self_initiated = self_initiated
      end

      def call
        plan = ActiveRecord::Base.transaction do
          plan = Plan.create!(title: MarkdownDocumentTitle.extract(MarkdownDocumentTitle.normalize(@content, fallback: @title)), created_by_user: @user, plan_type_id: @plan_type_id, visibility: @visibility, creation_key: @creation_key,
            requested_by_user: @requested_by_user, self_initiated: @self_initiated)
          version = PlanVersion.create_for_commit!(
            plan: plan,
            revision: 1,
            allow_empty_title: @actor_type == "human",
            input_sources: @input_sources,
            # Normalize line endings on the way in (ReplaceContent does the
            # same) — otherwise a CRLF-created document diffs against its
            # LF-edited successor on every line.
            content_markdown: @content.to_s.delete("\r"),
            actor_type: @actor_type,
            actor_id: @actor_id,
            agent_name: @agent_name,
            api_token_id: @api_token_id
          )
          AdvanceVersion.call(plan: plan, version: version)
          plan
        end

        # Deferred: callers may wrap creation in a larger transaction (the
        # API's create-and-file does), and a rollback there must not leave
        # behind an analytics event for a plan that never existed. Outside
        # any transaction this runs immediately.
        ActiveRecord.after_all_transactions_commit do
          Coplan::Analytics.track(
            "plan_created",
            user: @user,
            plan_id: plan.id,
            plan_type_id: plan.plan_type_id,
            visibility: plan.visibility,
            content_length: @content.to_s.length
          )
        end

        plan
      end
    end
  end
end
