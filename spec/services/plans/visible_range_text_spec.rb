require "rails_helper"

RSpec.describe Coplan::Plans::VisibleRangeText do
  # The lookup re-anchoring used before excerpts: one extraction of the
  # whole document.
  def whole_document_text(content)
    stripped, positions = Coplan::CommentThread.strip_markdown(content)
    mapped = positions.each_with_index.filter_map { |position, index| [ position, index ] if position >= 0 }
    lambda do |(start, finish)|
      from = mapped.bsearch { |position, _| position >= start }&.last
      to = mapped.bsearch { |position, _| position >= finish }&.last || positions.length
      from ? Coplan::CommentThread.fold_anchor(stripped[from...to].to_s).strip : ""
    end
  end

  def ranges_for(content, rng, count)
    length = content.length
    _, positions = Coplan::CommentThread.strip_markdown(content)
    mapped = positions.select { |position| position >= 0 }
    lines = [ 0 ]
    content.each_line { |line| lines << lines.last + line.length }
    ranges = [ [ 0, length ], [ 0, 0 ], [ length, length ] ]
    lines.each_cons(2).first(40).each { |first, last| ranges << [ first, last ] << [ last - 1, last ] }
    count.times do
      start = rng.rand(0..length)
      ranges << [ start, [ start + rng.rand(0..80), length ].min ]
      next if mapped.empty?

      # A selection: from one rendered character to the end of a later one.
      index = rng.rand(mapped.length)
      ranges << [ mapped[index], mapped[[ index + rng.rand(0..40), mapped.length - 1 ].min] + 1 ]
    end
    ranges.select { |start, finish| start <= finish }.uniq
  end

  EDGE_CASES = {
    "escaped pipes in table cells" => "Before\n\n| A | B |\n|---|---|\n| a\\|b | c |\n| `x\\|y` | z |\n\nAfter\n",
    "unmapped cell right after a paragraph" => "Some text ends here\n\n| `q\\|r` | `s\\|t` |\n|---|---|\n| `u\\|v` | w |\n",
    "ragged table rows" => "| H1 | H2 | H3 |\n|---|:-:|--:|\n| a | `x\\|y` | c |\n| d | e |\n| f | g | h | i |\n|| `j` | **k** |\nlazy row\n| &amp; | \\| | [l](u) |\n\nafter\n",
    "table without outer pipes" => "a | b\n--|--\nc | d\ne\n\nf\n",
    "table after a paragraph" => "para line\n| A | B |\n|---|---|\n| 1 | 2 |\n",
    "multi-line code spans" => "> start `code that\n> spans lines` end\n\n- item `code\n  continues` tail\n",
    "raw HTML blocks" => "Para\n\n<div>\n<b>bold</b> &amp; text\n</div>\n\n<!-- hidden\n\nstill hidden -->\n\n<script>\nvar a = 1;\n\nb()\n</script>\n\nAfter\n",
    "setext headings" => "Title\n=====\n\nSub\n---\n\npara\ncontinued\n---\n",
    "nested lists" => "- a\n  - b\n    - c\n\n      para in c\n  - d\n- e\n\n1. one\n2. two\n   > quote in item\n",
    "lazy continuation" => "> quoted line\nlazy line\n> back\n\n- item\nlazy item\n\n> - > 1. > text\n> - > 1. > lazy\n",
    "summary alerts" => "> [!SUMMARY]\n> | A | B |\n> |---|---|\n> | 1 | 2 |\n\n> [!summary] Custom\n> body\n",
    "math" => "Inline $x^2$ math and $$y$$ more.\n\n$$\nz\n$$\n\n```math\nq\n```\n",
    "code blocks" => "\tindented code\n\n```\nplain\n```\n\n```\nnever closed",
    "entities and escapes" => "&copy; &#233; &amp; &lt;tag&gt; &nbsp;x &bogus; \\*not em\\* \\\\ back\n",
    "links and images" => "Text ![alt words](http://x/y.png) [text](http://u \"t\") <http://auto> www.example.com\n",
    "link reference definitions" => "[foo] and [bar]\n\n> [foo]:\n> /url\n\n- [bar]:\n  /u 'title'\n\n[Foo Bar] [baz]\n\n[FOO bar]: /url\n",
    "definitions a table interrupts" => "[Foo]: /url\n[foo] here\n| A |\n|---|\n| [foo] |\n\n[foo] after\n",
    "reference size limit" => (1..60).map { |index| "Para #{index} cites [big] and [small].\n\n" }.join +
      "[big]: https://example.com/#{'x' * 2500}\n[small]: /s\n",
    "footnotes" => "Text[^1] and more[^1].\n\n[^1]: note\n",
    "lettered list" => "a) first\nb) second\n\nA) upper\n",
    "content region" => "# Demo\n\n::: {.component #retry type=\"retry\"}\n\nconst x = 1;\n\n:::\n\nafter\n",
    "line endings" => "line one\r\nline two\r\n\r\n| A |\r\n|---|\r\n| x |\r\n\r\nbare\rcr\n",
    "non-ASCII" => "🌱 café\n\n| Nom | Note |\n| --- | --- |\n| 同 | **same** |\n\n日本語の段落。\n",
  }.freeze

  PREFIXES = [ "", "> ", "  ", "    ", "- ", "1. ", ">> ", "\t" ].freeze

  def corpus
    rng = Random.new(20261216)
    files = Dir[Rails.root.join("{spec/fixtures,engine/db/demo/content}/**/*.md")].sort.to_h { |path| [ File.basename(path), File.read(path) ] }
    fragments = EDGE_CASES.except("reference size limit").values
    fuzz = Array.new(150) do |index|
      doc = Array.new(rng.rand(1..6)) do
        fragment = fragments.sample(random: rng)
        prefix = PREFIXES.sample(random: rng)
        prefix.empty? ? fragment : fragment.lines.map { |line| prefix + line }.join
      end.join(rng.rand < 0.5 ? "\n" : "")
      [ "fuzz #{index}", doc ]
    end
    [ rng, files.merge(EDGE_CASES).merge(fuzz.to_h) ]
  end

  it "reads every range exactly as a whole-document extraction does" do
    rng, docs = corpus
    current = nil
    whole = excerpt_ranges = checked = 0
    mismatches = []
    allow(Coplan::CommentThread).to receive(:strip_markdown).and_wrap_original do |original, source|
      whole += 1 if source.equal?(current)
      original.call(source)
    end

    docs.each do |name, content|
      # Some odd documents fail extraction outright; they did before too.
      expected = begin
        whole_document_text(content)
      rescue StandardError
        next
      end
      reader = nil
      ranges_for(content, rng, 12).each do |range|
        # No work limit, and a fresh reader after each fallback, so a
        # fallback on one range doesn't hide the excerpt path from the next.
        reader ||= described_class.new(content, excerpt_budget: Float::INFINITY)
        current = content
        whole = 0
        actual = reader.at(range)
        current = nil
        whole.zero? ? excerpt_ranges += 1 : reader = nil
        checked += 1
        mismatches << [ name, range, actual, expected.call(range) ] unless actual == expected.call(range)
      end
    end

    expect(mismatches).to be_empty
    # Many ranges must actually take the excerpt path. The corpus is heavy on
    # constructs that fall back, so not most.
    expect(excerpt_ranges).to be > checked / 3
  end

  describe "fallbacks" do
    let(:paragraphs) { (1..20).map { |index| "Paragraph #{index} has plain words.\n" }.join("\n") }

    def whole_extractions(content, range)
      expected = whole_document_text(content).call(range)
      count = 0
      allow(Coplan::CommentThread).to receive(:strip_markdown).and_wrap_original do |original, source|
        count += 1 if source.equal?(content)
        original.call(source)
      end
      expect(described_class.new(content).at(range)).to eq(expected)
      count
    end

    def range_of(content, text)
      start = content.index(text)
      [ start, start + text.length ]
    end

    it "reads a plain paragraph from its excerpt" do
      expect(whole_extractions(paragraphs, range_of(paragraphs, "Paragraph 7 has"))).to eq(0)
    end

    it "reads a table row with its header from an excerpt" do
      table = "| Name | Note |\n|---|---|\n" + (1..30).map { |index| "| row #{index} | note `#{index}\\|x` |\n" }.join
      content = "#{paragraphs}\n#{table}"

      expect(whole_extractions(content, range_of(content, "row 12 | note"))).to eq(0)
    end

    it "keeps unmapped text that follows the range, as the whole document does" do
      content = "#{paragraphs}\n| A | B |\n|---|---|\n| Intro | `a\\|b` |\n| next | row |\n"
      range = range_of(content, "Intro")

      expect(whole_extractions(content, range)).to eq(0)
      expect(described_class.new(content).at(range)).to eq("Intro a|b")
    end

    it "reads a link reference from an excerpt with a copy of its definition" do
      content = "#{paragraphs}\nSee [the guide] here.\n\n#{paragraphs}\n[The  Guide]: https://example.com\n"
      expect(whole_extractions(content, range_of(content, "See [the guide]"))).to eq(0)
      expect(described_class.new(content).at(range_of(content, "See [the guide] here"))).to eq("See the guide here")
    end

    it "extracts the whole document when the excerpt parses a block differently" do
      # Past a total size set by the document, comrak stops resolving
      # references. The excerpt's short copy would still resolve.
      cites = (1..5).map { |index| "Cite #{index} uses [big] here.\n" }.join("\n")
      content = "#{paragraphs}\n#{cites}\n[big]: https://example.com/#{'x' * 30_000}\n"
      expect(whole_extractions(content, range_of(content, "Cite 1 uses [big]"))).to eq(0)
      expect(whole_extractions(content, range_of(content, "Cite 3 uses [big]"))).to eq(1)
    end

    {
      "footnotes" => "Note[^1]\n\n[^1]: text\n",
      "content regions" => "::: {.presentation}\n\n# Slide\n\n:::\n",
      "bare carriage returns" => "the end\r",
    }.each do |label, extra|
      it "extracts the whole document for #{label}" do
        content = "#{paragraphs}\n#{extra}"
        expect(whole_extractions(content, range_of(content, "Paragraph 7 has"))).to eq(1)
      end
    end

    it "extracts the whole document when no mapped character follows the range in the excerpt" do
      expect(whole_extractions(paragraphs, [ paragraphs.length - 5, paragraphs.length ])).to eq(1)
    end

    it "extracts the whole document once excerpts would cost more than half of it" do
      reader = described_class.new(paragraphs)
      allow(Coplan::CommentThread).to receive(:strip_markdown).and_call_original

      (1..19).each { |index| reader.at(range_of(paragraphs, "Paragraph #{index} has")) }

      expect(Coplan::CommentThread).to have_received(:strip_markdown).with(paragraphs).once
    end

    it "leaves extraction errors to the whole-document pass" do
      allow(Coplan::CommentThread).to receive(:strip_markdown).and_wrap_original do |original, source|
        raise ArgumentError, "unreadable" unless source.equal?(paragraphs)

        original.call(source)
      end

      range = range_of(paragraphs, "Paragraph 7 has")
      expect(described_class.new(paragraphs).at(range)).to eq("Paragraph 7 has")
    end
  end
end
