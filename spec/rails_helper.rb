require "spec_helper"
ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
abort("The Rails environment is running in production mode!") if Rails.env.production?
require "rspec/rails"

if ENV["COPLAN_TEST_DOCUMENT_BACKEND"]
  Coplan.configuration.document_backend = ENV.fetch("COPLAN_TEST_DOCUMENT_BACKEND").to_sym
end

if ENV["COPLAN_TEST_PREPARE_WRITES"] == "1"
  Coplan.configuration.prepare_document_writes = true
  Coplan.configuration.document_write_backend = :verify
end

Dir[Rails.root.join("spec/support/**/*.rb")].each { |f| require f }

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!

  config.include FactoryBot::Syntax::Methods
  config.include ActiveSupport::Testing::TimeHelpers
  config.include Coplan::Engine.routes.url_helpers





  def sign_in_as(coplan_user)
    coplan_user.update!(email: "#{coplan_user.external_id}@test.example.com") unless coplan_user.email.present?
    post sign_in_path, params: { email: coplan_user.email }
  end
end
