module Coplan
  class PlanFavorite < ApplicationRecord
    belongs_to :plan
    belongs_to :user

    validates :last_viewed_at, presence: true

    after_commit :broadcast_membership, on: [ :create, :destroy ]

    scope :recently_viewed, -> { order(last_viewed_at: :desc, id: :desc) }

    def self.stream_name(user_id)
      "coplan_favorites:#{user_id}"
    end

    def self.button_stream_name(user_id, plan_id)
      "coplan_favorite:#{user_id}:#{plan_id}"
    end

    def self.updated_since_view?(plan, viewed_at:, viewed_revision:)
      version = plan.current_version_stub
      return false unless version && version.revision > 1

      # Favorites saved before revision tracking use their last open time.
      viewed_revision ? version.revision > viewed_revision : version.created_at > viewed_at
    end

    def self.broadcast_refresh_for(user_id)
      Rails.error.handle do
        Broadcaster.refresh_to(stream_name(user_id))
      end
    end

    def self.plans_for(user, query: nil)
      saved = where(user: user)
      plans = if query
        tokens = Plan.search_tokens(query)
        return [] if tokens.empty?

        Plan.adapter_search(Plan.where(id: saved.select(:plan_id)), tokens)
      else
        Plan.joins(:plan_favorites).merge(saved.recently_viewed)
          .select("coplan_plan_favorites.last_viewed_at AS favorite_viewed_at", "coplan_plan_favorites.id AS favorite_id")
          .select("coplan_plan_favorites.last_viewed_revision AS favorite_viewed_revision")
          .preload(:current_version_stub)
      end
      plans = plans
        .select(:id, :title, :slug, :slug_suffix, :created_by_user_id, :plan_type_id, :metadata, :visibility, :archived_at, :current_plan_version_id)
        .preload(:plan_type, created_by_user: { owned_library: :owner },
          placement: [ { library: :owner }, folder: { parent: { parent: { parent: :parent } } } ])
      plans.select do |plan|
        # An explicit bookmark can reach the same unlisted or archived documents as a direct link.
        PlanPolicy.new(user, plan).show? && plan.url_path.present?
      end
    end

    def self.record_view(plan:, user:, viewed_at: Time.current, viewed_revision: plan.current_revision)
      favorite = where(plan: plan, user: user)
      revision_behind = favorite.where(last_viewed_revision: ...viewed_revision).or(favorite.where(last_viewed_revision: nil))
      changed = favorite.where(last_viewed_at: ...viewed_at).or(revision_behind).update_all([
        "last_viewed_at = CASE WHEN last_viewed_at < ? THEN ? ELSE last_viewed_at END, " \
        "last_viewed_revision = CASE WHEN last_viewed_revision IS NULL OR last_viewed_revision < ? THEN ? ELSE last_viewed_revision END",
        viewed_at, viewed_at, viewed_revision, viewed_revision
      ])
      broadcast_refresh_for(user.id) if changed.positive?
    end

    def self.ransackable_attributes(_auth_object = nil)
      %w[id plan_id user_id last_viewed_at created_at updated_at]
    end

    def self.ransackable_associations(_auth_object = nil)
      %w[plan user]
    end

    private

    def broadcast_membership
      self.class.broadcast_refresh_for(user_id)
      Rails.error.handle do
        ActionCable.server.broadcast(self.class.button_stream_name(user_id, plan_id), favorited: !destroyed?)
      end
    end
  end
end
