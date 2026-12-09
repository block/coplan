require "rails_helper"

RSpec.describe "Personal favorites", type: :system do
  it "stars documents in place and instantly filters favorites in the dashboard sidebar" do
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

    click_link "Coplan"
    expect(page).to have_current_path(library_page_path(reader))
    within("#workspace-sidebar #workspace-favorites") do
      expect(page).to have_css("#favorite-documents li:first-child", text: "Guía de incorporación")
      search = find_field("Search favorites")
      search.set("/mateo incorporacion")
      expect(page).to have_link("Guía de incorporación", href: plan_page_path(other_document))
      expect(page).not_to have_link("Quarterly notes")

      search.set("no such title")
      expect(page).to have_content("No favorites match your search.")
      search.set("quarterly")
      search.send_keys(:enter)
    end
    expect(page).to have_current_path(plan_page_path(own_document))
    click_link "Coplan"
    expect(page).to have_css("#favorite-documents li:first-child", text: "Quarterly notes")

    within("#workspace-favorites") { click_link "Quarterly notes", href: plan_page_path(own_document) }
    find("#plan-favorite-button").click
    expect(page).to have_css(".plan-favorite__button[aria-pressed='false']")
    expect(page).to have_current_path(plan_page_path(own_document))
    click_link "Coplan"
    within("#workspace-favorites") { expect(page).not_to have_link("Quarterly notes") }
  end
end
