require "rails_helper"

RSpec.describe Coplan::Plans::SourceTargets do
  def mapped(content)
    html = Commonmarker.to_html(content, options: { render: { sourcepos: true } }, plugins: { syntax_highlighter: nil })
    described_class.new(content).annotate(Nokogiri::HTML.fragment(html))
  end

  def cells(content)
    mapped(content).css("[data-source-target]").map { |cell| JSON.parse(cell["data-source-target"]) }
  end

  def graph(source)
    content = "é before\n\n```mermaid\n#{source}\n```\n"
    pre = mapped(content).at_css("pre")
    [ content, JSON.parse(pre["data-source-targets"] || "null") ]
  end

  it "maps repeated Unicode and formatted cells to character offsets in their own source" do
    content = "🌱\n\n| Nom | Note |\n| --- | --- |\n| 同 | **same** |\n| 同 | **same** |\n"
    targets = cells(content)
    expect(targets.map { |t| t["text"] }).to eq([ " Nom ", " Note ", " 同 ", " **same** ", " 同 ", " **same** " ])
    expect(targets[2].values_at("start", "end")).to eq([ content.index(" 同 "), content.index(" 同 ") + 3 ])
    same = targets.select { |t| t["text"].include?("same") }
    expect(same.size).to eq(2)
    expect(same.map { |t| t["start"] }.uniq.size).to eq(2)
    targets.each do |target|
      expect(content[target["start"]...target["end"]]).to eq(target["text"])
      expect(described_class.resolve(target["token"], content)).to include("kind" => "table_cell", "start" => target["start"])
    end
  end

  it "fences empty cells, including adjacent empty cells, with real source delimiters" do
    content = "| A | B | C |\n|---|---|---|\n||| |\n"
    empty = cells(content).last(3)
    expect(empty.map { |t| t["text"] }).to eq([ "||", "||", "| |" ])
    expect(empty.map { |t| t["start"] }.uniq.size).to eq(3)
    empty.each do |target|
      expect {
        Coplan::Plans::TransformRange.transform([ target["start"], target["end"] ],
          resolved_range: [ target["start"] + 1, target["start"] + 1 ], delta: 4)
      }.to raise_error(Coplan::Plans::TransformRange::Conflict)
    end
  end

  it "maps escaped pipes without confusing the cell boundary" do
    targets = cells("| A | B |\n|---|---|\n| a\\|b | `x` |\n")
    expect(targets.last(2).map { |t| t["text"] }).to eq([ " a\\|b ", " `x` " ])
  end

  it "refuses synthetic cells with no source span" do
    targets = cells("| A | B |\n|---|---|\n| a |\n")
    expect(targets.size).to eq(3)
  end

  it "identifies repeated labels, parallel unlabeled edges, and chains independently" do
    content, map = graph("flowchart LR\n A[Same]-->B[Same]\n A-->B\n B -->|yes| C{同} --> D")
    expect(map["nodes"].keys).to eq(%w[A B C D])
    expect(map["edges"].size).to eq(4)
    expect(map["edges"].first(2).map { |t| t["start"] }.uniq.size).to eq(2)
    (map["nodes"].values + map["edges"]).each do |target|
      expect(content[target["start"]...target["end"]]).to eq(target["text"])
    end
    expect(map["nodes"]["C"]["text"]).to eq("C{同}")
    expect(map["edges"].last["text"]).to eq("C{同} --> D")
  end

  it "keeps character offsets after multibyte node and edge labels" do
    content, map = graph("flowchart LR\n A[🌱 同] -->|café 同| B[終]\n B --> C[🌈]")
    expected = { "A" => "A[🌱 同]", "B" => "B[終]", "C" => "C[🌈]" }
    expected.each do |id, text|
      target = map.fetch("nodes").fetch(id)
      expect(target.values_at("start", "end", "text")).to eq([ content.index(text), content.index(text) + text.length, text ])
      expect(described_class.resolve(target["token"], content)).to include("start" => content.index(text))
    end
    expect(map["edges"].map { |t| t["text"] }).to eq([ "A[🌱 同] -->|café 同| B[終]", "B --> C[🌈]" ])
  end

  it "declines nodes with repeated declarations rather than choosing by label" do
    _, map = graph("graph TD\nA[One] --> B\nA[Two]")
    expect(map["nodes"].keys).to eq([ "B" ])
  end

  it "offers an exact whole-fence fallback for other diagram types without inventing element targets" do
    [ "sequenceDiagram\nA->>B: hello", "flowchart LR\nA & B --> C", "flowchart LR\nA@{\n shape: rect\n} --> B" ].each do |source|
      content, map = graph(source)
      expect(map.values_at("nodes", "edges")).to eq([ {}, [] ])
      target = map.fetch("diagram")
      expect(target["text"]).to eq("```mermaid\n#{source}\n```")
      expect(described_class.resolve(target["token"], content)).to include("kind" => "mermaid_diagram")
      expect(described_class.new(content).ranges).to include([ "mermaid_diagram", target["start"], target["end"] ])
    end
  end

  it "maps new single-line shape declarations and their connections" do
    _, map = graph('flowchart LR; A@{ shape: doc, label: "Same {label}" } --> B@{ shape: cyl, label: "Same {label}" }')
    expect(map["nodes"].keys).to eq(%w[A B])
    expect(map["nodes"]["A"]["text"]).to eq('A@{ shape: doc, label: "Same {label}" }')
    expect(map["edges"].size).to eq(1)
  end

  it "rejects a token after any source edit, or after tampering" do
    content = "| A | B |\n|---|---|\n| x | y |\n"
    token = cells(content).last["token"]
    expect(described_class.resolve(token, "prefix\n#{content}")).to be_nil
    expect(described_class.resolve(token + "x", content)).to be_nil
  end
end

RSpec.describe Coplan::Plans::SourceTargets, "untrusted HTML" do
  it "never signs author-supplied source positions on raw HTML tables" do
    content = "Secret source\n\n<table><tr><td data-sourcepos=\"1:1-1:6\">Misleading label</td></tr></table>"
    html = Commonmarker.to_html(content, options: { render: { sourcepos: true, unsafe: true } })
    doc = described_class.new(content).annotate(Nokogiri::HTML.fragment(html))
    expect(doc.css("[data-source-target]")).to be_empty
  end
end

RSpec.describe Coplan::Plans::SourceTargets, "#ranges" do
  # The targets annotate offers on the rendered document, which ranges used
  # to compute by rendering and parsing the whole plan.
  def rendered_ranges(content)
    split = Coplan::ContentRegions::Split.call(content) if content.include?(Coplan::ContentRegions::Split::COMPONENT_PREFIX)
    html = Coplan::Markdown.to_html(split ? split.component_mask : content,
      options: { extension: Coplan::MarkdownHelper::EXTENSION_OPTIONS, render: { sourcepos: true } }, plugins: { syntax_highlighter: nil })
    doc = Nokogiri::HTML.fragment(html)
    split&.regions&.each do |region|
      doc.add_child(%(<button data-component-comment-line="#{region.start_line}"></button>)) if region.kind == :component
    end
    doc = described_class.new(content).annotate(doc)
    targets = doc.css("[data-source-target]").map { |node| JSON.parse(node["data-source-target"]) }
    doc.css("[data-source-targets]").each do |node|
      map = JSON.parse(node["data-source-targets"])
      targets.concat(map["nodes"].values + map["edges"] + [ map["diagram"] ])
    end
    targets.map { |target| target.values_at("kind", "start", "end") }.to_set
  end

  let(:edge_cases) do
    {
      "short rows" => "| A | B | C |\n|---|---|---|\n| a |\n",
      "empty cells" => "| A | B | C |\n|---|---|---|\n||| |\n|   |\t| x |\n",
      "escaped pipes and extra cells" => "| A | B |\n|---|---|\n| a\\|b | `x` | extra |\n",
      "tables without outer pipes" => "A | B\n--|--\na | b\n",
      "Unicode cells" => "🌱\n\n| Nom | Note |\n| --- | --- |\n| 同 | **same** |\n| 同 | **same** |\n",
      "nested tables" => "> | A | B |\n> |---|---|\n> | 1 | 2 |\n\n- item\n\n  | A | B |\n  |---|---|\n  | 1 | 2 |\n",
      "footnote tables" => "Text[^1] and again[^1].\n\n[^1]: Note\n\n    | A | B |\n    |---|---|\n    | 1 | 2 |\n\n[^2]: Unused\n\n    | C |\n    |---|\n    | 3 |\n",
      "authored HTML with source positions" => "Secret\n\n<table><tr><td data-sourcepos=\"1:1-1:6\">x</td></tr></table>\n\n| A |\n|---|\n| x |\n\n" \
        "<td data-sourcepos=\"7:2-7:4\">x</td>\n\n<pre lang=\"mermaid\" data-sourcepos=\"1:1-1:5\"><code>graph TD\nA-->B</code></pre>\n\n" \
        "<div data-source-target='{\"kind\":\"table_cell\",\"start\":0,\"end\":3}'>x</div>\n",
      "mermaid info strings" => "```mermaid title\ngraph TD\nA-->B\n```\n\n```mermaid\ttab\ngraph TD\nA-->B\n```\n\n```mermaid\vx\ngraph TD\nA-->B\n```\n\n" \
        "```mermaid&#32;x\ngraph TD\nA-->B\n```\n\n```&#109;ermaid\ngraph TD\nA-->B\n```\n\n```Mermaid\ngraph TD\nA-->B\n```\n\n~~~mermaid\ngraph TD\nA-->B\n~~~\n",
      "nested and indented fences" => "  ```mermaid\n  graph TD\n  A-->B\n  ```\n\n   ```mermaid\n graph TD\n   A-->B\n   ```\n\n" \
        "> ```mermaid\n> graph TD\n> A-->B\n> ```\n\n1. a\n   - b\n\n     ```mermaid\n     graph TD\n     A-->B\n     ```\n\n    graph TD\n    A-->B\n",
      "unclosed and empty fences" => "```mermaid\n```\n\n```mermaid\ngraph TD\nA-->B",
      "line endings" => "```mermaid\r\nflowchart LR\r\nA-->B\r\n```\r\n\r\n| A |\r\n|---|\r\n| x |\r\n\r\n```mermaid\rflowchart LR\rA-->B\r```\r",
      "characters XML cannot hold" => "```mermaid\nflowchart LR\nA-->B\u0001\n```\n\n```mermaid\nA\u007F\f\e\uFFFE\u0085\n```\n\n" \
        "```mermaid\nflowchart LR\nA-->B\u0000\n```\n\n| A\u0001 | \uFFFF |\n|---|---|\n\n```mermaid\nflowchart LR\nA-->B\u0001",
      "NUL ending an unclosed fence" => "```mermaid\nflowchart LR\nA-->B\u0000",
      "lettered lists and summaries" => "a) first\nb) second\n\n   | A | B |\n   |---|---|\n   | 1 | 2 |\n\nA) x\n\n```mermaid\ngraph TD\nA-->B\n```\n\n" \
        "> [!SUMMARY]\n> | A | B |\n> |---|---|\n> | 1 | 2 |\n",
      "components" => "Résumé\r\n\r\n::: {.component title=\"Retry flow\"}\r\n\r\n| A |\n|---|\n| x |\n\n```mermaid\ngraph TD\nA-->B\n```\n\n:::\r\n\r\n" \
        "| A |\r\n|---|\r\n| x |\r\n\r\n::: {.component}\n\nroot.textContent = 'café';\n\n:::\n"
    }
  end

  it "equals the targets annotate offers on the rendered document" do
    corpus = edge_cases.merge(Dir[Coplan::Engine.root.join("db/demo/content/*.md")].to_h { |path| [ File.basename(path), File.read(path) ] })
    kinds = Set.new
    corpus.each do |name, content|
      ranges = described_class.new(content).ranges
      expect(ranges).to eq(rendered_ranges(content)), name
      kinds.merge(ranges.map(&:first))
    end
    expect(kinds).to eq(described_class::KINDS.to_set)
  end

  it "does not render the document" do
    expect(Commonmarker).not_to receive(:to_html)
    expect(Nokogiri::HTML::DocumentFragment).not_to receive(:parse)
    content = "| A |\n|---|\n| x |\n\n```mermaid\ngraph TD\nA-->B\n```\n"
    expect(described_class.new(content).ranges.map(&:first).tally).to eq("table_cell" => 2, "mermaid_node" => 2, "mermaid_edge" => 1, "mermaid_diagram" => 1)
  end
end
