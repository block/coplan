ActiveAdmin.register Coplan::PlanFavorite, as: "PlanFavorite" do
  includes :plan, :user
  actions :index, :show
  config.batch_actions = false

  filter :plan_id
  filter :user_id
  filter :last_viewed_at

  index do
    id_column
    column :plan
    column :user
    column :last_viewed_at
    actions
  end
end
