require "rails_helper"

RSpec.describe Coplan::Plans::PrepareReplacement do
  around do |example|
    prepare, backend = Coplan.configuration.prepare_document_writes, Coplan.configuration.document_write_backend
    example.run
  ensure
    Coplan.configuration.prepare_document_writes, Coplan.configuration.document_write_backend = prepare, backend
  end

  it "retains the exact reference operations for generated Unicode edit sequences" do
    begin
      Coplan::Documents.load_native!
    rescue LoadError => error
      raise if ENV["COPLAN_NATIVE_REQUIRED"] == "1"
      skip "Build with bin/build-native: #{error.message}"
    end
    Coplan.configuration.prepare_document_writes = true
    Coplan.configuration.document_write_backend = :verify
    random = Random.new(361)
    100.times do
      before = "# Plan\n\n" + Array.new(25) { [ "雪", "👩‍💻", "é", "repeat", "\n", " ", "&amp;" ].sample(random:) }.join(" ")
      after = before.dup
      5.times do
        start = random.rand(8...after.length)
        after[start, random.rand(0..3)] = [ "new", "é", "", "\n" ].sample(random:)
      end
      %i[line character].each do |granularity|
        operations = Coplan::Plans::DiffToOperations.call(old_content: before, new_content: after, granularity:)
        expected = Coplan::Plans::ApplyOperations.call(content: before, operations:)
        expect(Coplan::Plans::AssembleReplacements.call(content: before, operations:)).to eq(expected)
      end
    end
  end

  it "checks title and version dependencies before reusing prepared work" do
    plan = build(:plan, title: "Plan", current_revision: 1)
    allow(plan).to receive(:current_content).and_return("# Plan\n\nbefore")
    prepared = described_class.call(plan:, content: "# Plan\n\nafter", granularity: :line, input_sources: nil, allow_empty_title: false)
    expect(prepared.matches?(plan)).to be(true)
    plan.title = "Renamed"
    expect(prepared.matches?(plan)).to be(false)
    plan.title = "Plan"
    plan.current_revision = 2
    expect(prepared.matches?(plan)).to be(false)
  end
end
