require "rails_helper"
require "open3"

RSpec.describe "Local component preview", type: :system do
  def open_preview(draft, *args)
    Dir.mktmpdir do |dir|
      tool = File.join(dir, "coplan-preview")
      File.write(tool, Coplan::ComponentPreviewTool.build)
      html, error, status = Open3.capture3(RbConfig.ruby, tool, *args, "-", stdin_data: draft)
      expect(status).to be_success, error
      file = File.join(dir, "preview.html")
      File.write(file, html)
      visit "file://#{file}"
      yield
    end
  end

  it "renders the payment lab offline and changes width and theme without resetting state" do
    allow(Coplan.configuration).to receive(:ui_locales).and_return(%i[en es])
    open_preview(Coplan::Engine.root.join("db/demo/content/diagram-systems.md").read, "--locale", "es") do
      expect(page).to have_css('main[data-status="ready"] figure[data-status="ready"]', count: 6)
      within_frame(find("#outcomes iframe")) { click_button "Redis offline" }
      expect(find("#width")["aria-label"]).to eq("Ancho del marco")
      select "390 px", from: "width"
      select "Oscuro", from: "theme"
      within_frame(find("#outcomes iframe")) do
        expect(page).to have_css('html[style*="color-scheme: dark"]')
        expect(page).to have_css('button[aria-pressed="true"]', text: "Redis offline")
        expect(page).to have_button("Explorar subsistema")
        expect(find('[data-node="reader"]').native.rect.y).to be < find('[data-node="api"]').native.rect.y
      end
    end
  end

  it "isolates draft bytes, blocks fetch and reports initialization errors at the original line" do
    draft = <<~'MD'
      ::: {.component #safe title="</script><script>bad()</script>"}

      try { await fetch("data:text/plain,test") } catch { root.textContent = "</script> blocked" }

      :::

      ::: {.component #bad}

      throw new Error("missing label")

      :::
    MD
    open_preview(draft) do
      expect(page).to have_css('main[data-status="error"]')
      expect(page).to have_css("#bad output", text: "Component error (line 9): missing label")
      expect(find("#safe iframe")["sandbox"]).to eq("allow-scripts")
      within_frame(find("#safe iframe")) { expect(page).to have_text("</script> blocked") }
    end
  end
end
