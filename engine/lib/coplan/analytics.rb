module Coplan
  module Analytics
    def self.track(event, user: nil, **properties)
      event_name = event.to_s
      at = Time.current
      if user&.id
        begin
          DailyActivity.record(event_name, user_id: user.id, at: at)
        rescue => e
          Coplan.configuration.error_reporter&.call(e, { coplan_analytics_event: event_name })
        end
      end

      Coplan.configuration.track_event&.call(event_name, {
        event: event_name,
        timestamp: at.iso8601,
        user_id: user&.id,
        properties: properties
      })
    rescue => e
      Coplan.configuration.error_reporter&.call(e, { coplan_analytics_event: event.to_s })
      nil
    end
  end
end
