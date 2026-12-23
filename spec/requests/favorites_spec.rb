require "rails_helper"

RSpec.describe "Favorites", type: :request do
  let(:reader) { create(:coplan_user, name: "Hampton Reader") }
  let(:author) { create(:coplan_user, name: "Mateo Author") }
  let(:own_document) { create(:plan, :brainstorm, created_by_user: reader, title: "My own draft") }
  let(:shared_document) { create(:plan, :considering, created_by_user: author, title: "Shared roadmap") }
  let(:stream_headers) { { "Accept" => "text/vnd.turbo-stream.html" } }

  def favorite_links
    Nokogiri::HTML(response.body).css(".workspace__main #favorite-documents .plan-row__title").map { |link| link["href"] }
  end

  it "requires a signed-in account to read or change favorites" do
    get favorites_path
    expect(response).to redirect_to(sign_in_path)

    expect { post plan_favorite_path(shared_document) }.not_to change(Coplan::PlanFavorite, :count)
    expect(response).to redirect_to(sign_in_path)
  end

  context "when signed in" do
    before { sign_in_as(reader) }

    it "redirects the old personal address and its handle aliases to the site-wide view" do
      old_path = browse_favorites_path(handle: reader.library.handle)

      get old_path
      expect(response).to redirect_to(favorites_path)

      reader.library.update!(handle: "renamed-reader")
      get old_path
      expect(response).to redirect_to(favorites_path)
    end

    it "uses a standalone heading and the header search when Favorites is empty" do
      get favorites_path

      expect(response.parsed_body.at_css(".workspace__main h1").text).to eq("Favorites")
      expect(response.parsed_body.at_css(".workspace__main input[type='search']")).to be_nil
      expect(response.parsed_body.at_css("#search-modal select[name='scope'] option[selected]").text).to eq("Favorites")
      expect(response.parsed_body.at_css(".workspace__main [role='status']").text).to include("Star any document")
      expect(favorite_links).to be_empty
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

    it "removes and restores only the requested row and preserves its viewing time" do
      viewed_at = 2.days.ago.change(usec: 123_456)
      original = reader.plan_favorites.create!(plan: shared_document, last_viewed_at: viewed_at, last_viewed_revision: 1)
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 1.day.ago)
      path = plan_favorite_path(shared_document)

      patch path, params: { favorited: "false", surface: "favorites" }, headers: stream_headers
      expect(response).to have_http_status(:ok)
      streams = Nokogiri::HTML(response.body)
      row_id = ActionView::RecordIdentifier.dom_id(shared_document, :favorite_row)
      expect(streams.at_css("turbo-stream[action='remove']")["target"]).to eq(row_id)
      undo = streams.at_css("input[name='undo']")["value"]
      expect(reader.plan_favorites.exists?(plan: shared_document)).to be(false)

      params = { favorited: "true", surface: "favorites", undo: undo }
      patch plan_favorite_path(own_document), params: params, headers: stream_headers
      expect(response).to have_http_status(:unprocessable_content)

      sign_in_as(author)
      patch path, params: params, headers: stream_headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(author.plan_favorites).to be_empty

      sign_in_as(reader)
      2.times do
        patch path, params: params, headers: stream_headers
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('action="append" target="favorite-documents"', "Restored to favorites")
      end
      restored = reader.plan_favorites.find_by!(plan: shared_document)
      expect(restored).to have_attributes(id: original.id, last_viewed_at: viewed_at, last_viewed_revision: 1)
      expect(reader.plan_favorites.recently_viewed.pluck(:plan_id)).to eq([ own_document.id, shared_document.id ])
    end

    it "lists only the viewer's bookmarks and changes their order on a real view" do
      unlisted = create(:plan, :brainstorm, created_by_user: author, title: "Unlisted link")
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 2.days.ago)
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: 1.day.ago)
      author.plan_favorites.create!(plan: unlisted, last_viewed_at: Time.current)

      get favorites_path
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(favorite_links).to eq([ plan_page_path(shared_document), plan_page_path(own_document) ])

      get plan_page_path(own_document), headers: { "X-Sec-Purpose" => "prefetch" }
      expect(response.body).to include('data-coplan--presence-prefetched-value="true"')
      get favorites_path
      expect(favorite_links.first).to eq(plan_page_path(shared_document))

      get plan_page_path(own_document)
      expect(response.body).to include('aria-pressed="true"')
      get favorites_path
      expect(favorite_links.first).to eq(plan_page_path(own_document))

      post plan_favorite_path(unlisted)
      expect(response).to redirect_to(plan_page_path(unlisted))
      get favorites_path
      expect(favorite_links.first).to eq(plan_page_path(unlisted))
    end

    it "marks newer edits without reordering, and clears the badge only on a real view" do
      # The version time can be truncated to a second on an existing database.
      older = reader.plan_favorites.create!(plan: shared_document, last_viewed_at: Time.current, last_viewed_revision: 1)
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 1.minute.from_now, last_viewed_revision: 1)
      edit_stream = [ shared_document, :favorite_updates ]
      allow(Coplan::Broadcaster).to receive(:refresh_to).and_call_original
      edit = Coplan::Plans::ReplaceContent.call(plan: shared_document,
        new_content: "#{shared_document.current_content}\n\nNew roadmap detail.\n",
        base_revision: shared_document.current_revision, actor_type: "human", actor_id: author.id)
      expect(edit[:version]).to be_present
      edit.fetch(:version).update_columns(created_at: older.last_viewed_at.change(usec: 0))
      expect(Coplan::Broadcaster).to have_received(:refresh_to).with(edit_stream).once

      get favorites_path
      expect(favorite_links).to eq([ plan_page_path(own_document), plan_page_path(shared_document) ])
      expect(response.parsed_body.at_css(".plan-row__updated").parent.text).to include("Shared roadmap", "Updated")

      expect {
        get plan_page_path(shared_document), headers: { "X-Sec-Purpose" => "prefetch" }
      }.not_to change { older.reload.last_viewed_at }
      get favorites_path
      expect(response.parsed_body.at_css(".plan-row__updated")).to be_present

      get plan_page_path(shared_document)
      get favorites_path
      expect(response.parsed_body.at_css(".plan-row__updated")).to be_nil
    end

    it "uses the document's current address after a library move" do
      post plan_favorite_path(shared_document)
      old_path = plan_page_path(shared_document)
      folder = create(:folder, created_by_user: author, name: "Moved")
      Coplan::Plans::Place.call(plan: shared_document, folder: folder, actor: author)

      get favorites_path
      expect(favorite_links).to eq([ plan_page_path(shared_document.reload) ])
      expect(favorite_links).not_to include(old_path)
      row = response.parsed_body.at_css("#favorite-documents .plan-row")
      source = row.at_css(".plan-row__library")
      expect(source["href"]).to eq(library_page_path(author))
      expect(source.text.strip).to eq(author.name)
      expect(row.css(".plan-row__folder, .plan-row__time, .plan-row__avatar")).to be_empty
      expect(row.text).not_to include(folder.name)
    end

    it "refreshes open Favorites after membership and recency changes" do
      allow(Coplan::Broadcaster).to receive(:refresh_to).and_call_original
      allow(ActionCable.server).to receive(:broadcast).and_call_original
      stream = Coplan::PlanFavorite.stream_name(reader.id)
      button_stream = Coplan::PlanFavorite.button_stream_name(reader.id, shared_document.id)

      2.times { post plan_favorite_path(shared_document), headers: stream_headers }
      expect(Coplan::Broadcaster).to have_received(:refresh_to).with(stream).once
      expect(ActionCable.server).to have_received(:broadcast).with(button_stream, favorited: true).once

      travel 1.minute do
        get plan_page_path(shared_document)
      end
      expect(Coplan::Broadcaster).to have_received(:refresh_to).with(stream).twice

      2.times { delete plan_favorite_path(shared_document), headers: stream_headers }
      expect(Coplan::Broadcaster).to have_received(:refresh_to).with(stream).exactly(3).times
      expect(ActionCable.server).to have_received(:broadcast).with(button_stream, favorited: false).once
    end

    it "still saves, opens, and removes a favorite when live refresh delivery fails" do
      stream = Coplan::PlanFavorite.stream_name(reader.id)
      allow(Coplan::Broadcaster).to receive(:refresh_to).and_call_original
      allow(Coplan::Broadcaster).to receive(:refresh_to).with(stream).and_raise(ActiveRecord::ConnectionNotEstablished)

      post plan_favorite_path(shared_document), headers: stream_headers
      expect(response).to have_http_status(:ok)
      favorite = reader.plan_favorites.find_by!(plan: shared_document)

      travel 1.minute do
        expect { get plan_page_path(shared_document) }.to change { favorite.reload.last_viewed_at }
        expect(response).to have_http_status(:ok)
      end

      delete plan_favorite_path(shared_document), headers: stream_headers
      expect(response).to have_http_status(:ok)
      expect(reader.plan_favorites).to be_empty
    end

    it "subscribes to the viewer's Favorites and each distinct source library" do
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 2.days.ago)
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: 1.day.ago)
      reader.plan_favorites.create!(plan: create(:plan, created_by_user: author), last_viewed_at: Time.current)

      get favorites_path

      streams = response.parsed_body.css("turbo-cable-stream-source").map do |source|
        Turbo.signed_stream_verifier.verified(source["signed-stream-name"])
      end
      expect(streams).to include(Coplan::PlanFavorite.stream_name(reader.id))
      expect(streams.count(reader.library.to_gid_param)).to eq(1)
      expect(streams.count(author.library.to_gid_param)).to eq(1)
    end

    it "loads root-library favorites without separate owner lookups or full-text search data" do
      reader.plan_favorites.create!(plan: own_document, last_viewed_at: 2.days.ago)
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: 1.day.ago)
      paths = [ plan_page_path(shared_document), plan_page_path(own_document) ]
      allow(Coplan::Library).to receive(:for).and_call_original
      queries = []
      capture_query = ->(*, payload) { queries << payload.fetch(:sql) }

      ActiveSupport::Notifications.subscribed(capture_query, "sql.active_record") { get favorites_path }

      expect(favorite_links).to eq(paths)
      expect(Coplan::Library).not_to have_received(:for).with(author)
      plan_query = queries.grep(/\bFROM ["`]?coplan_plans\b.*\bJOIN ["`]?coplan_plan_favorites\b/i).sole
      expect(plan_query).not_to match(/search_text|\.\*/i)
    end

    it "keeps many favorites behind one sidebar entry, separate from real folders" do
      folder = create(:folder, created_by_user: reader, name: "Favorites")
      documents = create_list(:plan, 21, :considering, created_by_user: author)
      documents.each { |plan| reader.plan_favorites.create!(plan: plan, last_viewed_at: Time.current) }

      get folder_page_path(folder)
      expect(response).to have_http_status(:ok)
      sidebar = Nokogiri::HTML(response.body).at_css("#workspace-sidebar")
      root_links = sidebar.css(".folder-tree--rooted > li > .folder-tree__link--root")
      expect(root_links.map { |link| link["href"] }).to eq([ library_page_path(reader), favorites_path ])
      expect(sidebar.at_css(".folder-tree--nested a")&.[]("href")).to eq(folder_page_path(folder))
      expect(sidebar.css(".sidebar__heading").map { |heading| heading.text.strip }).not_to include("Folders")
      expect(favorite_links).to be_empty

      get favorites_path
      expect(favorite_links).to match_array(documents.map { |plan| plan_page_path(plan) })
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("#workspace-favorites")["aria-current"]).to eq("page")
      expect(page.at_css("#workspace-favorites svg")).to be_present
      expect(page.at_css(".workspace__main h1").text).to eq("Favorites")
      expect(page.at_css(".workspace-crumbs")).to be_nil
      expect(page.at_css(".workspace")["data-controller"]).to include("coplan--folder-dnd")
      expect(page.at_css(".workspace__main")["data-action"]).to be_nil
      expect(page.css(".workspace__main .folder-row, .workspace__main .workspace-add, #favorite-documents [draggable='true']")).to be_empty
    end

    it "links to the viewer's site-wide Favorites from other libraries" do
      get library_page_path(author)
      expect(response.parsed_body.at_css("#workspace-favorites")["href"]).to eq(favorites_path)

      get browse_favorites_path(handle: author.library.handle)
      expect(response).to have_http_status(:not_found)
    end

    it "honors the readability policy for both listing and saving documents" do
      reader.plan_favorites.create!(plan: shared_document, last_viewed_at: Time.current)
      allow_any_instance_of(Coplan::PlanPolicy).to receive(:show?).and_return(false)

      get favorites_path
      expect(favorite_links).to be_empty

      post plan_favorite_path(shared_document), headers: stream_headers
      expect(response).to have_http_status(:not_found)
    end
  end
end
