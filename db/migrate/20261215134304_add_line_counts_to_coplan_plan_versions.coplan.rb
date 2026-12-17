# This migration comes from coplan (originally 20261215000000)
# History shows each version's added and removed lines. Storing the counts
# lets the list skip document bodies and diffs. Existing rows stay null and
# are counted once, on the first History view of their plan
# (PlanVersion.fill_line_counts), so deploying does not read every stored
# document.
class AddLineCountsToCoplanPlanVersions < ActiveRecord::Migration[8.1]
  def change
    change_table :coplan_plan_versions, bulk: true do |t|
      t.integer :lines_added
      t.integer :lines_removed
    end
  end
end
