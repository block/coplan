module Coplan
  class FavoritesController < ApplicationController
    before_action :load_plan, only: [ :create, :destroy ]

    def index
      no_store
      plans = Plan.joins(:plan_favorites).merge(current_user.plan_favorites.recently_viewed)
        .select(:id, :title, :slug, :slug_suffix, :created_by_user_id, :plan_type_id, :metadata, :visibility, :archived_at)
        .preload(:plan_type, created_by_user: :owned_library,
          placement: [ :library, folder: { parent: { parent: { parent: :parent } } } ])
      @plans = plans.select do |plan|
        # Saving a document is an explicit bookmark to a readable address.
        # Like a direct link, it can reach an unlisted or archived document.
        PlanPolicy.new(current_user, plan).show? && plan.url_path.present?
      end
    end

    def create
      current_user.plan_favorites.find_or_create_by!(plan: @plan) do |favorite|
        favorite.last_viewed_at = Time.current
      end
      respond_with_state(true)
    end

    def destroy
      current_user.plan_favorites.where(plan: @plan).delete_all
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
