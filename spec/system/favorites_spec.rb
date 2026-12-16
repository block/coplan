require "rails_helper"

RSpec.describe "Personal favorites", type: :system do
  it "stars documents in place and opens a folder-like list from the sidebar" do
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

    visit library_page_path(author)
    find("#workspace-favorites").click
    expect(page).to have_current_path(favorites_path)
    expect(page).to have_css(".workspace__main h1", text: "Favorites")
    expect(page).to have_css("#favorite-documents .plan-row:first-child", text: "Guía de incorporación")

    find("body").send_keys("/")
    expect(page).to have_select("Search in", selected: "Favorites", options: [ "Favorites", "Everywhere" ], enable_aria_label: true)
    find(".search-modal__input").fill_in with: "no matching title"
    expect(page).to have_css("#search-results-listbox[data-search-scope='favorites'][data-search-query='no matching title']", visible: :all)
    expect(page).to have_css("#search-results .search-modal__empty", text: "Nothing matches")

    select "Everywhere", from: "Search in", enable_aria_label: true
    expect(page).to have_css("#search-results-listbox[data-search-scope=''][data-search-query='no matching title']", visible: :all)
    find(".search-modal__input").send_keys(:escape)
    expect(page).to have_no_css("#search-modal:popover-open")

    find(".workspace__main h1").click
    find("body").send_keys("j")
    expect(page).to have_css(".workspace-key-selected", text: "Guía de incorporación")
    within("#favorite-documents") { click_link "Quarterly notes", href: plan_page_path(own_document) }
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
