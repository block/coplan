require "rails_helper"

RSpec.describe Coplan::Documents do
  it "loads Rust as part of the engine, without host configuration" do
    described_class.load_native!
    expect(Coplan::Native.compile("雪 **bold**", "雪 **bold**", "{}").text).to eq("雪 bold")
    expect(Coplan::Configuration.new).not_to respond_to(:document_backend, :document_write_backend, :prepare_document_writes)
  end

  describe ".for_plan" do
    let(:plan) { build(:plan) }

    it "keeps unscoped processing on Ruby and restores the caller after nested work" do
      allow(Coplan.configuration).to receive(:document_processor).and_return(->(_, op) { op == :read ? :native : :ruby })
      expect(described_class.native?).to be(false)
      described_class.for_plan(plan, :read) do
        expect(described_class.index("雪")).to be_a(described_class::NativeIndex)
        described_class.for_plan(plan, :write) do
          expect(described_class.index("雪")).to be_a(described_class::ReferenceIndex)
        end
        expect(described_class.native?).to be(true)
      end
      expect(described_class.native?).to be(false)
    end

    it "defaults to Ruby on policy failure without retrying a failing action" do
      allow(Coplan.configuration).to receive(:document_processor).and_return(->(*) { raise "offline" })
      calls = 0
      expect do
        described_class.for_plan(plan, :read) do
          calls += 1
          expect(described_class.native?).to be(false)
          raise "action failed"
        end
      end.to raise_error("action failed")
      expect(calls).to eq(1)
      expect(Coplan::Current.document_processor).to be_nil
    end
  end

  context "with the native extension" do
    before { described_class.load_native! }

    CORPUS = [
      "", "plain text", "Café 日本語 👩‍💻 é", "a\nb\n", "a\r\nb\r\n",
      "**bold** _emphasis_ ~~deleted~~ :smile:", "[link](https://example.com) ![alt](image.png)",
      "` code ` and `` a ` b ``", "`a\nb`", "&amp; &#x1f600; &NotEqualTilde; &unknown; \\*escaped\\*",
      "# heading\n\nparagraph\n\n---\n\nlast", "> quote\n> next\n\n- one\n- two\n",
      "- [ ] task\n- [x] done\n", "A) first\nB) second\n",
      "```ruby\nputs 'é'\n```\n", "    indented\n    code\n", "```\n```\n",
      "| A | B |\n|---|---|\n| 雪 | é |\n", "a[^b] and again[^b]\n\n[^b]: note\n",
      "> [!SUMMARY]\n> hello\n", "$x^2$ and text\n\n```math\nx\n```\n",
      "<p>hi &amp; <strong>雪</strong></p>\n", "<script>bad()</script>\n\ntext",
      "::: {.presentation}\n# slide\n\ncontent\n:::\n",
      "before\n\n::: {.component #demo}\nroot.textContent = '雪';\n:::\n\nafter",
      "::: {.iframe src=\"https://example.com\" /}\n"
    ].freeze

    it "matches Ruby Mermaid fence classification for ASCII and Unicode whitespace" do
      [ " ", "\t", "\v", "\f", "\u00a0", "&nbsp;", "\u2003" ].each do |separator|
        source = "```mermaid#{separator}notes\ngraph TD; A-->B\n```\n\nVisible paragraph.\n"
        [ false, true ].each do |exclude_nonprose|
          options = { source_spans: true, exclude_nonprose: exclude_nonprose }
          expected = Coplan::Plans::MarkdownTextExtractor.new(source, **options).call
          expect(described_class.extract(source, **options)).to eq(expected), separator.inspect
        end
      end
    end

    CORPUS.each_with_index do |source, index|
      it "matches all extraction modes for corpus #{index}" do
        [ false, true ].repeated_permutation(3) do |spans, nonprose, images|
          options = { source_spans: spans, exclude_nonprose: nonprose, exclude_images: images }
          expected = Coplan::Plans::MarkdownTextExtractor.new(source, **options).call
          expect(described_class.extract(source, **options)).to eq(expected)
        end
      end

      it "renders corpus #{index} with the same Markdown rules" do
        [ false, true ].repeated_permutation(2) do |sourcepos, unsafe|
          options = { extension: Coplan::MarkdownHelper::EXTENSION_OPTIONS, render: { sourcepos:, unsafe: } }
          normalized, = Coplan::Markdown.normalize(source, options:)
          expected = Commonmarker.to_html(normalized, options:, plugins: { syntax_highlighter: nil })
          actual = described_class.to_html(normalized, options:, plugins: { syntax_highlighter: nil })
          expect(described_class.canonical_html(actual)).to eq(described_class.canonical_html(expected))
        end
      end
    end

    it "matches the demo library for every extraction mode" do
      paths = Dir[Coplan::Engine.root.join("db/demo/content/*.md")].sort
      expect(paths).not_to be_empty
      paths.each do |path|
        source = File.read(path)
        [ false, true ].repeated_permutation(3) do |spans, nonprose, images|
          options = { source_spans: spans, exclude_nonprose: nonprose, exclude_images: images }
          expected = Coplan::Plans::MarkdownTextExtractor.new(source, **options).call
          expect(described_class.extract(source, **options)).to eq(expected), "#{File.basename(path)} #{options}"
        end
      end
    end

    it "matches deterministic generated Unicode and punctuation inputs" do
      random = Random.new(360)
      tokens = [ "é", "雪", "👩‍💻", "é", "text", "**bold**", "`code`", "&amp;", "\\*", " ", "\n\n" ]
      100.times do
        source = Array.new(30) { tokens.sample(random:) }.join(" ")
        [ false, true ].each do |source_spans|
          expected = Coplan::Plans::MarkdownTextExtractor.new(source, source_spans:).call
          expect(described_class.extract(source, source_spans:)).to eq(expected)
        end
      end
    end

    it "uses native ranges, without reference fallback, for a large Unicode document" do
      source = "日本語 paragraph with **bold** and &amp; text.\n\n" * 1000
      expect(Coplan::Plans::MarkdownTextExtractor).not_to receive(:new)
      expect(described_class.extract(source, source_spans: true).first).to include("日本語 paragraph with bold and & text.")
    end

    it "reuses a serialized index without parsing or expanding character arrays" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      source = "雪 **same** and same\n" * 100
      first = described_class.index(source, source_spans: true, exclude_images: true)
      expect(Coplan::Native).not_to receive(:compile)
      expect_any_instance_of(Coplan::Native::Document).not_to receive(:positions)
      second = described_class.index(source, source_spans: true, exclude_images: true)
      expect(second.text).to eq(first.text)
      expect(second.output_at_or_after(5)).to eq(first.output_at_or_after(5))
    end

    it "shares a parsed document between rendering and snapshot indexing" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      source = "# Plan\n\n" + "Café **雪** &amp; text.\n\n" * 200
      expect(Coplan::Native).to receive(:compile).once.and_call_original
      html = described_class.to_html(source, options: { extension: Coplan::MarkdownHelper::EXTENSION_OPTIONS,
        render: { unsafe: true, sourcepos: true } }, plugins: { syntax_highlighter: nil })
      document = described_class.index(source, source_spans: true, exclude_images: true)
      expect(Nokogiri::HTML.fragment(html).at_css("strong").text).to eq("雪")
      expect(document.text).to include("Café 雪 & text.")
    end

    it "separates cached extraction modes and invalidates changed content" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      source = "before ![image](test.png) after"
      expect(described_class.index(source).text).to include("image")
      expect(described_class.index(source, exclude_images: true).text).not_to include("image")
      expect(described_class.index(source + " new").text).to end_with("new")
    end

    it "rejects damaged indexes and rebuilds them from Markdown" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      described_class.index("snow 雪")
      allow(cache).to receive(:read).and_return('{"runs":[]}')
      expect(described_class.index("snow 雪").text).to eq("snow 雪")
    end

    it "matches direct range lookups across every corpus case" do
      CORPUS.each do |source|
        document = described_class.index(source, source_spans: true, exclude_images: true)
        positions = document.positions
        (-1..source.length).each do |offset|
          expect(document.output_at_or_after(offset)).to eq(positions.index { |p| p && p >= offset })
        end
      end
    end

    it "counts repeated snapshot quotes with the reference ordinal rules" do
      source = "雪 **repeat** and repeat 👩‍💻 é\n\nrepeat and missing."
      document = described_class.index(source, source_spans: true, exclude_images: true)
      reference = described_class::ReferenceIndex.new(Coplan::CommentThread.strip_markdown(source))
      [ "repeat", "and", "👩‍💻", "é", "absent" ].each do |quote|
        (0..source.length).each do |position|
          expect(document.occurrence(position, quote)).to eq(reference.occurrence(position, quote))
        end
      end
    end

    it "compiles independently on concurrent Ruby threads" do
      sources = [ "雪 **bold** &amp; ", "👩‍💻 *same* ", "é `code` " ].map { |s| s * 1000 }
      options = JSON.generate(source_spans: true)
      expected = sources.map { |source| Coplan::Native.compile(source, source, options).dump }
      threads = sources.each_with_index.map do |source, index|
        Thread.new { 10.times { expect(Coplan::Native.compile(source, source, options).dump).to eq(expected[index]) } }
      end
      threads.each(&:value)
    end

    it "reports invalid input without poisoning subsequent native calls" do
      expect { Coplan::Native.compile("source", "source", "not json") }.to raise_error(ArgumentError)
      expect { Coplan::Native.restore("not json") }.to raise_error(ArgumentError)
      expect(Coplan::Native.compile("雪", "雪", "{}").text).to eq("雪")
    end

    %i[compile restore].each do |operation|
      it "accounts retained #{operation} buffers in Ruby's GC pressure" do
        source = "雪 **bold** &amp; text.\n\n" * 3000
        serialized = Coplan::Native.compile(source, source, "{}").dump
        GC.start
        was_disabled = GC.disable
        before = GC.stat(:malloc_increase_bytes)
        document = operation == :compile ? Coplan::Native.compile(source, source, "{}") : Coplan::Native.restore(serialized)
        increase = GC.stat(:malloc_increase_bytes) - before
        expect(document.memory_bytes).to be > 100_000
        expect(increase).to be >= document.memory_bytes
      ensure
        GC.enable unless was_disabled
      end
    end

    it "keeps escaped pipes ending in multibyte characters local to their table cell" do
      [ "x\\|y†", "x\\|雪", "x\\|y🌱" ].each do |cell|
        source = "| a |\n|---|\n| #{cell} |\n\nAfter 雪"
        reference = Coplan::Plans::MarkdownTextExtractor.new(source, source_spans: true).call
        index = described_class.index(source, cache: false, source_spans: true)
        expect(index).to be_a(described_class::NativeIndex)
        expect([ index.text, index.positions, index.spans ]).to eq(reference)
        expect(index.positions[2, cell.length - 1]).to all(eq(-1))
        expect(index.positions.last).to eq(source.length - 1)
      end
    end

    it "keeps the Ruby mapping when an escaped cell runs to EOF without a delimiter" do
      source = "| a |\n|---|\n| x\\|y†"
      index = described_class.index(source, cache: false, source_spans: true)
      expect(index).to be_a(described_class::ReferenceIndex)
      expect(index.spans.last(4)).to eq([ [ 14, 15 ], [ 15, 17 ], [ 17, 18 ], [ 18, 19 ] ])
    end

    it "preserves inline code when an escaped pipe makes its closing position unmappable" do
      source = "| a |\n|---|\n| `x\\|y†` |\n\nAfter 雪"
      reference = Coplan::Plans::MarkdownTextExtractor.new(source).call
      expect(reference.first).to eq("a\nx|y†\nAfter 雪")
      expect(reference.last[2, 4]).to eq([ -1 ] * 4)
      expect(described_class.extract(source)).to eq(reference)
    end

    it "falls back safely when escaped pipes shift a text start inside a character" do
      source = "| a |\n|---|\n| a\\|a\\|*雪*x\\|x\\|x\\|🌱🌱 |\n"
      [ true, false ].each do |spans|
        expected = Coplan::Plans::MarkdownTextExtractor.new(source, source_spans: spans).call
        expect(expected.first).to eq("a\na|a|雪x|x|x|🌱🌱")
        expect(expected[1].last(8)).to all(eq(-1))
        expect(described_class.extract(source, source_spans: spans)).to eq(expected)
      end
    end

    it "keeps visible text when the Ruby decoder has no starting offset" do
      source = "| a |\n|---|\n| a\\|a\\|a\\|*雪*x\\|†† |\n\nAfter 雪"
      text, positions, spans = described_class.extract(source, source_spans: true)
      expect(text).to eq("a\na|a|a|雪x|††\nAfter 雪")
      expect(spans[text.index("x"), 4]).to all(eq([ -1, -1 ]))
      expect(positions.last).to eq(source.length - 1)
    end

    it "never hides a parity mismatch" do
      expect { described_class.compare!([ "original" ], [ "wrong" ], :extraction) }.to raise_error(described_class::ParityError)
    end

    it "renders unsupported HTML without materializing an unused Ruby index" do
      source = "<div>Raw HTML</div>\n\n" + ("Unicode 雪 " * 600)
      options = { extension: Coplan::MarkdownHelper::EXTENSION_OPTIONS, render: { unsafe: true, sourcepos: true } }
      plugins = { syntax_highlighter: nil }
      expect(Coplan::Plans::MarkdownTextExtractor).not_to receive(:new)
      expect(described_class.to_html(source, options:, plugins:)).to eq(Commonmarker.to_html(source, options:, plugins:))
    end

    it "reports unsupported sanitizer work instead of silently treating it as native" do
      events = []
      callback = ->(*args) { events << args.last.fetch(:reason) }
      ActiveSupport::Notifications.subscribed(callback, "fallback.documents.coplan") do
        described_class.extract("<p>HTML &amp; text</p>\n", source_spans: true)
      end
      expect(events).to eq([ "html_source_spans" ])
    end
  end
end
