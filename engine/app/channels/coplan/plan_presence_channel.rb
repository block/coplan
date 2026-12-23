module Coplan
  class PlanPresenceChannel < ActionCable::Channel::Base
    # The masthead list and the compact stack in the sticky nav. Both are
    # filled from one render; CSS trims the nav copy.
    VIEWER_TARGETS = "#plan-viewers, #plan-nav-viewers".freeze

    def subscribed
      unless current_user
        reject
        return
      end

      @plan = Plan.find_by(id: params[:plan_id])
      policy = @plan && PlanPolicy.new(current_user, @plan)
      unless @plan && policy&.show?
        reject
        return
      end

      stream_from PlanFavorite.button_stream_name(current_user.id, @plan.id)
      transmit({ favorited: current_user.plan_favorites.exists?(plan: @plan) })
      PlanViewer.track(plan: @plan, user: current_user)
      # Subscribing means the page is really open in front of somebody —
      # unlike the GET that fetched it, which Turbo also fires on hover and
      # may skip entirely when it serves the click from its prefetch cache.
      # So this is where the plan's unread notifications get cleared. The
      # bell updates over the notifications stream the layout subscribes to.
      Notifications::MarkPlanRead.call(user: current_user, plan_id: @plan.id)
      broadcast_viewers
    end

    def unsubscribed
      return unless @plan

      PlanViewer.expire(plan: @plan, user: current_user)
      broadcast_viewers
    end

    def ping
      return unless @plan

      PlanViewer.track(plan: @plan, user: current_user)
      broadcast_viewers
    end

    # The browser calls this once when it opens prefetched HTML. Keeping it
    # separate from subscriptions and pings leaves background tabs in place.
    def viewed(data)
      return unless @plan

      # Measure the browser's wait with a monotonic clock so device clock skew
      # and a delayed subscription can't reorder the viewer's open documents.
      now = Time.current
      elapsed_ms = Integer(data["elapsed_ms"], exception: false).to_i.clamp(0, now.to_i * 1000)
      revision = Integer(data["revision"], exception: false) || @plan.current_revision
      PlanFavorite.record_view(plan: @plan, user: current_user, viewed_at: now - elapsed_ms.fdiv(1000),
        viewed_revision: revision.clamp(0, @plan.current_revision))
    end

    private

    def current_user
      @current_user ||= resolve_current_user
    end

    def resolve_current_user
      return connection.current_user if connection.respond_to?(:current_user) && connection.current_user

      Coplan::Authentication.user_from_request(connection.__send__(:request))
    end

    # Every viewer pings every 15s, and each ping used to re-render and
    # re-broadcast the full viewer list to every open tab even when nothing
    # changed. Skip the render + broadcast when the active-viewer set is
    # identical to what was last broadcast. Stale viewers still disappear
    # promptly: their dropping out changes the fingerprint, so the next ping
    # from any remaining viewer triggers a broadcast. With no cache store
    # (dev/test) the read returns nil and every ping broadcasts, preserving
    # the old behavior.
    def broadcast_viewers
      viewers = PlanViewer.active_viewers_for(@plan)

      fingerprint = viewers.map(&:id).join(",")
      cache_key = "coplan/presence-broadcast/#{@plan.id}"
      return if Rails.cache.read(cache_key) == fingerprint
      Rails.cache.write(cache_key, fingerprint, expires_in: 10.minutes)

      Broadcaster.update_to(
        @plan,
        targets: VIEWER_TARGETS,
        partial: "coplan/plans/viewers",
        locals: { viewers: viewers }
      )
    end
  end
end
