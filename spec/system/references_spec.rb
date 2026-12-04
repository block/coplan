require "rails_helper"

RSpec.describe "Plan references", type: :system do
  let(:user) { create(:coplan_user, email: "refuser@example.com") }
  let(:plan) do
    p = Coplan::Plan.create!(title: "Test Plan", created_by_user: user)
    version = Coplan::PlanVersion.create!(
      plan: p, revision: 1,
      content_markdown: "# Hello\n\nSome content here.",
      actor_type: "human", actor_id: user.id
    )
    p.update!(current_plan_version: version, current_revision: 1)
    p
  end

  before do
    visit sign_in_path
    fill_in "Email address", with: user.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
  end

  it "previews and follows a numbered section link to the document title" do
    document = Coplan::Plans::Create.call(user: user, content: "# 1 Overview\n\nOpening title section text. See [overview](#section-1).\n\n# 2 Details\n\nDifferent section.", actor_type: "human")
    visit plan_page_path(document)
    expect(page).to have_css("h1#plan-title", text: "1 Overview")
    expect(page).to have_css("#plan-title #section-1", visible: :all)
    link = find('a.reference-anchor--section[href="#section-1"]')
    link.hover
    expect(page).to have_css(".reference-preview__title", text: "1 Overview", visible: true)
    expect(page).to have_css(".reference-preview__body", text: "Opening title section text", visible: true)
    expect(page).to have_no_css(".reference-preview__body", text: "Different section", visible: true)
    link.click
    expect(page).to have_current_path(/#section-1\z/, url: true)
  end

  it "previews and follows numbered and slug links to the same heading", :heading_slug_ids do
    padding = ("A paragraph to make the jump visible.\n\n" * 25).strip
    document = Coplan::Plans::Create.call(user: user, actor_type: "human", content: <<~MARKDOWN)
      # Section link check

      See the [numbered section](#section-4-1) or the [heading slug](#41-findings).

      #{padding}

      ### 4.1. Findings

      This is the findings preview.

      #{padding}
    MARKDOWN
    document_path = plan_page_path(document)

    { "numbered section" => "section-4-1", "heading slug" => "41-findings" }.each do |label, fragment|
      visit document_path
      link = find_link(label, href: "##{fragment}")
      link.hover
      expect(page).to have_css(".reference-preview__title", text: "4.1. Findings", visible: true)
      expect(page).to have_css(".reference-preview__body", text: "This is the findings preview.", visible: true)
      link.click
      expect(page).to have_current_path(/##{fragment}\z/, url: true)
      expect(page).to have_css('h3[id="41-findings"]', obscured: false)
    end

    visit root_path
    visit "#{document_path}#section-4-1"
    expect(page).to have_css('h3[id="41-findings"]', obscured: false)
    expect(page.evaluate_script(<<~JS)).to be(true)
      document.getElementById("41-findings").getBoundingClientRect().top >=
        document.querySelector(".site-nav").getBoundingClientRect().bottom
    JS
  end

  it "previews a numbered alias on another slide and opens that slide", :heading_slug_ids do
    document = Coplan::Plans::Create.call(user: user, actor_type: "human", content: <<~MARKDOWN)
      # Deck section links

      See [the second review](#section-4-1-2).

      ::: {.presentation}

      ## 4.1. First review

      First slide details.

      ---

      ## 4.1. Later review

      Second slide details.

      :::
    MARKDOWN
    visit plan_page_path(document)

    link = find_link("the second review", href: "#section-4-1-2")
    link.hover
    expect(page).to have_css(".reference-preview__title", text: "4.1. Later review", visible: true)
    expect(page).to have_css(".reference-preview__body", text: "Second slide details.", visible: true)
    link.click
    expect(page).to have_current_path(/#section-4-1-2\z/, url: true)
    expect(page).to have_css('.deck-slide--current h2[id="41-later-review"]', visible: true)
  end

  # References live under the document as a footnote section — same page as
  # the content, no tabs.
  def open_add_reference_modal
    within("#footnote-references") { click_button "Add a reference", enable_aria_label: true }
  end

  describe "footnote section" do
    context "with a long citation" do
      let(:identifier) { "x" * 180 }
      let(:document) do
        Coplan::Plans::Create.call(user: user, content: <<~MARKDOWN)
          # Wrap references

          See the generated identifier.[^identifier] Another source adds context.[^context]

          [^identifier]: The system reported `#{identifier}`.
          [^context]: Additional context.
        MARKDOWN
      end

      it "wraps long inline code in current and historical references" do
        {
          plan_page_path(document) => ".reference-citations > ol",
          plan_version_page_path(document, document.current_plan_version) => ".markdown-rendered section[data-footnotes] > ol"
        }.each do |path, selector|
          visit path
          list = find(selector)
          expect(list).to have_css("#fn-identifier code", text: identifier)
          expect(list).to have_css("#fn-context", text: "Additional context.")
          expect(page.evaluate_script("arguments[0].scrollWidth - arguments[0].clientWidth", list)).to eq(0)
        end
      end

      it "wraps long inline code in the citation preview" do
        visit plan_page_path(document)

        find('a.reference-anchor--footnote[href="#fn-identifier"]').hover
        preview = find(".reference-preview:popover-open")
        expect(preview).to have_css("code", text: identifier)
        expect(page.evaluate_script("arguments[0].scrollWidth - arguments[0].clientWidth", preview)).to eq(0)
      end
    end

    it "shows content and references on one page" do
      visit plan_page_path(plan)

      expect(page).to have_content("Some content here")
      # Empty state is one quiet line, scoped to the section (attachments
      # has its own "None yet").
      expect(page).to have_no_css("#footnote-references .plan-footnote__empty")
      expect(page).to have_css("#footnote-references .plan-footnote__title", text: /references/i)
    end

    it "includes auto-extracted links as rich resources when they are not citations" do
      version = Coplan::PlanVersion.create!(
        plan: plan,
        revision: 2,
        content_markdown: "Read the [Coplan repository](https://github.com/block/coplan) for implementation details.",
        actor_type: "human",
        actor_id: user.id
      )
      plan.update!(current_plan_version: version, current_revision: 2)

      visit plan_page_path(plan)

      within("#plan-extracted-references") do
        link = find_link("Coplan repository", href: "https://github.com/block/coplan")
        expect(link["target"]).to eq("_blank")
        expect(link["rel"]).to eq("noopener noreferrer")
        expect(page).to have_css(".references-list__meta", text: /GitHub repository\s+·\s+github\.com ↗/)
      end
      expect(page).to have_css("#references-count", text: "1")
    end
  end

  describe "inline reference previews" do
    let(:referenced_plan) do
      p = Coplan::Plan.create!(title: "Referenced Plan", created_by_user: user)
      version = Coplan::PlanVersion.create!(
        plan: p,
        revision: 1,
        content_markdown: <<~MARKDOWN,
          # Referenced Plan

          This claim has evidence.[^launch-data] See [§2.1](#section-2-1) for the rollout.

          ## 2.1 Rollout

          Start with a five-percent cohort and monitor errors for one week.

          [^launch-data]: The production sample covered 30 days. [Open the source](https://docs.google.com/document/d/evidence).
        MARKDOWN
        actor_type: "human",
        actor_id: user.id
      )
      p.update!(current_plan_version: version, current_revision: 1)
      p
    end

    # The reference line, as the reader meets it: one paragraph carrying both
    # a citation and a section link. Commenting on it means dragging across
    # both, so these gestures have to be real — a scripted Range fires no
    # mouseenter and synthesizes no click, which is exactly the machinery
    # under test.
    def line_with_references
      find("#plan-content-body p", match: :first)
    end

    def press_at_start_of(element)
      page.driver.browser.action
          .move_to(element.native, -(element.native.rect.width.to_i / 2) + 2, 0)
          .click_and_hold
    end

    # A held button outlives a failed example and would silence the preview
    # for every later one, reporting one regression as a cascade.
    after { page.driver.browser.action.release_actions }

    it "keeps the preview out of the way while a selection is dragged across the line" do
      visit plan_page_path(referenced_plan)

      line = line_with_references
      section_link = find('a.reference-anchor--section[href="#section-2-1"]')

      # Press on plain text and sweep onto the anchor, holding there. The
      # press cannot start on the link — that begins Chrome's native link
      # drag instead of a selection — and the held move has to land on the
      # anchor, since one pointerMove only fires mouseenter for the element
      # under its destination.
      press_at_start_of(line).move_to(section_link.native).perform

      # Longer than HOVER_OPEN_DELAY, so an unguarded controller has time to
      # open the card. It has to sit between two performs: a `pause` inside
      # the chain blocks the renderer, and the timer would never run.
      sleep 0.5

      # Proves the sweep reached the anchor. Without it the assertions below
      # would pass just as well for a gesture that missed.
      expect(page).to have_css("a.reference-anchor--section:hover", visible: :visible)
      expect(page).to have_no_css(".reference-preview", visible: :visible)
      expect(section_link["aria-expanded"]).to eq("false")

      page.driver.browser.action.release.perform

      # The suppression is specific to the drag — an ordinary hover still
      # previews. Moving off the anchor first is load bearing: the pointer is
      # still inside it, and staying inside fires no second mouseenter.
      find("h2", text: "2.1 Rollout").hover
      section_link.hover
      expect(page).to have_css(".reference-preview__title", text: "2.1 Rollout", visible: :visible)
    end

    it "keeps the preview out of the way when the press lands on the reference itself" do
      visit plan_page_path(referenced_plan)

      section_link = find('a.reference-anchor--section[href="#section-2-1"]')

      # Crossing the anchor arms the open timer, and the press then focuses
      # it — which re-arms, and turns the card away because a press never
      # matches :focus-visible. `duration: 0` is what makes this the gesture
      # worth testing: Selenium's default 250ms move outlasts
      # HOVER_OPEN_DELAY, so the card would already be open before the press
      # landed and the example would be asking a different question.
      page.driver.browser.action(duration: 0).move_to(section_link.native).click_and_hold.perform
      sleep 0.5

      expect(page).to have_no_css(".reference-preview", visible: :visible)
      expect(section_link["aria-expanded"]).to eq("false")

      page.driver.browser.action.release.perform
    end

    # The press above is turned away by asking :focus-visible, not by
    # refusing focus outright — so the reader who never touches a mouse still
    # gets the preview a hover would have given them.
    it "still previews for a reader who reaches the reference with the keyboard" do
      visit plan_page_path(referenced_plan)

      # Focus is moved directly rather than by tabbing: the citation sits
      # ahead of the section link, and walking through it leaves a card
      # opening and a close timer in flight that race the assertion. Scripted
      # focus matches :focus-visible exactly as Tab does, which is the branch
      # under test.
      page.execute_script(%{document.querySelector('a.reference-anchor--section').focus()})

      expect(page.evaluate_script("document.activeElement.className"))
        .to include("reference-anchor--section")
      expect(page).to have_css(".reference-preview__title", text: "2.1 Rollout", visible: :visible)
    end

    # The tempting fix for the drag case is to have #follow bail whenever a
    # selection is live. It must not: the browser dispatches a sweep's click
    # on the paragraph rather than the anchor and will not start a selection
    # from a press on a link, so a selection here is always older than the
    # click and the click is always deliberate. Swallowing it strands the
    # reader for good, because clicking a link never collapses a selection.
    it "still follows a reference clicked while text is selected" do
      visit plan_page_path(referenced_plan)

      line = line_with_references
      press_at_start_of(line)
        .move_to(line.native, (line.native.rect.width.to_i / 2) - 2, 0)
        .release
        .perform

      expect(page.evaluate_script("document.getSelection().toString()"))
        .to include("This claim has evidence")

      find('a.reference-anchor--section[href="#section-2-1"]').click
      expect(page.evaluate_script("window.location.hash")).to eq("#section-2-1")
    end

    it "previews references on hover and follows their links on click" do
      visit plan_page_path(referenced_plan)

      citation = find("a.reference-anchor--footnote")
      citation.hover
      expect(page).to have_css(".reference-preview", text: "production sample covered 30 days", visible: :visible)
      within(".reference-preview") do
        expect(page).to have_no_text("CITATION")
        expect(page).to have_no_text("Reference 1")
        source_link = find_link("Open the source", href: "https://docs.google.com/document/d/evidence")
        expect(source_link["target"]).to eq("_blank")
        expect(source_link["rel"]).to eq("noopener noreferrer")
        expect(source_link["aria-label"]).to eq("Open source: Open the source in a new tab (Google Doc · docs.google.com)")
        expect(source_link).to have_css(".citation-source__meta", text: "Google Doc · docs.google.com ↗")
      end
      expect(page).to have_css("#references-count", text: "1")
      expect(page).to have_no_css("#plan-content-body section[data-footnotes]")
      within("#plan-citations") do
        source_link = find_link("Open the source", href: "https://docs.google.com/document/d/evidence")
        expect(source_link["target"]).to eq("_blank")
        expect(source_link[:class]).to include("citation-source--block")
        expect(source_link).to have_css(".citation-source__meta", text: "Google Doc · docs.google.com ↗")
      end
      within("#plan-references") do
        expect(page).to have_no_link("Open the source", href: "https://docs.google.com/document/d/evidence")
        expect(page).to have_no_text("No references yet.")
      end

      citation.click
      expect(page.evaluate_script("window.location.hash")).to eq("#fn-launch-data")
      expect(page.evaluate_script(<<~JS)).to be(true)
        document.querySelector("#fn-launch-data").getBoundingClientRect().top >=
          document.querySelector(".site-nav").getBoundingClientRect().bottom
      JS

      visit plan_page_path(referenced_plan)
      section_link = find('a.reference-anchor--section[href="#section-2-1"]')
      section_link.hover
      expect(section_link["aria-expanded"]).to eq("true")
      expect(page).to have_no_css(".reference-preview", text: "INTERNAL REFERENCE", visible: :visible)
      expect(page).to have_css(".reference-preview__title", text: "2.1 Rollout", visible: :visible)
      expect(page).to have_css(".reference-preview__body", text: "five-percent cohort", visible: :visible)
      expect(page).to have_no_css(".reference-preview__body", text: "production sample covered 30 days", visible: :visible)

      section_link.click
      expect(page.evaluate_script("window.location.hash")).to eq("#section-2-1")
      expect(page).to have_no_css(".reference-preview__jump")
    end

    # The whole point of getting the preview out of the way: the reader is
    # trying to comment. Everything else here stops at the card, which leaves
    # the half that actually fails a reader untested — the selection has to
    # survive the trip to the server and come back as a placed anchor. Only a
    # real drag proves it: the citation reaches the server as the number the
    # reader saw, not as the `[^label]` the source spells.
    it "saves a comment selected across a citation" do
      visit plan_page_path(referenced_plan)

      line = line_with_references
      press_at_start_of(line).move_to(find('a.reference-anchor--section[href="#section-2-1"]').native).release.perform

      find(".comment-popover button").click
      within("#new-comment-form") do
        fill_in "comment_thread[body_markdown]", with: "Does this cover the rollout?"
        click_button "Comment"
      end
      expect(page).to have_no_css("#new-comment-form", visible: true)

      thread = referenced_plan.comment_threads.reload.last
      expect(thread).to be_present
      expect(thread.anchor_text).to include("evidence.1")
      expect(thread.anchor_start).to be_present
      raw = referenced_plan.current_content[thread.anchor_start...thread.anchor_end]
      expect(raw).to include("[^launch-data]")
    end
  end

  describe "adding references via Turbo Stream" do
    it "closes the add-modal via the X button and via Escape" do
      visit plan_page_path(plan)
      find("#footnote-references summary").click

      open_add_reference_modal
      expect(page).to have_css(".add-modal:popover-open")
      within(".add-modal:popover-open") { find(".add-modal__close").click }
      expect(page).not_to have_css(".add-modal:popover-open")

      open_add_reference_modal
      expect(page).to have_css(".add-modal:popover-open")
      find("body").send_keys(:escape)
      expect(page).not_to have_css(".add-modal:popover-open")
    end

    it "appends the reference to the DOM without a navigation" do
      visit plan_page_path(plan)

      open_add_reference_modal
      expect(page).to have_css(".add-modal:popover-open")

      within(".add-modal:popover-open") do
        fill_in "reference[url]", with: "https://github.com/org/repo"
        fill_in "reference[title]", with: "My Repo"
        fill_in "reference[key]", with: "my-repo"
        click_button "Add reference"
      end

      # Turbo Stream replaces the list — reference appears without navigation
      expect(page).to have_link("My Repo", href: "https://github.com/org/repo")
      expect(page).not_to have_css("#footnote-references .plan-footnote__empty")
      expect(page).to have_no_text("my-repo")

      # Count spans updated in-place via Turbo Stream (separate stream
      # targets) — the footnote header and the document outline.
      expect(page).to have_css("#references-count", text: "1")
      expect(page).to have_css("#nav-references-count", text: "1")

      # The document is still right there — same page, no tabs.
      expect(page).to have_content("Some content here")
    end

    it "supports sequential adds with form re-expansion" do
      visit plan_page_path(plan)

      open_add_reference_modal
      within(".add-modal:popover-open") do
        fill_in "reference[url]", with: "https://github.com/org/repo"
        fill_in "reference[title]", with: "Repo One"
        click_button "Add reference"
      end
      expect(page).to have_content("Repo One")
      expect(page).to have_css("#references-count", text: "1")

      # The Turbo Stream replace swaps out the whole section — including the
      # lightbox, which closes it; user must be able to reopen and add another
      open_add_reference_modal
      within(".add-modal:popover-open") do
        fill_in "reference[url]", with: "https://github.com/org/other"
        fill_in "reference[title]", with: "Repo Two"
        click_button "Add reference"
      end

      expect(page).to have_content("Repo One")
      expect(page).to have_content("Repo Two")
      expect(page).to have_css("#references-count", text: "2")
    end
  end

  describe "removing references via Turbo Stream" do
    it "removes reference from DOM with confirm dialog" do
      create(:reference, plan: plan, url: "https://example.com", title: "Doomed", source: "explicit")

      visit plan_page_path(plan)
      expect(page).to have_content("Doomed")
      expect(page).to have_css("#references-count", text: "1")

      # The quiet remove control appears when the reference row is active.
      within("#plan-references") { find(".references-list__item").hover }

      # data-turbo-confirm triggers a browser confirm dialog. Scoped because
      # the TOC also has a "✕" control.
      accept_confirm("Remove this reference?") do
        within("#plan-references") { click_button "✕" }
      end

      # Turbo Stream removes the reference and updates count
      expect(page).not_to have_content("Doomed")
      expect(page).to have_no_css("#references-count", visible: true)
      expect(page).to have_css("#references-count:empty", visible: :all)
      expect(page).to have_no_css("#footnote-references .plan-footnote__empty")
    end
  end

  describe "section keyboard jumps" do
    it "jumps to the references footnote with ] and back up with [" do
      visit plan_page_path(plan)

      find("body").send_keys("]")
      expect(page).to have_css("#footnote-references", visible: :visible)
      # The references section scrolled into view.
      in_view = page.evaluate_script(
        "document.querySelector('#footnote-references').getBoundingClientRect().top < window.innerHeight"
      )
      expect(in_view).to be(true)
    end
  end
end
