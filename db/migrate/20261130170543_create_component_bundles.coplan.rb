# This migration comes from coplan (originally 20261130120100)
class CreateComponentBundles < ActiveRecord::Migration[8.1]
  def change
    create_table :coplan_component_bundles, id: :string, limit: 64 do |t|
      t.text :source, limit: 4.gigabytes - 1, null: false
    end
  end
end
