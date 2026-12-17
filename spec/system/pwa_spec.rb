require "rails_helper"

RSpec.describe "Coplan PWA", type: :system do
  it "is installable and controls a document page without push credentials" do
    allow(Coplan.configuration).to receive(:web_push_configured?).and_return(false)
    user = create(:coplan_user, email: "pwa@example.com")
    plan = create(:plan, :published, created_by_user: user)
    browser = page.driver.browser

    visit sign_in_path
    fill_in "Email address", with: user.email
    click_button "Sign In"
    expect(page).to have_button("Menu")
    # Wait for activation before navigating. A page loaded in the middle of
    # activation can miss the worker's first clients.claim().
    worker_url = page.evaluate_async_script(<<~JS)
      const done = arguments[0]
      navigator.serviceWorker.ready.then(registration => done(registration.active.scriptURL))
    JS
    expect(worker_url).to end_with(service_worker_path)

    visit plan_page_path(plan)
    expect(page).to have_content(plan.title)
    expect(page.evaluate_script("navigator.serviceWorker.controller.scriptURL")).to eq(worker_url)
    expect(browser.execute_cdp("Page.getInstallabilityErrors").fetch("installabilityErrors")).to be_empty
  end
end
