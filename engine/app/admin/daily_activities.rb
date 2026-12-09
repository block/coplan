ActiveAdmin.register Coplan::Analytics::DailyActivity, as: "DailyActivity" do
  menu false
  actions :index, :show
  config.filters = false

  index download_links: false do
    id_column
    column :day
    column :page_views
  end

  show do
    attributes_table do
      row :id
      row :day
      row :page_views
    end
  end
end
