module Coplan
  class Plan < ApplicationRecord
    include BroadcastsLibraryChanges

    VISIBILITIES = %w[draft published].freeze

    # Legacy API compatibility: the pre-2026-07 five-state `status` field.
    # Accepted on writes and emitted on reads for a deprecation window; the
    # canonical model is `visibility` + `archived_at`.
    LEGACY_STATUSES = %w[brainstorm considering developing live abandoned].freeze

    # Server-side limits for file attachments. Content types are an allowlist:
    # anything renderable-but-scriptable (html, svg, js) is deliberately
    # excluded so an attachment can never execute in a viewer's browser.
    ATTACHMENT_MAX_BYTES = 25.megabytes
    ATTACHMENT_CONTENT_TYPES = %w[
      image/png image/jpeg image/gif image/webp
      application/pdf
      text/plain text/markdown text/csv
      application/json
      application/zip
    ].freeze

    belongs_to :created_by_user, class_name: "Coplan::User"
    # The person a service account wrote this plan for. Approval evidence
    # treats them like the author, so they can't approve work they asked
    # for. Set once at creation (see Configuration#plan_requester_allowed);
    # self_initiated says nobody asked.
    belongs_to :requested_by_user, class_name: "Coplan::User", optional: true
    attr_readonly :requested_by_user_id, :self_initiated
    belongs_to :current_plan_version, class_name: "PlanVersion", optional: true
    # Lean handle on the current version for list pages: the preview cache
    # key needs content_sha256, nothing else — preloading the full row drags
    # MEDIUMTEXT content, diffs, and operation logs out of MySQL per row.
    belongs_to :current_version_stub, -> { select(:id, :content_sha256) },
      class_name: "PlanVersion", foreign_key: :current_plan_version_id, optional: true
    belongs_to :plan_type
    # At most one: a plan is filed in a single folder of a single library.
    has_one :placement, class_name: "Coplan::PlanPlacement", inverse_of: :plan, dependent: :destroy
    has_many :review_requests, dependent: :destroy
    has_many :plan_versions, -> { order(revision: :asc) }, dependent: :destroy
    has_many :plan_events, dependent: :destroy
    has_many :plan_collaborators, dependent: :destroy
    has_many :collaborators, through: :plan_collaborators, source: :user
    has_many :comment_threads, dependent: :destroy
    has_many :comments, through: :comment_threads
    has_many :edit_sessions, dependent: :destroy
    has_one :edit_lease, dependent: :destroy
    has_many :plan_tags, dependent: :destroy
    has_many :tags, through: :plan_tags, source: :tag
    has_many :plan_viewers, dependent: :destroy
    has_many :plan_reads, dependent: :destroy
    has_many :notifications, dependent: :destroy
    has_many :references, dependent: :destroy
    # delete_all, not destroy: inbox rows and presence pills are transient
    # state with no teardown of their own, and both tables FK this plan —
    # without these, destroying a plan with collaboration history raises.
    has_many :agent_events, dependent: :delete_all
    has_many :agent_sessions, dependent: :delete_all
    has_many_attached :attachments

    after_initialize { self.metadata ||= {} }

    # Every plan has a type (belongs_to above + NOT NULL in the schema).
    # Callers that don't pick one get the General catch-all, so creation
    # paths — API, services, direct creates — stay type-optional while
    # untyped rows stay unrepresentable.
    before_validation :assign_default_plan_type, on: :create
    before_validation :extract_document_title

    # The URL segment follows the title, so a shared link reads like the
    # document it points at, and the old URL keeps resolving via UrlAlias.
    # Private documents can be shared by URL too; only archived documents
    # skip recording new aliases.
    before_save :assign_url_slug, if: :url_slug_stale?

    validates :title, presence: true
    validates :reset_reviews_on_change, inclusion: { in: [ true, false ] }
    validates :visibility, presence: true, inclusion: { in: VISIBILITIES }
    validate :attachments_within_limits
    validate :requester_or_self_initiated

    scope :with_tag, ->(name) { joins(:tags).where(coplan_tags: { name: name }) }

    # Plans `user` discovers on their own: everything published plus the
    # user's own drafts. Drafts are unlisted, not locked — direct URLs work
    # for anyone (PlanPolicy#show?), but every list, count, feed, search
    # result, or shelf shown to a user must go through this scope (or
    # PlanPolicy#listed?, which mirrors it) so drafts never surface
    # uninvited. This is THE discovery predicate: never test `visibility`
    # inline elsewhere.
    scope :visible_to, ->(user) {
      where(visibility: "published").or(where(created_by_user_id: user.id))
    }

    # Archived plans are hidden from every default surface; callers opt in
    # with `.archived` or by dropping the `.active` scope explicitly.
    scope :active, -> { where(archived_at: nil) }
    scope :archived, -> { where.not(archived_at: nil) }

    # The viewer-independent subset of visible_to: what *everyone* may
    # discover. Used by them-facing surfaces (profiles, the Home feed)
    # where even your own drafts and archived plans stay hidden — a
    # profile is a public shelf, not a workspace.
    scope :publicly_listed, -> { active.where(visibility: "published") }

    after_save :refresh_search_text!, if: :search_text_needs_refresh?

    # What a library row says about a document, and whether it says anything
    # at all. Content edits aren't here: they don't change the row, and a
    # refresh on every autosave would be a storm for one stale timestamp.
    LISTED_ATTRIBUTES = %w[title slug slug_suffix visibility archived_at plan_type_id].freeze

    after_save :remember_listing_change
    after_commit :broadcast_listing_change, on: [ :create, :update ]
    after_update :remember_document_name_change
    after_update_commit :broadcast_document_name
    after_rollback { @document_name_changed = @listing_changed = false }
    after_update :record_title_change, if: :saved_change_to_title?

    # Sitewide search over a denormalized `search_text` column maintained by
    # `refresh_search_text!`. The matching strategy is adapter-specific but
    # the contract is not: tokens are AND-ed, each token matches as a prefix
    # (`repor` finds "Reporting" — important for search-as-you-type), and
    # matching is case-insensitive. See `adapter_search` for the per-adapter
    # implementations.
    #
    # Visibility: draft plans are hidden from everyone except their
    # author — matches the `index` action's filter. `user` is required;
    # the controller enforces sign-in so we don't have to handle nil here.
    scope :search, ->(query, user:) {
      tokens = search_tokens(query)
      return none if tokens.empty?

      # Archived plans stay out of search — they remain reachable by direct
      # URL and via explicit archived filters, but never resurface on their
      # own.
      adapter_search(visible_to(user).active, tokens)
    }

    def self.search_tokens(query)
      # Strips every character that is an operator in some adapter's query
      # syntax (FULLTEXT BOOLEAN mode: + - > < ( ) ~ * " @ \ ; tsquery:
      # & | ! : ') so user input can never break out of the query, then
      # splits into whitespace-separated tokens.
      query.to_s.gsub(/[+\-><()~*"@\\&|!:']/, " ").split(/\s+/).reject(&:blank?)
    end

    # Adapter-specific matching behind the portable `search` contract:
    #
    #   MySQL      — FULLTEXT in BOOLEAN mode (prefix via `token*`); BOOLEAN
    #                mode also avoids MySQL's 50%-of-rows natural-language
    #                threshold on small datasets. Relevance-ordered.
    #   PostgreSQL — tsquery over `to_tsvector('simple', …)` (prefix via
    #                `'token':*`), backed by the GIN expression index from
    #                the AddSearchToCoplanPlans migration; the tsvector
    #                expression here must match that index's expression
    #                exactly. Ordered by ts_rank.
    #   otherwise  — parameterized LIKE per token (unindexed but functional,
    #                e.g. SQLite in a host's test env). Ordered by recency
    #                since there is no rank.
    def self.adapter_search(scoped, tokens)
      case connection.adapter_name
      when /mysql|trilogy/i
        term = tokens.map { |t| "#{t}*" }.join(" ")
        scoped
          .where("MATCH(search_text) AGAINST (? IN BOOLEAN MODE)", term)
          .order(Arel.sql("MATCH(search_text) AGAINST (#{connection.quote(term)} IN BOOLEAN MODE) DESC"))
      when /postg/i
        # Tokens are quoted lexemes (search_tokens strips ' and \), so
        # punctuation inside a token can't read as tsquery syntax. The
        # 'simple' config lowercases without stemming — same matching
        # semantics as MySQL FULLTEXT's default collation.
        term = tokens.map { |t| "'#{t}':*" }.join(" & ")
        vector = "to_tsvector('simple', coalesce(search_text, ''))"
        scoped
          .where("#{vector} @@ to_tsquery('simple', ?)", term)
          .order(Arel.sql("ts_rank(#{vector}, to_tsquery('simple', #{connection.quote(term)})) DESC"))
      else
        tokens
          .reduce(scoped) { |rel, t| rel.where("LOWER(search_text) LIKE ?", "%#{sanitize_sql_like(t.downcase)}%") }
          .order(updated_at: :desc)
      end
    end

    # Recomputes the denormalized `search_text` column from the plan's title,
    # author name, tag names, and stripped current content. Called from the
    # after-commit hook above and from the backfill migration.
    def refresh_search_text!
      new_text = self.class.build_search_text(self)
      return if new_text == search_text
      update_columns(search_text: new_text)
    end

    # Builds the denormalized search text for a plan. Exposed as a class
    # method so the backfill migration can call it without instantiating
    # callbacks.
    #
    # Uses `map(&:name)` rather than `pluck(:name)` so callers that preload
    # `:tags` (e.g. the migration backfill) don't trigger an extra query per
    # plan.
    def self.build_search_text(plan)
      parts = []
      parts << plan.title.to_s
      parts << plan.created_by_user&.name.to_s
      parts << plan.tags.map(&:name).join(" ") if plan.persisted?
      content = plan.current_plan_version&.content_markdown
      if content.present?
        stripped, _ = Plans::MarkdownTextExtractor.call(content)
        parts << stripped
      end
      parts.reject(&:blank?).join(" ")
    end

    def self.ransackable_attributes(auth_object = nil)
      %w[id title slug slug_suffix visibility archived_at plan_type_id created_by_user_id current_plan_version_id current_revision created_at updated_at]
    end

    def self.ransackable_associations(auth_object = nil)
      %w[plan_type created_by_user]
    end

    # --- Where the plan lives ------------------------------------------
    #
    # One library, one folder, one address. A filed plan lives wherever
    # its placement puts it; an unfiled one sits at the root of the
    # library it was born into, which is its author's. Nothing here is
    # viewer-relative — every reader of a plan sees the same location,
    # because there is only one.

    def library
      placement&.library || created_by_user&.library
    end


    def folder
      placement&.folder
    end

    def library_handle
      library&.handle
    end

    # "orders/liveorder/cart-roadmap" — handle first, no leading slash,
    # exactly what Urls::Resolve walks and what UrlAlias stores.
    def url_path
      return nil if slug.blank? || library_handle.blank?

      [ library_handle, folder&.slug_path, leaf_segment ].compact_blank.join("/")
    end

    # The disambiguating suffix rides on the leaf and nowhere else, so
    # every ancestor prefix of a plan's URL stays clean and browsable.
    def leaf_segment
      slug_suffix.present? ? "#{slug}~#{slug_suffix}" : slug
    end

    def draft?
      visibility == "draft"
    end

    def published?
      visibility == "published"
    end

    def archived?
      archived_at.present?
    end

    # Legacy API compatibility (see LEGACY_STATUSES). Emits the closest
    # five-state equivalent of the current visibility/archival state.
    def legacy_status
      return "brainstorm" if draft?
      return "abandoned" if archived?
      "considering"
    end

    # Maps a legacy five-state status write onto the canonical fields.
    # Returns the attributes to assign; raises nothing — validation of the
    # mapped values happens on save.
    def self.attributes_for_legacy_status(status)
      case status.to_s
      when "brainstorm" then { visibility: "draft", archived_at: nil }
      # Archiving must never implicitly publish: a draft archived via the
      # legacy API stays a (archived) draft rather than leaking.
      when "abandoned" then { archived_at: Time.current }
      when *LEGACY_STATUSES then { visibility: "published", archived_at: nil }
      else {}
      end
    end

    # Autosaves update the name but retain the published address. Done calls
    # this under the same revision lock as the final content save.
    def finalize_title!
      Plans::AssignSlug.call(plan: self)
      save!
    end

    def current_content
      current_plan_version&.content_markdown
    end

    # Memoized stripped-markdown + position map for the current content.
    # Reused by multiple CommentThread#anchor_occurrence_index calls within
    # the same request to avoid re-parsing the full plan for each thread.
    def stripped_content
      @stripped_content ||= begin
        content = current_content
        content.present? ? CommentThread.strip_markdown(content) : [ +"", [] ]
      end
    end

    # Free when `tags` is already loaded — `pluck` reads the loaded records
    # instead of querying — and one query when it isn't. So a list endpoint
    # pays a query a plan unless it eager-loads `:tags`; they all do.
    def tag_names
      tags.pluck(:name)
    end

    def tag_names=(names)
      desired = Array(names).map(&:strip).reject(&:blank?).uniq
      self.tags = desired.map { |name| Tag.find_or_create_by!(name: name) }
    end

    # Unified, time-sorted feed of everything that has happened to this plan:
    # both content versions (PlanVersion) and metadata events (PlanEvent).
    # Used by the history tab. Newest first.
    #
    # PlanVersions and PlanEvents both expose a `created_at` and a
    # `#history_kind` so the view can render each appropriately without
    # branching on class. Eager-loads actors for both to avoid N+1.
    def history_items
      versions = plan_versions.includes(:actor_user).reorder(revision: :desc).to_a
      events = plan_events.includes(:actor_user).order(created_at: :desc).to_a
      # MySQL hosts may store timestamps at second precision. Versions made
      # in the same second must still form a newest-first revision range.
      (versions + events).sort_by { |item| [ -item.created_at.to_f, item.history_kind == :version ? -item.revision : 0 ] }
    end

    private

    def record_title_change
      version = current_plan_version
      return unless version
      Plans::LogEvent.call(plan: self, actor: version.actor_user, event_type: "title_changed",
        before: title_before_last_save, after: title, actor_type: version.actor_type,
        actor_id: version.actor_id, agent_name: version.agent_name, api_token_id: version.api_token_id)
    end

    def remember_document_name_change
      @document_name_changed ||= saved_change_to_title? || saved_change_to_slug? || saved_change_to_slug_suffix?
    end

    def broadcast_document_name
      return unless @document_name_changed
      @document_name_changed = false
      Broadcaster.replace_to(self, target: "plan-nav-context", partial: "coplan/plans/nav_context", locals: { plan: self })
    end

    def remember_listing_change
      @listing_changed ||= previously_new_record? || (saved_changes.keys & LISTED_ATTRIBUTES).any?
    end

    def broadcast_listing_change
      return unless @listing_changed
      @listing_changed = false

      broadcast_library_refresh(library)
    end

    def extract_document_title
      if current_plan_version && (will_save_change_to_current_plan_version_id? || will_save_change_to_title?)
        self.title = MarkdownDocumentTitle.extract(current_content)
      end
    end

    def assign_default_plan_type
      self.plan_type ||= PlanType.general
    end

    def url_slug_stale?
      slug.blank? || (will_save_change_to_title? &&
        !(will_save_change_to_current_plan_version_id? && current_plan_version&.actor_type == "human"))
    end

    def assign_url_slug
      Plans::AssignSlug.call(plan: self)
    end

    # Backstop validation for attachment size/type. The primary check lives in
    # Plans::AddAttachment (which can reject before a blob is even created),
    # but this guarantees no code path can persist an oversized or disallowed
    # attachment — `attachments.attach` on a persisted record goes through
    # `save`, so a failure here aborts the attach. Only newly-built attachment
    # records in the pending change are validated: `attach` re-assigns
    # existing blobs alongside the new one, and re-validating already
    # persisted attachments would let one legacy attachment (attached under
    # older, looser rules) block every future upload on the plan.
    def requester_or_self_initiated
      errors.add(:self_initiated, "can't be set with a requester") if self_initiated && requested_by_user_id
      errors.add(:requested_by_user, "can't be the author") if requested_by_user_id && requested_by_user_id == created_by_user_id
    end

    def attachments_within_limits
      change = attachment_changes["attachments"]
      return unless change.respond_to?(:attachments)

      change.attachments.each do |attachment|
        next if attachment.persisted?
        blob = attachment.blob
        next unless blob

        if blob.byte_size.to_i > ATTACHMENT_MAX_BYTES
          errors.add(:attachments, "#{blob.filename} is too large (maximum is #{ATTACHMENT_MAX_BYTES / 1.megabyte} MB)")
        end
        unless ATTACHMENT_CONTENT_TYPES.include?(blob.content_type)
          errors.add(:attachments, "#{blob.filename} has a disallowed content type (#{blob.content_type.presence || "unknown"})")
        end
      end
    end

    # Refresh `search_text` when any of the inputs that feed into it have
    # changed at the Plan level. Tag and PlanVersion changes call
    # `refresh_search_text!` directly from their own callbacks.
    def search_text_needs_refresh?
      saved_change_to_title? || saved_change_to_current_plan_version_id? || saved_change_to_created_by_user_id?
    end
  end
end
