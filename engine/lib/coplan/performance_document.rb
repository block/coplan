module Coplan
  # Shared synthetic input for the demo library and request benchmarks.
  # No network requests, timers, or costly animation in the component.
  module PerformanceDocument
    SIZES = { "100kb" => 100_000, "1mb" => 1_000_000, "3mb" => 3_000_000 }.freeze
    ANCHORS = [ "Start checkpoint: Café 日本語 👩‍💻 é", "Middle checkpoint: مرحبا 雪", "End checkpoint: résumé 🚀" ].freeze

    def self.source(size)
      bytes = SIZES.fetch(size)
      intro = File.read(File.expand_path("../../db/demo/content/performance-document.md", __dir__))
      text = +"# Large document — #{size}\n\n#{intro}\n\nEdit near start: ready.\n\n#{ANCHORS.first}\n\n"
      section_budget = bytes / 48
      24.times do |section|
        text << "## Section #{section + 1}: delivery review\n\n"
        paragraph = 0
        section_start = text.bytesize
        while text.bytesize - section_start < section_budget
          paragraph += 1
          text << "Review #{section + 1}.#{paragraph}: Café 日本語 👩‍💻 é — preserve this exact wording. " \
            "The receipt remains **durable** when a reader reconnects. Repeated phrase: ready for review. " \
            "Use `request_id` to trace a save; retries must preserve authorship and comment positions.\n\n"
        end
        text << "| Region | State |\n| --- | --- |\n| 東京 | Ready |\n| Montréal | Ready |\n\n"
        text << "Edit near middle: ready.\n\n#{ANCHORS[1]}\n\n" if section == 11
      end
      text << "## Component source\n\nThis component counts a static review dataset. It does not animate or contact a server.\n\n"
      text << "::: {.component title=\"Review dataset\"}\n\nconst records = [\n"
      row = 0
      while text.bytesize < bytes - 300
        text << "  {id: #{row}, region: '東京', note: 'Café 👩‍💻 — retain receipt and exact Unicode source'},\n"
        row += 1
      end
      text << "];\nroot.textContent = `${records.length} review records loaded`;\n:::\n\n## Final checkpoint\n\nEdit near end: ready.\n\n#{ANCHORS.last}\n"
      text
    end
  end
end
