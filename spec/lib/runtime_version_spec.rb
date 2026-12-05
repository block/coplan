require "rails_helper"
require "open3"

RSpec.describe "Packaged engine runtime loading" do
  it "loads its version without relying on path-gem specification evaluation" do
    script = <<~RUBY
      require "rails"
      require "rails/engine"
      # Bundler evaluates this checkout's gemspec, unlike an installed gem.
      # Remove that side effect before loading the actual runtime entry point.
      Coplan.send(:remove_const, :VERSION) if defined?(Coplan::VERSION)
      $LOADED_FEATURES.reject! { |path| path.end_with?("/coplan/version.rb") }
      require "coplan"
      puts Coplan::VERSION
    RUBY
    output, error, status = Open3.capture3(RbConfig.ruby, "-e", script)
    expect(status).to be_success, error
    expect(output.strip).to eq(Coplan::VERSION)
  end
end
