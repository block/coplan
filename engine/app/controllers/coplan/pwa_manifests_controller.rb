module Coplan
  class PwaManifestsController < ApplicationController
    skip_before_action :authenticate_coplan_user!

    def show
      root_path = coplan.root_path
      expires_in 5.minutes, public: true
      render json: {
        id: root_path,
        name: "Coplan",
        short_name: "Coplan",
        start_url: root_path,
        scope: root_path,
        display: "standalone",
        background_color: "#fdfdfc",
        theme_color: "#fdfdfc",
        icons: [
          { src: helpers.asset_path(helpers.coplan_logo_asset(format: :png)), sizes: "192x192", type: "image/png" },
          { src: helpers.asset_path("coplan/pwa-icon.png"), sizes: "512x512", type: "image/png" },
          { src: helpers.asset_path("coplan/pwa-icon-maskable.png"), sizes: "512x512", type: "image/png", purpose: "maskable" }
        ]
      }, content_type: "application/manifest+json"
    end
  end
end
