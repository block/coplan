module Coplan
  module Plans
    # The text a reader sees at a source range, as comment re-anchoring
    # compares it. It runs from the first mapped character at or after the
    # range start up to the first mapped character at or after the range end.
    # Whitespace is folded.
    #
    # Extracting a whole plan takes a quarter of a second or more, and
    # re-anchoring runs inside the plan lock. So each range is read from an
    # excerpt first: the top-level blocks around it, extracted on their own.
    # A table body row is read with its table's header and delimiter rows,
    # which set its columns. The excerpt is used only when it parses every
    # block from the range start to the end of its text exactly as the whole
    # document does, since the extractor's text for a block depends only on
    # how the block parsed. This assumes the extractor maps a block's text
    # only to that block's own source lines. Otherwise the whole document is
    # extracted, exactly as before.
    class VisibleRangeText
      OPTIONS = { extension: MarkdownHelper::EXTENSION_OPTIONS }.freeze

      # Anything that could be a link reference definition: a bracketed label
      # and a colon at the start of a line (after any quote, list or indent
      # prefix), then a destination that ends its line or is followed by a
      # title. Broader than the grammar; parse checks catch the rest.
      LINK_DEFINITION = /
        ^(?:[ \t>]|(?:[-+*]|\d{1,9}[.)])[ \t])*
        \[((?:[^\[\]\\]|\\.)*)\]:
        [ \t]*(?:\r?\n[ \t>]*)?
        (?:<[^>\n]*>|\S+)
        [ \t]*(?:$|["'(])
      /xm
      BRACKETED = /\[((?:[^\[\]\\]|\\.)*)\]/m

      # Labels match case-insensitively with whitespace collapsed. Dropping
      # whitespace, quote markers and escapes as well can only add matches.
      def self.label_key(label)
        label.downcase(:fold).delete(" \t\n\r\f\v>\\\\")
      end

      def initialize(content, excerpt_budget: content.to_s.length / 2)
        @content = content.to_s
        @excerpts = {}
        # Overlapping excerpts can add up to more work than one whole pass.
        @excerpt_budget = excerpt_budget
      end

      def at(range)
        start, finish = range
        text, mapped = excerpt(start, finish) || whole
        from = mapped.bsearch { |position, _| position >= start }&.last
        to = mapped.bsearch { |position, _| position >= finish }&.last || text.length
        from ? CommentThread.fold_anchor(text[from...to].to_s).strip : ""
      end

      private

      # [text, [[source position, text index], ...]] for mapped characters.
      # Synthetic separators map to -1, and the block returns nil for text
      # that is not in the document; dropping both lets each range find its
      # bounds by binary search.
      def mapped_pairs(text, positions)
        pairs = positions.each_with_index.filter_map do |position, index|
          source = yield(position) if position >= 0
          [ source, index ] if source
        end
        [ text, pairs ]
      end

      def whole
        @whole ||= mapped_pairs(*CommentThread.strip_markdown(@content)) { |position| position }
      end

      def excerpt(start, finish)
        return if @whole || !segments
        # Unusual ranges keep the original lookup.
        return unless start.is_a?(Integer) && finish.is_a?(Integer) && start >= 0 && start <= finish && finish <= @content.length

        # Earlier segments lie on earlier lines, so all their characters map
        # before the range start. One more segment after the range end, so
        # the first mapped character after it usually falls inside.
        first = segment_at(start)
        last = [ segment_at(finish) + 1, segments.length - 1 ].min
        found = @excerpts.fetch([ first, last ]) { @excerpts[[ first, last ]] = extract(first, last) }
        return unless found

        text, mapped, blocks, line_map = found
        # Unmapped text after the range belongs to it up to the next mapped
        # character. If that character is outside the excerpt, the text could
        # continue past it.
        stop = mapped.bsearch { |position, _| position >= finish }
        return unless stop
        # Binary search finds the first character past a bound only when no
        # character before it is past the bound too. The extractor can map a
        # line break after the text that follows it.
        ordered = [ start, finish ].all? do |bound|
          mapped.each_cons(2).none? { |(position, _), (following, _)| position >= bound && following < bound }
        end
        return unless ordered

        verified = (first..segment_at(stop.first)).all? do |index|
          block = segments[index].last
          same_parse?(block, blocks[block.source_position[:start_line]], line_map)
        end
        [ text, mapped ] if verified
      end

      # [text, mapped, {document line => block or row}, excerpt line to document line]
      def extract(first, last)
        start_line, header = segments[first]
        body = @content[line_offset(start_line)...segment_end(last)]
        head = header ? @content[line_offset(header.first)...line_offset(header.last + 1)] : ""
        return if (@excerpt_budget -= head.length + body.length).negative?

        definitions = definition_copies(head + body)
        source = definitions + head + body
        skipped = definitions.count("\n")
        header_lines = header ? header.last - header.first + 1 : 0
        line_map = lambda do |line|
          if line <= skipped then nil
          elsif line <= skipped + header_lines then header.first + line - skipped - 1
          else start_line + line - skipped - header_lines - 1
          end
        end
        text, mapped = mapped_pairs(*CommentThread.strip_markdown(source)) do |position|
          position -= definitions.length
          if position.negative? then nil
          elsif position < head.length then position + line_offset(header.first)
          else position - head.length + line_offset(start_line)
          end
        end
        [ text, mapped, blocks_by_line(Coplan::Markdown.parse(source, options: OPTIONS), line_map), line_map ]
      rescue StandardError
        # Leave errors to the whole-document pass, which raised them before.
        nil
      end

      # A definition elsewhere in the document can turn `[label]` into link
      # text. Copies of every definition the excerpt might use go in front of
      # it. Definitions produce no text and the blank line ends them. Whether
      # the copies resolve exactly as the originals do is left to the parse
      # check.
      def definition_copies(source)
        keys = source.scan(BRACKETED).to_set { |(label)| self.class.label_key(label) }
        copies = @labels.select do |label|
          key = self.class.label_key(label)
          !key.empty? && keys.include?(key) && !label.match?(/[\r\n]/)
        end
        copies.empty? ? "" : "#{copies.map { |label| "[#{label}]: x\n" }.join}\n"
      end

      # Top-level blocks by document start line, with each table's rows in
      # place of the table.
      def blocks_by_line(doc, line_map)
        doc.each_with_object({}) do |node, blocks|
          if node.type == :table
            node.each { |row| blocks[line_map.call(row.source_position[:start_line])] = row }
          else
            blocks[line_map.call(node.source_position[:start_line])] = node
          end
        end
      end

      # Same node types, literal text, fence info and source positions, all
      # the way down. The extractor reads nothing else from a block.
      def same_parse?(node, copy, line_map)
        return false unless copy && node.type == copy.type

        position = node.source_position
        other = copy.source_position
        return false unless position[:start_line] == line_map.call(other[:start_line]) && position[:end_line] == line_map.call(other[:end_line]) &&
          position[:start_column] == other[:start_column] && position[:end_column] == other[:end_column] &&
          literal(node) == literal(copy)

        children = node.to_a
        copies = copy.to_a
        children.length == copies.length && children.zip(copies).all? { |child, child_copy| same_parse?(child, child_copy, line_map) }
      end

      # The literal content the extractor reads from a node. It reads raw
      # HTML from the source by position, and other nodes add no text.
      def literal(node)
        case node.type
        when :code_block then [ node.string_content, node.fence_info ]
        when :text, :code then node.string_content
        end
      end

      # [[start line, header lines or nil, block], ...] in document order,
      # or nil when excerpts are unsafe for this document. A segment is a
      # top-level block or a table row; a table's segment is its header row.
      # It runs until the next segment starts, because a paragraph of only
      # link definitions leaves no node and blank lines belong to no block.
      def segments
        return @segments if defined?(@segments)

        @segments = nil
        # Footnotes are numbered in document order by the extractor itself.
        return if @content.include?("[^")
        # The extractor reads canonical region source, not the stored text.
        return if ContentRegions::Split.region_source?(@content)
        # comrak ends a line at a bare CR; String#lines does not.
        return if @content.match?(/\r(?!\n)/)

        @labels = @content.scan(LINK_DEFINITION).map(&:first).uniq
        @line_offsets = [ 0 ]
        @content.each_line { |line| @line_offsets << @line_offsets.last + line.length }
        list = []
        Coplan::Markdown.parse(@content, options: OPTIONS).each do |node|
          rows = node.type == :table ? node.to_a : [ node ]
          header_line = rows.first.source_position[:start_line]
          rows.each_with_index do |row, index|
            line = row.source_position[:start_line]
            return unless line.between?(1, @line_offsets.length - 1) && (list.empty? || line > list.last.first)

            # A body row is read after its table's header and delimiter rows.
            list << [ line, (index.positive? ? [ header_line, header_line + 1 ] : nil), row ]
          end
        end
        return if list.empty?

        # Leading blank lines belong to the first segment.
        list[0][0] = 1
        @segments = list
      end

      def segment_at(position)
        line = @line_offsets.bsearch_index { |offset| offset > position } || @line_offsets.length
        (segments.bsearch_index { |start, _| start > line } || segments.length) - 1
      end

      def segment_end(index)
        index + 1 < segments.length ? line_offset(segments[index + 1].first) : @content.length
      end

      def line_offset(line)
        @line_offsets[line - 1]
      end
    end
  end
end
