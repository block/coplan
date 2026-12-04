ActiveAdmin.register Coplan::ComponentBundle, as: "ComponentBundle" do
  actions :index, :show
  filter :id

  index do
    column("SHA-256", :id)
    actions
  end

  show do
    attributes_table do
      row :id
      row :source
    end
  end
end
