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
  TABLE_COLUMNS = 4
  TABLE_SMALL = 2_000
  TABLE_LARGE = 8_000

  def self.source(paragraphs, unicode: false)
    text = PARAGRAPH * paragraphs
    text[0] = "é" if unicode
    text
  end

  def self.table_source(rows, unicode: false)
    text = "| Name | Owner | State | Notes |\n|---|---|---|---|\n" + ("| item | team | open | **some** `code` |\n" * rows)
    text[2] = "é" if unicode
    text
  end

  def self.source_target_html(text)
    Coplan::Markdown.to_html(text, options: { extension: Coplan::MarkdownHelper::EXTENSION_OPTIONS, render: { sourcepos: true } },
      plugins: { syntax_highlighter: nil })
  end

  # Builds and signs a comment target for every cell, as page rendering does.
  def self.annotate_targets(text, html)
    doc = Coplan::Plans::SourceTargets.new(text).annotate(Nokogiri::HTML.fragment(html))
    doc.css("[data-source-target]").map { |node| JSON.parse(node["data-source-target"]) }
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

  def self.run(large: false, &on_progress)
    report = { status: "running", ruby: RUBY_DESCRIPTION, samples: SAMPLES, extraction: {}, source_targets: {}, rendering: {}, failures: [] }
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

    # Comment targets for every table cell. One accented character once made
    # each cell's character slice scan the document from the start.
    table_cases = { ascii_small: table_source(TABLE_SMALL), ascii_large: table_source(TABLE_LARGE),
                    unicode_small: table_source(TABLE_SMALL, unicode: true), unicode_large: table_source(TABLE_LARGE, unicode: true) }
    table_html = table_cases.transform_values { |text| source_target_html(text) }
    checkpoint.call("source target warmup")
    annotate_targets(table_source(100, unicode: true), source_target_html(table_source(100, unicode: true)))
    target_measurements = Hash.new { |hash, key| hash[key] = [] }
    target_digests = {}
    SAMPLES.times do |iteration|
      table_cases.keys.rotate(iteration).each do |name|
        workload = "source targets #{name} sample #{iteration + 1}/#{SAMPLES}"
        checkpoint.call(workload)
        result, metrics = measure { annotate_targets(table_cases.fetch(name), table_html.fetch(name)) }
        target_measurements[name] << metrics
        # Ranges, labels and text, with the one substituted character normalized.
        normalized = result.map { |target| target.values_at("kind", "start", "end", "label") + [ target.fetch("text").tr("é", "N") ] }
        expected = ((name.end_with?("large") ? TABLE_LARGE : TABLE_SMALL) + 1) * TABLE_COLUMNS
        report[:failures] << "source targets #{name}: #{normalized.length} targets, expected #{expected}" unless normalized.length == expected
        digest = Digest::SHA256.hexdigest(Marshal.dump(normalized))
        report[:failures] << "source targets #{name}: targets changed between samples" if target_digests[name] && target_digests[name] != digest
        target_digests[name] = digest
        result = normalized = nil
        checkpoint.call(workload)
      end
    end
    target_measurements.each do |name, samples|
      report[:source_targets][name] = { characters: table_cases.fetch(name).length, measurements: samples,
        median_cpu_seconds: median(samples.map { |sample| sample.fetch(:cpu_seconds) }),
        median_allocated_objects: median(samples.map { |sample| sample.fetch(:allocated_objects) }),
        targets_sha256: target_digests.fetch(name) }
    end
    %i[small large].each do |size|
      unless target_digests.fetch(:"ascii_#{size}") == target_digests.fetch(:"unicode_#{size}")
        report[:failures] << "source targets #{size}: Unicode changed target ranges, labels or text"
      end
    end
    targets = report.fetch(:source_targets)
    %i[ascii unicode].each do |kind|
      small, big = targets.values_at(:"#{kind}_small", :"#{kind}_large")
      ratio = big.fetch(:median_cpu_seconds) / small.fetch(:median_cpu_seconds)
      report[:failures] << "source targets #{kind}: 4x input used #{ratio.round(2)}x CPU (budget 7x)" if ratio > 7
    end
    penalty = targets.fetch(:unicode_large).fetch(:median_cpu_seconds) / targets.fetch(:ascii_large).fetch(:median_cpu_seconds)
    report[:failures] << "source targets: one Unicode character used #{penalty.round(2)}x ASCII CPU (budget 3x)" if penalty > 3

    # Existing uncached rendering has a known source-position selector cost.
    # Characterize it honestly; do not loosen a passing budget to bless it.
    checkpoint.call("rendering warmup")
    helper = Coplan::ApplicationController.helpers
    helper.render_plan_document(source(10, unicode: true))
    { ascii: false, unicode: true }.each do |name, unicode_source|
      report[:rendering][name] = []
      [ 1_000, 4_000 ].each do |paragraphs|
        workload = "render #{name} #{paragraphs} paragraphs"
        checkpoint.call(workload)
        text = source(paragraphs, unicode: unicode_source)
        html, metrics = measure { helper.render_plan_document(text) }
        report[:rendering][name] << metrics.merge(characters: text.length, html_bytes: html.bytesize)
        checkpoint.call(workload)
      end
    end
    report[:rendering][:status] = "report_only_known_source_position_selector_cost"
    if large
      checkpoint.call("extract multi-million-character document")
      text = source(48_000, unicode: true)
      result, metrics = measure { extract(text) }
      report[:large_document] = metrics.merge(characters: text.length, output_characters: result.first.length)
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
