require "rails_helper"

RSpec.describe "Engine native packaging" do
  let(:specification) { Gem::Specification.load(Rails.root.join("engine/coplan.gemspec").to_s) }

  it "requires Rust processing and Ruby 4 without a companion release" do
    expect(specification.extensions).to eq([ "native/ruby/extconf.rb" ])
    expect(specification.required_ruby_version).not_to be_satisfied_by(Gem::Version.new("3.4.7"))
    expect(specification.required_ruby_version).to be_satisfied_by(Gem::Version.new("4.0.10"))
    expect(specification.files).to include("native/LICENSE", "native/Cargo.lock", "native/core/src/lib.rs", "native/ruby/src/lib.rs", "native/rust-toolchain.toml")
    expect(specification.files.grep(/\.(so|bundle|gem)$/)).to be_empty
    dependency = specification.dependencies.find { |item| item.name == "commonmarker" }
    expect(dependency.requirement).to be_satisfied_by(Gem::Version.new("2.10.0"))
    expect(dependency.requirement).not_to be_satisfied_by(Gem::Version.new("2.9.0"))
  end
end
