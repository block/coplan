module Coplan
  module Plans
    # DiffToOperations emits disjoint replacements from left to right, with
    # coordinates adjusted for earlier edits. Assemble once, while retaining
    # ApplyOperations' exact operation metadata. General agent edits still use
    # ApplyOperations because a later operation may target earlier new text.
    class AssembleReplacements
      def self.call(content:, operations:)
        return ApplyOperations.call(content: content, operations: operations) unless Documents.native?

        length = content.length
        cursor = delta = 0
        replacements = []
        applied = operations.map do |operation|
          ranges = operation.fetch("_pre_resolved_ranges")
          raise ArgumentError, "Expected one ordered replacement" unless operation["op"] == "replace_exact" && ranges.one?
          first, last = ranges.first
          from, to = first - delta, last - delta
          raise ArgumentError, "Overlapping or invalid replacement" unless from >= cursor && to >= from && to <= length
          text = operation.fetch("new_text")
          replacements << [ from, to, text, operation.fetch("old_text") ]
          cursor = to
          change = text.length - (last - first)
          delta += change
          operation.except("_pre_resolved_ranges").merge("resolved_range" => [ first, last ],
            "new_range" => [ first, first + text.length ], "delta" => change)
        end
        Documents.load_native!
        { content: Coplan::Native.splice(content, replacements), applied: applied }
      end
    end
  end
end
