module Coplan
  module Plans
    # Pure preparation against a saved version. The writer must check this
    # snapshot again under its plan lock before using any of these results.
    class PrepareReplacement
      attr_reader :content, :input_sources, :result, :diff, :changed_sections

      def self.call(plan:, content:, granularity:, input_sources:, allow_empty_title:)
        new(plan:, content:, granularity:, input_sources:, allow_empty_title:).tap(&:prepare)
      end

      def initialize(plan:, content:, granularity:, input_sources:, allow_empty_title:)
        @revision = plan.current_revision
        @version_id = plan.current_plan_version_id
        @title = plan.title
        @before = plan.current_content.to_s
        @content, @granularity, @input_sources, @allow_empty_title = content, granularity, input_sources, allow_empty_title
      end

      def matches?(plan)
        @revision == plan.current_revision && @version_id == plan.current_plan_version_id && @title == plan.title
      end

      def no_op?
        @before == content
      end

      def prepare
        ActiveSupport::Notifications.instrument("prepare.documents.coplan", characters: @content.length) do
          normalized = MarkdownDocumentTitle.normalize(@content, fallback: @title, allow_empty: @allow_empty_title)
          @input_sources = WritingProvenance.adjust_input_sources_for_content_change(@input_sources, @content, normalized)
          @content = normalized
          next if no_op?

          operations = DiffToOperations.call(old_content: @before, new_content: content, granularity: @granularity)
          @result = if Coplan.configuration.prepare_document_writes
            AssembleReplacements.call(content: @before, operations: operations)
          else
            ApplyOperations.call(content: @before, operations: operations)
          end
          unless result[:content] == content
            raise ReplaceContent::RoundtripFailureError, "DiffToOperations roundtrip failure"
          end
          @diff = Diffy::Diff.new(@before, content).to_s.presence
          @changed_sections = ChangedSections.call(old_content: @before, new_content: content)
        end
      end
    end
  end
end
