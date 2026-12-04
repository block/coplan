require "rails_helper"

RSpec.describe "Document rendering compatibility", type: :helper do
  include Coplan::MarkdownHelper

  corpus = JSON.parse(File.read(Rails.root.join("spec/fixtures/documents/rendering.json")))
  corpus.fetch("cases").each_with_index do |sample, index|
    it "preserves reference rendering #{index}" do
      options = sample.fetch("options").symbolize_keys
      options[:footnotes] = options.fetch(:footnotes).to_sym
      actual = render_markdown(sample.fetch("source"), **options)
      expect(Coplan::Documents.canonical_html(actual)).to eq(sample.fetch("html"))
    end
  end
end
