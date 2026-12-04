module Coplan
  module Plans
    # DiffToOperations emits disjoint replacements from left to right, with
    # coordinates adjusted for earlier edits. Assemble once, while retaining
    # ApplyOperations' exact operation metadata. General agent edits still use
    # ApplyOperations because a later operation may target earlier new text.
    class AssembleReplacements
      def self.call(content:, operations:)
        native = Coplan.configuration.document_write_backend != :ruby
        length = content.length
        cursor = delta = 0
        replacements = []
        pieces = []
        applied = operations.map do |operation|
          ranges = operation.fetch("_pre_resolved_ranges")
          raise ArgumentError, "Expected one ordered replacement" unless operation["op"] == "replace_exact" && ranges.one?
          first, last = ranges.first
          from, to = first - delta, last - delta
          raise ArgumentError, "Overlapping or invalid replacement" unless from >= cursor && to >= from && to <= length
          unless native
            raise ArgumentError, "Replacement does not match source" unless content[from...to] == operation.fetch("old_text")
          end
          text = operation.fetch("new_text")
          if native
            replacements << [ from, to, text, operation.fetch("old_text") ]
          else
            pieces << content[cursor...from] << text
          end
          cursor = to
          change = text.length - (last - first)
          delta += change
          operation.except("_pre_resolved_ranges").merge("resolved_range" => [ first, last ],
            "new_range" => [ first, first + text.length ], "delta" => change)
        end
        assembled = if native
          Documents.load_native!
          Coplan::Native.splice(content, replacements)
        else
          pieces << content[cursor..]
          pieces.join
        end
        result = { content: assembled, applied: applied }
        if Coplan.configuration.document_write_backend == :verify
          Documents.compare!(ApplyOperations.call(content:, operations:), result, :operations)
        end
        result
      end
    end
  end
end
