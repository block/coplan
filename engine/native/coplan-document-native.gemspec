Gem::Specification.new do |spec|
  spec.name = "coplan-document-native"
  spec.version = "0.1.0"
  spec.authors = [ "Block" ]
  spec.summary = "Native document processing for Coplan"
  spec.license = "Apache-2.0"
  spec.homepage = "https://github.com/block/coplan"
  spec.required_ruby_version = [ ">= 3.4", "< 4.1" ]
  spec.metadata["allowed_push_host"] = "https://rubygems.org"

  if ENV["COPLAN_PRECOMPILED_GEM"] == "1"
    # A compiled extension is tied to the Ruby minor version that built it.
    spec.required_ruby_version = "~> #{RUBY_VERSION.split('.').first(2).join('.')}.0"
    spec.platform = Gem::Platform.local
    spec.platform = Gem::Platform.new("#{spec.platform.cpu}-darwin") if spec.platform.os == "darwin"
    spec.files = Dir.chdir(__dir__) { Dir["lib/coplan/native/*.{bundle,so}", "LICENSE"] }
    raise "Build the native library before packaging" unless spec.files.any? { |path| path.end_with?(".bundle", ".so") }
  else
    spec.files = Dir.chdir(__dir__) do
      Dir["Cargo.toml", "Cargo.lock", "{core,ruby}/Cargo.toml", "{core,ruby}/src/**/*.rs", "ruby/extconf.rb", "LICENSE", "README.md"]
    end
    spec.extensions = [ "ruby/extconf.rb" ]
    spec.add_dependency "rb_sys", "~> 0.9.130"
  end
  spec.add_dependency "commonmarker", "= 2.6.3"
  spec.require_paths = [ "lib" ]
end
