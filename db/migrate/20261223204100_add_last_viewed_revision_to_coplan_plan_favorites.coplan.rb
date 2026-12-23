# This migration comes from coplan (originally 20261223204100)
class AddLastViewedRevisionToCoplanPlanFavorites < ActiveRecord::Migration[8.1]
  def change
    add_column :coplan_plan_favorites, :last_viewed_revision, :integer
  end
end
