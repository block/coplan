require "rails_helper"

RSpec.describe "Personal favorites", type: :system do
  it "shows a new edit on an open Favorites page and clears it when read" do
    reader = create(:coplan_user, email: "favorite-updates@example.com")
    own_document = create(:plan, created_by_user: reader)
    saved_document = create(:plan, :published, title: "Release checklist")
    reader.plan_favorites.create!(plan: saved_document, last_viewed_at: 2.days.ago)
    reader.plan_favorites.create!(plan: own_document, last_viewed_at: 1.day.ago)

    visit sign_in_path
    fill_in "Email address", with: reader.email
    click_button "Sign In"
    find("#workspace-favorites").click
    expect(page).to have_content("Your Favorites are a personal list across all libraries.")
    expect(page).to have_css("#favorite-documents turbo-cable-stream-source[connected]", count: 2, visible: :all)
    expect(page).to have_no_css(".plan-row__updated")

    edit = Coplan::Plans::ReplaceContent.call(plan: saved_document,
      new_content: "#{saved_document.current_content}\n\nAdd a rollout checklist.\n",
      base_revision: saved_document.current_revision, actor_type: "human", actor_id: saved_document.created_by_user_id)
    expect(edit[:version]).to be_present
    expect(page).to have_css(".plan-row__updated", text: "Updated")
    expect(page).to have_css(".plan-row:first-child", text: own_document.title)

    within("#favorite-documents") { click_link "Release checklist", href: plan_page_path(saved_document) }
    expect(page).to have_current_path(plan_page_path(saved_document))
    visit favorites_path
    expect(page).to have_no_css(".plan-row__updated")
  end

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
    expect(page).to have_button("Undo removal of Quarterly notes from favorites", enable_aria_label: true)
    expect(page).to have_current_path(plan_page_path(own_document))
    click_link "Coplan"
    find("#workspace-favorites").click
    within("#favorite-documents") { expect(page).not_to have_link("Quarterly notes") }
  end

  it "removes and undoes from the list without navigating, including the last favorite" do
    reader = create(:coplan_user, email: "favorite-undo@example.com")
    create(:plan, created_by_user: reader)
    recent = create(:plan, :published, title: "Recent document")
    earlier = create(:plan, :published, title: "Earlier document")
    reader.plan_favorites.create!(plan: earlier, last_viewed_at: 2.days.ago)
    reader.plan_favorites.create!(plan: recent, last_viewed_at: 1.day.ago)

    visit sign_in_path
    fill_in "Email address", with: reader.email
    click_button "Sign In"
    find("#workspace-favorites").click
    expect(page).to have_current_path(favorites_path)
    page.execute_script("window.favoritePage = document.querySelector('.workspace__main')")

    find_button("Remove Recent document from favorites", enable_aria_label: true).send_keys(:space)
    expect(page).to have_no_link("Recent document")
    expect(page).to have_css(".toasts__toast--action button:focus", text: "Undo")
    # An update in another tab can morph Favorites while Undo is open.
    page.execute_script(<<~JS)
      Turbo.renderStreamMessage('<turbo-stream action="update" method="morph" target="coplan-toasts"><template><span id="test-toast-refresh"></span></template></turbo-stream>')
    JS
    expect(page).to have_css("#test-toast-refresh", visible: :all)
    expect(page).to have_css(".toasts__toast--action button:focus", text: "Undo")
    click_button "Undo removal of Recent document from favorites", enable_aria_label: true
    expect(page).to have_css("#favorite-documents .plan-row:first-child", text: "Recent document")
    expect(page).to have_css(".plan-favorite__button--remove:focus")
    expect(page).to have_content("Restored to favorites")

    click_button "Remove Recent document from favorites", enable_aria_label: true
    expect(page).to have_no_link("Recent document")
    click_button "Remove Earlier document from favorites", enable_aria_label: true
    expect(page).to have_content("Star any document to find it here.")
    click_button "Undo removal of Earlier document from favorites", enable_aria_label: true
    expect(page).to have_link("Earlier document")
    expect(page).to have_no_content("Star any document to find it here.")
    expect(page).to have_no_link("Recent document")
    expect(page).to have_current_path(favorites_path)
    expect(page.evaluate_script("window.favoritePage === document.querySelector('.workspace__main')")).to be(true)
  end
end
