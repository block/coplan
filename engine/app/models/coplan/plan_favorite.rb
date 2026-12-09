module Coplan
  class PlanFavorite < ApplicationRecord
    belongs_to :plan
    belongs_to :user

    validates :last_viewed_at, presence: true

    scope :recently_viewed, -> { order(last_viewed_at: :desc, id: :desc) }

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
