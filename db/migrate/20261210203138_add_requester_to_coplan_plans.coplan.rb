# This migration comes from coplan (originally 20261210200000)
class AddRequesterToCoplanPlans < ActiveRecord::Migration[8.1]
  def change
    add_column :coplan_plans, :requested_by_user_id, :string, limit: 36
    add_column :coplan_plans, :self_initiated, :boolean, null: false, default: false
    add_index :coplan_plans, :requested_by_user_id
    add_foreign_key :coplan_plans, :coplan_users, column: :requested_by_user_id
  end
end
