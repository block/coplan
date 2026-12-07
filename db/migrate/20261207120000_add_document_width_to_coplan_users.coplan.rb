# This migration comes from coplan (originally 20261207120000)
class AddDocumentWidthToCoplanUsers < ActiveRecord::Migration[8.1]
  # How wide plan pages and the editor are (Coplan::User::DOCUMENT_WIDTHS).
  def change
    add_column :coplan_users, :document_width, :string, null: false, default: "standard"
  end
end
