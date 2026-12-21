require "json"

module Coplan
  # Rust handles parsing and indexing. Ruby retains sanitization and the
  # compatibility mapping for document constructs not represented by Comrak.
  module Documents
    class ParityError < StandardError; end
    COMMONMARKER_VERSION = "2.10.1".freeze

    module_function

    def native?
      return false if ENV["COPLAN_DOCUMENTS_RUBY_ONLY"] == "1"

      return Current.document_processor == :native if Current.document_processor

      Coplan.configuration.document_processor.nil?
    end

    def renderer_cache_key
      [ native? ? "native" : "ruby", COMMONMARKER_VERSION ]
    end

    def for_plan(plan, operation)
      policy = Coplan.configuration.document_processor
      return yield unless policy
      return Current.set(document_processor: :ruby) { yield } if ENV["COPLAN_DOCUMENTS_RUBY_ONLY"] == "1"

      processor = begin
        policy.call(plan, operation) == :native ? :native : :ruby
      rescue StandardError => error
        ActiveSupport::Notifications.instrument("policy_error.documents.coplan", error: error.class.name)
        :ruby
      end
      ActiveSupport::Notifications.instrument("process.documents.coplan", processor:, operation:) do
        Current.set(document_processor: processor) { yield }
      end
    end

    def load_native!
      unless Commonmarker::VERSION == COMMONMARKER_VERSION
        raise LoadError, "Native document parser requires Commonmarker #{COMMONMARKER_VERSION}; run compatibility tests before upgrading"
      end
      require "coplan/native/coplan_document"
    end

    # The snapshot query needs a position lookup, not one Ruby object for
    # every character. Keep the compact index behind the same small interface.
    class ReferenceIndex
      attr_reader :text, :positions, :spans

      def initialize(result)
        @text, @positions, @spans = result
      end

      def output_at_or_after(source)
        positions.index { |position| position && position >= source }
      end

      def occurrence(source, quote)
        first = output_at_or_after(source)
        return if first.nil?
        ordinal = cursor = 0
        while (position = text.index(quote, cursor))
          return ordinal if position >= first
          cursor = position + quote.length
          ordinal += 1
        end
        0
      end
    end

    class NativeIndex
      attr_reader :text
      delegate :html, :positions, :spans, to: :@document

      def initialize(document)
        @document = document
        @text = document.text.freeze
      end

      def output_at_or_after(source)
        actual = @document.output_at_or_after(source)
        actual
      end

      def occurrence(source, quote)
        actual = @document.occurrence(source, quote)
        actual
      end
    end

    def extract(content, **options)
      document = index(content, cache: false, **options)
      result = [ document.text.dup, document.positions ]
      result << document.spans if options[:source_spans]
      result
    end

    def index(content, cache: true, exclude_nonprose: false, source_spans: false, exclude_images: false)
      options = { exclude_nonprose:, source_spans:, exclude_images: }
      reference = -> { Plans::MarkdownTextExtractor.new(content, **options).call }

      return ReferenceIndex.new(reference.call) unless native?

      load_native!
      # Derived data only: no user permissions, unread state, or component
      # runtime state. Changing the parser or mapping rules invalidates it.
      persist = cache && !Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
      key = [ "coplan/documents/index-v5", Coplan::VERSION, COMMONMARKER_VERSION, Digest::SHA256.hexdigest(JSON.generate(render_configuration)), Digest::SHA256.hexdigest(content), options.values ]
      cached = Rails.cache.read(key) if persist
      document = begin
        Native.restore(cached) if cached.is_a?(String)
      rescue ArgumentError
        ActiveSupport::Notifications.instrument("fallback.documents.coplan", reason: "invalid_cached_index")
        nil
      end
      unless document
        source = ContentRegions::Split.region_source?(content.to_s) ? ContentRegions::Split.call(content).canonical_source : content
        normalized, = Markdown.normalize(source, options: { extension: MarkdownHelper::EXTENSION_OPTIONS })
        excluded_lines = if exclude_nonprose && source.include?(ContentRegions::Iframe::PREFIX)
          source.lines.each_with_index.filter_map { |line, index| index + 1 if ContentRegions::Iframe.call(line.chomp) }
        else
          []
        end
        request = options.merge(excluded_lines:, html: cache, markdown: render_configuration)
        document = Native.compile(source, normalized, JSON.generate(request))
        Rails.cache.write(key, document.dump, expires_in: 7.days) if persist
      end
      NativeIndex.new(document)
    rescue NotImplementedError => error
      raise unless %w[html_source_spans nesting_depth unmapped_source_position source_line source_start code_start].include?(error.message)

      # Only explicit unsupported document features use the reference. Parser
      # defects and parity failures must never be hidden behind a fallback.
      ActiveSupport::Notifications.instrument("fallback.documents.coplan", reason: error.message)
      return yield if block_given?

      ReferenceIndex.new(reference.call)
    end

    def to_html(source, **options)
      reference = -> { Commonmarker.to_html(source, **options) }
      plugins = Commonmarker::Config.process_plugins(options.fetch(:plugins, Commonmarker::Config::PLUGINS))
      return reference.call if plugins[:syntax_highlighter] || !native?

      load_native!
      markdown = Commonmarker::Config.process_options(options[:options] || {})
      if source.bytesize >= 4.kilobytes && markdown == render_configuration && !ContentRegions::Split.region_source?(source)
        # Normal document reads and snapshots share one prepared artifact:
        # Comrak renders and indexes the same tree before it is discarded.
        # Rendering alone needs no character map on the reference path.
        document = index(source, source_spans: true, exclude_images: true) { return reference.call }
        result = document.html
      else
        request = { extract: false, html: true, markdown: markdown }
        result = Native.compile(source, source, JSON.generate(request)).html
      end
      result
    end

    def render_configuration
      Commonmarker::Config.process_options(extension: MarkdownHelper::EXTENSION_OPTIONS,
        render: { unsafe: true, sourcepos: true })
    end

    def compare!(expected, actual, operation)
      if operation == :html
        expected = canonical_html(expected)
        actual = canonical_html(actual)
      end
      return if expected == actual

      raise ParityError, "Native #{operation} differs from the reference implementation"
    end

    # Comrak uses randomized HashMaps for pre/code attributes, even between
    # two calls to the reference renderer. Ignore only that attribute order;
    # preserve text, whitespace, escaping, and every attribute value exactly.
    def canonical_html(html)
      html.gsub(/<(pre|code)((?: [\w-]+="[^"]*")*)>/) do
        tag, attributes = Regexp.last_match.captures
        "<#{tag}#{attributes.scan(/ [\w-]+="[^"]*"/).sort.join}>"
      end
    end
  end
end
