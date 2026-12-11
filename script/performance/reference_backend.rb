# Benchmark-only oracle. This file is outside the engine gem and cannot change
# a host's runtime configuration. Production always uses the Rust pipeline.
module DocumentBenchmarkReference
  module_function

  def install!(backend)
    return if backend.to_sym == :native
    const_set(:ACTIVE, true)
    verify = backend.to_sym == :verify
    Coplan::Documents.singleton_class.prepend(Module.new do
      define_method(:index) do |content, cache: true, **options|
        expected = Coplan::Documents::ReferenceIndex.new(Coplan::Plans::MarkdownTextExtractor.new(content, **options).call)
        next expected unless verify
        actual = super(content, cache: cache, **options)
        Coplan::Documents.compare!([ expected.text, expected.positions ], [ actual.text, actual.positions ], :index)
        Coplan::Documents.compare!(expected.spans, actual.spans, :spans) if options[:source_spans]
        actual
      end
      define_method(:to_html) do |source, **options|
        expected = Commonmarker.to_html(source, **options)
        next expected unless verify
        actual = super(source, **options)
        Coplan::Documents.compare!(expected, actual, :html)
        actual
      end
    end)
    Coplan::Plans::AssembleReplacements.singleton_class.prepend(Module.new do
      define_method(:call) do |content:, operations:|
        expected = Coplan::Plans::ApplyOperations.call(content: content, operations: operations)
        next expected unless verify
        actual = super(content: content, operations: operations)
        Coplan::Documents.compare!(expected, actual, :operations)
        actual
      end
    end)
  end
end
