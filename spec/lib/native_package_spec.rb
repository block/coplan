require "rails_helper"

RSpec.describe "Native companion packaging" do
  [ "0", "1" ].each do |precompiled|
    it "requires the matching Commonmarker version (precompiled: #{precompiled})" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("COPLAN_PRECOMPILED_GEM").and_return(precompiled)
      allow(Dir).to receive(:[]).and_call_original
      allow(Dir).to receive(:[]).with("lib/coplan/native/*.{bundle,so}", "LICENSE")
        .and_return([ "lib/coplan/native/document.bundle", "LICENSE" ])
      # RubyGems otherwise returns the first mode's cached specification.
      Gem::Specification.reset
      specification = Gem::Specification.load(Rails.root.join("engine/native/coplan-document-native.gemspec").to_s)
      dependency = specification.dependencies.find { |item| item.name == "commonmarker" }
      expect(dependency).to be_present
      expect(dependency.requirement).to be_satisfied_by(Gem::Version.new("2.6.3"))
      expect(dependency.requirement).not_to be_satisfied_by(Gem::Version.new("2.9.0"))

      ruby_requirement = specification.required_ruby_version
      expect(ruby_requirement).to be_satisfied_by(Gem::Version.new(RUBY_VERSION))
      [ "3.4.7", "4.0.10" ].each do |version|
        compatible = precompiled == "0" || version.split('.').first(2) == RUBY_VERSION.split('.').first(2)
        expect(ruby_requirement.satisfied_by?(Gem::Version.new(version))).to eq(compatible)
      end
      expect(ruby_requirement).not_to be_satisfied_by(Gem::Version.new("3.3.0"))
      expect(ruby_requirement).not_to be_satisfied_by(Gem::Version.new("4.1.0"))
    end
  end
end
