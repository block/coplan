# Run through bin/performance. Inputs are synthetic: no production documents.
require "digest"
require "json"
require "fileutils"

module LargeDocumentPerformance
  PARAGRAPH = "A paragraph with **bold**, `code` and &amp; escaped \\*text\\*.\n\n".freeze
  PLAIN_PARAGRAPH = "A paragraph with bold, code and & escaped *text*.".freeze
  SAMPLES = 3
  SMALL = 4_000
  LARGE = 16_000
  # Ruby 4 allocates more VM bookkeeping objects during the same DOM work.
  # Main's renderer uses 14.62 objects/character on Ruby 4.0 (12.73 on 3.4);
  # these limits still reject it while allowing the shared DOM pipeline.
  RENDER_ALLOCATION_BUDGET = RUBY_VERSION.to_i >= 4 ? 14 : 12

  def self.source(paragraphs, unicode: false)
    text = PARAGRAPH * paragraphs
    text[0] = "é" if unicode
    text
  end

  def self.median(values)
    values.sort.fetch(values.length / 2)
  end

  def self.measure
    GC.start
    allocations = GC.stat(:total_allocated_objects)
    cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    wall = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = yield
    metrics = {
      cpu_seconds: Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu,
      wall_seconds: Process.clock_gettime(Process::CLOCK_MONOTONIC) - wall,
      allocated_objects: GC.stat(:total_allocated_objects) - allocations
    }
    [ result, metrics ]
  end

  def self.extract(text)
    Coplan::Plans::MarkdownTextExtractor.call(text, source_spans: true)
  end

  def self.table_wrapping(helper)
    block = "<p>Café 雪 👩‍💻 — Preserve every character.</p>" * 10 + "<table><tr><td>東京</td></tr></table>"
    helper.send(:wrap_data_tables, block)
    failures = []
    samples = [ 100, 400 ].map do |count|
      html = block * count
      runs = Array.new(SAMPLES) { measure { helper.send(:wrap_data_tables, html) } }
      output = Nokogiri::HTML::DocumentFragment.parse(runs.last.first)
      if output.css(".data-grid__frame > table").length != count || output.text != Nokogiri::HTML::DocumentFragment.parse(html).text
        failures << "table wrapping changed table count or visible Unicode text"
      end
      { tables: count, median_cpu_seconds: median(runs.map { |_, metrics| metrics.fetch(:cpu_seconds) }) }
    end
    ratio = samples.last.fetch(:median_cpu_seconds) / samples.first.fetch(:median_cpu_seconds)
    failures << "table wrapping: 4x input used #{ratio.round(2)}x CPU (budget 7x)" if ratio > 7
    { samples: samples, failures: failures }
  end

  def self.source_targets
    failures = []
    samples = [ 1_000, 4_000 ].map do |count|
      # One leading non-ASCII character makes repeated full-source character
      # slices scan the prefix again even when all subsequent cells are ASCII.
      source = "é\n\n| Name | Note |\n|---|---|\n" + ("| task | " + "review " * 12 + "|\n") * count
      html = Commonmarker.to_html(source, options: { render: { sourcepos: true } }, plugins: { syntax_highlighter: nil })
      runs = Array.new(SAMPLES) do
        doc = Nokogiri::HTML.fragment(html)
        measure { Coplan::Plans::SourceTargets.new(source).annotate(doc) }
      end
      targets = runs.last.first.css("[data-source-target]").map { |node| JSON.parse(node["data-source-target"]) }
      exact = targets.length == (count + 1) * 2 && targets.all? do |target|
        target["text"] == source[target["start"]...target["end"]] &&
          Coplan::Plans::SourceTargets.resolve(target["token"], source)&.slice("start", "end") == target.slice("start", "end")
      end
      failures << "source targets lost cells, Unicode ranges, or valid signatures" unless exact
      { rows: count, median_cpu_seconds: median(runs.map { |_, metrics| metrics.fetch(:cpu_seconds) }) }
    end
    ratio = samples.last.fetch(:median_cpu_seconds) / samples.first.fetch(:median_cpu_seconds)
    failures << "source targets: 4x input used #{ratio.round(2)}x CPU (budget 7x)" if ratio > 7
    { samples: samples, failures: failures }
  end

  def self.run(large: false, &on_progress)
    report = { status: "running", ruby: RUBY_DESCRIPTION, samples: SAMPLES, extraction: {}, rendering: {}, failures: [] }
    checkpoint = lambda do |workload|
      report[:current_workload] = workload
      on_progress&.call(report)
    end
    cases = { ascii_small: source(SMALL), ascii_large: source(LARGE),
              unicode_small: source(SMALL, unicode: true), unicode_large: source(LARGE, unicode: true) }
    expected_text = cases.transform_values { |text| Array.new(text.length / PARAGRAPH.length, PLAIN_PARAGRAPH).join("\n") }
    checkpoint.call("extractor warmup")
    extract(source(100, unicode: true)) # Warm parser and lazy constants outside measurements.
    measurements = Hash.new { |hash, key| hash[key] = [] }
    cases.each do |name, text|
      report[:extraction][name] = { characters: text.length, measurements: measurements[name] }
    end
    digests = {}
    SAMPLES.times do |iteration|
      # Alternate order so one case is not always measured after the others.
      cases.keys.rotate(iteration).each do |name|
        workload = "extract #{name} sample #{iteration + 1}/#{SAMPLES}"
        checkpoint.call(workload)
        result, metrics = measure { extract(cases.fetch(name)) }
        measurements[name] << metrics
        # Normalize the one substituted character, preserving character offsets.
        # Include positions AND source spans: fast but incorrect anchors must fail.
        normalized = [ result[0].sub(/\Aé/, "A"), result[1], result[2] ]
        unless normalized[0] == expected_text.fetch(name) && result[1].length == result[0].length && result[2].length == result[0].length
          report[:failures] << "#{name}: extraction lost text or character mappings"
        end
        digest = Digest::SHA256.hexdigest(Marshal.dump(normalized))
        report[:failures] << "#{name}: extraction changed between samples" if digests[name] && digests[name] != digest
        digests[name] = digest
        result = normalized = nil
        checkpoint.call(workload)
      end
    end
    measurements.each do |name, samples|
      report[:extraction][name] = { characters: cases.fetch(name).length, measurements: samples,
        median_cpu_seconds: median(samples.map { |sample| sample.fetch(:cpu_seconds) }),
        median_allocated_objects: median(samples.map { |sample| sample.fetch(:allocated_objects) }),
        text_positions_spans_sha256: digests.fetch(name) }
    end

    %i[small large].each do |size|
      unless digests.fetch(:"ascii_#{size}") == digests.fetch(:"unicode_#{size}")
        report[:failures] << "#{size}: Unicode changed normalized text, positions or spans"
      end
    end
    extraction = report.fetch(:extraction)
    # A 4x input should cost approximately 4x. Seven allows GC/runtime noise
    # but rejects the old quadratic Unicode path (roughly 12-16x).
    %i[ascii unicode].each do |kind|
      small, big = extraction.values_at(:"#{kind}_small", :"#{kind}_large")
      ratio = big.fetch(:median_cpu_seconds) / small.fetch(:median_cpu_seconds)
      report[:failures] << "#{kind}: 4x input used #{ratio.round(2)}x CPU (budget 7x)" if ratio > 7
      allocation_ratio = big.fetch(:median_allocated_objects).to_f / small.fetch(:median_allocated_objects)
      report[:failures] << "#{kind}: 4x input allocated #{allocation_ratio.round(2)}x objects (budget 5x)" if allocation_ratio > 5
    end
    unicode = extraction.fetch(:unicode_large)
    ascii = extraction.fetch(:ascii_large)
    penalty = unicode.fetch(:median_cpu_seconds) / ascii.fetch(:median_cpu_seconds)
    report[:failures] << "one Unicode character used #{penalty.round(2)}x ASCII CPU (budget 3x)" if penalty > 3
    extraction.each do |name, sample|
      per_character = sample.fetch(:median_allocated_objects).to_f / sample.fetch(:characters)
      report[:failures] << "#{name}: #{per_character.round(2)} objects per character (budget 20)" if per_character > 20
    end

    # The shared DOM pipeline removes repeated parsing and the quadratic
    # source-position selector. Keep the budget below the reference renderer
    # on each supported Ruby runtime, not just below the current measurement.
    checkpoint.call("rendering warmup")
    helper = Coplan::ApplicationController.helpers
    helper.render_plan_document(source(10, unicode: true))
    { ascii: false, unicode: true }.each do |name, unicode_source|
      report[:rendering][name] = []
      [ 1_000, 4_000 ].each do |paragraphs|
        workload = "render #{name} #{paragraphs} paragraphs"
        checkpoint.call(workload)
        text = source(paragraphs, unicode: unicode_source)
        samples = Array.new(SAMPLES) { measure { helper.render_plan_document(text) } }
        metrics = {
          cpu_seconds: median(samples.map { |_, m| m.fetch(:cpu_seconds) }),
          allocated_objects: median(samples.map { |_, m| m.fetch(:allocated_objects) })
        }
        report[:rendering][name] << metrics.merge(characters: text.length, html_bytes: samples.last.first.bytesize)
        per_character = metrics.fetch(:allocated_objects).to_f / text.length
        report[:failures] << "render #{name}: #{per_character.round(2)} objects per character (budget #{RENDER_ALLOCATION_BUDGET})" if per_character > RENDER_ALLOCATION_BUDGET
        checkpoint.call(workload)
      end
    end
    %i[ascii unicode].each do |name|
      small, big = report[:rendering].fetch(name)
      ratio = big.fetch(:cpu_seconds) / small.fetch(:cpu_seconds)
      report[:failures] << "render #{name}: 4x input used #{ratio.round(2)}x CPU (budget 7x)" if ratio > 7
    end
    report[:rendering][:status] = "gated"
    report[:rendering][:allocation_budget] = RENDER_ALLOCATION_BUDGET
    checkpoint.call("table wrapping scaling")
    report[:table_wrapping] = table_wrapping(helper)
    report[:failures].concat(report[:table_wrapping].fetch(:failures))
    checkpoint.call("source target scaling")
    report[:source_targets] = source_targets
    report[:failures].concat(report[:source_targets].fetch(:failures))
    if large
      checkpoint.call("extract multi-million-character document")
      text = source(48_000, unicode: true)
      result, metrics = measure { extract(text) }
      report[:large_document] = metrics.merge(characters: text.length, output_characters: result.first.length)
    end
    # Sparse edits must retain exact OT metadata while avoiding a full string
    # copy for every operation. Both algorithms use the same resolved ranges.
    checkpoint.call("sparse Unicode replacements")
    before = source(LARGE, unicode: true)
    operations = 200.times.map do |i|
      position = i * 5_000
      { "op" => "replace_exact", "old_text" => before[position, 1], "new_text" => "雪",
        "_pre_resolved_ranges" => [ [ position, position + 1 ] ] }
    end
    reference, old_metrics = measure { Coplan::Plans::ApplyOperations.call(content: before, operations:) }
    assembled, metrics = measure { Coplan::Plans::AssembleReplacements.call(content: before, operations:) }
    report[:edits] = { reference: old_metrics, prepared: metrics, operations: operations.length, characters: before.length }
    report[:failures] << "sparse edits changed saved text or operation metadata" unless assembled == reference
    if Coplan.configuration.document_write_backend == :native
      ratio = metrics.fetch(:cpu_seconds) / old_metrics.fetch(:cpu_seconds)
      report[:failures] << "native assembly used #{ratio.round(2)}x reference CPU (budget 0.5x)" if ratio > 0.5
    end
    # Linux high-water RSS includes boot, all workloads and digest validation.
    # It is a diagnostic, not a per-request memory budget or a CI assertion.
    status = File.read("/proc/self/status") if File.exist?("/proc/self/status")
    report[:process_peak_rss_bytes] = status&.match(/^VmHWM:\s+(\d+) kB/)&.captures&.first&.to_i&.*(1024)
    report[:status] = report[:failures].empty? ? "passed" : "failed"
    checkpoint.call("complete")
    report
  end
end
