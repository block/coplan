require "rails_helper"

RSpec.describe "PWA manifest", type: :request do
  it "provides public installation metadata and usable icons" do
    get pwa_manifest_path

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/manifest+json")
    expect(response.headers["Cache-Control"]).to include("public")
    manifest = JSON.parse(response.body)
    expect(manifest).to include(
      "id" => root_path, "start_url" => root_path, "scope" => root_path,
      "name" => "Coplan", "display" => "standalone"
    )
    expect(manifest.fetch("icons").pluck("sizes")).to include("192x192", "512x512")
    expect(manifest.fetch("icons")).to include(hash_including("sizes" => "512x512", "purpose" => "maskable"))
    manifest.fetch("icons").each do |icon|
      get icon.fetch("src")
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/png")
    end
  end

  it "keeps the app identity, start page, and scope within the mount point" do
    get pwa_manifest_path, env: { "SCRIPT_NAME" => "/coplan" }

    expect(JSON.parse(response.body)).to include(
      "id" => "/coplan/", "start_url" => "/coplan/", "scope" => "/coplan/"
    )
  end

  it "links the manifest and the service worker without Web Push configured" do
    allow(Coplan.configuration).to receive(:web_push_configured?).and_return(false)

    get root_path

    expect(response.parsed_body.at_css("link[rel=manifest]")["href"]).to eq(pwa_manifest_path)
    expect(response.parsed_body.at_css("meta[name=coplan-service-worker-url]")["content"]).to eq(service_worker_path)
  end
end
