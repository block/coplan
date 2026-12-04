require "rails_helper"

RSpec.describe "Delayed document discussion refresh", type: :system do
  let(:author) { create(:coplan_user, email: "delayed-reader@example.com") }
  let(:plan) { create(:plan, created_by_user: author) }

  before do
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
    visit plan_page_path(plan)
    expect(page).to have_css("#plan-content-body")
    page.execute_script(<<~JS)
      const target = document.createElement("div")
      target.id = "delayed-discussion-probe"
      target.textContent = "Original discussion"
      document.body.appendChild(target)
    JS
  end

  def discussion(revision, text)
    page.execute_script(<<~JS, revision, text)
      const stream = document.createElement("turbo-stream")
      stream.setAttribute("target", "delayed-discussion-probe")
      stream.setAttribute("data-revision", arguments[0])
      const template = document.createElement("template")
      const target = document.createElement("div")
      target.id = "delayed-discussion-probe"
      target.textContent = arguments[1]
      template.content.appendChild(target)
      stream.appendChild(template)
      window.Turbo.StreamActions["coplan-replace-projection"].call(stream)
    JS
  end

  it "accepts matching discussions but rejects stale, future and malformed revisions" do
    page.execute_script('document.getElementById("plan-content-body").setAttribute("data-coplan--live-update-revision-value", "3")')
    discussion(3, "Current discussion")
    expect(page).to have_css("#delayed-discussion-probe", text: "Current discussion")
    [ 2, 4, "invalid" ].each do |revision|
      discussion(revision, "Wrong discussion")
      expect(page).to have_css("#delayed-discussion-probe", text: "Current discussion")
    end
  end

  it "does not install new discussion offsets when a dirty draft defers the new body" do
    page.execute_script(<<~JS)
      const draft = document.createElement("textarea")
      draft.value = "Unsaved reply"
      document.body.appendChild(draft)
      const body = document.getElementById("plan-content-body")
      const stream = document.createElement("turbo-stream")
      stream.setAttribute("target", "plan-content-body")
      stream.setAttribute("data-revision", "2")
      const template = document.createElement("template")
      template.innerHTML = body.innerHTML
      stream.appendChild(template)
      window.Turbo.StreamActions["coplan-replace-if-clean"].call(stream)
    JS
    discussion(2, "Premature discussion")
    expect(page).to have_css('#plan-content-body[data-coplan--live-update-revision-value="1"]')
    expect(page).to have_css("#delayed-discussion-probe", text: "Original discussion")
    expect(page).to have_field(type: "textarea", with: "Unsaved reply")
  end

  it "installs queued discussions and citations when a deferred presentation body arrives" do
    discussion(2, "Matching queued discussion")
    page.execute_script(<<~JS)
      const body = document.getElementById("plan-content-body")
      const presenting = document.createElement("div")
      presenting.className = "deck--presenting"
      body.appendChild(presenting)
      const stream = document.createElement("turbo-stream")
      stream.setAttribute("target", "plan-content-body")
      stream.setAttribute("data-revision", "2")
      const template = document.createElement("template")
      template.innerHTML = body.innerHTML.replace("deck--presenting", "")
      stream.appendChild(template)
      window.Turbo.StreamActions["coplan-replace-if-clean"].call(stream)
      const citations = document.createElement("div")
      citations.id = "delayed-citation-probe"
      citations.textContent = "Original citation"
      document.body.appendChild(citations)
      const citationStream = document.createElement("turbo-stream")
      citationStream.setAttribute("target", citations.id)
      citationStream.setAttribute("data-revision", "2")
      citationStream.setAttribute("data-projection-update", "true")
      const citationTemplate = document.createElement("template")
      citationTemplate.innerHTML = "New citation"
      citationStream.appendChild(citationTemplate)
      window.Turbo.StreamActions["coplan-replace-projection"].call(citationStream)
    JS
    expect(page).to have_css("#delayed-discussion-probe", text: "Original discussion")
    expect(page).to have_css("#delayed-citation-probe", text: "Original citation")
    page.execute_script('document.getElementById("plan-content-body").dispatchEvent(new CustomEvent("coplan:deck-stopped"))')
    expect(page).to have_css('#plan-content-body[data-coplan--live-update-revision-value="2"]')
    expect(page).to have_css("#delayed-discussion-probe", text: "Matching queued discussion")
    expect(page).to have_css("#delayed-citation-probe", text: "New citation")
  end

  it "refuses provenance for a newer revision even if the inspector was already refreshed" do
    find(".writing-provenance__trigger").click
    expect(page).to have_button("Inspect writing")
    error = page.evaluate_async_script(<<~JS)
      const done = arguments[0]
      const element = document.getElementById("writing-provenance")
      const controller = Stimulus.getControllerForElementAndIdentifier(element, "coplan--writing-provenance")
      controller.revisionValue = 2
      const original = window.fetch
      window.fetch = async () => ({ ok: true, json: async () => ({ revision: 2 }) })
      controller.highlight().then(() => {
        window.fetch = original
        done({ message: controller.errorTarget.textContent, highlighted: Boolean(controller.highlighted) })
      }).catch(error => { window.fetch = original; done({ error: error.message }) })
    JS
    expect(error).to include("highlighted" => false, "message" => I18n.t("coplan.client.reader.source_document_changed"))
  end

  it "retains intermediate projections and flushes after an inline reader installs each revision" do
    discussion(2, "Second revision")
    discussion(3, "Third revision")
    page.execute_script(<<~JS)
      const body = document.getElementById("plan-content-body")
      body.setAttribute("data-coplan--live-update-revision-value", "2")
      body.dispatchEvent(new CustomEvent("coplan:content-updated", { bubbles: true }))
    JS
    expect(page).to have_css("#delayed-discussion-probe", text: "Second revision")
    page.execute_script('document.getElementById("plan-content-body").setAttribute("data-coplan--live-update-revision-value", "3")')
    expect(page).to have_css("#delayed-discussion-probe", text: "Third revision")
    expect(page.evaluate_script('document.getElementById("plan-content-body").__pendingProjections.size')).to eq(0)
  end
end
