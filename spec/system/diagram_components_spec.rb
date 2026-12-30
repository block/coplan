require "rails_helper"

RSpec.describe "Diagram components", type: :system do
  let(:author) { create(:coplan_user, email: "diagrams@example.com") }
  let(:gallery) { Coplan::Engine.root.join("db/demo/content/diagram-gallery.md").read }

  let(:lab) { Coplan::Engine.root.join("db/demo/content/diagram-systems.md").read }

  before do
    visit sign_in_path
    fill_in "Email address", with: author.email
    click_button "Sign In"
    expect(page).to have_current_path(root_path)
  end

  def open_document(content)
    plan = Coplan::Plans::Create.call(title: "Diagrams in motion", content: content, user: author, actor_type: "human")
    visit plan_page_path(plan)
  end

  def in_diagram(id, &block)
    within_frame(find("##{id} iframe"), &block)
  end

  it "runs all six examples in the sandbox and plays concurrent messages" do
    open_document(gallery)
    expect(page).to have_css("figure[data-render-ms]", count: 6)
    in_diagram("payment-path") do
      expect(page).to have_css("svg text", text: "Payments cloud")
      expect(page).to have_css("[data-node]", count: 4)
      expect(page).to have_css("[data-edge]", count: 4)
    end
    in_diagram("retry") do
      expect(page).to have_button("Play")
      click_button "Next step"
      expect(page).to have_css("span", text: "Commit sale")
      expect(page).to have_text("2 / 8")
      click_button "Previous step"
      expect(page).to have_text("1 / 8")
      click_button "Play"
      expect(page).to have_button("Pause")
      expect(page).to have_text("2 / 8", wait: 5)
      click_button "Pause"
      expect(page).to have_button("Play")
    end
    in_diagram("fanout") do
      click_button "Next step"
      expect(page).to have_css('[data-edge][stroke-width="2.6"]', count: 2)
      expect(page).to have_css("[data-node]", count: 7)
    end
    in_diagram("scanner") do
      expect(page).to have_css('[data-node="scan"] path[d^="M3 4v16"]')
      expect(page).to have_no_button("Play")
    end
    in_diagram("timing") do
      expect(page).to have_css("svg text", text: "240 ms")
      expect(page).to have_css("[data-node]", count: 6)
      expect(page).to have_text(%r{/ 5})
    end
    in_diagram("symbols") { expect(page).to have_css("main svg", count: 29) }
  end

  it "renders a Base import, escapes labels and supports seeking and disposal" do
    open_document(<<~'MD')
      ::: {.component #base uses="diagrams@1"}

      const { render } = await import("diagrams")
      const spec = {
        animate: true, autoplay: false,
        nodes: { a: "<script>", b: "Database", c: "Queue" },
        edges: [["a", "b"], ["b", "c"], ["c", "a"]]
      }
      const first = render(root, spec)
      const second = render(root, spec)
      first.destroy()
      second.seek(2)
      root.append(String(second.index), String(second.playing))

      :::
    MD
    in_diagram("base") do
      expect(page).to have_css('svg[role="img"]', count: 1)
      expect(page).to have_css("svg text", text: "<script>")
      expect(page).to have_no_css("main script", visible: :all)
      expect(page).to have_text("2false")
      expect(page).to have_text("3 / 3")
      click_button "Next step"
      expect(page).to have_text("1 / 3")
    end
  end

  it "starts paused with reduced motion and localizes controls on a narrow screen" do
    allow(Coplan.configuration).to receive(:ui_locales).and_return(%i[en es])
    page.current_window.resize_to(420, 840)
    visit settings_root_path
    select "Español", from: "Language"
    expect(page).to have_css('html[lang="es"]')
    # Chrome does not propagate top-frame media emulation into the sandbox.
    reduced_motion = <<~JS
      const media = window.matchMedia.bind(window)
      window.matchMedia = query => media(query === "(prefers-reduced-motion: reduce)" ? "all" : query)
    JS
    open_document(gallery.sub("diagram({", reduced_motion + "diagram({"))
    in_diagram("payment-path") do
      expect(page).to have_button("Reproducir")
      expect(find('[data-node="card"]').native.rect.y).to be < find('[data-node="api"]').native.rect.y
      click_button "Paso siguiente"
      expect(page).to have_text("2 / 4")
      expect(page).to have_button("Paso anterior")
      click_button "Reproducir"
      expect(page).to have_button("Pausar")
    end
  ensure
    page.current_window.resize_to(1400, 900)
  end

  it "switches payment routes without moving nodes and inspects a subsystem in place" do
    open_document(lab)
    expect(page).to have_css("figure[data-render-ms]", count: 6)
    in_diagram("outcomes") do
      click_button "Pause"
      diagram = find('svg[role="group"]')
      width = diagram.native.rect.width
      height = find("main").native.rect.height
      gateway = find('[data-node="api"][aria-pressed="true"]')
      expect(gateway.native.css_value("outline-style")).to eq("none")
      expect(gateway).to have_css('[data-highlight][x="0"][y="0"][rx="13"]', count: 1)
      # The middle label must not sit on the outgoing curve to Redis.
      expect(page.evaluate_script(<<~JS)).to be(false)
        (() => {
          const path = document.querySelector('[data-edge="2"] path')
          const label = [...document.querySelectorAll("svg text")].find(t => t.textContent === "Write")
          const box = label.previousElementSibling.getBBox()
          for (let i = 0; i < path.getTotalLength(); i++) {
            const {x, y} = path.getPointAtLength(i)
            if (x >= box.x && x <= box.x + box.width && y >= box.y && y <= box.y + box.height) return true
          }
          return false
        })()
      JS
      positions = all("[data-node]").map { |n| n["transform"] }
      click_button "Redis offline"
      expect(page).to have_css('button[aria-pressed="true"]', text: "Redis offline")
      expect(page).to have_text("1 / 3")
      click_button "Next step"
      expect(page).to have_text("Ledger checks the key and writes once")
      expect(all("[data-node]").map { |n| n["transform"] }).to eq(positions)
      find('[data-node="cache"]').send_keys(:enter)
      expect(page).to have_text("A cache hit returns an existing receipt.")
      expect(page).to have_no_button("Explore subsystem")
      expect(find("main").native.rect.height).to eq(height)
      click_button "Zoom in"
      expect(diagram.native.rect.width).to be_within(2).of(width * 1.25)
      click_button "Reset zoom"
      expect(diagram.native.rect.width).to be_within(1).of(width)
      find('[data-node="api"]').click
      click_button "Explore subsystem"
      within("dialog[open]") do
        expect(page).to have_text("Stateless")
        expect(page).to have_css("[data-node]", count: 3)
        click_button "Back"
      end
      expect(page).to have_no_css("dialog[open]")
      expect(page).to have_button("Play")
      expect(page).to have_text("2 / 3")
    end
  end

  it "steps through retry states and renders the infrastructure, swimlanes, models and SVG extension" do
    open_document(lab)
    in_diagram("lifecycle") do
      click_button "Retry"
      expect(page).to have_css('[data-node="draft"][data-current="true"]')
      %w[pending retry pending paid].each do |state|
        click_button "Next step"
        expect(page).to have_css(%([data-node="#{state}"][data-current="true"]))
      end
      expect(page).to have_text("5 / 5")
      click_button "Success"
      expect(page).to have_text("1 / 3")
    end
    in_diagram("infrastructure") do
      expect(page).to have_css("[data-zone]", count: 4)
      expect(page).to have_css('[data-node="api"] text', text: "×3")
    end
    in_diagram("handoff") do
      expect(page).to have_css("[data-zone]", count: 2)
      expect(find('[data-node="pos"]').native.rect.y).to eq(find('[data-node="receipt"]').native.rect.y)
    end
    in_diagram("records") do
      expect(page).to have_text("1 → N")
      expect(page).to have_text("canRetry()")
    end
    in_diagram("custom-card") { expect(page).to have_css('[data-node="gateway"] polyline') }
  end

  it "rejects impossible state paths, unknown edges and cyclic zone ancestry" do
    open_document(<<~'MD')
      ::: {.component #invalid type="diagram" uses="diagram-states@1"}

      const { stateMachine } = await import("diagram-states")
      const spec = { initial: "ready", states: { ready: "Ready", done: { final: true } },
        transitions: { pay: ["ready", "done"] }, paths: { Retry: ["pay", "pay"] } }
      const cases = [
        () => stateMachine(spec),
        () => stateMachine({...spec, transitions: { undo: ["done", "ready"] }}),
        () => diagram({ nodes: { app: "Client" }, scenarios: { Normal: ["missing"] } }),
        () => diagram({ nodes: { api: { zone: "a" } }, zones: { a: { parent: "b" }, b: { parent: "a" } } })
      ]
      for (const run of cases) {
        try { run() } catch (e) { root.append(e.message) }
      }

      :::
    MD
    in_diagram("invalid") do
      expect(page).to have_text("paths[Retry]: done ↛ pay")
      expect(page).to have_text("transitions.undo: done → ready")
      expect(page).to have_text('scenarios[Normal] → "missing" ∉ edges')
      expect(page).to have_text("zones → a → parent")
      expect(page).to have_no_css("main svg")
    end
  end

  it "replays the arrow examples, rebuilding only the selected graph" do
    open_document(Coplan::Engine.root.join("db/demo/content/diagram-script.md").read)
    expect(page).to have_css("figure[data-render-ms]", count: 4)
    in_diagram("seat-race") do
      expect(page).to have_css('[data-edge="1"][stroke-width="2.6"]', count: 2)
      expect(page).to have_css("[data-value]", text: "Free · v7", count: 3)
      initial = all("[data-node]").map { |n| n["transform"] }
      click_button "Next step"
      expect(page).to have_css("[data-value]", text: "Held · v8", count: 2)
      expect(page).to have_text("Web commits first.")
      click_button "Previous step"
      expect(page).to have_css("[data-value]", text: "Free · v7", count: 3)
      expect(all("[data-node]").map { |n| n["transform"] }).to eq(initial)
      click_button "Kiosk"
      expect(page).to have_css("svg[role=img]", count: 1)
      expect(page).to have_css('button[aria-pressed="true"]', text: "Kiosk")
      click_button "Next step"
      expect(page).to have_css('[data-node="Kiosk"] [data-value]', text: "Held · v8")
      expect(page).to have_css('[data-node="Web"] [data-value]', text: "Free · v7")
      click_button "Next step"
      expect(page).to have_text("Web still expects v7")
      click_button "Next step"
      expect(page).to have_css("[data-value]", text: "Held · v8", count: 3)
    end
    in_diagram("delivery-policy") do
      expect(page).to have_text("Hold")
      click_button "Verified"
      expect(page).to have_text("Deliver")
      click_button "Register"
      click_button "Unverified"
      expect(page).to have_text("Deliver")
      expect(page).to have_css("[data-node]", count: 3)
    end
    in_diagram("job-paths") do
      expect(page).to have_css("[data-edge]", count: 3)
      expect(find('[data-node="Queued"]').native.rect.x).to be < find('[data-node="Done"]').native.rect.x
      click_button "Retry"
      %w[Running Queued Running Done].each do |key|
        click_button "Next step"
        expect(page).to have_css(%([data-node="#{key}"][data-current="true"]))
      end
    end
    in_diagram("event-detail") do
      expect(page).to have_css("[data-node]", count: 5)
      click_button "Next step"
      expect(page).to have_css('[data-edge][stroke-width="2.6"]', count: 3)
      click_button "Explore subsystem"
      expect(page).to have_css("dialog[open] [data-node]", count: 2)
    end
  end

  it "restores per-scenario snapshots, comments and callbacks on seek, redraw and switch" do
    open_document(<<~'MD')
      ::: {.component #values type="diagram"}

      const changes = document.createElement("output")
      root.append(changes)
      const player = diagram({
        nodes: { a: "Reader", b: { value: 0 } },
        edges: [{ id: "save", from: "a", to: "b", values: {b:1}, note: "First" }],
        scenarios: {
          Twice: ["save", { edges:["save"], values:{b:2}, note:"<em>Second</em>" }],
          Once: ["save", "save"]
        },
        startAt: 1, autoplay: false,
        onStep({scenario,index,values}) { changes.append(scenario + index + "=" + values.b + " ") }
      })
      player.seek(1)
      player.seek(0)
      player.seek(1)
      root.style.width = "345px"

      :::
    MD
    in_diagram("values") do
      expect(page).to have_css("[data-value]", text: "2")
      expect(page).to have_text("<em>Second</em>")
      expect(page).to have_no_css("em")
      expect(find("output").text).to eq("Twice1=2 Twice0=1 Twice1=2")
      click_button "Once"
      expect(page).to have_css("[data-value]", text: "1")
      expect(find("output").text).to end_with("Once1=1")
      expect(page).to have_css('[aria-live="polite"]', text: "First")
    end
  end

  it "diagnoses malformed lines, invalid snapshots and ambiguous simultaneous writes" do
    open_document(<<~'MD')
      ::: {.component #grammar type="diagram" uses="diagram-script@1"}

      const { sequence } = await import("diagram-script")
      for (const source of ["A -> B\nA -- C", "+ A -> B", "A -> B | Missing=1", "A -> B | B=1\n+ C -> B | B=2"]) {
        try { diagram(sequence(source)) } catch (e) { root.append(e.message) }
      }

      :::
    MD
    in_diagram("grammar") do
      expect(page).to have_text("script[2]")
      expect(page).to have_text("script[1]")
      expect(page).to have_text("values.Missing")
      expect(page).to have_text("values.B × 2")
      expect(page).to have_no_css("main svg")
    end
  end

  it "keeps choice controls, snapshots and nested players isolated" do
    open_document(<<~'MD')
      ::: {.component #config type="diagram" uses="diagram-script@1"}

      const { sequence } = await import("diagram-script")
      const view = diagram({
        choices: { Mode:["A","B"], Size:{ options:["Small","Large"], when: v => v.Mode === "B" } },
        build({Mode,Size}) {
          return sequence("A ->> B: Ask | A=waiting\nB -->> A: Reply | A=ok", {
            caption:Mode === "A" ? "Default" : Size, startAt:1, duration:3000
          })
        }
      })
      const previous = view.player
      view.select({Mode:"B",Size:"Large"})
      previous.play()
      root.append([previous.playing,view.player.values.A,view.selection.Size].join("/"))

      :::
    MD
    in_diagram("config") do
      expect(page).to have_text("false/ok/Large")
      expect(page).to have_button("Large")
      click_button "A"
      expect(page).to have_no_button("Large")
      expect(page).to have_text("Default")
      click_button "B"
      expect(page).to have_css('button[aria-pressed="true"]', text: "Large")
      click_button "Play from start"
      expect(page).to have_button("Pause")
      expect(page).to have_css("[data-value]", text: "waiting")
      click_button "Pause"
      expect(page).to have_css('path[stroke-dasharray="5 5"]', count: 1)
    end
  end

  it "runs each diagram guide's example in its own component" do
    blocks = Coplan::DiagramComponent::GUIDES.flat_map do |guide|
      visit agent_instructions_guide_path(guide:, format: :html)
      example = find('pre[lang="markdown"] code').text
      marker = example.lines.first.sub(/ #\S+/, "")
      scripts = all('pre[lang="javascript"] code', minimum: 0).map(&:text)
      [ example, *scripts.map { |script| "#{marker}\n#{script}\n\n:::" } ]
    end
    open_document(blocks.join("\n\n"))
    expect(page).to have_css("figure[data-render-ms]", count: blocks.size)
    all("figure iframe", count: blocks.size).each do |frame|
      within_frame(frame) { expect(page).to have_css("svg [data-node]") }
    end
  end

  it "keeps one charge through the retry in the introductory diagram" do
    visit agent_instructions_guide_path(guide: "diagrams", format: :html)
    open_document(find('pre[lang="markdown"] code').text)
    in_diagram("retry") do
      expect(page).to have_text("The reply times out.")
      expect(page).to have_css("[data-value]", text: "1 charge")
      click_button "Next step"
      expect(page).to have_text("skips the write")
      expect(page).to have_css("[data-value]", text: "1 charge")
      click_button "Next step"
      expect(page).to have_text("3 / 3")
      expect(page).to have_css("[data-value]", text: "1 charge")
    end
  end

  it "imports the native ES modules directly and reuses one explorable specification across responsive views" do
    document = <<~HTML
      <!doctype html><main style="width:680px"></main><aside style="display:none"></aside>
      <script type="module">
        import { render } from "./diagrams.js"
        import { explore } from "./diagrams/explore.js"
        const spec = explore({
          nodes: { a: { inspect: "Start" }, b: { inspect: "End" }, c: "Store" },
          edges: [{id:"send", from:"a", to:"b"}, {id:"save", from:"a", to:"c"}],
          scenarios: { Single: ["send"], Both: [["send", "save"]] }, autoplay: false
        })
        const first = render(document.querySelector("main"), spec)
        const other = document.querySelector("aside")
        const second = render(other, spec)
        second.choose("Both")
        other.style.display = "block"
      </script>
    HTML
    files = Rack::Files.new(Coplan::DiagramComponent::ROOT)
    app = ->(env) { env["PATH_INFO"] == "/" ? [ 200, { "content-type" => "text/html" }, [ document ] ] : files.call(env) }
    server = Capybara::Server.new(app).boot
    visit "http://#{server.host}:#{server.port}/"
    expect(page).to have_css('aside [data-edge][stroke-width="2.6"]', count: 2)
    expect(page).to have_css('main [data-edge][stroke-width="2.6"]', count: 1)
    before = find('main [data-node="b"]')["transform"]
    page.execute_script('document.querySelector("main").style.width = "400px"')
    expect(page).to have_no_css(%(main [data-node="b"][transform="#{before}"]))
    find('main [data-node="b"][role="button"]').click
    expect(find("main")).to have_text("End")
    expect(find("aside")).to have_text("Start")
  end

  it "reports unknown endpoints at the calling line" do
    open_document(<<~'MD')
      # Diagrams in motion

      ::: {.component #broken type="diagram"}

      diagram({ nodes: { api: "API" }, edges: [["api", "missing"]] })

      :::
    MD
    in_diagram("broken") { expect(page).to have_text('Component error (line 5): "missing" ∉ nodes') }
  end
end
