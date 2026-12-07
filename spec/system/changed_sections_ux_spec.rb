require "rails_helper"

RSpec.describe "Updated section signposts", type: :system do
  let(:author) { create(:coplan_user) }
  let(:viewer) { create(:coplan_user, email: "update-reader@example.com") }
  let(:content) do
    <<~MD
      An introduction before the headings.

      ## Design

      Keep the prose easy to read.

      ```ruby
      Order.create!(context_rule_id: "rule-61")
      ```

      | Field | Purpose |
      | --- | --- |
      | Rule UID | Attribution |
      | Rule name | Display label |

      ```mermaid
      flowchart LR
        Catalog --> Order
      ```

      ## Design

      A second section with the same heading.

      ## Rollout

      Ship gradually.

      ## Testing

      Verify attribution.

      ## References

      Background reading stays unchanged.
    MD
  end
  let(:plan) do
    p = create(:plan, :published, created_by_user: author)
    set_version_fixture(p.current_plan_version, content_markdown: content, created_at: 2.hours.ago)
    Coplan::PlanViewer.create!(plan: p, user: viewer, last_seen_at: 1.hour.ago)
    version = create(:plan_version, plan: p, revision: 2, actor_id: author.id,
      content_markdown: content.sub("easy to read", "comfortable to read").sub("same heading", "same heading, now updated"))
    p.update!(current_plan_version: version, current_revision: 2)
    p
  end

  before do
    plan
    visit sign_in_path
    fill_in "Email address", with: viewer.email
    click_button "Sign In"
    expect(page).to have_button("Menu")
    visit plan_page_path(plan)
    expect(page).to have_css(".plan-layout")
  end

  def broadcast_section_update(keys:, revision: 3, rewritten: false, rename: false)
    page.execute_script(<<~JS)
      const body = document.getElementById('plan-content-body')
      const stream = document.createElement('turbo-stream')
      stream.setAttribute('action', 'coplan-replace-if-clean')
      stream.setAttribute('target', 'plan-content-body')
      stream.setAttribute('data-revision', '#{revision}')
      stream.setAttribute('data-section-update', JSON.stringify({by: 'Live editor', at: new Date().toISOString(), ago: 'just now', revision: #{revision}, keys: #{keys.to_json}, rewritten: #{rewritten}}))
      const template = document.createElement('template')
      template.innerHTML = body.innerHTML.replace('comfortable to read', 'a recent live revision')
        .replace('Entirely new Design body.', 'Revised Design body.')
      if (#{rename}) {
        const heading = template.content.querySelector('#design')
        heading.textContent = 'Approach'
        heading.removeAttribute('id')
        template.content.querySelector('.markdown-rendered').insertAdjacentHTML('beforeend', '<h2>New section</h2><p>Fresh material.</p>')
      }
      if (#{rewritten}) {
        template.content.querySelector('.markdown-rendered').innerHTML = ['Design', 'Data', 'Rollout', 'Testing'].map(title => `<h2>${title}</h2><p>Entirely new ${title} body.</p>`).join('')
      }
      stream.append(template)
      document.body.append(stream)
    JS
  end

  it "marks new and renamed sections introduced by a live edit without a summary banner" do
    broadcast_section_update(keys: %w[approach new-section], rename: true)
    find("#approach .section-update-marker").hover
    expect(page).to have_css('#approach .section-update-marker[aria-label*="Live editor"]')
    expect(page).to have_css("#new-section.section-updated")
    expect(page).to have_no_css(".changed-sections-note", visible: :all)
    expect(page).to have_no_css("#design")
  end

  it "receives live update dots without a banner, gap, or shifted headings" do
    window = page.current_window
    original_size = window.size
    [ [ 1400, 900 ], [ 390, 844 ] ].each do |size|
      %w[light dark].each do |theme|
        window.resize_to(*size)
        Coplan::PlanViewer.find_by!(plan: plan, user: viewer).update!(last_seen_at: Time.current)
        visit plan_page_path(plan)
        page.execute_script("document.documentElement.dataset.theme = '#{theme}'; window.scrollTo(0, 0)")
        expect(page).to have_no_css(".changed-sections-note")
        top = page.evaluate_script("document.getElementById('design').getBoundingClientRect().top")

        broadcast_section_update(keys: %w[design])

        expect(page).to have_css('#design .section-update-marker[aria-label*="Live editor"]')
        expect(page).to have_no_css(".changed-sections-note", visible: :all)
        expect(page.evaluate_script("document.getElementById('design').getBoundingClientRect().top")).to eq(top)
        expect(page.evaluate_script("window.scrollY")).to eq(0)
      end
    end
  ensure
    window.resize_to(*original_size) if original_size
  end

  it "shows fresh dots for a later edit after an extensive rewrite without a banner" do
    broadcast_section_update(keys: [], rewritten: true)
    expect(page).to have_no_css(".section-update-marker", visible: :all)
    broadcast_section_update(keys: %w[design], revision: 4)
    expect(page).to have_css('#design .section-update-marker[aria-label*="Live editor"]')
    expect(page).to have_no_css(".changed-sections-note", visible: :all)
  end

  it "flashes edited table rows without flashing rows that only received new comment metadata" do
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all, wait: 10)
    revised = plan.current_content.sub("## Design\n", "## Design\n\nAdd a note before the table.\n")
    rev = plan.current_revision
    Coplan::Plans::ReplaceContent.call(plan:, new_content: revised, base_revision: rev,
      actor_type: "human", actor_id: author.id)

    expect(page).to have_css("#plan-content-body .agent-flash-block", text: "Add a note before the table.")
    expect(page).to have_no_css("#plan-content-body .data-grid.agent-flash-block, #plan-content-body tr.agent-flash-block", wait: 0)

    rev = plan.current_revision
    revised = plan.current_content.sub("| Rule UID | Attribution |", "| Rule UID | Owner attribution |")
    Coplan::Plans::ReplaceContent.call(plan:, new_content: revised, base_revision: rev,
      actor_type: "human", actor_id: author.id)

    expect(page).to have_css("#plan-content-body tbody tr.agent-flash-block", text: "Owner attribution")
    expect(page).to have_css("#plan-content-body tr.agent-flash-block", count: 1, wait: 0)
    expect(page).to have_no_css("#plan-content-body .data-grid.agent-flash-block", wait: 0)
  end

  it "flashes the edited row when it becomes identical to another row and another table" do
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all, wait: 10)
    status_tables = <<~MD
      | Status |
      | --- |
      | queued |
      | running |

      | Status |
      | --- |
      | running |
      | running |

    MD
    revised = plan.current_content.sub("| Field |", "#{status_tables}| Field |")
    Coplan::Plans::ReplaceContent.call(plan:, new_content: revised, base_revision: plan.current_revision,
      actor_type: "human", actor_id: author.id)
    expect(page).to have_css("#plan-content-body .data-grid", count: 3)

    revised = revised.sub("| queued |", "| running |")
    Coplan::Plans::ReplaceContent.call(plan:, new_content: revised, base_revision: plan.current_revision,
      actor_type: "human", actor_id: author.id)

    expect(page).to have_css("#plan-content-body[data-coplan--live-update-revision-value='#{plan.current_revision}']")
    expect(all("#plan-content-body .data-grid").first).to have_css("tbody tr:first-child.agent-flash-block", text: "running")
    expect(page).to have_css("#plan-content-body tr.agent-flash-block", count: 1)
  end

  it "marks only section starts and keeps rich content's own surfaces in both modes" do
    %w[light dark].each do |theme|
      page.execute_script("document.documentElement.dataset.theme = '#{theme}'")
      expect(page).to have_no_css(".changed-sections-note", visible: :all)
      expect(page).to have_css("h2.section-updated", count: 2)
      expect(page).to have_no_css("p.section-updated, pre.section-updated, .table-wrapper.section-updated, .mermaid.section-updated")
      expect(page.evaluate_script(<<~JS)).to be true
        Array.from(document.querySelectorAll("h2.section-updated")).every(node => {
          const style = getComputedStyle(node)
          const marker = node.querySelector('.section-update-marker')
          const target = getComputedStyle(marker)
          const dot = getComputedStyle(marker, '::before')
          return style.backgroundColor === "rgba(0, 0, 0, 0)" && style.boxShadow === "none" && style.paddingLeft === "0px" &&
            target.position === "absolute" && parseFloat(target.width) >= 22 && parseFloat(target.height) >= 22 &&
            dot.content === '\"\"' && dot.width === "5px"
        })
      JS
      # The signpost must not become part of heading text, copied content,
      # or the slug used by the outline and duplicate heading matching.
      expect(page).to have_css(".content-nav__link-text", text: "Design", count: 2)
    end
  end

  it "clears viewed markers without shifting headings or moving content" do
    expect(page).to have_no_button("Review updates ↓")
    expect(page).to have_no_button("Next ↓")
    marker = find("#design .section-update-marker")
    marker.hover
    top = page.evaluate_script("document.getElementById('plan-content-body').getBoundingClientRect().top + window.scrollY")
    height = find("#design").native.rect.height
    find_button("Menu").hover
    expect(page).to have_css("#design.section-updated--viewed", wait: 5)
    expect(page).to have_no_css("#design .section-update-marker")
    expect(find("#design").native.rect.height).to eq(height)

    page.execute_script(<<~JS)
      const layout = document.querySelector('.plan-layout')
      window.Stimulus.getControllerForElementAndIdentifier(layout, 'coplan--changed-sections').connect()
    JS
    expect(page).to have_no_css("#design .section-update-marker")
    expect(page).to have_no_css(".changed-sections-note")
    expect(page.evaluate_script("document.getElementById('plan-content-body').getBoundingClientRect().top + window.scrollY")).to eq(top)
  end

  it "shows attribution on hover or focus and keeps the marker while either is active" do
    marker = find("#design .section-update-marker")
    marker.hover
    expect(marker["aria-label"]).to include("Updated by #{author.name}", "ago")
    expect(page.evaluate_script("getComputedStyle(document.querySelector('#design .section-update-marker'), '::after').visibility")).to eq("visible")
    # Wait past the read delay: hovering must keep metadata available.
    sleep 3.2
    expect(page).to have_no_css("#design.section-updated--viewed")
    page.execute_script("document.querySelector('#design .section-update-marker').focus()")
    find_button("Menu").hover
    sleep 3.2
    expect(page).to have_no_css("#design.section-updated--viewed")
    expect(page.evaluate_script("getComputedStyle(document.querySelector('#design .section-update-marker'), '::after').visibility")).to eq("visible")
    page.execute_script("document.activeElement.blur()")
    expect(page).to have_css("#design.section-updated--viewed", wait: 5)
  end

  it "does not count a quick scroll past as viewing a section" do
    page.execute_script("document.getElementById('design').scrollIntoView({block: 'center'})")
    page.execute_script("document.getElementById('references').scrollIntoView({block: 'start'})")
    sleep 3.2
    expect(page).to have_no_css("#design.section-updated--viewed")
    page.execute_script("document.getElementById('design').scrollIntoView({block: 'center'})")
    expect(page).to have_css("#design.section-updated--viewed", wait: 5)
  end

  it "avoids marking the whole page or showing a banner for widespread changes" do
    rewritten = content.scan(/^## (.+)$/).map { |heading| "## #{heading.first}\n\nEntirely new section body.\n" }.join("\n")
    version = create(:plan_version, plan: plan, revision: 3, actor_id: author.id, content_markdown: rewritten)
    plan.update!(current_plan_version: version, current_revision: 3)
    Coplan::PlanViewer.find_by!(plan: plan, user: viewer).update!(last_seen_at: 1.hour.ago)
    visit plan_page_path(plan)
    expect(page).to have_no_css(".changed-sections-note", visible: :all)
    expect(page).to have_no_css(".section-updated")
  end

  # Classic keeps the dot inside its document card. Neutral has no card: its
  # text lines up with the header, and the dot sits in the page margin.
  it "keeps mobile dots on screen and tappable without a summary banner" do
    window = page.current_window
    original_size = window.size
    [ 320, 390, 481 ].product(%w[classic neutral]).each do |width, app_theme|
      viewer.update!(app_theme: app_theme)
      %w[light dark].each do |theme|
        window.resize_to(width, 853)
        Coplan::PlanViewer.find_by!(plan: plan, user: viewer).update!(last_seen_at: 1.hour.ago)
        visit plan_page_path(plan)
        page.execute_script("document.documentElement.dataset.theme = '#{theme}'")
        find("#design .section-update-marker").hover
        find("#design .section-update-marker").send_keys(:tab, [ :shift, :tab ])
        expect(page.evaluate_script(<<~JS)).to be true
          (() => {
            const card = document.querySelector('.plan-document').getBoundingClientRect()
            const marker = document.querySelector('#design .section-update-marker')
            const target = marker.getBoundingClientRect()
            const placed = #{app_theme == "neutral"}
              ? target.left >= 0 && target.width >= 22 &&
                target.right <= document.querySelector('#design').getBoundingClientRect().left &&
                Math.abs(document.querySelector('.plan-masthead').getBoundingClientRect().left - card.left) < 1 &&
                Math.abs(document.querySelector('#design').getBoundingClientRect().left - card.left) < 1
              : target.left > card.left && target.right < card.right
            const ring = getComputedStyle(marker)
            const outside = Math.max(0, parseFloat(ring.outlineOffset) + parseFloat(ring.outlineWidth))
            return placed && marker.matches(':focus-visible') && target.left - outside >= 0 &&
              getComputedStyle(marker, '::after').visibility === 'visible' &&
              document.documentElement.scrollWidth <= window.innerWidth
          })()
        JS
      end
    end
  ensure
    window.resize_to(*original_size) if original_size
  end

  it "reapplies signposts after a live content swap and remembers viewed sections" do
    expect(page).to have_css("#design.section-updated--viewed", wait: 5)
    page.execute_script(<<~JS)
      const body = document.getElementById('plan-content-body')
      body.innerHTML = body.innerHTML.replace('comfortable to read', 'pleasant to read')
      body.dispatchEvent(new CustomEvent('coplan:content-updated', { bubbles: true }))
    JS
    expect(page).to have_css("h2.section-updated", count: 2)
    expect(page).to have_css("#design.section-updated--viewed")
    expect(page).to have_no_css(".changed-sections-note", visible: :all)
  end

  %w[local remote].each do |source|
    it "shows a fresh dot for a later #{source} edit, but not for the same edit twice" do
      expect(page).to have_css("#design.section-updated--viewed", wait: 5)
      page.execute_script(<<~JS)
        const layout = document.querySelector('.plan-layout')
        const body = document.getElementById('plan-content-body')
        const updates = JSON.parse(layout.getAttribute('data-coplan--changed-sections-updates-value'))
        if ('#{source}' === 'local') body.setAttribute('data-coplan--live-update-revision-value', '3')
        const stream = document.createElement('turbo-stream')
        stream.setAttribute('action', 'coplan-replace-if-clean')
        stream.setAttribute('target', 'plan-content-body')
        stream.setAttribute('data-revision', '3')
        // Keep the timestamp identical to the earlier edit to test revision identity.
        stream.setAttribute('data-section-update', JSON.stringify({...updates.design, by: 'Later editor', revision: 3, keys: ['design']}))
        const template = document.createElement('template')
        template.innerHTML = body.innerHTML.replace('comfortable to read', 'a later design')
        stream.append(template)
        document.body.append(stream)
      JS
      marker = find('#design:not(.section-updated--viewed) .section-update-marker[aria-label*="Later editor"]')
      marker.hover
      expect(marker["aria-label"]).to include("Later editor")
      find_button("Menu").hover
      expect(page).to have_css("#design.section-updated--viewed", wait: 5)

      # A reconnect or repeat delivery of this revision must preserve its acknowledgement.
      page.execute_script(<<~JS)
        const layout = document.querySelector('.plan-layout')
        const updates = JSON.parse(layout.getAttribute('data-coplan--changed-sections-updates-value'))
        document.getElementById('plan-content-body').dispatchEvent(new CustomEvent('coplan:section-update', {
          bubbles: true, detail: {keys: ['design'], update: updates.design}
        }))
      JS
      expect(page).to have_css("#design.section-updated--viewed")
      expect(page).to have_no_css("#design .section-update-marker")
    end
  end

  [ 2, 3 ].each do |incoming_revision|
    it "refreshes attribution at revision #{incoming_revision}, including a body already installed by a local save" do
      find("#design .section-update-marker").hover
      page.execute_script(<<~JS)
        const body = document.getElementById('plan-content-body')
        const stream = document.createElement('turbo-stream')
        stream.setAttribute('action', 'coplan-replace-if-clean')
        stream.setAttribute('target', 'plan-content-body')
        stream.setAttribute('data-revision', '#{incoming_revision}')
        stream.setAttribute('data-changed-sections', JSON.stringify({keys: ['design']}))
        stream.setAttribute('data-section-update', JSON.stringify({by: 'Another editor', at: new Date().toISOString(), ago: 'less than a minute ago', revision: #{incoming_revision}, keys: ['design']}))
        const template = document.createElement('template')
        template.innerHTML = body.innerHTML.replace('comfortable to read', 'newly updated')
        stream.append(template)
        document.body.append(stream)
      JS
      expect(page).to have_css('#design .section-update-marker[aria-label*="Another editor"]')
      expected_body = incoming_revision == 2 ? "comfortable to read" : "newly updated"
      expect(page).to have_css('#plan-content-body', text: expected_body, wait: 5)
    end
  end

  it "marks an unheaded introduction once and survives reconnecting without duplicating notices" do
    page.execute_script(<<~JS)
      const layout = document.querySelector('.plan-layout')
      layout.setAttribute('data-coplan--changed-sections-keys-value', '["__top__"]')
      const controller = window.Stimulus.getControllerForElementAndIdentifier(layout, 'coplan--changed-sections')
      controller.connect()
      controller.connect()
    JS
    expect(page).to have_css("p.section-updated", text: "An introduction", count: 1)
    expect(page).to have_no_css(".changed-sections-note", visible: :all)
    expect(page).to have_css("p.section-updated--viewed", wait: 5)
  end
end
