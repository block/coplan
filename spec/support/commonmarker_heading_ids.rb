RSpec.shared_context "Commonmarker heading slug IDs" do
  before do
    # Commonmarker 2.9 moved the slug ID from the self-link to the heading.
    # Exercise that output after the selected backend renders real Markdown.
    # A reference-only stub would deliberately cause a native parity failure.
    allow(Coplan::Documents).to receive(:to_html).and_wrap_original do |render, *args, **options|
      html = render.call(*args, **options)
      doc = Nokogiri::HTML.fragment(html)
      anchors = doc.css("a.anchor[id]").select do |anchor|
        anchor.parent.name.match?(/\Ah[1-6]\z/) && !anchor.parent.key?("id")
      end
      next html if anchors.empty?

      anchors.each do |anchor|
        anchor.parent["id"] = anchor.remove_attribute("id").value
      end
      doc.to_html
    end
  end
end

RSpec.configure do |config|
  config.include_context "Commonmarker heading slug IDs", :heading_slug_ids
end
