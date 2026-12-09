require "rails_helper"

RSpec.describe "Browsing usage analytics", type: :system do
  it "inspects daily values by pointer and keyboard and switches breakdown in place" do
    user = create(:coplan_user, admin: true, email: "analytics@example.com")
    plan = create(:plan)
    create(:plan_version, plan: plan, revision: 2, actor_type: "local_agent", agent_name: "Codex")
    visit sign_in_path
    fill_in "Email address", with: user.email
    click_button "Sign In"
    expect(page).to have_button("Menu")
    visit analytics_path(days: 7)
    expect(page).to have_css(".analytics__readout dd", exact_text: "1")

    find_all(".analytics__bar").first.hover
    expect(find("[role=slider]")["aria-valuenow"]).to eq("1")
    expect(page).to have_css(".analytics__readout dd", exact_text: "0")
    find("[role=slider]").send_keys(:end)
    expect(find("[role=slider]")["aria-valuetext"]).to include("Local agent 1")

    page.execute_script("window.analyticsPageMarker = true")
    click_link "Agent tool"
    expect(page).to have_css(".analytics__panel h2", text: "Edits by agent tool")
    expect(page).to have_css(".analytics__readout dt", text: "Codex")
    expect(page.evaluate_script("window.analyticsPageMarker")).to be(true)
  end
end
