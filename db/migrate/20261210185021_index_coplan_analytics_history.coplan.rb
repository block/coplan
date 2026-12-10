# This migration comes from coplan (originally 20261210185000)
class IndexCoplanAnalyticsHistory < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[coplan_plan_versions coplan_comments coplan_plans].freeze

  def up
    TABLES.each do |table|
      name = connection.index_name(table, :created_at)
      index = connection.indexes(table).find { |candidate| candidate.name == name }
      next if index&.valid?

      # An interrupted concurrent build can leave an invalid index behind.
      remove_index table, name: name, **index_options if index
      add_index table, :created_at, **index_options
    end
  end

  def down
    TABLES.each do |table|
      remove_index table, name: connection.index_name(table, :created_at), if_exists: true, **index_options
    end
  end

  private

  def index_options
    connection.adapter_name == "PostgreSQL" ? { algorithm: :concurrently } : {}
  end
end
