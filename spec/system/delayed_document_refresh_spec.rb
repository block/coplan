require "rails_helper"

RSpec.describe "Delayed document discussion refresh", type: :system do
  let(:author) { create(:coplan_user) }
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
      window.Turbo.StreamActions["coplan-replace-discussion"].call(stream)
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
end
