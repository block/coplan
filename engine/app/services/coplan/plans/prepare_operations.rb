module Coplan
  module Plans
    # Preserve the semantic resolver and its tie-breaking while moving work
    # against an unchanged version out of the writer's lock. Stale rebases
    # continue through the reference path until they have their own corpus.
    class PrepareOperations
      attr_reader :result, :diff

      def self.call(plan:, operations:)
        new(plan:, operations:).tap(&:prepare)
      end

      def initialize(plan:, operations:)
        @version_id, @revision, @title = plan.current_plan_version_id, plan.current_revision, plan.title
        @content, @operations = plan.current_content.to_s, operations
      end

      def matches?(plan)
        @version_id == plan.current_plan_version_id && @revision == plan.current_revision && @title == plan.title
      end

      def prepare
        @result = ApplyOperations.call(content: @content, operations: @operations)
        @diff = Diffy::Diff.new(@content, result[:content]).to_s
      rescue OperationError => error
        # Defer the error until the lock checks run. A human-edit fence or
        # stale-revision response must retain precedence over invalid edits.
        @error = error
      end

      def checked_result
        raise @error if @error
        result
      end
    end
  end
end
