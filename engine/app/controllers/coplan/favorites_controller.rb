module Coplan
  class FavoritesController < ApplicationController
    before_action :load_plan, only: [ :create, :update, :destroy ]

    def create
      restored = undo_verifier.verified(params[:undo].to_s, purpose: undo_purpose) if params.key?(:undo)
      return head :unprocessable_content if params.key?(:undo) && !restored
      favorite = current_user.plan_favorites.find_or_create_by!(plan: @plan) do |favorite|
        if restored
          favorite.id, last_viewed_at, favorite.last_viewed_revision = restored
          favorite.last_viewed_at = Time.iso8601(last_viewed_at)
        else
          favorite.last_viewed_at = Time.current
          favorite.last_viewed_revision = @plan.current_revision
        end
      end
      respond_with_state(favorite)
    end

    def update
      case params[:favorited]
      when "true" then create
      when "false" then destroy
      else head :unprocessable_content
      end
    end

    def destroy
      removed = PlanFavorite.transaction do
        current_user.plan_favorites.lock.find_by(plan: @plan)&.destroy!
      end
      if removed
        undo = undo_verifier.generate([ removed.id, removed.last_viewed_at.iso8601(6), removed.last_viewed_revision ],
          purpose: undo_purpose, expires_in: 15.minutes)
      end
      respond_with_state(nil, undo:)
    end

    private

    def load_plan
      @plan = Plan.find(params[:plan_id])
      authorize!(@plan, :show?)
    end

    def from_favorites?
      params[:surface] == "favorites"
    end

    def undo_verifier
      Rails.application.message_verifier("coplan-favorite-undo")
    end

    def undo_purpose
      "#{current_user.id}:#{@plan.id}"
    end

    def respond_with_state(favorite, undo: nil)
      respond_to do |format|
        format.turbo_stream do
          streams = favorite_state_streams(favorite)
          if undo
            streams << turbo_stream.append("coplan-toasts", partial: "coplan/favorites/undo_toast",
              locals: { plan: @plan, undo: undo, from_favorites: from_favorites? })
          elsif favorite
            streams << turbo_stream.remove(helpers.dom_id(@plan, :favorite_undo))
            message = params.key?(:undo) ? I18n.t("coplan.favorites.restored") : I18n.t("coplan.favorites.added")
            streams << toast_stream(message, "notice")
          else
            streams << toast_stream(I18n.t("coplan.favorites.removed"), "notice")
          end
          render turbo_stream: streams
        end
        format.html { redirect_to(from_favorites? ? favorites_path : helpers.plan_browse_path(@plan), status: :see_other) }
      end
    end

    def favorite_state_streams(favorite)
      autofocus = params.key?(:undo)
      unless from_favorites?
        return [ turbo_stream.replace("plan-favorite", method: :morph, partial: "coplan/favorites/button",
          locals: { plan: @plan, favorited: favorite.present?, autofocus: autofocus }) ]
      end

      return [ turbo_stream.remove(helpers.dom_id(@plan, :favorite_row)) ] unless favorite

      unread = current_user.notifications.unread.where(plan: @plan).count
      streams = [
        turbo_stream.append("favorite-documents", partial: "coplan/plans/plan_row",
          locals: { plan: @plan, unread: unread, favorite: true, autofocus: autofocus, favorite_viewed_revision: favorite.last_viewed_revision,
            favorite_order: [ favorite.last_viewed_at, favorite.id ], restore_favorite_order: true })
      ]
      if @plan.library != current_user.library
        streams << turbo_stream.append("favorite-library-streams", partial: "coplan/favorites/library_stream", locals: { library: @plan.library })
      end
      streams
    end
  end
end
