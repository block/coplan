module Coplan
  class Comment < ApplicationRecord
    AUTHOR_TYPES = %w[human local_agent cloud_persona system].freeze

    # Attribution labels sit inline next to the body, so they stay short.
    AGENT_NAME_LIMIT = 20

    # Public readers see a tombstone; the stored body remains available to admins.
    DELETED_BODY = "_This comment was deleted._".freeze

    has_one_attached :component_snapshot
    belongs_to :comment_thread
    # Notifications reference the comment, so deleting one used to fail on
    # a foreign key. They're delivery records for a comment that no longer
    # exists — they go with it.
    has_many :notifications, class_name: "Coplan::Notification", dependent: :destroy
    has_many :reactions, class_name: "Coplan::CommentReaction", dependent: :delete_all
    belongs_to :api_token, class_name: "Coplan::ApiToken", optional: true
    belongs_to :agent_harness, class_name: "Coplan::AgentHarness", optional: true

    def self.ransackable_attributes(_auth_object = nil)
      %w[id comment_thread_id author_type author_id created_at deleted_at]
    end

    def self.ransackable_associations(_auth_object = nil)
      []
    end

    validates :body_markdown, presence: true
    validates :author_type, presence: true, inclusion: { in: AUTHOR_TYPES }
    validates :agent_name, presence: { message: "is required for agent comments" }, if: -> { author_type == "local_agent" }
    validates :agent_name, length: { maximum: AGENT_NAME_LIMIT }, allow_nil: true

    before_create :assign_agent_harness, if: :agent?
    before_save :rewrite_plain_mentions, if: :body_markdown_changed?
    after_create_commit :notify_thread_participants
    after_create_commit :track_comment_created
    # Runs on save (not just create) so adding a mention via edit also
    # notifies. ProcessMentions uses find_or_create_by to dedupe.
    after_save_commit :process_mentions, if: -> { saved_change_to_body_markdown? && !deleted? }

    scope :kept, -> { where(deleted_at: nil) }

    def agent?
      agent_name.present? || author_type.in?(%w[local_agent cloud_persona])
    end

    def deleted?
      deleted_at.present?
    end

    def component_annotation?
      !deleted? && component_selection.present?
    end

    def selection_description
      return unless component_annotation?
      w, h = component_selection.values_at("w", "h")
      area = w.zero? && h.zero? ? I18n.t("coplan.client.components.point", **component_selection.slice("x", "y").symbolize_keys) :
        I18n.t("coplan.client.components.area", **component_selection.slice("x", "y", "w", "h").symbolize_keys)
      [ component_selection["quote"].presence || component_selection["label"].presence, area ].compact.join(" · ")
    end

    def soft_delete!
      update!(deleted_at: Time.current)
    end

    def public_body_markdown
      deleted? ? DELETED_BODY : body_markdown
    end

    def review_note?
      ReviewResponse.exists?(comment_thread_id: comment_thread_id) &&
        comment_thread.comments.order(:created_at, :id).pick(:id) == id
    end

    # Call in the same transaction that changes this comment's reactions.
    # Pages keep whichever render of the reactions has the highest version,
    # so an older render that arrives late can't undo a newer one. A render
    # always reads the comment before its reactions, which keeps the version
    # from claiming more than the reactions it shows.
    def bump_reactions_version!
      self.class.where(id: id).update_all("reactions_version = reactions_version + 1")
    end

    # Resolves the comment author to a Coplan::User instance, or nil for
    # author types that don't map to a user (cloud_persona, system).
    # For both human and local_agent comments, author_id is the user's id
    # (local_agent rows store the user behind the API token, not the token
    # id), so a single find_by resolves both — agent_name distinguishes
    # which agent posted on the user's behalf.
    def author
      return unless author_type.in?(%w[human local_agent])

      Coplan::User.find_by(id: author_id)
    end

    private

    def assign_agent_harness
      identity = api_token&.metadata.to_h["harness"].presence || agent_name.presence || "agent"
      self.agent_harness ||= AgentHarness.resolve(identifier: identity)
    end

    def first_comment_in_thread?
      # IDs are random UUIDs, not insertion-ordered, so we can't compare them
      # with `id < ?`. after_create_commit guarantees the row is persisted, so
      # a total count of 1 reliably means this comment opened the thread.
      # Memoized since the analytics callback re-asks in the same request.
      return @first_comment_in_thread if defined?(@first_comment_in_thread)
      @first_comment_in_thread = comment_thread.comments.count == 1
    end

    def notify_thread_participants
      Coplan::NotificationJob.perform_later(
        "comment_created",
        { comment_thread_id: comment_thread_id, comment_created_at: created_at }
      )
    end

    def track_comment_created
      Coplan::Analytics.track(
        "comment_created",
        user: author,
        plan_id: comment_thread.plan_id,
        comment_thread_id: comment_thread_id,
        comment_id: id,
        author_type: author_type,
        is_first_in_thread: first_comment_in_thread?,
        body_length: body_markdown.to_s.length
      )
    end

    def process_mentions
      Coplan::Comments::ProcessMentions.call(self)
    end

    def rewrite_plain_mentions
      self.body_markdown = Coplan::Comments::RewriteMentions.call(body_markdown)
    end
  end
end
