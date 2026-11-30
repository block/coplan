# This migration comes from coplan (originally 20261130120000)
class CompactComponentThreadAnchors < ActiveRecord::Migration[8.1]
  def up
    execute "UPDATE coplan_comment_threads SET anchor_text = 'Component' WHERE anchor_kind = 'component'"
  end

  def down
    # The signed source offsets continue to identify the original selection.
    raise ActiveRecord::IrreversibleMigration
  end
end
