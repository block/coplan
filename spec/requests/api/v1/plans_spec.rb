require "rails_helper"

RSpec.describe "Api::V1::Plans", type: :request do
  # These examples configure their own catalog. Seeded reference data must
  # not determine their fixtures or the order in which they pass.
  before { Coplan::PlanType.delete_all }

  let(:alice) { create(:coplan_user, :admin) }
  let(:carol) { create(:coplan_user, :admin) }
  let(:alice_token) { create(:api_token, user: alice, raw_token: "test-token-alice", agent_name: "Claude") }
  let(:carol_token) { create(:api_token, user: carol, raw_token: "test-token-carol") }
  let(:revoked_token) { create(:api_token, :revoked, user: alice, raw_token: "test-token-revoked") }
  let(:headers) { { "Authorization" => "Bearer test-token-alice" } }
  let(:plan) { create(:plan, :considering, created_by_user: alice, title: "Acme Roadmap") }

  before do
    alice_token # ensure token exists
  end

  # Counts the index's queries against one set of tables rather than all of
  # them: each preload spec below is about a single field, and a total would
  # fail for an unrelated query and then get bumped to whatever number made
  # it pass. The assertion is a shape — the cost doesn't follow the list —
  # not a magic number.
  def index_queries_touching(table_pattern)
    count = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      next if payload[:name].to_s =~ /SCHEMA|TRANSACTION/
      count += 1 if payload[:sql].to_s.match?(table_pattern)
    end
    get api_v1_plans_path, headers: headers
    ActiveSupport::Notifications.unsubscribe(sub)
    expect(response).to have_http_status(:success)
    count
  end

  # Every row carries `url` and `folder_path`, and both want the plan's
  # whole location — the folder's ancestors, and the library for its handle.
  # Reached through the associations that's several queries per plan on a
  # list agents page through, so the location is preloaded.
  it "reads each plan's location once for the whole index, not once per plan" do
    file_plans = lambda do |count, prefix|
      count.times do |i|
        folder = Coplan::Folder.find_or_create_by_path!("#{prefix} #{i}/Q3/Android/Rollout/Retro", library: alice.library)
        Coplan::Plans::Place.call(plan: create(:plan, :considering, created_by_user: alice, title: "#{prefix} #{i}"), folder: folder, actor: alice)
      end
    end

    file_plans.call(3, "Roadmap")
    few = index_queries_touching(/coplan_(plan_placements|folders|libraries)/)

    file_plans.call(27, "Later")
    many = index_queries_touching(/coplan_(plan_placements|folders|libraries)/)

    body = JSON.parse(response.body)
    expect(body.size).to eq(30)
    # The preload has to be right, not just cheap — thirty distinct addresses,
    # each naming the folder the plan is actually in.
    expect(body.map { |p| p["url"] }.uniq.size).to eq(30)
    expected_paths = (0...3).map { |i| "Roadmap #{i}/Q3/Android/Rollout/Retro" } +
      (0...27).map { |i| "Later #{i}/Q3/Android/Rollout/Retro" }
    expect(body.map { |p| p["folder_path"] }).to match_array(expected_paths)
    expect(many).to eq(few)
  end

  # Same story for `tags`: `tag_names` reads them straight off the plan when
  # they're loaded, and queries for them when they aren't, so leaving them
  # out of the index's eager loads costs a query a row.
  it "reads every plan's tags once for the whole index, not once per plan" do
    tag_plans = lambda do |count, prefix|
      count.times do |i|
        plan = create(:plan, :considering, created_by_user: alice, title: "#{prefix} #{i}")
        plan.tag_names = [ "roadmap", "#{prefix.downcase}-#{i}" ]
      end
    end

    tag_plans.call(3, "Roadmap")
    few = index_queries_touching(/coplan_(tags|plan_tags)/)

    tag_plans.call(27, "Later")
    many = index_queries_touching(/coplan_(tags|plan_tags)/)

    body = JSON.parse(response.body)
    expect(body.size).to eq(30)
    # Cheap and correct: each plan still gets its own two tags, not another's.
    expected = (0...3).map { |i| [ "roadmap", "roadmap-#{i}" ] } +
      (0...27).map { |i| [ "later-#{i}", "roadmap" ] }
    expect(body.map { |p| p["tags"].sort }.sort).to eq(expected.map(&:sort).sort)
    expect(many).to eq(few)
  end

  it "index returns plans" do
    plan # trigger creation
    get api_v1_plans_path, headers: headers
    expect(response).to have_http_status(:success)
    plans = JSON.parse(response.body)
    expect(plans.any? { |p| p["title"] == "Acme Roadmap" }).to be true
  end

  it "index shows all non-brainstorm plans to any authenticated user" do
    plan # trigger creation
    carol_token # ensure token exists
    get api_v1_plans_path, headers: { "Authorization" => "Bearer test-token-carol" }
    expect(response).to have_http_status(:success)
    plans = JSON.parse(response.body)
    expect(plans.any? { |p| p["title"] == "Acme Roadmap" }).to be true
  end

  it "index requires auth" do
    get api_v1_plans_path
    expect(response).to have_http_status(:unauthorized)
  end

  it "index with revoked token" do
    revoked_token # ensure token exists
    get api_v1_plans_path, headers: { "Authorization" => "Bearer test-token-revoked" }
    expect(response).to have_http_status(:unauthorized)
  end

  it "show returns plan" do
    get api_v1_plan_path(plan), headers: headers
    expect(response).to have_http_status(:success)
    body = JSON.parse(response.body)
    expect(body["title"]).to eq("Acme Roadmap")
    expect(body["current_content"]).to be_present
  end

  describe "plan url" do
    it "uses the request's host by default" do
      get api_v1_plan_path(plan), headers: headers
      body = JSON.parse(response.body)
      expect(body["url"]).to eq("http://www.example.com#{Coplan::Urls::Canonical.plan_path(plan)}")
    end

    # Agents call the API on one host while people browse another; the
    # link they hand over has to be the one people use. Hosts say which
    # with Rails' own default_url_options.
    it "uses the host's default_url_options instead of the API host" do
      original = ActionController::API.default_url_options
      ActionController::API.default_url_options = { host: "coplan.example.org", protocol: "https" }
      get api_v1_plan_path(plan), headers: headers
      body = JSON.parse(response.body)
      expect(body["url"]).to eq("https://coplan.example.org#{Coplan::Urls::Canonical.plan_path(plan)}")
    ensure
      ActionController::API.default_url_options = original
    end
  end

  it "show returns plan for any authenticated user" do
    carol_token # ensure token exists
    get api_v1_plan_path(plan), headers: { "Authorization" => "Bearer test-token-carol" }
    expect(response).to have_http_status(:success)
  end

  it "create creates new plan" do
    expect {
      post api_v1_plans_path, params: { title: "API Plan", content: "# API Plan\n\nCreated via API." }, headers: headers, as: :json
    }.to change(Coplan::Plan, :count).by(1)
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["title"]).to eq("API Plan")
    expect(body["current_revision"]).to eq(1)

    version = Coplan::Plan.find(body.fetch("id")).current_plan_version
    expect(version).to have_attributes(
      actor_type: "local_agent",
      actor_id: alice.id,
      agent_name: "Claude",
      api_token_id: alice_token.id
    )
  end

  it "create without plan_type files the plan under the General catch-all" do
    post api_v1_plans_path, params: { title: "Untyped Plan", content: "# Untyped" }, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["plan_type_name"]).to eq("General")
  end

  it "create with plan_type by name" do
    plan_type = create(:plan_type, name: "design-doc")
    post api_v1_plans_path, params: { title: "Typed Plan", content: "# Typed", plan_type: "design-doc" }, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["plan_type_id"]).to eq(plan_type.id)
    expect(body["plan_type_name"]).to eq("design-doc")
  end

  # The documented /agent-instructions payload sends "general" while the
  # built-in type is stored as "General" — resolution must not depend on the
  # database's collation being case-insensitive (MySQL's usually is,
  # PostgreSQL's isn't).
  it "create resolves plan_type case-insensitively" do
    plan_type = create(:plan_type, name: "General")
    post api_v1_plans_path, params: { title: "My Plan", content: "# My Plan\n\nContent here.", plan_type: "general" }, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    body = JSON.parse(response.body)
    expect(body["plan_type_id"]).to eq(plan_type.id)
    expect(body["plan_type_name"]).to eq("General")
  end

  it "create with unknown plan_type returns 422 with available types" do
    create(:plan_type, name: "design-doc")
    create(:plan_type, name: "rfc")
    post api_v1_plans_path, params: { title: "Bad Type", plan_type: "nope" }, headers: headers, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    body = JSON.parse(response.body)
    expect(body["error"]).to include("nope")
    expect(body["error"]).to include("design-doc")
    expect(body["error"]).to include("rfc")
  end

  it "creates without metadata and normalizes a missing heading" do
    post api_v1_plans_path, params: { content: "no title" }, headers: headers, as: :json
    expect(response).to have_http_status(:created)
    expect(JSON.parse(response.body)["title"]).to eq("Untitled")
  end

  describe "references on plan writes" do
    let(:reference) { { url: "https://github.com/example/project", key: "project", title: "Project" } }

    it "rejects a non-object entry before creating a plan or folder" do
      expect {
        post api_v1_plans_path, params: { content: "# Plan", folder_path: "New Folder", references: [ reference, [] ] },
          headers: headers, as: :json
      }.not_to change(Coplan::Plan, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.fetch("error")).to eq("references[1] must be an object")
      expect(alice.library.folders).to be_empty
    end

    it "rejects a non-object entry before saving references or metadata" do
      patch api_v1_plan_path(plan), params: { archived: true, references: [ reference, [] ] }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.fetch("error")).to eq("references[1] must be an object")
      expect(plan.reload).not_to be_archived
      expect(plan.references).to be_empty
    end

    it "rejects an object in place of the references array" do
      post api_v1_plans_path, params: { content: "# Plan", references: reference }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.fetch("error")).to eq("references must be an array")
    end

    it "still treats a null references field as omitted" do
      patch api_v1_plan_path(plan), params: { archived: true, references: nil }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(plan.reload).to be_archived
    end

    it "continues to create and update object references" do
      post api_v1_plans_path, params: { content: "# Plan", references: [ reference ] }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      created_plan = Coplan::Plan.find(response.parsed_body.fetch("id"))
      expect(created_plan.references.sole).to have_attributes(reference.merge(reference_type: "repository", source: "explicit"))

      patch api_v1_plan_path(created_plan), params: { references: [ reference.merge(title: "New title") ] }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(created_plan.references.reload.sole.title).to eq("New title")
    end
  end

  describe "filing on create" do
    it "files the plan via folder_path, creating the hierarchy in the caller's library" do
      post api_v1_plans_path, params: { title: "Filed Plan", content: "# Filed", folder_path: "Team EBT/Q3/Android/Rollout/Retro" }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      body = JSON.parse(response.body)
      expect(body["folder_path"]).to eq("Team EBT/Q3/Android/Rollout/Retro")

      placement = alice.library.placements.find_by(plan_id: body.fetch("id"))
      expect(placement.folder.path).to eq("Team EBT/Q3/Android/Rollout/Retro")
      expect(alice.library.folders.count).to eq(5)
    end

    it "rolls back a create with a sixth folder level" do
      expect {
        post api_v1_plans_path, params: { title: "Too deep", content: "# Plan", folder_path: "A/B/C/D/E/F" }, headers: headers, as: :json
      }.not_to change(Coplan::Plan, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(alice.library.folders).to be_empty
    end

    it "files the plan via folder_id" do
      folder = create(:folder, name: "Infra", created_by_user: alice)
      post api_v1_plans_path, params: { title: "Filed Plan", content: "# Filed", folder_id: folder.id }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(JSON.parse(response.body)["folder_id"]).to eq(folder.id)
    end

    it "records the filing in the library audit log with agent attribution" do
      post api_v1_plans_path, params: { title: "Filed Plan", content: "# Filed", folder_path: "Infra" }, headers: headers, as: :json
      expect(response).to have_http_status(:created)

      event = alice.library.library_events.find_by(event_type: "plan_filed")
      expect(event).to be_present
      expect(event.actor_type).to eq("local_agent")
      expect(event.agent_name).to eq("Claude")
    end

    it "rolls back the whole create when the folder_id is unknown" do
      expect {
        post api_v1_plans_path, params: { title: "Doomed Plan", content: "# Doomed", folder_id: "nope" }, headers: headers, as: :json
      }.not_to change(Coplan::Plan, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to include("Unknown folder_id")
    end

    it "does not emit a plan_created analytics event for a rolled-back create" do
      events = capture_analytics_events do
        post api_v1_plans_path, params: { title: "Doomed Plan", content: "# Doomed", folder_id: "nope" }, headers: headers, as: :json
      end
      expect(response).to have_http_status(:unprocessable_content)
      expect(events.select { |name, _| name == "plan_created" }).to be_empty
    end

    it "emits plan_created exactly once for a successful filed create" do
      events = capture_analytics_events do
        post api_v1_plans_path, params: { title: "Filed Plan", content: "# Filed", folder_path: "Infra" }, headers: headers, as: :json
      end
      expect(response).to have_http_status(:created)
      expect(events.select { |name, _| name == "plan_created" }.length).to eq(1)
    end
  end

  it "retains publication history and analytics after broadcasting the header" do
    draft = create(:plan, visibility: "draft", created_by_user: alice)
    allow(Coplan::Analytics).to receive(:track)

    patch api_v1_plan_path(draft), params: { visibility: "published" }, headers: headers, as: :json

    expect(response).to have_http_status(:success)
    expect(draft.plan_events.where(event_type: "published")).to exist
    expect(Coplan::Analytics).to have_received(:track).with("plan_published",
      user: alice, plan_id: draft.id, plan_type_id: draft.plan_type_id, via: "api")
  end

  describe "retyping via update" do
    let!(:scratchpad) { create(:plan_type, name: "Scratchpad", default_tags: []) }
    let!(:design) { create(:plan_type, name: "Engineering Design", default_tags: [ "design" ]) }

    it "changes the plan's type, adopts default_tags, and logs events" do
      typed_plan = create(:plan, :considering, created_by_user: alice, plan_type: scratchpad)

      allow(Coplan::Broadcaster).to receive(:replace_to).and_call_original
      patch api_v1_plan_path(typed_plan), params: { plan_type: "engineering design" }, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)
      expect(body["plan_type_name"]).to eq("Engineering Design")
      expect(Coplan::Broadcaster).to have_received(:replace_to).with(typed_plan,
        target: "plan-nav-context", partial: "coplan/plans/nav_context", locals: { plan: typed_plan })
      expect(body["tags"]).to include("design")

      type_event = typed_plan.plan_events.find_by(event_type: "plan_type_changed")
      expect(type_event.before_value).to eq("Scratchpad")
      expect(type_event.after_value).to eq("Engineering Design")
      expect(typed_plan.plan_events.where(event_type: "tag_added", after_value: "design")).to exist
    end

    it "keeps existing tags on retype" do
      typed_plan = create(:plan, :considering, created_by_user: alice, plan_type: scratchpad)
      typed_plan.tag_names = [ "pricing" ]

      patch api_v1_plan_path(typed_plan), params: { plan_type: "Engineering Design" }, headers: headers, as: :json

      expect(JSON.parse(response.body)["tags"]).to match_array([ "pricing", "design" ])
    end

    it "is a no-op event-wise when the type is unchanged" do
      typed_plan = create(:plan, :considering, created_by_user: alice, plan_type: design)

      patch api_v1_plan_path(typed_plan), params: { plan_type: "Engineering Design" }, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(typed_plan.plan_events.where(event_type: "plan_type_changed")).not_to exist
    end

    it "rejects an unknown plan_type with the valid names" do
      typed_plan = create(:plan, :considering, created_by_user: alice, plan_type: scratchpad)

      patch api_v1_plan_path(typed_plan), params: { plan_type: "nope" }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to include("Scratchpad")
      expect(typed_plan.reload.plan_type).to eq(scratchpad)
    end

    it "rejects a blank plan_type — every plan has a type" do
      typed_plan = create(:plan, :considering, created_by_user: alice, plan_type: scratchpad)

      patch api_v1_plan_path(typed_plan), params: { plan_type: "" }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(JSON.parse(response.body)["error"]).to include("cannot be blank")
    end
  end

  describe "tags on create" do
    it "applies the plan type's default_tags" do
      create(:plan_type, name: "design-doc", default_tags: [ "design", "architecture" ])
      post api_v1_plans_path, params: { title: "Tagged Plan", content: "# Tagged", plan_type: "design-doc" }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(JSON.parse(response.body)["tags"]).to match_array([ "design", "architecture" ])
    end

    it "merges explicit tags with the type's default_tags" do
      create(:plan_type, name: "design-doc", default_tags: [ "design" ])
      post api_v1_plans_path, params: { title: "Tagged Plan", content: "# Tagged", plan_type: "design-doc", tags: [ "pricing", "design" ] }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(JSON.parse(response.body)["tags"]).to match_array([ "design", "pricing" ])
    end

    it "accepts explicit tags without a plan_type" do
      post api_v1_plans_path, params: { title: "Tagged Plan", content: "# Tagged", tags: [ "pricing" ] }, headers: headers, as: :json
      expect(response).to have_http_status(:created)
      expect(JSON.parse(response.body)["tags"]).to eq([ "pricing" ])
    end
  end

  describe "PATCH /api/v1/plans/:id" do
    it "ignores the legacy metadata title" do
      patch api_v1_plan_path(plan), params: { title: "New Title" }, headers: headers, as: :json
      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)
      expect(body["title"]).to eq("Acme Roadmap")
      expect(plan.reload.title).to eq("Acme Roadmap")
    end

    it "does not broadcast a rename for ignored legacy metadata" do
      targets = []
      allow(Coplan::Broadcaster).to receive(:replace_to) { |_plan, **kwargs| targets << kwargs[:target] }
      patch api_v1_plan_path(plan), params: { title: "New Title" }, headers: headers, as: :json
      expect(targets).not_to include("plan-title", "plan-nav-context")
    end

    it "leaves the title alone when the title did not change" do
      targets = []
      allow(Coplan::Broadcaster).to receive(:replace_to) { |_plan, **kwargs| targets << kwargs[:target] }
      patch api_v1_plan_path(plan), params: { tags: [ "infra" ] }, headers: headers, as: :json
      expect(targets).not_to include("plan-title")
    end

    it "maps legacy status writes onto visibility/archived" do
      draft = create(:plan, :draft, created_by_user: alice)
      patch api_v1_plan_path(draft), params: { status: "developing" }, headers: headers, as: :json
      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)
      expect(body["visibility"]).to eq("published")
      # Legacy echo: active published plans read back as "considering".
      expect(body["status"]).to eq("considering")
      expect(draft.reload.published?).to be(true)
    end

    it "updates plan tags" do
      patch api_v1_plan_path(plan), params: { tags: [ "infra", "api" ] }, headers: headers, as: :json
      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)
      expect(body["tags"]).to match_array([ "infra", "api" ])
      expect(plan.reload.tag_names).to match_array([ "infra", "api" ])
    end

    it "updates multiple fields at once" do
      patch api_v1_plan_path(plan), params: { title: "Updated", archived: true, tags: [ "v2" ] }, headers: headers, as: :json
      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)
      expect(body["title"]).to eq("Acme Roadmap")
      expect(body["archived"]).to be(true)
      expect(body["tags"]).to eq([ "v2" ])
    end

    it "leaves unchanged fields alone" do
      original_title = plan.title
      patch api_v1_plan_path(plan), params: { tags: [ "new-tag" ] }, headers: headers, as: :json
      expect(response).to have_http_status(:success)
      expect(plan.reload.title).to eq(original_title)
    end

    it "rejects invalid status" do
      patch api_v1_plan_path(plan), params: { status: "invalid" }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "returns 403 for non-author (carol)" do
      carol_token
      patch api_v1_plan_path(plan), params: { title: "Hacked" }, headers: { "Authorization" => "Bearer test-token-carol" }, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 for non-author" do
      bob = create(:coplan_user)
      bob_token = create(:api_token, user: bob, raw_token: "test-token-bob")
      patch api_v1_plan_path(plan), params: { title: "Nope" }, headers: { "Authorization" => "Bearer test-token-bob" }, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "requires auth" do
      patch api_v1_plan_path(plan), params: { title: "No Auth" }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    describe "folder assignment (placements in the caller's library)" do
      def alice_placement
        alice.library.placements.find_by(plan_id: plan.id)
      end

      [ { archived: true }, { status: "abandoned" } ].each do |archive_params|
        %i[folder_id folder_path].each do |folder_param|
          it "skips redirects when #{archive_params} archives a private plan while moving by #{folder_param}" do
            draft = create(:plan, :draft, created_by_user: alice, title: "Private roadmap")
            folder = create(:folder, name: "Archive", created_by_user: alice)
            folder_value = folder_param == :folder_id ? folder.id : folder.path

            expect {
              patch api_v1_plan_path(draft), params: archive_params.merge(folder_param => folder_value),
                headers: headers, as: :json
            }.not_to change(Coplan::UrlAlias, :count)

            expect(response).to have_http_status(:success)
            expect(draft.reload).to be_archived
            expect(draft.folder).to eq(folder)
            expect(draft.plan_events.where(event_type: "archived")).to exist
          end
        end
      end

      it "preserves old links when restoring, moving, and retitling a private plan together" do
        draft = create(:plan, :archived, visibility: "draft", created_by_user: alice, title: "Private roadmap")
        old_path = draft.url_path

        patch api_v1_plan_path(draft), params: { archived: false, folder_path: "Active", title: "Current roadmap" },
          headers: headers, as: :json

        expect(response).to have_http_status(:success)
        expect(draft.reload).not_to be_archived
        expect(draft).to be_draft
        expect(draft.folder.path).to eq("Active")
        expect(Coplan::UrlAlias.rewrite(old_path)).to eq(draft.url_path)
        expect(draft.plan_events.where(event_type: "unarchived")).to exist
      end

      [ true, false ].each do |archived|
        it "refreshes a stale archival snapshot before moving a now-#{archived ? 'archived' : 'active'} private plan" do
          draft = create(:plan, :draft, created_by_user: alice, title: "Private roadmap",
            archived_at: archived ? nil : Time.current)
          old_path = draft.url_path
          folder = create(:folder, name: "Destination", created_by_user: alice)
          # The request loaded this instance before another request
          # changed archival state. The real row lock must refresh it.
          Coplan::Plan.where(id: draft.id).update_all(archived_at: archived ? Time.current : nil)
          allow(Coplan::Plan).to receive(:find_by).and_call_original
          allow(Coplan::Plan).to receive(:find_by).with(id: draft.id).and_return(draft)

          patch api_v1_plan_path(draft), params: { folder_id: folder.id }, headers: headers, as: :json

          expect(response).to have_http_status(:success)
          expect(draft.reload.archived?).to eq(archived)
          expect(draft.folder).to eq(folder)
          expect(Coplan::UrlAlias.rewrite(old_path)).to eq(archived ? nil : draft.url_path)
        end
      end

      it "shelves the plan in a folder by folder_id and logs an event" do
        folder = create(:folder, name: "Infra", created_by_user: alice)
        expect {
          patch api_v1_plan_path(plan), params: { folder_id: folder.id }, headers: headers, as: :json
        }.to change(Coplan::PlanEvent, :count).by(1)
        expect(response).to have_http_status(:success)
        body = JSON.parse(response.body)
        expect(body["folder_id"]).to eq(folder.id)
        expect(body["folder_path"]).to eq("Infra")
        expect(alice_placement.folder).to eq(folder)

        event = Coplan::PlanEvent.order(:created_at).last
        expect(event.event_type).to eq("moved_to_folder")
        expect(event.field).to eq("folder")
        expect(event.before_value).to be_nil
        expect(event.after_value).to eq("Infra")
      end

      it "finds-or-creates the hierarchy in the caller's library via folder_path" do
        expect {
          patch api_v1_plan_path(plan), params: { folder_path: "Team EBT/Q3" }, headers: headers, as: :json
        }.to change(Coplan::Folder, :count).by(2)
        expect(response).to have_http_status(:success)
        expect(JSON.parse(response.body)["folder_path"]).to eq("Team EBT/Q3")
        expect(alice_placement.folder.path).to eq("Team EBT/Q3")
        expect(alice_placement.folder.library).to eq(alice.library)
      end

      it "reuses existing folders via folder_path" do
        root = create(:folder, name: "Team EBT", created_by_user: alice)
        sub = create(:folder, name: "Q3", parent: root, created_by_user: alice, library: root.library)
        expect {
          patch api_v1_plan_path(plan), params: { folder_path: "Team EBT/Q3" }, headers: headers, as: :json
        }.not_to change(Coplan::Folder, :count)
        expect(alice_placement.folder).to eq(sub)
      end

      it "rejects a folder_id from someone else's library" do
        other_folder = create(:folder, name: "Not Yours")
        patch api_v1_plan_path(plan), params: { folder_id: other_folder.id }, headers: headers, as: :json
        expect(response).to have_http_status(:unprocessable_content)
        expect(alice_placement).to be_nil
      end

      it "takes the plan off the shelf with a blank folder_id" do
        folder = create(:folder, name: "Infra", created_by_user: alice)
        Coplan::Plans::Place.call(plan: plan, folder: folder, actor: alice)

        patch api_v1_plan_path(plan), params: { folder_id: "" }, headers: headers, as: :json
        expect(response).to have_http_status(:success)
        expect(alice_placement).to be_nil

        event = Coplan::PlanEvent.order(:created_at).last
        expect(event.event_type).to eq("moved_to_folder")
        expect(event.before_value).to eq("Infra")
        expect(event.after_value).to be_nil
      end

      it "rejects an unknown folder_id" do
        patch api_v1_plan_path(plan), params: { folder_id: "nope" }, headers: headers, as: :json
        expect(response).to have_http_status(:unprocessable_content)
        expect(JSON.parse(response.body)["error"]).to include("Unknown folder_id")
        expect(alice_placement).to be_nil
      end

      it "rejects a folder_path deeper than the max depth" do
        original_title = plan.title
        expect {
          patch api_v1_plan_path(plan), params: { title: "Too deep", folder_path: "A/B/C/D/E/F" }, headers: headers, as: :json
        }.not_to change(Coplan::Folder, :count)
        expect(response).to have_http_status(:unprocessable_content)
        expect(plan.reload.title).to eq(original_title)
        expect(alice_placement).to be_nil
      end

      it "does not log an event when the folder is unchanged" do
        folder = create(:folder, name: "Infra", created_by_user: alice)
        Coplan::Plans::Place.call(plan: plan, folder: folder, actor: alice)
        expect {
          patch api_v1_plan_path(plan), params: { folder_id: folder.id }, headers: headers, as: :json
        }.not_to change(Coplan::PlanEvent, :count)
      end

      it "rolls back folder_path creation when the rest of the update fails" do
        patch api_v1_plan_path(plan),
          params: { folder_path: "New Team/Sub", status: "bogus" },
          headers: headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(alice_placement).to be_nil
        # The invalid status aborted the whole update — no orphaned
        # folders left behind for a move that never happened.
        expect(Coplan::Folder.count).to eq(0)
      end
    end
  end

  it "versions returns version list" do
    get versions_api_v1_plan_path(plan), headers: headers
    expect(response).to have_http_status(:success)
    versions = JSON.parse(response.body)
    expect(versions.any? { |v| v["revision"] == 1 }).to be true
  end

  it "versions lists metadata without reading stored bodies" do
    create(:plan_version, plan: plan, revision: 2, content_markdown: "# Acme Roadmap\n\nNext\n", diff_unified: "+Next\n")

    reads = multi_row_version_body_reads { get versions_api_v1_plan_path(plan), headers: headers }

    expect(response).to have_http_status(:success)
    expect(reads).to be_empty
    expect(JSON.parse(response.body).map(&:keys)).to all(eq(%w[id revision content_sha256 actor_type change_summary created_at]))
  end

  it "comments returns thread list with anchor_text" do
    thread = create(:comment_thread, :with_anchor, plan: plan,
      plan_version: plan.current_plan_version, created_by_user: alice)
    get comments_api_v1_plan_path(plan), headers: headers
    expect(response).to have_http_status(:success)
    threads = JSON.parse(response.body)
    expect(threads).to be_a(Array)
    matching = threads.find { |t| t["id"] == thread.id }
    expect(matching["anchor_text"]).to eq("Some content here")
  end

  describe "GET /api/v1/plans/:id/snapshot" do
    it "does not extract a document with no positioned text discussions" do
      create(:comment_thread, plan: plan, created_by_user: alice)
      expect(Coplan::Documents).not_to receive(:index)

      get snapshot_api_v1_plan_path(plan), headers: headers

      expect(response).to have_http_status(:success)
      expect(JSON.parse(response.body).fetch("comment_threads").size).to eq(1)
    end

    it "returns plan with all nested data in one response" do
      thread = create(:comment_thread, :with_positioned_anchor, plan: plan,
        plan_version: plan.current_plan_version, created_by_user: alice)
      comment = create(:comment, comment_thread: thread, body_markdown: "Snapshot comment")
      ref = create(:reference, plan: plan, url: "https://example.com/snapshot", title: "Snapshot Ref")
      collaborator = create(:plan_collaborator, plan: plan, user: carol, role: "reviewer")

      get snapshot_api_v1_plan_path(plan), headers: headers

      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)

      # Plan metadata — created_by preserved as string, created_by_user added as object
      expect(body["id"]).to eq(plan.id)
      expect(body["title"]).to eq("Acme Roadmap")
      expect(body["current_content"]).to be_present
      expect(body["current_revision"]).to be_present
      expect(body["created_by"]).to eq(alice.name)
      expect(body["created_by_user"]).to eq({ "id" => alice.id, "name" => alice.name })

      # Comment threads with anchor_occurrence and structured created_by_user
      expect(body["comment_threads"]).to be_a(Array)
      matching_thread = body["comment_threads"].find { |t| t["id"] == thread.id }
      expect(matching_thread["anchor_text"]).to eq("some anchor text")
      expect(matching_thread).to have_key("anchor_occurrence")
      expect(matching_thread["created_by"]).to eq(alice.name)
      expect(matching_thread["created_by_user"]).to eq({ "id" => alice.id, "name" => alice.name })
      expect(matching_thread["comments"]).to be_a(Array)
      matching_comment = matching_thread["comments"].find { |c| c["body_markdown"] == "Snapshot comment" }
      expect(matching_comment).to be_present
      expect(matching_comment).to have_key("author_id")

      # References
      expect(body["references"]).to be_a(Array)
      expect(body["references"].any? { |r| r["url"] == "https://example.com/snapshot" }).to be true

      # Collaborators with structured user
      expect(body["collaborators"]).to be_a(Array)
      matching_collab = body["collaborators"].find { |c| c.dig("user", "id") == carol.id }
      expect(matching_collab["role"]).to eq("reviewer")
      expect(matching_collab["user"]["name"]).to eq(carol.name)
    end

    it "requires auth" do
      get snapshot_api_v1_plan_path(plan)
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns 404 for nonexistent plan" do
      get snapshot_api_v1_plan_path(id: "nonexistent"), headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/v1/plans/resolve" do
    def resolve(url, with: headers, env: {})
      get "/api/v1/plans/resolve", params: { url: url }, headers: with, env: env
    end

    it "finds someone else's private plan, which the index leaves out" do
      draft = create(:plan, :draft, created_by_user: carol, title: "Webhook integrations")

      get api_v1_plans_path, headers: headers
      expect(JSON.parse(response.body).map { |p| p["id"] }).not_to include(draft.id)

      resolve("http://www.example.com/#{draft.url_path}")

      expect(response).to have_http_status(:success)
      body = JSON.parse(response.body)
      expect(body["id"]).to eq(draft.id)
      expect(body["visibility"]).to eq("draft")
    end

    it "follows an old address to a plan that was retitled" do
      old_path = plan.url_path
      Coplan::Plans::ReplaceContent.call(plan: plan, new_content: "# Acme Roadmap 2027\n\nBody", base_revision: plan.current_revision, actor_type: "local_agent", actor_id: alice.id)
      expect(plan.reload.url_path).not_to eq(old_path)

      resolve("http://www.example.com/#{old_path}")

      expect(response).to have_http_status(:success)
      expect(JSON.parse(response.body)["id"]).to eq(plan.id)
    end

    it "accepts the legacy /plans/<id> address" do
      resolve("http://www.example.com/plans/#{plan.id}")

      expect(response).to have_http_status(:success)
      expect(JSON.parse(response.body)["id"]).to eq(plan.id)
    end

    it "returns 404 when the address names no plan" do
      resolve("http://www.example.com/#{alice.library.handle}/no-such-plan")
      expect(response).to have_http_status(:not_found)

      resolve("")
      expect(response).to have_http_status(:not_found)
    end

    it "accepts readable and legacy paths without a domain" do
      [ "/#{plan.url_path}", plan.url_path, "/plans/#{plan.id}" ].each do |path|
        resolve(path)
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["id"]).to eq(plan.id)
      end
      resolve("/coplan/#{plan.url_path}", env: { "SCRIPT_NAME" => "/coplan" })
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["id"]).to eq(plan.id)
    end

    it "accepts displayed Unicode paths and URLs" do
      [ "信頼性向上ロードマップ", "خطة المشروع", "incorporación" ].each do |title|
        document = create(:plan, title: title, created_by_user: alice)
        [ "/#{document.url_path}", "https://other.example/#{document.url_path}" ].each do |url|
          resolve(url)
          expect(response).to have_http_status(:ok)
          expect(JSON.parse(response.body)["id"]).to eq(document.id)
        end
      end
    end

    it "resolves known plan subpages including stale links" do
      old_path = plan.url_path
      patch api_v1_plan_path(plan), params: { title: "Renamed Roadmap" }, headers: headers, as: :json
      [ old_path, plan.reload.url_path ].each do |path|
        [ "/edit", "/history", "/history/3", "/history/3/diff", ".md" ].each do |tail|
          resolve("/#{path}#{tail}")
          expect(response).to have_http_status(:ok), "#{path}#{tail}"
          expect(JSON.parse(response.body)["id"]).to eq(plan.id)
        end
      end
    end

    it "preserves plans named history or edit and rejects unknown subpages" do
      %w[History Edit].each do |title|
        document = create(:plan, title: title, created_by_user: alice)
        resolve("/#{document.url_path}")
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["id"]).to eq(document.id)
      end
      resolve("/#{plan.url_path}/history/not-a-revision")
      expect(response).to have_http_status(:not_found)
    end

    it "follows a renamed library handle" do
      old_path = plan.url_path
      alice.library.update!(handle: "renamed-library")

      resolve("http://www.example.com/#{old_path}")
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["id"]).to eq(plan.id)
    end

    it "resolves readable and legacy URLs within the engine mount" do
      [ plan.url_path, "plans/#{plan.id}" ].each do |path|
        resolve("http://www.example.com/coplan/#{path}", env: { "SCRIPT_NAME" => "/coplan" })
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["id"]).to eq(plan.id)
      end
    end

    it "rejects addresses outside the engine mount" do
      [ "http://www.example.com/?next=/plans/#{plan.id}",
       "http://www.example.com/plans/#{plan.id}/not-a-plan",
       "http://www.example.com/#{plan.url_path}" ].each do |url|
        resolve(url, env: { "SCRIPT_NAME" => "/coplan" })
        expect(response).to have_http_status(:not_found), url
      end
    end

    it "resolves matching paths regardless of the supplied domain" do
      original = ActionController::API.default_url_options
      ActionController::API.default_url_options = { host: "coplan.example.org", protocol: "https" }
      [ "https://coplan.example.org", "http://www.example.com", "https://other.example:444" ].each do |base|
        resolve("#{base}/#{plan.url_path}")
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body)["id"]).to eq(plan.id)
      end
    ensure
      ActionController::API.default_url_options = original
    end

    it "rejects malformed input and ids embedded outside the plan path" do
      [ nil, [], { bad: "input" }, "not a URL", "http://[invalid",
       "ftp://www.example.com/#{plan.url_path}",
       "http://www.example.com/%00/a",
       "http://www.example.com/#{alice.library.handle}/%00",
       "http://www.example.com/?next=/plans/#{plan.id}",
       "http://www.example.com/#/plans/#{plan.id}",
       "http://www.example.com/other/plans/#{plan.id}",
       "http://www.example.com/plans/#{plan.id}/extra" ].each do |url|
        resolve(url)
        expect(response).to have_http_status(:not_found), url.inspect
        expect(JSON.parse(response.body)).to eq("error" => "Plan not found")
      end
    end

    it "resolves archived plans without recording a content read" do
      plan.update!(archived_at: Time.current)
      expect {
        resolve("http://www.example.com/#{plan.url_path}?view=read#discussion")
      }.not_to change(Coplan::PlanRead, :count)
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to include("id" => plan.id, "archived" => true)
    end

    it "applies the reader's show policy" do
      allow_any_instance_of(Coplan::PlanPolicy).to receive(:show?).and_return(false)
      resolve("http://www.example.com/#{plan.url_path}")
      expect(response).to have_http_status(:not_found)
    end

    it "requires auth" do
      resolve("http://www.example.com/#{plan.url_path}", with: {})
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "GET /api/v1/plans/:id/locations" do
    # Still an array — a plan has one location or none, and clients
    # already iterate it.
    it "returns the one library the plan is filed in" do
      alice.update!(username: "alice")
      published = create(:plan, :considering, created_by_user: alice)
      alice_folder = create(:folder, name: "Mine", description: "Alice's shelf", created_by_user: alice)
      Coplan::Plans::Place.call(plan: published, folder: alice_folder, actor: alice)

      get locations_api_v1_plan_path(published), headers: headers
      expect(response).to have_http_status(:success)
      location = JSON.parse(response.body).sole

      expect(location["library_id"]).to eq(alice.library.id)
      expect(location["folder_path"]).to eq("Mine")
      expect(location["folder_description"]).to eq("Alice's shelf")
      expect(location["writable"]).to be(true)
      expect(location["owner"]).to eq(
        "type" => "user",
        "id" => alice.id,
        "name" => alice.name,
        "username" => "alice"
      )
      expect(location["placed_by"]).to eq(alice.name)
    end

    it "returns nothing for an unfiled plan" do
      get locations_api_v1_plan_path(create(:plan, :considering, created_by_user: alice)),
        headers: headers
      expect(JSON.parse(response.body)).to be_empty
    end

    it "requires auth" do
      get locations_api_v1_plan_path(plan)
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
