module Coplan
  class PlanFavorite < ApplicationRecord
    belongs_to :plan
    belongs_to :user

    validates :last_viewed_at, presence: true

    scope :recently_viewed, -> { order(last_viewed_at: :desc, id: :desc) }

    def self.plans_for(user)
      plans = Plan.joins(:plan_favorites).merge(where(user: user).recently_viewed)
        .select(:id, :title, :slug, :slug_suffix, :created_by_user_id, :plan_type_id, :metadata, :visibility, :archived_at)
        .preload(:plan_type, created_by_user: :owned_library,
          placement: [ :library, folder: { parent: { parent: { parent: :parent } } } ])
      plans.select do |plan|
        # An explicit bookmark can reach the same unlisted or archived documents as a direct link.
        PlanPolicy.new(user, plan).show? && plan.url_path.present?
      end
    end

    def self.record_view(plan:, user:)
      now = Time.current
      where(plan: plan, user: user, last_viewed_at: ...now).update_all(last_viewed_at: now)
    end

    def self.ransackable_attributes(_auth_object = nil)
      %w[id plan_id user_id last_viewed_at created_at updated_at]
    end

    def self.ransackable_associations(_auth_object = nil)
      %w[plan user]
    end
  end
end
