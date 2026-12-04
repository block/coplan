module Coplan
  module Plans
    # A quiet-period refresh replaces several intermediate revisions. Retain
    # the last author and revision for every section touched in that burst.
    # Walk backward with at most two Markdown versions in memory at a time.
    class RecentSectionUpdates
      Result = Data.define(:changes, :versions)

      def self.call(plan:, delay: 10.seconds)
        version = plan.current_plan_version
        versions = {}
        rewritten = false
        while version && version.revision > 1
          previous = plan.plan_versions.find_by(revision: version.revision - 1)
          changes = ChangedSections.call(old_content: previous&.content_markdown, new_content: version.content_markdown)
          rewritten ||= changes.rewritten?
          # Keep only the metadata needed by localized section_update_details.
          metadata = PlanVersion.instantiate(version.attributes.slice(
            "id", "plan_id", "revision", "actor_type", "actor_id", "agent_name", "api_token_id", "created_at"
          ))
          changes.keys.each { |key| versions[key] ||= metadata }
          break unless previous && version.created_at - previous.created_at <= delay
          version = previous
        end
        Result.new(changes: ChangedSections::Result.new(keys: rewritten ? [] : versions.keys, rewritten:), versions:)
      end
    end
  end
end
