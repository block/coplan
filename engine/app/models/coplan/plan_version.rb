module Coplan
  class PlanVersion < ApplicationRecord
    attr_readonly :id, :plan_id, :revision, :content_markdown, :content_sha256, :component_catalog

    attr_accessor :edit_lease_token, :input_sources, :writing_identity, :allow_empty_title

    before_create :enforce_edit_lease
    before_create :pin_component_catalog
    before_create :capture_writing_provenance
    after_create :cache_writing_provenance_summary

    ACTOR_TYPES = %w[human local_agent cloud_persona system].freeze

    belongs_to :plan
    belongs_to :actor_user, class_name: "Coplan::User", foreign_key: "actor_id", optional: true
    belongs_to :api_token, class_name: "Coplan::ApiToken", optional: true
    has_many :comment_threads, dependent: :nullify

    def self.ransackable_attributes(_auth_object = nil)
      %w[id plan_id revision actor_type actor_id created_at]
    end

    def self.ransackable_associations(_auth_object = nil)
      []
    end

    # has_attribute? guard: list pages load lean stubs (id + sha only) via
    # Plan#current_version_stub, which never select this column.
    after_initialize { self.operations_json ||= [] if has_attribute?(:operations_json) }

    validates :revision, presence: true, uniqueness: { scope: :plan_id }
    validates :content_markdown, presence: true
    validates :content_sha256, presence: true
    validates :actor_type, presence: true, inclusion: { in: ACTOR_TYPES }
    # Same cap as Comment#agent_name — the two render through the same
    # "Agent (via User)" convention.
    validates :agent_name, length: { maximum: 20 }, allow_nil: true

    before_validation :compute_sha256, if: -> { content_markdown.present? && content_sha256.blank? }

    validate :content_hash_matches, on: :create

    def verified_content!
      unless Digest::SHA256.hexdigest(content_markdown.to_s) == content_sha256
        errors.add(:content_sha256, "does not match the stored Markdown bytes")
        raise ActiveRecord::RecordInvalid, self
      end
      content_markdown
    end

    # Marker so a mixed history feed (PlanVersion + PlanEvent) can render each
    # item appropriately without introspecting class names.
    def history_kind
      :version
    end

    def history_line_changes(previous_version: nil)
      return [ content_markdown.each_line.count, 0 ] if revision == 1

      diff = diff_unified
      if diff.blank?
        return unless previous_version
        return [ 0, 0 ] if previous_version.content_sha256 == content_sha256

        diff = Diffy::Diff.new(previous_version.content_markdown, content_markdown).to_s
      end

      added = removed = 0
      diff.each_line do |line|
        added += 1 if line.start_with?("+")
        removed += 1 if line.start_with?("-")
      end
      [ added, removed ]
    end

    after_create_commit :extract_references
    after_create_commit :broadcast_history_update
    after_create_commit :enqueue_summary_regeneration
    after_create_commit :backfill_writing_provenance
    after_create_commit :broadcast_writing_provenance

    # Commit paths use this constructor. Plain create! remains available for
    # importing immutable historical versions, which must retain exact source.
    def self.create_for_commit!(**attributes)
      transaction do
        version = new(**attributes)
        version.send(:enforce_edit_lease)
        version.send(:normalize_document_title)
        version.save!
        version
      end
    end

    private

    # Normalize before hashing/provenance. When normalization adds text, record
    # its operations after the caller's operations so OT sees the exact bytes
    # that were committed, including repairs to titleless agent submissions.
    def normalize_document_title
      original = content_markdown.to_s
      normalized = MarkdownDocumentTitle.normalize(original, fallback: plan.title, allow_empty: allow_empty_title)
      return if original == normalized

      self.input_sources = Plans::WritingProvenance.adjust_input_sources_for_content_change(input_sources, original, normalized)
      if plan.current_plan_version
        repairs = Plans::DiffToOperations.call(old_content: original, new_content: normalized)
        applied = Plans::ApplyOperations.call(content: original, operations: repairs)
        self.operations_json = operations_json.to_a + applied[:applied]
        self.diff_unified = Diffy::Diff.new(plan.current_content.to_s, normalized).to_s.presence
      end
      self.content_markdown = normalized
      self.content_sha256 = nil
    end

    def pin_component_catalog
      return unless content_markdown.include?(ContentRegions::Split::COMPONENT_PREFIX)

      components = ContentRegions::Split.call(content_markdown).regions.select { |region| region.kind == :component }
      self.component_catalog = Coplan.configuration.component_catalog.pin(components) if components.any?
    end

    def capture_writing_provenance
      previous = plan.current_plan_version
      @writing_backfill_needed = previous && previous.writing_provenance.to_h["sha256"] != previous.content_sha256
      self.writing_provenance = Plans::WritingProvenance.call(version: self, previous: previous)
    end

    def cache_writing_provenance_summary
      updates = { writing_provenance_summary: writing_provenance.fetch("summary") }
      state = plan.writing_provenance_backfill
      if state && !state["token"] && !@writing_backfill_needed && state["revision"] == revision - 1 && state.fetch("finalized_revision", 0) == revision - 1
        updates[:writing_provenance_backfill] = state.merge("revision" => revision, "finalized_revision" => revision)
      end
      plan.update_columns(updates)
    end

    def backfill_writing_provenance
      WritingProvenanceJob.request(plan) if @writing_backfill_needed
    end

    def broadcast_writing_provenance
      plan.reload
      Broadcaster.replace_to(plan, target: "writing-provenance", partial: "coplan/plans/writing_provenance", locals: { plan: plan })
      Broadcaster.replace_to(plan, target: "plan-version-label", partial: "coplan/plans/version_label", locals: { plan: plan })
    end

    def enforce_edit_lease
      plan.lock!
      EditLease.enforce!(plan: plan, lease_token: edit_lease_token)
    end

    def extract_references
      Coplan::References::ExtractFromContent.call(plan: plan, content: content_markdown)
      Broadcaster.replace_plan_references(plan)
    end

    def broadcast_history_update
      previous_version = plan.plan_versions.find_by(revision: revision - 1) if revision > 1 && diff_unified.blank?
      Broadcaster.prepend_to(
        plan,
        target: "plan-history-list",
        partial: "coplan/plans/version_item",
        locals: { version: self, plan: plan, previous_version: previous_version }
      )
    end

    def content_hash_matches
      errors.add(:content_sha256, "must match the Markdown bytes") unless Digest::SHA256.hexdigest(content_markdown.to_s) == content_sha256
    end

    def compute_sha256
      self.content_sha256 = Digest::SHA256.hexdigest(content_markdown)
    end

    def enqueue_summary_regeneration
      SummarizePlanJob.set(wait: Coplan.configuration.summary_debounce_delay).perform_later(plan_id: plan_id, version_id: id)
    end
  end
end
