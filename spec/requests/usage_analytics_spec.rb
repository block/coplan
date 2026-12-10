require "rails_helper"

RSpec.describe "Usage analytics", type: :request do
  it "requires an authenticated administrator" do
    get analytics_path
    expect(response).to redirect_to("/sign_in")
    sign_in_as(create(:coplan_user))
    get analytics_path
    expect(response).to have_http_status(:forbidden)
  end

  it "renders bounded daily inspection, tool and plan breakdowns on the engine route" do
    sign_in_as(create(:coplan_user, admin: true))
    plan = create(:plan)
    create(:plan_version, plan: plan, revision: 2, actor_type: "local_agent", agent_name: "Codex")
    create(:plan_version, plan: plan, revision: 3)
    get analytics_path(days: 7)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Usage analytics", "Share of all edits", "50%", "Codex", plan.plan_type.name)
    expect(response.parsed_body.css(".analytics__bar").size).to eq(7)

    get analytics_path(days: 90, metric: "tools"), headers: { "Turbo-Frame" => "usage-analytics" }
    expect(response.parsed_body.css(".analytics__bar").size).to eq(90)
    expect(response.parsed_body.at_css(".analytics__panel h2").text).to eq("Edits by agent tool")
  end
end
