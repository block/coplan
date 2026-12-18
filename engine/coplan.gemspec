require_relative "lib/coplan/version"

Gem::Specification.new do |spec|
  spec.name        = "coplan-engine"
  spec.version     = Coplan::VERSION
  spec.authors     = [ "Block" ]
  spec.summary     = "Coplan — AI-assisted engineering design doc review"
  spec.description = "A Rails Engine for collaborative plan review with AI-powered feedback."
  spec.license     = "Apache-2.0"
  spec.required_ruby_version = ">= 4.0"
  spec.extensions = [ "native/ruby/extconf.rb" ]
  spec.bindir = "exe"
  spec.executables = [ "coplan-build-native", "coplan-check-native" ]

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    Dir["{agent_tools,app,config,db,lib,prompts,exe}/**/*", "Rakefile",
      "native/{Cargo.toml,Cargo.lock,rust-toolchain.toml,LICENSE}", "native/{core,ruby}/Cargo.toml",
      "native/{core,ruby}/src/**/*.rs", "native/ruby/extconf.rb"].select { |path| File.file?(path) && !path.end_with?(".bundle", ".so") }
  end

  spec.add_dependency "rails", ">= 8.0"
  spec.add_dependency "rails-i18n", "~> 8.0"
  spec.add_dependency "commonmarker", "= 2.10.0"
  spec.add_dependency "rb_sys", "~> 0.9.130"
  spec.add_dependency "diff-lcs"
  spec.add_dependency "diffy"
  spec.add_dependency "ruby-openai"
  spec.add_dependency "propshaft"
  spec.add_dependency "importmap-rails"
  spec.add_dependency "turbo-rails"
  spec.add_dependency "stimulus-rails"
  spec.add_dependency "jbuilder"
  spec.add_dependency "web-push", "~> 3.0"
end
