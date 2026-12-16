module Coplan
  module Analytics
    class DailyActivity < ApplicationRecord
      self.table_name = "coplan_daily_activities"

      # One row per person and UTC day. Store neither the event payload nor a
      # cross-day user identifier. The unique index deduplicates concurrent visits.
      def self.record(event, user_id:, at:)
        day = at.utc.to_date
        secret = Rails.application.key_generator.generate_key("coplan.analytics.daily_visitor", 32)
        key = { day: day, visitor_key: OpenSSL::HMAC.hexdigest("SHA256", secret, "#{day}/#{user_id}") }
        transaction(requires_new: true) do
          insert_all([ key.merge(id: SecureRandom.uuid_v7) ])
          where(key).update_counters(page_views: 1) if event == "page_view"
        end
      end

      def self.ransackable_attributes(_auth_object = nil)
        %w[day page_views]
      end

      def self.ransackable_associations(_auth_object = nil)
        []
      end
    end
  end
end
