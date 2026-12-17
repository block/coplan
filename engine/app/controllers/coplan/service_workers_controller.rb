module Coplan
  class ServiceWorkersController < ApplicationController
    # Service worker registration runs from the browser without our session
    # cookie, and the SW URL needs to be public anyway.
    skip_before_action :authenticate_coplan_user!
    skip_before_action :verify_authenticity_token, raise: false

    SW_PATH     = Coplan::Engine.root.join("app/javascript/coplan_service_worker.js")
    SW_TEMPLATE = SW_PATH.read.freeze

    def show
      # No Service-Worker-Allowed header on purpose: default scope is the
      # SW's own directory, which is the engine mount point. Push events
      # fire regardless of scope, so this doesn't limit notification reach.
      #
      # Render inline rather than send_file: the JS lives inside the gem,
      # so any reverse proxy that intercepts X-Sendfile (NGINX et al) won't
      # reach it. The script is cached at boot, and each response embeds
      # the digested icon URL and the host's localized offline pages.
      response.headers["Cache-Control"] = "no-cache"
      icon = view_context.asset_path(view_context.coplan_logo_asset(format: :png))
      offline_pages = Coplan.configuration.ui_locales.index_with do |locale|
        view_context.render(partial: "coplan/service_workers/offline", locals: { locale: locale })
      end
      settings = {
        icon: icon,
        offlinePages: offline_pages,
        defaultLocale: Coplan.configuration.ui_default_locale
      }
      render plain: SW_TEMPLATE.sub("__COPLAN_PWA_SETTINGS__") { settings.to_json },
             content_type: "application/javascript"
    end
  end
end
