require "rails_helper"

RSpec.describe Coplan::Plans::MarkdownTextExtractor do
  # Text, inline code, entities, escapes, authored HTML, a footnote and a
  # fenced block, with non-ASCII characters before and inside each.
  let(:source) do
    <<~MD
      # Café ☀️ plan

      Résumé with `naïve code`, &amp; an \\*escape\\* and 日本語 text.[^note]

      <p>Ünïcode <b>HTML</b> block</p>

      ```
      fenced ✓ code
      ```

      [^note]: Footnote — with an em dash.
    MD
  end

  it "does not map a visible quote to a hidden source after HTML5 table repair" do
    content = '<div><table><tr><td><section data-footnotes="">Hello</section></td></tr><b>Hello</b></table></div>'
    text, positions = described_class.call(content, source_spans: true)
    expect(text.strip).to eq("Hello")
    expect(positions.first(5)).to eq([ -1 ] * 5)
  end

  it "extracts many visible nodes without searching the fragment for each one" do
    content = "<div>#{'<b>雪</b>' * 1000}<section data-footnotes>Hidden</section></div>"
    expect_any_instance_of(Nokogiri::XML::Node).not_to receive(:ancestors).with("section[data-footnotes]")
    text, positions = described_class.call(content, source_spans: true)
    expect(text.strip).to eq("雪" * 1000)
    expect(positions[999]).to eq(content.rindex("雪"))
  end

  it "maps every stripped character of a non-ASCII source to the source character it came from" do
    stripped, positions, spans = described_class.call(source, source_spans: true)

    stripped.each_char.with_index do |char, index|
      first, last = spans[index]
      next if first.negative?

      # A decoded entity, an escape or a footnote number spans its whole source.
      expect(source[first...last]).to eq(char).or(satisfy { |raw| raw.start_with?("&", "\\", "[^") }),
        "#{char.inspect} at #{index} maps to #{source[first...last].inspect}"
      expect(positions[index]).to eq(first) unless source[first...last].start_with?("[^")
    end
    expect(stripped).to include("Café ☀️ plan", "naïve code", "& an *escape*", "日本語", "Ünïcode HTML block", "fenced ✓ code")
  end

  it "gives a non-ASCII source the same spans as the same source spelled in ASCII" do
    ascii = source.tr("éï☀️日本語Ü✓—", "eiSSJJJUvx")
    expect(ascii.length).to eq(source.length)

    _, ascii_positions, ascii_spans = described_class.call(ascii, source_spans: true)
    _, positions, spans = described_class.call(source, source_spans: true)

    expect(positions).to eq(ascii_positions)
    expect(spans).to eq(ascii_spans)
  end

  # A character index into a string with any non-ASCII character makes Ruby
  # scan from the start of the string. Done once per text node, that made a
  # 2.7M-character plan's snapshot take over 30 s in production.
  it "never indexes the source by character once it holds a non-ASCII character" do
    content = ("Résumé paragraph with `code` and &amp; text.[^n]\n\n<p>block</p>\n\n" * 50) + "[^n]: note\n"
    allow(content).to receive(:[]).and_call_original

    described_class.call(content, source_spans: true)

    expect(content).not_to have_received(:[])
  end

  [ "\n", "\r\n" ].each do |newline|
    it "preserves anchors in mixed Unicode, entities and HTML with #{newline.inspect} line endings" do
      markdown = <<~MD.gsub("\n", newline)
        # Café 👩‍💻

        é and 日本語 with `naïve code`, &amp; and &#x1F600; and \\*escaped\\*.[^note]

        <p>Ünicode <b>HTML &amp; emoji 😃</b></p>

        ```
        fenced ✓ code
        ```

        [^note]: Footnote — text.
      MD
      ascii = markdown.each_char.map { |char| char.ascii_only? ? char : "x" }.join
      stripped, positions, spans = described_class.call(markdown, source_spans: true)
      _, ascii_positions, ascii_spans = described_class.call(ascii, source_spans: true)

      expect(stripped).to include("Café 👩‍💻", "é and 日本語", "naïve code", "& and 😀", "*escaped*", "Ünicode HTML & emoji 😃", "fenced ✓ code")
      expect(positions).to eq(ascii_positions)
      expect(spans).to eq(ascii_spans)
      expect(spans.length).to eq(stripped.length)
      stripped.each_char.with_index do |char, index|
        first, last = spans.fetch(index)
        next if first.negative?

        raw = markdown[first...last]
        expect(raw).to eq(char).or(satisfy { |text| text.start_with?("&", "\\", "[^") })
      end
    end
  end
end
