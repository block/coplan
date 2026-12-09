# This migration comes from coplan (originally 20261209190000)
class CreateCoplanDailyActivities < ActiveRecord::Migration[8.1]
  def change
    create_table :coplan_daily_activities, id: :string, limit: 36 do |t|
      t.date :day, null: false
      t.string :visitor_key, limit: 64, null: false
      t.bigint :page_views, null: false, default: 0
      t.index [ :day, :visitor_key ], unique: true
    end
    add_index :coplan_plan_versions, :created_at
    add_index :coplan_comments, :created_at
    add_index :coplan_plans, :created_at
  end
end
