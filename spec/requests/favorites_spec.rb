require "rails_helper"

RSpec.describe "Favorites", type: :request do
  let(:reader) { create(:coplan_user, name: "Hampton Reader") }
  let(:author) { create(:coplan_user, name: "Mateo Author") }
  let(:own_document) { create(:plan, :brainstorm, created_by_user: reader, title: "My own draft") }
  let(:shared_document) { create(:plan, :considering, created_by_user: author, title: "Shared roadmap") }
  let(:stream_headers) { { "Accept" => "text/vnd.turbo-stream.html" } }

  def favorite_links
    Nokogiri::HTML(response.body).css("#workspace-sidebar #favorite-documents a").map { |link| link["href"] }
  end

  it "requires a signed-in account to read or change favorites" do
    get library_page_path(reader)
    expect(response).to redirect_to(sign_in_path)

    expect { post plan_favorite_path(shared_document) }.not_to change(Coplan::PlanFavorite, :count)
    expect(response).to redirect_to(sign_in_path)
  end

  context "when signed in" do
    before { sign_in_as(reader) }

    it "redirects the old Favorites address to the viewer's library dashboard" do
      get favorites_path

      expect(response).to redirect_to(library_page_path(reader))
    end

    it "adds and removes a document from another library in place, safely on retries" do
      folder = create(:folder, created_by_user: author, name: "Roadmaps")
      Coplan::Plans::Place.call(plan: shared_document, folder: folder, actor: author)

      expect {
        2.times { post plan_favorite_path(shared_document), headers: stream_headers }
      }.to change { reader.plan_favorites.count }.by(1)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('target="plan-favorite"', 'aria-pressed="true"')
      expect(shared_document.reload.folder).to eq(folder)

      other_favorite = author.plan_favorites.create!(plan: shared_document, last_viewed_at: Time.current)
      expect {
        2.times { delete plan_favorite_path(shared_document), headers: stream_headers }
      }.to change { reader.plan_favorites.count }.by(-1)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('aria-pressed="false"')
      expect(Coplan::PlanFavorite.exists?(other_favorite.id)).to be(true)
    end

    it "lists only the viewer's bookmarks and changes their order on a real view" do
      unlisted = create(:plan, :brainstorm, created_by_user: author, title: "Unlisted link")
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 2.days.ago)
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: 1.day.ago)
      author.plan_favorites.create!(plan: unlisted, last_viewed_at: Time.current)

      get library_page_path(reader)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(favorite_links).to eq([ plan_page_path(shared_document), plan_page_path(own_document) ])

      get plan_page_path(own_document), headers: { "X-Sec-Purpose" => "prefetch" }
      expect(response.body).to include('data-coplan--presence-prefetched-value="true"')
      get library_page_path(reader)
      expect(favorite_links.first).to eq(plan_page_path(shared_document))

      get plan_page_path(own_document)
      expect(response.body).to include('aria-pressed="true"')
      get library_page_path(reader)
      expect(favorite_links.first).to eq(plan_page_path(own_document))

      post plan_favorite_path(unlisted)
      expect(response).to redirect_to(plan_page_path(unlisted))
      get library_page_path(reader)
      expect(favorite_links.first).to eq(plan_page_path(unlisted))
    end

    it "uses the document's current address after a library move" do
      post plan_favorite_path(shared_document)
      old_path = plan_page_path(shared_document)
      folder = create(:folder, created_by_user: author, name: "Moved")
      Coplan::Plans::Place.call(plan: shared_document, folder: folder, actor: author)

      get library_page_path(reader)
      expect(favorite_links).to eq([ plan_page_path(shared_document.reload) ])
      expect(favorite_links).not_to include(old_path)
    end

    it "loads root-library favorites without separate owner lookups or full-text search data" do
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 2.days.ago)
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: 1.day.ago)
      paths = [ plan_page_path(shared_document), plan_page_path(own_document) ]
      allow(Coplan::Library).to receive(:for).and_call_original
      queries = []
      capture_query = ->(*, payload) { queries << payload.fetch(:sql) }

      ActiveSupport::Notifications.subscribed(capture_query, "sql.active_record") { get library_page_path(reader) }

      expect(favorite_links).to eq(paths)
      expect(Coplan::Library).not_to have_received(:for).with(author)
      plan_query = queries.grep(/\bFROM ["`]?coplan_plans\b.*\bJOIN ["`]?coplan_plan_favorites\b/i).sole
      expect(plan_query).not_to match(/search_text|\.\*/i)
    end

    it "shows the same bookmarks while browsing a folder in your own library" do
      folder = create(:folder, created_by_user: reader, name: "Projects")
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: Time.current)

      get folder_page_path(folder)
      expect(favorite_links).to eq([ plan_page_path(shared_document) ])

      get library_page_path(author)
      expect(Nokogiri::HTML(response.body).at_css("#workspace-favorites")).to be_nil
    end

    it "honors the readability policy for both listing and saving documents" do
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: Time.current)
      allow_any_instance_of(Coplan::PlanPolicy).to receive(:show?).and_return(false)

      get library_page_path(reader)
      expect(favorite_links).to be_empty

      post plan_favorite_path(shared_document), headers: stream_headers
      expect(response).to have_http_status(:not_found)
    end
  end
end
