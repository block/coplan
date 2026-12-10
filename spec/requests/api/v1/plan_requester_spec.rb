require "rails_helper"

RSpec.describe "Plan requester on create", type: :request do
  let(:service) { create(:coplan_user, external_id: "service:sa-test") }
  let(:requester) { create(:coplan_user, username: "requester") }
  let(:person) { create(:coplan_user) }
  let(:service_headers) { create(:api_token, user: service, raw_token: "service-token"); { "Authorization" => "Bearer service-token" } }
  let(:person_headers) { create(:api_token, user: person, raw_token: "person-token"); { "Authorization" => "Bearer person-token" } }

  around do |example|
    original = Coplan.configuration.plan_requester_allowed
    Coplan.configuration.plan_requester_allowed = ->(user) { user.external_id.start_with?("service:") }
    example.run
  ensure
    Coplan.configuration.plan_requester_allowed = original
  end

  def create_plan(headers, **fields)
    post api_v1_plans_path, params: { content: "# Requested" }.merge(fields), headers: headers, as: :json
  end

  it "records the requester for an allowed caller and reports it" do
    create_plan(service_headers, requested_by: requester.username)

    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to include("requested_by_user" => { "id" => requester.id, "name" => requester.name }, "self_initiated" => false)
    plan = Coplan::Plan.find(response.parsed_body.fetch("id"))
    expect(Coplan::Reviews::Evidence.call(plan: plan)).to include(requested_by_user_id: requester.id, self_initiated: false)
  end

  it "records a self-initiated plan" do
    create_plan(service_headers, self_initiated: true)

    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to include("requested_by_user" => nil, "self_initiated" => true)
  end

  it "refuses callers the host does not allow" do
    expect { create_plan(person_headers, requested_by: requester.username) }.not_to change(Coplan::Plan, :count)
    expect(response).to have_http_status(:forbidden)

    create_plan(person_headers, self_initiated: true)
    expect(response).to have_http_status(:forbidden)
  end

  it "refuses everyone when the host configures nothing" do
    Coplan.configuration.plan_requester_allowed = nil
    create_plan(service_headers, self_initiated: true)
    expect(response).to have_http_status(:forbidden)
  end

  it "requires exactly one of requested_by or self_initiated" do
    create_plan(service_headers, requested_by: requester.username, self_initiated: true)
    expect(response).to have_http_status(:unprocessable_content)

    create_plan(service_headers, self_initiated: false)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "rejects an unknown username or the author itself" do
    create_plan(service_headers, requested_by: "nobody")
    expect(response).to have_http_status(:unprocessable_content)

    service.update!(username: "sa-test")
    create_plan(service_headers, requested_by: "sa-test")
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "leaves plans created without the fields unattributed" do
    create_plan(person_headers)
    expect(response.parsed_body).to include("requested_by_user" => nil, "self_initiated" => false)
  end

  it "keeps the requester fixed after creation" do
    create_plan(service_headers, requested_by: requester.username)
    plan = Coplan::Plan.find(response.parsed_body.fetch("id"))
    expect { plan.update!(requested_by_user_id: person.id) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect { plan.update!(self_initiated: true) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    expect(plan.reload).to have_attributes(requested_by_user_id: requester.id, self_initiated: false)
  end
end
