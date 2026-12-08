require "rails_helper"

# The editor's diagram preview is the same complete overview as the reader's:
# scaled to fit the column and part of the window, never cropped, and kept
# whole as the source changes.
RSpec.describe "Editor Mermaid preview", type: :system do
  let(:author) { create(:coplan_user, email: "mermaid-preview@example.com") }
  let(:tall) do
    <<~MERMAID.strip
      graph TD
        DPS[Visa DPS Send Passcode] --> ITS[ITS CashApp tenant]
        VTS[VTS Send Passcode] --> ITS
        ITS -->|TriggerCampaign with otp only| P[Promoter]
        P -->|pinned template version| L[(Leaflet template in Flack)]
        P --> PM[Postmaster sends SMS or email]
    MERMAID
  end
  let(:plan) do
    Coplan::Plans::Create.call(title: "Diagram preview", content: "# Diagram preview\n\n```mermaid\n#{tall}\n```\n\nAfter the diagram.\n",
      user: author, visibility: "draft", actor_type: "human")
  end

  before do
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
  end

  # How far the drawing reaches past its frame, and past the block that holds
  # the preview, in CSS pixels. Both are zero when nothing is cropped or
  # drawn over the text that follows.
  def overflow
    page.evaluate_script(<<~JS)
      (() => {
        const diagram = document.querySelector(".document-editor__block .mermaid-diagram")
        const svg = diagram.querySelector(".mermaid-diagram__canvas > svg").getBoundingClientRect()
        const frame = diagram.getBoundingClientRect()
        const block = diagram.closest(".document-editor__block").getBoundingClientRect()
        return { frame: Math.max(0, svg.bottom - frame.bottom), block: Math.max(0, svg.bottom - block.bottom), height: svg.height }
      })()
    JS
  end

  it "shows the whole diagram without expanding it" do
    visit plan_edit_page_path(plan)
    expect(page).to have_css(".document-editor__block .mermaid-diagram__canvas > svg", wait: 20)

    result = overflow
    expect(result["height"]).to be > 360
    expect(result["frame"]).to be <= 1
    expect(result["block"]).to be <= 1
  end

  it "keeps the whole diagram in view as its source grows" do
    visit plan_edit_page_path(plan)
    expect(page).to have_css(".document-editor__block .mermaid-diagram__canvas > svg", wait: 20)
    before_height = overflow["height"]

    find(".document-editor__block pre code").click
    page.execute_script(<<~JS)
      const code = document.querySelector(".document-editor__block pre code")
      const range = document.createRange(); range.selectNodeContents(code); range.collapse(false)
      const selection = getSelection(); selection.removeAllRanges(); selection.addRange(range)
    JS
    find(".document-editor__block pre code").send_keys(:enter, "  PM --> R[Receipt stored]", :enter, "  R --> A[Audit log]")

    expect(page).to have_css(".document-editor__block .mermaid-diagram svg", text: "Audit log", wait: 20)
    result = overflow
    expect(result["height"]).to be >= before_height
    expect(result["frame"]).to be <= 1
    expect(result["block"]).to be <= 1
  end
end
