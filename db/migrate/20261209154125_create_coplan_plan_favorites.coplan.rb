# This migration comes from coplan (originally 20261209000000)
class CreateCoplanPlanFavorites < ActiveRecord::Migration[8.1]
  def change
    create_table :coplan_plan_favorites, id: { type: :string, limit: 36 } do |t|
      t.references :user, type: :string, limit: 36, null: false, index: false, foreign_key: { to_table: :coplan_users }
      t.references :plan, type: :string, limit: 36, null: false, foreign_key: { to_table: :coplan_plans }
      t.datetime :last_viewed_at, null: false
      t.timestamps

      t.index [ :user_id, :plan_id ], unique: true
      t.index [ :user_id, :last_viewed_at ]
    end
  end
end
