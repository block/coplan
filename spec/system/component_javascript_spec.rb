require "rails_helper"

RSpec.describe "Component JavaScript in a local HTML file", type: :system do
  def download(params = {}, file = "components.js")
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.get("/agent-tools/#{file}", params:)
    expect(client.response.status).to eq(200)
    client.response.body
  end

  def open_page(html, javascript = nil)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "components.js"), javascript) if javascript
      file = File.join(dir, "demo.html")
      File.write(file, html)
      visit "file://#{file}"
      yield
    end
  end

  def check_retry
    expect(page).to have_css("[data-value]", text: "1 charge")
    expect(find("main").style("padding")["padding"]).to eq("12px")
    2.times { click_button "Next step" }
    expect(page).to have_text("3 / 3")
    expect(page).to have_css("[data-value]", text: "1 charge")
  end

  it "loads one remote script from an HTML file copied directly from the served guide" do
    visit agent_instructions_guide_path(guide: "components/preview", format: :html)
    base, diagram = all('pre[lang="html"] code', count: 2).map(&:text)
    expect(base).to eq(download({}, "button.html").strip)
    expect(diagram).to include('crossorigin="anonymous"')
    open_page(base) do
      click_button "Try payment"
      expect(page).to have_button("Paid")
    end
    open_page(diagram) { check_retry }
  end

  it "runs the linked offline example and a separately saved bundle from disk" do
    open_page(download({}, "payment-retry.html")) { check_retry }
    open_page(Coplan::ComponentAssets::RETRY, download(type: "diagram", uses: "diagram-script@1")) { check_retry }
  end

  it "styles only the component and supports both themes without any libraries" do
    html = <<~HTML
      <!doctype html><p>Outside</p><main style="color-scheme: dark"></main>
      <script src="components.js"></script>
      <script type="module">
        await Coplan.run(document.querySelector("main"), async ({ root }) => {
          root.innerHTML = '<button style="color:var(--coplan-primary)">Light</button>'
          root.onclick = () => { root.style.colorScheme = "light" }
        })
      </script>
    HTML
    open_page(html, download) do
      expect(page).to have_button("Light")
      expect(page.evaluate_script('getComputedStyle(document.querySelector("p")).getPropertyValue("--coplan-primary")')).to eq("")
      expect(find("main").style("padding", "background-color").values).to contain_exactly("12px", "rgba(21, 32, 51, 1)")
      expect(find("button").style("color")["color"]).to eq("rgba(96, 165, 250, 1)")
      click_button "Light"
      expect(find("button").style("color")["color"]).to eq("rgba(37, 99, 235, 1)")
    end
  end

  it "embeds the same script inline and runs an installed type's setup and mount hooks" do
    catalog = Coplan::ComponentCatalog.new
    catalog.library("label@1", source: 'export const label = "</script> ready"', example: "")
    catalog.type("card", bindings: [ "label" ], uses: [ "label@1" ], example: "", source: <<~JS)
      import { label } from "label"
      export function setup({ title }) { return { label, title } }
      export function mount({ root, title }) { root.append(title) }
    JS
    allow(Coplan.configuration).to receive(:component_catalog).and_return(catalog)
    html = <<~HTML
      <!doctype html><title>Demo</title><main></main>
      <script>#{download(type: "card")}</script>
      <script type="module">
        await Coplan.run(document.querySelector("main"), async ({ root, label }) => root.append(label + " "))
      </script>
    HTML
    open_page(html) { expect(page).to have_text("</script> ready Demo") }
  end
end
