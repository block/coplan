module Coplan
  class ApplicationController < ::ApplicationController
    rescue_from Coplan::EditLease::Conflict do |error|
      respond_to do |format|
        format.json { render json: { error: error.message, code: "edit_locked" }, status: :conflict }
        format.turbo_stream { render turbo_stream: toast_stream(error.message, "alert"), status: :conflict }
        format.html { render "coplan/shared/edit_locked", locals: { message: error.message }, status: :conflict }
      end
    end

    layout "coplan/application"

    helper Coplan::ApplicationHelper
    helper Coplan::PlansHelper
    helper Coplan::MarkdownHelper
    helper Coplan::SlideshowsHelper
    helper Coplan::CommentsHelper
    helper Coplan::ReferencesHelper
    helper Coplan::PlanEventsHelper
    helper Coplan::AttachmentsHelper
    helper Coplan::FoldersHelper
    helper Coplan::BrowseHelper
    helper Coplan::WritingProvenanceHelper

    # Skip host auth — Coplan handles authentication internally via config.authenticate
    skip_before_action :authenticate_user!, raise: false

    before_action :authenticate_coplan_user!
    before_action :set_coplan_current
    after_action :set_agent_instructions_header
    after_action :track_page_view
    after_action :restrict_embedded_frames

    helper_method :current_user, :signed_in?, :show_api_tokens?

    class NotAuthorizedError < StandardError; end

    rescue_from NotAuthorizedError, ActiveRecord::RecordNotFound, with: :render_not_found

    private

    # Rails runs rescue_from handlers outside the action callback chain.
    # Wrap dispatch so rescued HTML and Turbo responses use the same locale.
    def process_action(...)
      # This controller also serves JSON to the browser. The separate API
      # controller keeps its stable, machine-facing messages.
      return super unless request.format.html? || request.format.json? || request.format == Mime::ALL

      locale = UiLocale.for_request(request)
      I18n.with_locale(locale) do
        super.tap { set_language_headers(locale, negotiated: Coplan.configuration.ui_locales.many?) }
      end
    end

    def set_language_headers(locale, negotiated:)
      return unless [ Mime[:html].to_s, Mime[:turbo_stream].to_s, Mime[:json].to_s ].include?(response.media_type)

      response.headers["Content-Language"] = locale.to_s
      return unless negotiated

      vary = response.headers["Vary"].to_s.split(",").map(&:strip)
      return if vary.include?("*")

      vary = (vary + [ "Accept-Language", "Cookie" ]).uniq(&:downcase)
      response.headers["Vary"] = vary.join(", ")
    end

    def render_not_found
      # Mime#html? also matches Turbo Streams, which need an empty error response.
      if request.format == Mime[:html] && action_name != "markdown"
        render "coplan/errors/not_found", layout: "coplan/application", status: :not_found
      else
        head :not_found
      end
    end

    # A second CSP composes with any stricter host policy. It also constrains
    # frame redirects, rather than trusting only the initial iframe URL.
    def restrict_embedded_frames
      return unless response.media_type == "text/html"

      hosts = EmbedDomain.order(:hostname).pluck(:hostname).reject { |host| host == request.host.downcase }
      sources = hosts.map { |host| "https://#{host}" }
      sources << component_frame_url if Coplan.configuration.components_enabled
      policy = "frame-src #{sources.presence&.join(' ') || "'none'"}"
      existing = response.headers["Content-Security-Policy"]
      # Rails' middleware skips generating its policy when a response already
      # has a CSP header. Build the host policy first so we do not replace it.
      if (host_policy = request.content_security_policy)
        configured = host_policy.build(self, request.content_security_policy_nonce, request.content_security_policy_nonce_directives)
        if request.content_security_policy_report_only
          response.headers["Content-Security-Policy-Report-Only"] ||= configured
        else
          existing = [ existing.presence, configured.presence ].compact.join(", ")
        end
      end
      response.headers["Content-Security-Policy"] = [ existing.presence, policy ].compact.join(", ")
    end

    def current_user
      @current_coplan_user
    end

    def signed_in?
      current_user.present?
    end

    def authenticate_coplan_user!
      if request.get? && agent_request?
        render plain: agent_redirect_instructions, content_type: "text/markdown", status: :unauthorized
        return
      end

      @current_coplan_user = Coplan::Authentication.user_from_request(request)
      if @current_coplan_user
        # People sync leaves directory records passive; the first authenticated
        # Coplan request creates the person's own library.
        @current_coplan_user.library
      else
        if request.format.json?
          render json: { error: I18n.t("coplan.common.messages.your_session_ended_sign_in"),
                         code: "authentication_required", sign_in_path: Coplan.configuration.sign_in_path }, status: :unauthorized
        elsif Coplan.configuration.sign_in_path
          redirect_to Coplan.configuration.sign_in_path, alert: I18n.t("coplan.display.sign_in_required")
        else
          head :unauthorized
        end
      end
    end

    def set_coplan_current
      Coplan::Current.user = current_user
    end

    def show_api_tokens?
      Coplan.configuration.show_api_tokens?
    end

    def require_api_tokens_enabled
      head :not_found unless show_api_tokens?
    end

    def authorize!(record, action)
      policy_class = "Coplan::#{record.class.name.demodulize}Policy".constantize
      policy = policy_class.new(current_user, record)
      unless policy.public_send(action)
        raise NotAuthorizedError
      end
    end

    # Boolean form of authorize! for views that show or hide affordances.
    # Only safe in request-rendered templates — broadcast-rendered partials
    # have no current_user and must gate client-side instead.
    def allowed_to?(record, action)
      policy_class = "Coplan::#{record.class.name.demodulize}Policy".constantize
      policy_class.new(current_user, record).public_send(action)
    end
    helper_method :allowed_to?

    # A bottom-corner toast as a Turbo Stream — append it to any
    # turbo_stream response so in-place actions get feedback without a
    # top-of-page flash (which would mean scrolling the reader away).
    def toast_stream(message, kind)
      turbo_stream.append("coplan-toasts",
        helpers.content_tag(:div, message,
          class: "flash flash--#{kind} toasts__toast",
          role: "status",
          data: { controller: "coplan--toast" }))
    end

    # Fires once per successful, signed-in HTML GET. Skips Turbo Frame
    # requests (those are partial reloads within an already-counted page),
    # non-2xx responses, agent/API traffic, and anything that isn't HTML.
    def track_page_view
      return unless current_user
      return unless request.get?
      return unless response.media_type == "text/html"
      return unless response.status >= 200 && response.status < 300
      return if turbo_frame_request?
      return if agent_request?

      Coplan::Analytics.track(
        "page_view",
        user: current_user,
        path: request.path,
        controller: controller_path,
        action: action_name
      )
    end

    def set_agent_instructions_header
      response.headers["X-Agent-Instructions"] = coplan.agent_instructions_path
    end

    def agent_request?
      ua = request.user_agent.to_s
      ua.present? && !ua.start_with?("Mozilla")
    end

    def agent_redirect_instructions
      base = request.base_url
      <<~MARKDOWN
        # Coplan API

        You're accessing Coplan's web UI, which requires browser authentication.

        To interact with Coplan programmatically, use the API. Full instructions are at:

        #{base}#{coplan.agent_instructions_path}

        Read that document for authentication setup, endpoint reference, and usage examples.
      MARKDOWN
    end
  end
end
