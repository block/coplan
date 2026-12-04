module Coplan
  # Live reader updates are best effort. Saved versions are already durable;
  # a slow renderer or unavailable Cable connection must not hold up a save.
  class DocumentUpdateJob < ApplicationJob
    def perform(plan_id, revision)
      plan = Plan.includes(:current_plan_version).find_by(id: plan_id)
      # A later save has its own delayed job. Suppress intermediate edits
      # instead of flashing each one at readers as its timer expires.
      return unless plan && plan.current_revision == revision
      updates = Plans::RecentSectionUpdates.call(plan: plan)
      Broadcaster.replace_plan_content(plan, immediate: true, changed_sections: updates.changes, section_versions: updates.versions)
    rescue StandardError => error
      Rails.error.report(error, context: { plan_id: plan_id })
    end
  end
end
