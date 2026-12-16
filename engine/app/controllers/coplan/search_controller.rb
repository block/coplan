module Coplan
  # Sitewide search. Accessible from anywhere via the `/` keyboard shortcut or
  # the header search bar.
  #
  # The endpoint serves two shapes:
  # * `format=html` (default) — full search results page (used for direct
  #   navigation, e.g. a bookmarked /search?q=foo).
  # * `frame=results` query param — just the results list partial, used by
  #   the modal's Turbo Frame to swap in results as the user types.
  #
  # Sign-in required. Anonymous visitors get the usual redirect to the
  # sign-in page — we don't want search leaking plan titles or content to
  # unauthenticated callers.
  class SearchController < ApplicationController
    MAX_RESULTS = 20
    MAX_PEOPLE = 5

    def index
      @query = params[:q].to_s.strip
      @search_scope = "favorites" if params[:scope] == "favorites" && params[:frame] != "links"
      no_store if @search_scope
      @results = if @query.present?
        if @search_scope
          PlanFavorite.plans_for(current_user, query: @query).first(MAX_RESULTS)
        else
          Plan.search(@query, user: current_user)
            .includes(:created_by_user, :tags, :plan_type)
            .limit(MAX_RESULTS)
            .to_a
        end
      else
        []
      end

      # Search finds people too — landing on a profile is how you get to
      # someone's library. Local-table match; the directory adapter enriches
      # the profile itself, not the search.
      @people = if @query.present? && !@search_scope
        # LOWER on both sides: bare LIKE is case-insensitive only under
        # MySQL's default collations, and people search must not be
        # case-sensitive on PostgreSQL hosts.
        sanitized = User.sanitize_sql_like(@query.downcase)
        User.where("LOWER(name) LIKE :q OR LOWER(username) LIKE :q OR LOWER(email) LIKE :q", q: "%#{sanitized}%")
          .order(:name)
          .limit(MAX_PEOPLE)
          .to_a
      else
        []
      end

      # Only persist explicit navigations as recent searches — not every
      # typeahead `frame=results` request fired on each keystroke. Otherwise
      # typing "roadmap" would log r, ro, roa, … and evict actual recents.
      if @query.present? && !%w[results links].include?(params[:frame])
        SearchQuery.log!(user: current_user, query: @query)
      end

      if params[:frame] == "links"
        render partial: "coplan/search/link_results", locals: { results: @results, people: @people }
        return
      end

      @recent_queries = SearchQuery.recent_for(current_user).pluck(:query)

      if params[:frame] == "results"
        render partial: "coplan/search/results", layout: false, locals: {
          query: @query,
          results: @results,
          people: @people,
          recent_queries: @recent_queries,
          scope: @search_scope
        }
      end
    end
  end
end
