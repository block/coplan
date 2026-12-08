module Coplan
  class CommentThread < ApplicationRecord
    STATUSES = %w[open resolved].freeze
    OPEN_STATUSES = %w[open].freeze
    CLOSED_STATUSES = %w[resolved].freeze
    MAX_SELECTION_REVISION_DISTANCE = 100

    attr_accessor :anchor_occurrence, :source_token, :anchor_from_rendered_text, :selection_revision

    belongs_to :plan
    belongs_to :plan_version
    belongs_to :created_by_user, class_name: "Coplan::User"
    belongs_to :resolved_by_user, class_name: "Coplan::User", optional: true
    belongs_to :out_of_date_since_version, class_name: "PlanVersion", optional: true
    belongs_to :addressed_in_plan_version, class_name: "PlanVersion", optional: true
    has_many :comments, dependent: :destroy
    has_many :notifications, dependent: :destroy

    def self.ransackable_attributes(_auth_object = nil)
      %w[id plan_id status out_of_date created_at]
    end

    def self.ransackable_associations(_auth_object = nil)
      []
    end

    validates :status, presence: true, inclusion: { in: STATUSES }
    validates :anchor_kind, inclusion: { in: Plans::SourceTargets::KINDS }, allow_nil: true

    # Resolution runs before validation so validation can see its result:
    # a thread whose anchor never resolved renders nowhere — no highlight,
    # no popover, no way to reach it from the page — so it is refused at
    # the door rather than created invisible. Create-only on both: a
    # resolved thread whose content later drifts is the out_of_date flow,
    # not a validity problem.
    before_validation :resolve_anchor_position, on: :create
    validate :anchor_must_resolve, on: :create

    # Closing a thread settles its inbox rows. Every path that resolves it
    # goes through an ordinary status write, so the sweep lives here rather
    # than in the controllers that trigger it.
    after_commit :mark_notifications_read_if_closed, on: :update

    scope :open_threads, -> { where(status: OPEN_STATUSES) }
    scope :current, -> { where(out_of_date: false) }
    scope :active, -> { where(status: OPEN_STATUSES, out_of_date: false) }
    scope :archived, -> { where("status NOT IN (?) OR out_of_date = ?", OPEN_STATUSES, true) }
    # Threads with at least one non-deleted comment. A thread whose only
    # comments have all been soft-deleted is effectively gone — hide it
    # from the doc view rather than leaving a dangling anchor + popover.
    scope :with_kept_comments, -> {
      where(id: Coplan::Comment.kept.select(:comment_thread_id))
    }

    def empty?
      comments.kept.none?
    end

    # Transforms anchor positions through intervening version edits using OT.
    # Threads without positional data (anchor_start/anchor_end/anchor_revision)
    # are marked out-of-date unconditionally — all new threads resolve positions
    # on creation via resolve_anchor_position.
    def self.mark_out_of_date_for_new_version!(new_version)
      threads = where(out_of_date: false).where.not(plan_version_id: new_version.id)
      anchored_threads = threads.select(&:anchored?)

      # Pre-fetch all versions that any thread might need (from the oldest
      # anchor_revision to the new version) in a single query.
      min_anchor_rev = anchored_threads
        .filter_map { |t| t.anchor_revision if t.anchor_start.present? && t.anchor_end.present? && t.anchor_revision.present? }
        .min

      all_versions = if min_anchor_rev
        new_version.plan.plan_versions
          .where("revision > ? AND revision <= ?", min_anchor_rev, new_version.revision)
          .order(revision: :asc)
          .to_a
      else
        []
      end

      source_ranges = if anchored_threads.any? { |thread| thread.anchor_kind.present? }
        Plans::SourceTargets.new(new_version.content_markdown).ranges
      end

      stripped_positions = nil
      source_positions = nil
      visible_text_at = lambda do |range|
        stripped, positions = (stripped_positions ||= strip_markdown(new_version.content_markdown))
        # Synthetic separators map to -1. Drop them once so each comment
        # can find its source bounds without scanning the whole document.
        source_positions ||= positions.each_with_index.filter_map { |position, index| [ position, index ] if position >= 0 }
        from = source_positions.bsearch { |position, _| position >= range[0] }&.last
        to = source_positions.bsearch { |position, _| position >= range[1] }&.last || positions.length
        from ? fold_anchor(stripped[from...to].to_s).strip : ""
      end
      anchored_threads.each do |thread|
        unless thread.anchor_start.present? && thread.anchor_end.present? && thread.anchor_revision.present?
          thread.update_columns(out_of_date: true, out_of_date_since_version_id: new_version.id)
          next
        end

        intervening = all_versions.select { |v| v.revision > thread.anchor_revision && v.revision <= new_version.revision }

        begin
          new_range, touched = Plans::TransformRange.transform_comment_through_versions(
            [ thread.anchor_start, thread.anchor_end ],
            intervening
          )
          if thread.anchor_kind.present? && !source_ranges.include?([ thread.anchor_kind, *new_range ])
            raise Plans::TransformRange::Conflict, "Source element no longer exists"
          end
          new_anchor = if touched && thread.anchor_kind.nil?
            selected = visible_text_at.call(new_range)
            original = fold_anchor(thread.anchor_text).strip
            prefix = 0
            prefix += 1 while prefix < [ selected.length, original.length ].min && selected[prefix] == original[prefix]
            suffix = 0
            suffix += 1 while suffix < [ selected.length, original.length ].min - prefix && selected[-suffix - 1] == original[-suffix - 1]
            insertion_inside = prefix.positive? && suffix.positive? && prefix + suffix == original.length
            deletion_inside = prefix.positive? && suffix.positive? && prefix + suffix == selected.length &&
              selected.length >= [ 3, (original.length * 0.3).ceil ].max
            small_change = prefix + suffix >= original.length - 8
            raise Plans::TransformRange::Conflict if selected.blank? || !(insertion_inside || deletion_inside || small_change)
            selected
          end
          thread.update_columns(
            anchor_start: new_range[0],
            anchor_end: new_range[1],
            anchor_revision: new_version.revision,
            **(new_anchor ? { anchor_text: new_anchor } : {})
          )
        rescue Plans::TransformRange::Conflict
          thread.update_columns(
            out_of_date: true,
            out_of_date_since_version_id: new_version.id
          )
        end
      end

      # An undo can restore the exact quote at its original source range
      # after a previous version marked it out of date. Reattach only at
      # that stored position; searching for matching text elsewhere could
      # move the comment to the wrong passage.
      where(out_of_date: true).each do |thread|
        next if thread.anchor_kind.present?
        next unless thread.anchored? && thread.anchor_start.present? && thread.anchor_end.present?
        next unless visible_text_at.call([ thread.anchor_start, thread.anchor_end ]) == fold_anchor(thread.anchor_text).strip

        thread.update_columns(
          out_of_date: false,
          out_of_date_since_version_id: nil,
          anchor_revision: new_version.revision
        )
      end
    end

    def anchored?
      anchor_kind.present? || anchor_text.present?
    end

    def line_specific?
      start_line.present?
    end

    def line_range_text
      return nil unless line_specific?
      start_line == end_line ? "Line #{start_line}" : "Lines #{start_line}–#{end_line}"
    end

    def anchor_preview(max_length: 80)
      return nil unless anchored?
      anchor_text.length > max_length ? "#{anchor_text[0...max_length]}…" : anchor_text
    end

    def resolve!(user)
      previous_status = status
      update!(status: "resolved", resolved_by_user: user)
      Coplan::Analytics.track(
        "thread_resolved",
        user: user,
        plan_id: plan_id,
        comment_thread_id: id,
        previous_status: previous_status,
        comment_count: comments.count,
        anchored: anchored?
      )
    end

    def reopen!(user)
      update!(status: "open", resolved_by_user: nil)
    end

    def open?
      OPEN_STATUSES.include?(status)
    end

    def closed?
      CLOSED_STATUSES.include?(status)
    end

    def anchor_valid?
      return true unless anchored?
      !out_of_date
    end

    # API callers may quote Markdown source, including formatting or table
    # delimiters. Project that source range through the full document's text
    # map; parsing the quote alone would lose its table or code-block context.
    # Keep the stored quote and offsets intact for API clients and edit tracking.
    def rendered_anchor_text
      return anchor_text if anchor_kind.present? || out_of_date?
      return anchor_text unless anchor_start && anchor_end
      return anchor_text unless plan.current_content.to_s[anchor_start...anchor_end] == anchor_text

      stripped, positions = plan.stripped_content
      first = positions.index { |position| position >= anchor_start && position < anchor_end }
      last = positions.rindex { |position| position >= anchor_start && position < anchor_end }
      # Authored HTML can render text that the Markdown extractor omits.
      # Give the browser the original quote when there is no mapped text.
      first ? stripped[first..last] : anchor_text
    end

    # Returns the 0-based occurrence index of anchor_text in the rendered
    # (stripped) content, computed from anchor_start. The frontend uses this
    # to find the correct occurrence in the rendered DOM text.
    def anchor_occurrence_index
      return nil unless anchored?
      return nil if anchor_kind.present?

      content = plan.current_content
      return nil unless content.present? && rendered_anchor_text.present?

      # When anchor_start is known, count occurrences before it.
      if anchor_start.present?
        # Folded the same way resolution folds it — the two have to agree on
        # what the text looks like or they disagree about which occurrence
        # this is, and the highlight lands on the wrong copy of the phrase.
        stripped, pos_map = self.class.fold_whitespace(*plan.stripped_content)
        # Map raw anchor_start to its position in the stripped string.
        # Use >= to find the closest valid position if anchor_start falls
        # on a stripped formatting character.
        stripped_start = pos_map.index { |raw_idx| raw_idx >= anchor_start }
        return nil if stripped_start.nil?

        ranges = find_all_occurrences(stripped, self.class.fold_anchor(rendered_anchor_text))
        return ranges.index { |s, _| s >= stripped_start } || 0
      end

      # Fallback: anchor_start was never resolved — default to 0 (first occurrence).
      0
    end

    def anchor_context_with_highlight(chars: 100)
      return nil unless anchored? && anchor_start.present?
      return "**#{anchor_context.presence || Plans::SourceTargets::COMPONENT_ANCHOR}**" if anchor_kind == "component"

      content = plan.current_content

      # Outdated ranges belong to their last successfully tracked revision.
      # Showing current source here would hand agents an unrelated neighbor.
      if out_of_date? && anchor_kind.present?
        content = plan.plan_versions.find_by(revision: anchor_revision)&.content_markdown
        return unless content
      end
      return nil unless content.present?
      context_start = [ anchor_start - chars, 0 ].max
      context_end = [ anchor_end + chars, content.length ].min

      before = content[context_start...anchor_start]
      anchor = content[anchor_start...anchor_end]
      after = content[anchor_end...context_end]

      "#{before}**#{anchor}**#{after}"
    end

    def self.strip_markdown(content)
      Plans::MarkdownTextExtractor.call(content, source_spans: true, exclude_images: true).first(2)
    end

    # A browser hands back a selection with every run of whitespace collapsed
    # to a single space: a hard-wrapped paragraph is one flowing line on
    # screen, and the reader swept across it as one. The extractor keeps the
    # source's own newlines, so without this a selection that crosses a
    # wrapped line — reference or not — never resolves.
    def self.fold_anchor(text)
      text.gsub(/\s+/, " ")
    end

    # The same fold over the stripped text, carrying the position map. A run
    # collapses onto its first character, so ranges still land on real source
    # positions.
    def self.fold_whitespace(text, pos_map)
      folded = +""
      map = []
      in_run = false

      text.each_char.with_index do |char, i|
        if char.match?(/\s/)
          next if in_run
          in_run = true
          folded << " "
        else
          in_run = false
          folded << char
        end
        map << pos_map[i]
      end

      [ folded, map ]
    end

    private

    def mark_notifications_read_if_closed
      return unless saved_change_to_status? && closed?

      Notifications::MarkThreadRead.call(comment_thread: self)
    end

    def anchor_must_resolve
      if @selection_changed
        errors.add(:base, :selection_changed, message: I18n.t("coplan.discussions.messages.selection_changed"))
        return
      end
      if source_token.present? && !@source_token_valid
        errors.add(:base, "This source selection is no longer valid. Reopen the latest plan and select the element again; your comment has not been posted.")
        return
      end
      return if anchor_text.blank? || anchor_start.present?

      errors.add(:anchor_text, "doesn't match the plan content — the comment would have nowhere to appear")
    end

    def resolve_anchor_position
      return if source_token.blank? && anchor_text.blank?

      @selection_changed = false
      current_version = plan.current_plan_version
      revision = current_version&.revision
      selected_version = if selection_revision && selection_revision != revision
        raise Plans::TransformRange::Conflict unless revision && (revision - selection_revision).between?(1, MAX_SELECTION_REVISION_DISTANCE)

        plan.plan_versions.find_by(revision: selection_revision)
      else
        current_version
      end
      content = selected_version&.content_markdown.to_s

      resolve_selection_in(content)
      if selected_version != current_version
        rebase_selection(selected_version, current_version)
      end
      self.anchor_revision = revision if anchor_start.present?
    rescue Plans::TransformRange::Conflict
      @selection_changed = true
    end

    def rebase_selection(selected_version, current_version)
      raise Plans::TransformRange::Conflict unless selected_version && current_version && anchor_start.present?

      versions = plan.plan_versions.where(revision: (selected_version.revision + 1)..current_version.revision)
        .select(:id, :revision, :operations_json, :content_sha256)
      previous_version = selected_version
      range = [ anchor_start, anchor_end ]
      versions.find_each(cursor: [ :revision, :id ], batch_size: 8) do |version|
        if version.revision != previous_version.revision + 1 ||
            (version.operations_json.blank? && version.content_sha256 != previous_version.content_sha256)
          raise Plans::TransformRange::Conflict
        end
        Plans::TransformRange.selection_edits(version.operations_json).each do |edit|
          range = Plans::TransformRange.transform(range, edit)
        end
        previous_version = version
      end
      raise Plans::TransformRange::Conflict unless previous_version == current_version

      source = current_version.content_markdown
      if source[range[0]...range[1]] != selected_version.content_markdown[anchor_start...anchor_end]
        raise Plans::TransformRange::Conflict
      end
      if anchor_kind
        raise Plans::TransformRange::Conflict unless Plans::SourceTargets.new(source).ranges.include?([ anchor_kind, *range ])
      elsif anchor_from_rendered_text
        # The same source bytes can become an HTML comment or link destination.
        # Verify this range is still rendered, even when another copy is visible.
        raise Plans::TransformRange::Conflict unless rendered_selection_at?(source, range)
      end

      self.anchor_start, self.anchor_end = range
    end

    def resolve_selection_in(content)
      if source_token.present?
        data = Plans::SourceTargets.resolve(source_token, content)
        @source_token_valid = data.present?
        if data
          self.anchor_start, self.anchor_end = data.values_at("start", "end")
          self.anchor_kind = data["kind"]
          self.anchor_text = anchor_kind == "component" ? Plans::SourceTargets::COMPONENT_ANCHOR : content[anchor_start...anchor_end]
          self.anchor_context = data["label"]
        end
        return
      end
      return unless content.present?

      occurrence = self.anchor_occurrence || 1
      return if occurrence < 1

      # Browser occurrences count rendered text, never hidden notes or link
      # destinations. API callers may still quote exact Markdown source.
      visible_source = ContentRegions::Split.component_mask(content)
      ranges = anchor_from_rendered_text ? [] : find_all_occurrences(visible_source, anchor_text)

      # Browser selections and source quotes without an exact match may span
      # Markdown formatting
      # (e.g. DOM text "Hello me you" vs raw "Hello `me` you", or table
      # cell text without pipe delimiters). Parse the markdown AST to
      # extract plain text with source position mapping.
      ranges = rendered_selection_ranges(content) if ranges.empty?

      if ranges.length >= occurrence
        range = ranges[occurrence - 1]
        # Some authored HTML and escaped table text has no source map. Keep
        # exact, unique source quotes working; repeated quotes stay unpinned
        # rather than guessing which hidden or visible copy was selected.
        if range.nil?
          exact = find_all_occurrences(visible_source, anchor_text)
          range = exact.first if exact.one?
        end
        if range
          self.anchor_start = range[0]
          self.anchor_end = range[1]
        end
      end
    end

    def rendered_selection_at?(content, range)
      ranges = rendered_selection_ranges(content)
      return true if ranges.include?(range)
      return false unless ranges == [ nil ] && find_all_occurrences(ContentRegions::Split.component_mask(content), anchor_text) == [ range ]

      # A unique rendered quote may lack source positions. Check that changing
      # a word at the exact range changes the rendered text, keeping markup intact.
      word = anchor_text.match(/[[:alnum:]]+/)
      return false unless word

      marker = "CoplanSelection#{SecureRandom.hex(12)}"
      probe = content.dup
      probe[(range.first + word.begin(0))...(range.first + word.end(0))] = marker
      rendered, = Plans::MarkdownTextExtractor.call(probe, source_spans: true, exclude_images: true)
      rendered.include?(marker)
    end

    def rendered_selection_ranges(content)
      text, positions, spans = Plans::MarkdownTextExtractor.call(content, source_spans: true, exclude_images: true)
      stripped, pos_map = self.class.fold_whitespace(text, positions)
      # Synthetic separators and citation numbers have no source character.
      # Entity/escape spans do: their final character can consume several.
      ends = spans.each_with_index.map { |span, index| positions[index] >= 0 ? span.last : -1 }
      _, end_map = self.class.fold_whitespace(text, ends)
      # Citation numbers have real spans but no source character. Other
      # unmapped non-whitespace text must not be dropped from a selection.
      unmapped = positions.each_with_index.map { |position, index| position < 0 && spans[index].first < 0 && text[index].match?(/\S/) }
      _, unmapped_map = self.class.fold_whitespace(text, unmapped)
      # Fold the anchor to match: tabs between table cells, and the newlines
      # a hard-wrapped paragraph carries, both reach us as plain spaces.
      normalized_anchor = self.class.fold_anchor(anchor_text)
      stripped_ranges = find_all_occurrences(stripped, normalized_anchor)

      # Mermaid labels line-break on literal <br/> tags, and the browser
      # reads the label back without them — "first<br/>fetching" renders
      # (and gets selected) as "firstfetching". Drop the tags from the
      # search text; the position map keeps pointing at the source.
      if stripped_ranges.empty?
        without_breaks, pos_map = remove_break_tags(stripped, pos_map)
        _, end_map = remove_break_tags(stripped, end_map)
        _, unmapped_map = remove_break_tags(stripped, unmapped_map)
        stripped = without_breaks
        stripped_ranges = find_all_occurrences(stripped, normalized_anchor)
      end

      stripped_ranges.map do |s, e|
        next nil if unmapped_map[s...e].any?
        # Never search beyond this match when the extractor cannot map a
        # construct. Neighboring text is not evidence of this selection.
        raw_start = pos_map[s...e].find { |position| position >= 0 }
        raw_end = end_map[s...e].reverse.find { |position| position >= 0 }
        next nil unless raw_start && raw_end && raw_end > raw_start
        [ raw_start, raw_end ]
      end
    end

    # Removes <br>/<br/> tags from stripped text, carrying the position
    # map along so matches still resolve to raw source positions.
    def remove_break_tags(text, pos_map)
      kept = +""
      map = []
      last = 0
      text.scan(/<br\s*\/?>/i) do
        m = Regexp.last_match
        kept << text[last...m.begin(0)]
        map.concat(pos_map[last...m.begin(0)])
        last = m.end(0)
      end
      kept << text[last..]
      map.concat(pos_map[last..])
      [ kept, map ]
    end

    def find_all_occurrences(text, search)
      ranges = []
      start_pos = 0
      while (idx = text.index(search, start_pos))
        ranges << [ idx, idx + search.length ]
        start_pos = idx + search.length
      end
      ranges
    end
  end
end
