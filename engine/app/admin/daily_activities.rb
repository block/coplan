ActiveAdmin.register Coplan::Analytics::DailyActivity, as: "DailyActivity" do
  menu false
  actions :index
  config.filters = false

  index download_links: false do
    column :day
    column :page_views
  end
end
