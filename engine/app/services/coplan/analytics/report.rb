module Coplan
  module Analytics
    class Report
      WINDOWS = [ 7, 30, 90 ].freeze
      EDITORS = %i[human local_agent cloud_persona unknown].freeze
      attr_reader :dates, :days

      def initialize(days: nil, ending: nil, today: Time.now.utc.to_date)
        @days = WINDOWS.find { |size| size.to_s == days.to_s } || 30
        last = period_end(ending, today)
        @dates = ((last - @days + 1)..last).to_a
      end

      # Each series is a hash of segment => { UTC date => count }. Query only
      # grouped scalars, never revision content, diffs, or full provenance maps.
      def editors
        load_edits
        @editors
      end

      def tools
        load_edits
        @tools
      end

      def plans
        @plans ||= grouped_counts(Plan.joins(:plan_type), "coplan_plan_types.name")
      end

      def comments
        @comments ||= { comments: grouped_counts(Comment).fetch(nil, {}) }
      end

      def active_users
        @active_users ||= { active_users: activity.group(:day).count }
      end

      def page_views
        @page_views ||= { page_views: activity.group(:day).sum(:page_views) }
      end

      def first_activity
        return @first_activity if defined?(@first_activity)
        @first_activity = DailyActivity.minimum(:day)
      end

      def tracked_days
        dates.count { |day| first_activity && day >= first_activity }
      end

      def totals(series)
        series.transform_values { |counts| counts.values.sum }
      end

      private

      def period_end(ending, today)
        return today if ending.blank?
        Date.iso8601(ending.to_s).clamp(Date.new(1970), today)
      rescue ArgumentError
        today
      end

      def activity
        DailyActivity.where(day: dates.first..dates.last)
      end

      def range
        dates.first.to_time(:utc)...(dates.last + 1).to_time(:utc)
      end

      # Rails quotes UTC midnight in the database's storage timezone. Compare
      # against those same boundaries when a host stores local timestamps.
      def day_group(scope)
        timestamp = scope.arel_table[:created_at]
        return Arel::Nodes::NamedFunction.new("DATE", [ timestamp ]) if scope.with_connection(&:default_timezone) == :utc

        group = Arel::Nodes::Case.new
        dates.each do |day|
          group.when(timestamp.lt((day + 1).to_time(:utc))).then(day.iso8601)
        end
        group
      end

      def grouped_counts(scope, segment = nil)
        table = scope.table_name
        groups = [ day_group(scope), segment ].compact
        result = {}
        scope.where(table => { created_at: range }).group(*groups).pluck(*groups, Arel.sql("COUNT(*)")).each do |*key, count|
          day, label = key
          (result[label] ||= {})[day.to_date] = count.to_i
        end
        result
      end

      def load_edits
        return if defined?(@editors)
        @editors = EDITORS.index_with { Hash.new(0) }
        @tools = {}
        # During a rolling upgrade the host can serve requests before its
        # migration runs. Keep the existing query until the new fields exist.
        indexed = PlanVersion.column_names.include?("analytics_named_agent")
        actor_column = indexed ? :analytics_actor_type : :actor_type
        name_column = indexed ? :analytics_named_agent : :agent_name
        fields = indexed ? %i[source_kind source_harness source_agent_name] : source_fields
        groups = [ day_group(PlanVersion), actor_column, name_column, Arel.sql("api_token_id IS NOT NULL"), *fields ]
        PlanVersion.where(created_at: range, actor_column => %w[human local_agent cloud_persona])
          .where("revision > 1")
          .group(*groups).pluck(*groups, Arel.sql("COUNT(*)")).each do |date, actor, name, token, kind, harness, saved_name, count|
          count = count.to_i
          day = date.to_date
          named = indexed ? ActiveModel::Type::Boolean.new.cast(name) : name.present?
          editor = editor_type(day, actor, named, token, kind)
          @editors.fetch(editor)[day] += count
          next unless %i[local_agent cloud_persona].include?(editor)
          tool = tool_name(harness, indexed ? saved_name : saved_name.presence || name)
          (@tools[tool] ||= Hash.new(0))[day] += count
        end
      end

      def editor_type(day, actor, named, token, kind)
        return actor.to_sym unless actor == "human"
        return :local_agent if kind == "ai" || named || ActiveModel::Type::Boolean.new.cast(token)
        return :unknown if kind == "unknown" || day < Plans::WritingProvenance::RELIABLE_HUMAN_ATTRIBUTION_FROM.to_date
        :human
      end

      def tool_name(harness, name)
        # An arbitrary agent nickname is not evidence of a specific tool.
        key = AgentHarness.canonical_key(harness.presence || name)
        AgentHarness::BUILT_INS.dig(key, :display_name) || (harness.presence && AgentHarness.default_display_name(key, harness)) || :unspecified
      end

      # Only the small identity fields are needed. Keep the
      # JSON extraction in the database even for document-sized provenance.
      def source_fields
        case PlanVersion.connection.adapter_name
        when /postg/i
          [ Arel.sql("writing_provenance #>> '{write_source,kind}'"),
            Arel.sql("writing_provenance #>> '{write_source,harness}'"),
            Arel.sql("writing_provenance #>> '{write_source,agent_name}'") ]
        when /mysql|trilogy/i
          [ Arel.sql("NULLIF(JSON_UNQUOTE(JSON_EXTRACT(writing_provenance, '$.write_source.kind')), 'null')"),
            Arel.sql("NULLIF(JSON_UNQUOTE(JSON_EXTRACT(writing_provenance, '$.write_source.harness')), 'null')"),
            Arel.sql("NULLIF(JSON_UNQUOTE(JSON_EXTRACT(writing_provenance, '$.write_source.agent_name')), 'null')") ]
        else
          [ Arel.sql("json_extract(writing_provenance, '$.write_source.kind')"),
            Arel.sql("json_extract(writing_provenance, '$.write_source.harness')"),
            Arel.sql("json_extract(writing_provenance, '$.write_source.agent_name')") ]
        end
      end
    end
  end
end
