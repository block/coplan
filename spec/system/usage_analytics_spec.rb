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
    admin_assets = "performance.getEntriesByType('resource').map(entry => entry.name).filter(name => /analytics|comment_deletion/.test(name))"
    expect(page.evaluate_script(admin_assets)).to be_empty
    expect(page).to have_no_css('link[rel="modulepreload"][href*="analytics"]', visible: :all)

    click_button "Menu"
    click_link "Usage analytics"
    expect(page).to have_css(".analytics__panel h2", text: "Edits by editor")
    click_link "7 days"
    expect(page).to have_css('[role="slider"][aria-valuemax="7"]')
    expect(page).to have_css(".analytics__readout dd", exact_text: "1")

    expect(page).to have_css(".analytics__bar svg", visible: true)
    find_all(".analytics__bar").first.hover
    expect(find("[role=slider]")["aria-valuenow"]).to eq("1")
    expect(page.evaluate_script(admin_assets)).to include(a_string_matching(%r{/coplan/admin/analytics[^/]*\.js}))
    expect(page).to have_css(".analytics__readout dd", exact_text: "0")
    expect(page).to have_css('.analytics__bar[data-selected="true"]', count: 1)
    find("[role=slider]").send_keys(:end)
    expect(find("[role=slider]")["aria-valuetext"]).to include("Local agent 1")

    page.execute_script("window.analyticsPageMarker = true")
    click_link "Agent tool"
    expect(page).to have_css(".analytics__panel h2", text: "Edits by agent tool")
    expect(page).to have_css(".analytics__readout dt", text: "Codex")
    expect(page.evaluate_script("window.analyticsPageMarker")).to be(true)
  end
end
