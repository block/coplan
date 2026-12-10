module Coplan
  module Admin
    module AnalyticsHelper
      def analytics_path_for(**changes)
        coplan.analytics_path({ days: @report.days, ending: @report.dates.last.iso8601, metric: @metric }.merge(changes))
      end

      def analytics_label(key)
        key.is_a?(Symbol) ? t("coplan.analytics.labels").fetch(key) : key
      end

      def analytics_summary(key)
        sum = @report.totals(@report.public_send(key)).values.sum
        return "—" if %i[active_users page_views].include?(key) && @report.tracked_days.zero?
        return number_with_precision(sum.fdiv(@report.tracked_days), precision: 1) if key == :active_users
        number_with_delimiter(sum)
      end

      def analytics_share(count, total)
        return "—" if total.zero?
        number_to_percentage(100.0 * count / total, precision: 1, strip_insignificant_zeros: true)
      end

      # Keep a stable order across the window. With many host-defined types,
      # combine the long tail for the plot while preserving every daily count.
      def analytics_segments(series)
        return series if @metric == "editors"
        ranked = series.sort_by { |label, counts| [ -counts.values.sum, analytics_label(label) ] }
        return ranked.to_h if ranked.size <= 6
        other = Hash.new(0)
        ranked.drop(5).each { |_, counts| counts.each { |day, count| other[day] += count } }
        ranked.take(5).to_h.merge(other: other)
      end

      def analytics_points(segments)
        traffic = %w[active_users page_views].include?(@metric)
        @report.dates.map do |day|
          counts = segments.values.map { |by_day| by_day.fetch(day, 0) }
          recorded = !traffic || (@report.first_activity && day >= @report.first_activity)
          values = counts.map { |n| recorded ? number_with_delimiter(n) : "—" }
          if @metric == "editors" && counts.sum.positive?
            values[0] = "#{values.first} · #{analytics_share(counts.first, counts.sum)}"
          end
          { date: l(day, format: :long), counts: counts, values: values,
            total: recorded ? number_with_delimiter(counts.sum) : "—", recorded: recorded }
        end
      end
    end
  end
end
