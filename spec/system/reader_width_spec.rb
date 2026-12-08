require "rails_helper"

RSpec.describe "Reading width", type: :system do
  let(:author) { create(:coplan_user, email: "reader-width@example.com") }
  let(:plan) do
    content = "Keep the delivery history visible.\n\n" + ("A paragraph for checking the handle while scrolling.\n\n" * 40)
    Coplan::Plans::Create.call(title: "Webhook delivery", content:,
      user: author, visibility: "draft", actor_type: "human")
  end

  def geometry(selector, property = "width")
    page.evaluate_script("document.querySelector(#{selector.to_json}).getBoundingClientRect()[#{property.to_json}]")
  end

  def drag_grip(pixels)
    grip = find(".reader-width-grip", visible: :all)
    page.driver.browser.action.move_to(grip.native).perform
    expect(page).to have_css(".reader-width-grip[data-nearby]", visible: :all)
    page.driver.browser.action.click_and_hold.move_by(pixels, 0).release.perform
  end

  before do
    @window_size = page.current_window.size
    page.current_window.resize_to(1800, 900)
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
  end

  after do
    page.execute_script("localStorage.removeItem('coplan.reader-width')")
    page.current_window.resize_to(*@window_size)
  end

  it "fades in near the title and stays reachable after scrolling" do
    visit plan_page_path(plan)
    grip = find(".reader-width-grip", visible: :all)
    expect(grip.evaluate_script("getComputedStyle(this).opacity")).to eq("0")
    title_top = geometry("#plan-title", "top")
    expect(geometry(".reader-width-grip", "top")).to be_within(7).of(title_top)

    browser = page.driver.browser
    browser.action.move_to(grip.native, -24, 0).perform
    expect(page).to have_css(".reader-width-grip[data-nearby]", visible: :all)
    expect(page).to have_css(".reader-width-grip", visible: :all) { |handle| handle.evaluate_script("getComputedStyle(this).opacity") == "1" }

    hover_color = grip.evaluate_script(<<~JS)
      (() => {
        const swatch = document.createElement("span");
        swatch.style.backgroundColor = "var(--color-primary-light)";
        this.append(swatch);
        const color = getComputedStyle(swatch).backgroundColor;
        swatch.remove();
        return color;
      })()
    JS
    browser.action.move_to(grip.native).perform
    expect(page).to have_css(".reader-width-grip:hover") { |handle| handle.evaluate_script("getComputedStyle(this).backgroundColor") == hover_color }

    browser.action.move_by(-140, 0).perform
    expect(page).to have_no_css(".reader-width-grip[data-nearby]", visible: :all)
    expect(page).to have_css(".reader-width-grip", visible: :all) { |handle| handle.evaluate_script("getComputedStyle(this).opacity") == "0" }

    page.execute_script("window.scrollTo(0, 640)")
    expect(geometry(".reader-width-grip", "top")).to be_between(50, 100)
    expect(geometry("#plan-title", "bottom")).to be < 0
    browser.action.move_to(grip.native, 24, 0).perform
    expect(page).to have_css(".reader-width-grip[data-nearby]", visible: :all)
  end

  it "keeps the grip under the pointer, centers the card, and shares the preference between documents and viewport sizes" do
    other_plan = Coplan::Plans::Create.call(title: "Delivery retries", content: "Retry failed delivery.", user: author, visibility: "draft", actor_type: "human")
    visit plan_page_path(plan)
    base_width = geometry(".plan-document")
    shell_width = geometry(".main-content")
    nav_width = geometry(".site-nav__inner")
    nav_left = geometry(".site-nav__brand", "left")
    left_edge = geometry(".plan-document", "left")
    right_edge = geometry(".plan-document", "right")
    grip_center = geometry(".reader-width-grip", "left") + geometry(".reader-width-grip") / 2
    expect(grip_center).to be_within(1).of(geometry(".plan-document", "right"))
    icon_center = geometry(".reader-width-grip svg", "left") + geometry(".reader-width-grip svg") / 2
    expect(icon_center).to be_within(1).of(grip_center)

    drag_grip(70)

    expect(geometry(".plan-document")).to eq(base_width + 140)
    expect(geometry(".plan-document", "left")).to eq(left_edge - 70)
    expect(geometry(".plan-document", "right")).to eq(right_edge + 70)
    expect(geometry(".main-content")).to eq(shell_width)
    expect(geometry(".site-nav__inner")).to eq(nav_width + 140)
    expect(geometry(".site-nav__brand", "left")).to eq(nav_left - 70)
    expect(geometry(".site-nav__right", "right")).to eq(geometry(".plan-document", "right"))

    refresh
    expect(geometry(".plan-document")).to eq(base_width + 140)
    visit plan_page_path(other_plan)
    expect(geometry(".plan-document")).to eq(base_width + 140)
    visit settings_root_path
    expect(geometry(".site-nav__inner")).to eq(nav_width + 140)
    expect(geometry(".site-nav__brand", "left")).to eq(nav_left - 70)
    visit plan_page_path(other_plan)

    page.current_window.resize_to(1360, 900)
    expect(geometry(".plan-document")).to be_between(base_width, base_width + 139)
    page.current_window.resize_to(1200, 900)
    expect(page).to have_no_css(".reader-width-grip")
    expect(geometry(".plan-document")).to eq(base_width)

    page.current_window.resize_to(1800, 900)
    expect(geometry(".plan-document")).to eq(base_width + 140)
  end

  it "keeps the previous preference if the viewport gets too narrow during a drag" do
    visit plan_page_path(plan)
    drag_grip(50)
    saved_width = geometry(".plan-document")

    grip = find(".reader-width-grip", visible: :all)
    browser = page.driver.browser
    browser.action.move_to(grip.native).perform
    expect(page).to have_css(".reader-width-grip[data-nearby]", visible: :all)
    browser.action.click_and_hold.move_by(30, 0).perform
    expect(geometry(".plan-document")).to be > saved_width

    page.current_window.resize_to(1200, 900)
    browser.action.move_to(find(".site-nav__brand").native).release.perform
    page.current_window.resize_to(1800, 900)
    expect(geometry(".plan-document")).to eq(saved_width)
  end

  it "widens Neutral prose from its theme default and keeps the same preference in Classic" do
    author.update!(app_theme: "neutral")
    visit plan_page_path(plan)
    prose = ".plan-reader .markdown-rendered"
    standard_width = geometry(prose)
    expect(geometry(".reader-width-grip", "top")).to be_within(7).of(geometry("#plan-title", "top"))

    drag_grip(70)
    resized_card_width = geometry(".plan-document")
    expect(geometry(prose)).to be_within(1).of(standard_width + 140)

    author.update!(app_theme: "classic")
    refresh
    expect(geometry(".plan-document")).to eq(resized_card_width)
  end

  it "shrinks and resets from the keyboard" do
    visit plan_page_path(plan)
    base_width = geometry(".plan-document")
    grip = find_button("Resize reading width", enable_aria_label: true, visible: :all)
    grip.send_keys(:arrow_left, :arrow_left)
    expect(geometry(".plan-document")).to eq(base_width - 48)

    grip.send_keys(:enter, :space)
    expect(geometry(".plan-document")).to eq(base_width - 48)

    refresh
    expect(geometry(".plan-document")).to eq(base_width - 48)
    find_button("Resize reading width", enable_aria_label: true, visible: :all).send_keys(:home)
    expect(geometry(".plan-document")).to eq(base_width)
  end

  it "keeps the chosen prose width while hiding the grip in the inline editor" do
    visit plan_page_path(plan)
    drag_grip(120)
    wide_width = geometry(".plan-reader .markdown-rendered")

    within("#plan-toolbar") { click_link "Edit" }
    expect(page).to have_css(".inline-editor .ProseMirror[contenteditable='true']", wait: 20)
    expect(geometry(".reader-width-grip")).to eq(0)
    expect(geometry(".inline-editor .ProseMirror")).to eq(wide_width)

    within("#plan-toolbar") { click_link "Done" }
    expect(page).to have_css(".reader-width-grip", visible: :all)
    expect(geometry(".plan-reader .markdown-rendered")).to eq(wide_width)
  end

  it "retains access to an anchored discussion at the widest setting" do
    thread = plan.comment_threads.create!(plan_version: plan.current_plan_version, anchor_text: "delivery history",
      anchor_occurrence: 1, created_by_user: author, status: "open")
    thread.comments.create!(author_type: "human", author_id: author.id, body_markdown: "How long do we keep it?")

    visit plan_page_path(plan)
    find(".comment-margin__card").click
    popover = ".thread-popover:popover-open"
    expect(page).to have_css(popover, text: "How long do we keep it?")
    initial_left = geometry(popover, "left")
    find_button("Resize reading width", enable_aria_label: true, visible: :all).send_keys(:arrow_right)
    expect(page).to have_css(popover) { |window| window.evaluate_script("this.getBoundingClientRect().left") != initial_left }

    max_width = page.evaluate_script("parseFloat(getComputedStyle(document.querySelector('.plan-view')).maxWidth)")
    drag_grip(300)
    expect(geometry(".plan-document")).to be_within(1).of(max_width)
    find(".comment-margin__card").click
    expect(page).to have_css(popover, text: "How long do we keep it?")
  end
end
