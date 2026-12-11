require "rails_helper"
require "coplan/performance_document"

RSpec.describe Coplan::PerformanceDocument do
  it "builds a real component region, rather than rendering its JavaScript as prose" do
    source = described_class.source("100kb")
    components = Coplan::ContentRegions::Split.call(source).regions.select { |region| region.kind == :component }
    expect(components.size).to eq(1)
    expect(components.first.source).to include("const records = [", "root.textContent")
    expect(components.first.source.bytesize).to be > 30_000
    expect(described_class.source("100kb")).to eq(source)
  end
end
