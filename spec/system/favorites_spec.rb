require "rails_helper"

RSpec.describe "Personal favorites", type: :system do
  it "stars documents in place and opens a searchable folder-like list from the sidebar" do
    reader = create(:coplan_user, email: "favorite-reader@example.com", name: "Hampton Reader")
    author = create(:coplan_user, name: "Mateo Author", username: "mateo")
    own_document = create(:plan, created_by_user: reader, title: "Quarterly notes")
    other_document = create(:plan, :considering, created_by_user: author, title: "Guía de incorporación")
    reader.plan_favorites.create!(plan: own_document, last_viewed_at: 1.day.ago)

    visit sign_in_path
    fill_in "Email address", with: reader.email
    click_button "Sign In"
    expect(page).to have_current_path(library_page_path(reader))
    visit plan_page_path(other_document)

    find("#plan-favorite-button").send_keys(:space)
    expect(page).to have_css(".plan-favorite__button[aria-pressed='true']")
    expect(page).to have_css("#plan-favorite-button:focus")
    expect(page).to have_current_path(plan_page_path(other_document))
    expect(page).to have_content("Added to favorites")

    page.execute_script(<<~JS)
      document.getElementById('plan-favorite').dispatchEvent(
        new CustomEvent('coplan:favorite-state', { detail: { favorited: false } })
      )
    JS
    expect(page).to have_css("#plan-favorite-button[aria-pressed='false']")
    expect(find("#plan-favorite-button")[:title]).to eq("Add to favorites")
    expect(page.evaluate_script("document.querySelector('#plan-favorite form').elements.favorited.value")).to eq("true")

    click_link "Coplan"
    expect(page).to have_current_path(library_page_path(reader))
    expect(page).not_to have_field("Search favorites")
    find("#workspace-favorites").click
    expect(page).to have_current_path(browse_favorites_path(handle: reader.library.handle))
    within(".workspace__main") do
      expect(page).to have_css("#favorite-documents .plan-row:first-child", text: "Guía de incorporación")
      unfiltered_markup = page.evaluate_script("document.getElementById('workspace-favorite-list').outerHTML")
      search = find_field("Search favorites")
      search.set("/mateo incorporacion")
      expect(page).to have_link("Guía de incorporación", href: plan_page_path(other_document))
      expect(page).not_to have_link("Quarterly notes")

      find(".workspace-crumbs__crumb--current").click
      page.execute_script(<<~JS, unfiltered_markup)
        Turbo.renderStreamMessage(
          '<turbo-stream action="replace" method="morph" target="workspace-favorite-list"><template>' +
          arguments[0] + '</template></turbo-stream>'
        )
      JS
      expect(page).to have_field("Search favorites", with: "/mateo incorporacion")
      expect(page).not_to have_link("Quarterly notes")
      page.driver.browser.action.send_keys("j").perform
      expect(page).to have_css(".workspace-key-selected", text: "Guía de incorporación")
      search.set("quarterly")
      find(".workspace-crumbs__crumb--current").click
      page.driver.browser.action.send_keys("j").perform
      search.set("")
      expect(page).to have_css(".workspace-key-selected", count: 1, text: "Quarterly notes")
      expect(page).to have_css(".workspace-key-selected", count: 1)

      search.set("no such title")
      expect(page).to have_content("No favorites match your search.")
      search.set("quarterly")
      search.send_keys(:enter)
    end
    expect(page).to have_current_path(plan_page_path(own_document))
    click_link "Coplan"
    find("#workspace-favorites").click
    expect(page).to have_css("#favorite-documents .plan-row:first-child", text: "Quarterly notes")

    within("#favorite-documents") { click_link "Quarterly notes", href: plan_page_path(own_document) }
    find("#plan-favorite-button").click
    expect(page).to have_css(".plan-favorite__button[aria-pressed='false']")
    expect(page).to have_current_path(plan_page_path(own_document))
    click_link "Coplan"
    find("#workspace-favorites").click
    within("#favorite-documents") { expect(page).not_to have_link("Quarterly notes") }
  end
end
