module Coplan
  class FavoritesController < ApplicationController
    before_action :load_plan, only: [ :create, :update, :destroy ]

    def index
      redirect_to browse_favorites_path(handle: current_user.library.handle)
    end

    def create
      current_user.plan_favorites.find_or_create_by!(plan: @plan) do |favorite|
        favorite.last_viewed_at = Time.current
      end
      respond_with_state(true)
    end

    def update
      case params[:favorited]
      when "true" then create
      when "false" then destroy
      else head :unprocessable_content
      end
    end

    def destroy
      current_user.plan_favorites.find_by(plan: @plan)&.destroy!
      respond_with_state(false)
    end

    private

    def load_plan
      @plan = Plan.find(params[:plan_id])
      authorize!(@plan, :show?)
    end

    def respond_with_state(favorited)
      respond_to do |format|
        format.turbo_stream do
          message = favorited ? I18n.t("coplan.favorites.added") : I18n.t("coplan.favorites.removed")
          render turbo_stream: [
            turbo_stream.replace("plan-favorite", method: :morph, partial: "coplan/favorites/button", locals: { plan: @plan, favorited: favorited }),
            toast_stream(message, "notice")
          ]
        end
        format.html { redirect_to helpers.plan_browse_path(@plan), status: :see_other }
      end
    end
  end
end
