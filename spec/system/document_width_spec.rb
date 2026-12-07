require "rails_helper"

# Document width (Settings → Appearance): picked in Settings, applied without
# a reload, and shared by reading and editing. Dual always takes the window.
RSpec.describe "Document width", type: :system do
  let(:user) { create(:coplan_user, email: "document-width@example.com") }
  let(:plan) do
    Coplan::Plans::Create.call(title: "Wide plan", content: "# Wide plan\n\nSome prose to read and edit.\n",
      user: user, visibility: "draft", actor_type: "human")
  end

  def sign_in(user)
    visit sign_in_path
    fill_in "Email address", with: user.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
  end

  def width_attribute = page.evaluate_script("document.documentElement.dataset.documentWidth")
  def content_width = page.evaluate_script("document.querySelector('.main-content').getBoundingClientRect().width").round
  def nav_width = page.evaluate_script("document.querySelector('.site-nav__inner').getBoundingClientRect().width").round
  def available_width = page.evaluate_script("document.querySelector('.main-content').parentElement.clientWidth").round
  def rem = page.evaluate_script("parseFloat(getComputedStyle(document.documentElement).fontSize)")

  def open_inline_editor
    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css('[data-editing="true"] .inline-editor .ProseMirror[contenteditable="true"]', wait: 20)
  end

  # Wider than Wide, so Standard, Wide and Full each give a different width.
  before do
    @original_size = page.current_window.size
    page.current_window.resize_to(1800, 900)
    sign_in(user)
  end

  after { page.current_window.resize_to(*@original_size) if @original_size }

  it "applies a picked width at once, saves it, and keeps it across visits" do
    visit settings_root_path
    expect(page).to have_css(".segmented__option:has(input:checked)", text: "Standard")
    expect(width_attribute).to eq("standard")

    find(".segmented__option", text: "Wide").click

    expect(width_attribute).to eq("wide")
    Timeout.timeout(5) { sleep 0.1 until user.reload.document_width == "wide" }

    visit settings_root_path
    expect(page).to have_css(".segmented__option:has(input:checked)", text: "Wide")
    expect(width_attribute).to eq("wide")
  end

  it "widens plans for reading and editing alike, and leaves the nav bar alone" do
    visit plan_page_path(plan)
    expect(content_width).to eq((72 * rem).round)
    standard_nav = nav_width

    user.update!(document_width: "wide")
    visit plan_page_path(plan)
    expect(content_width).to eq((96 * rem).round)
    expect(nav_width).to eq(standard_nav)

    open_inline_editor
    expect(content_width).to eq((96 * rem).round)

    user.update!(document_width: "full")
    visit plan_page_path(plan)
    expect(content_width).to eq(available_width)

    visit settings_root_path
    expect(content_width).to eq((72 * rem).round)
  end

  it "gives Dual the whole window, and returns to the chosen width when leaving it" do
    visit plan_page_path(plan)
    open_inline_editor
    expect(content_width).to eq((72 * rem).round)

    click_button "Dual", exact: true
    expect(page).to have_css('.document-editor[data-mode="dual"]')
    expect(content_width).to eq(available_width)

    click_button "Raw", exact: true
    expect(content_width).to eq((72 * rem).round)
  end

  it "widens the Neutral theme's line along with the page" do
    measure = -> { page.evaluate_script("getComputedStyle(document.querySelector('.plan-reader .markdown-rendered')).maxWidth") }
    user.update!(app_theme: "neutral")
    visit plan_page_path(plan)
    standard = measure.call.to_f

    user.update!(document_width: "wide")
    visit plan_page_path(plan)
    expect(measure.call.to_f).to be > standard

    user.update!(document_width: "full")
    visit plan_page_path(plan)
    expect(measure.call).to eq("none")
  end

  it "ends on the width the server saved when quick picks race" do
    visit settings_root_path
    page.execute_script(<<~JS)
      const fetch = window.fetch
      window.fetch = (url, options) => {
        if (!String(url).includes("document_width")) return fetch(url, options)
        if (options.body.includes("full")) return Promise.resolve(new Response("", { status: 500 }))
        return new Promise(resolve => setTimeout(() => resolve(fetch(url, options)), 500))
      }
    JS

    find(".segmented__option", text: "Wide").click
    find(".segmented__option", text: "Full").click

    expect(page).to have_content("Couldn’t save the document width")
    expect(page).to have_css(".segmented__option:has(input:checked)", text: "Wide")
    expect(width_attribute).to eq("wide")
    expect(user.reload.document_width).to eq("wide")
  end

  it "puts the old choice back when the save fails" do
    visit settings_root_path
    page.execute_script(<<~JS)
      const fetch = window.fetch
      window.fetch = (url, options) => String(url).includes("document_width") ? Promise.resolve(new Response("", { status: 500 })) : fetch(url, options)
    JS

    find(".segmented__option", text: "Full").click

    expect(page).to have_content("Couldn’t save the document width")
    expect(page).to have_css(".segmented__option:has(input:checked)", text: "Standard")
    expect(width_attribute).to eq("standard")
    expect(user.reload.document_width).to eq("standard")
  end
end
