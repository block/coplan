module Coplan
  module Admin
    class AnalyticsController < ApplicationController
      helper Coplan::Admin::AnalyticsHelper

      def show
        return head :forbidden unless current_user.admin?

        @report = Analytics::Report.new(days: params[:days], ending: params[:ending])
        @metric = %w[editors tools plans comments active_users page_views].find { |metric| metric == params[:metric] } || "editors"
      end
    end
  end
end
