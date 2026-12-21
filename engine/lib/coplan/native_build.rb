require "rbconfig"
require "fileutils"

module Coplan
  # Path dependencies are not compiled by Bundler. Hosts using a local checkout
  # run this before boot; Git and released gems use RubyGems' extension builder.
  module NativeBuild
    module_function

    def call
      root = File.expand_path("../..", __dir__)
      native = File.join(root, "native")
      target_dir = File.join(native, "target", "#{RUBY_ENGINE}-#{RUBY_VERSION}-#{RUBY_PLATFORM}")
      env = { "RUBY" => RbConfig.ruby, "CARGO_TARGET_DIR" => target_dir }
      if RbConfig::CONFIG.fetch("host_os").include?("darwin")
        env["RUSTFLAGS"] = [ ENV["RUSTFLAGS"], "-C link-arg=-Wl,-undefined,dynamic_lookup" ].compact.join(" ")
      end
      Dir.chdir(native) do
        system(env, "cargo", "build", "--locked", "--release", "-p", "coplan-document-ruby", exception: true)
      end
      library = RbConfig::CONFIG.fetch("host_os").include?("darwin") ? "libcoplan_document.dylib" : "libcoplan_document.so"
      destination = File.join(root, "lib/coplan/native")
      FileUtils.mkdir_p(destination)
      target = File.join(destination, "coplan_document.#{RbConfig::CONFIG.fetch('DLEXT')}")
      temporary = "#{target}.#{Process.pid}.tmp"
      begin
        FileUtils.cp(File.join(target_dir, "release", library), temporary)
        File.rename(temporary, target)
      ensure
        FileUtils.rm_f(temporary)
      end
      puts "Built Coplan for #{RUBY_DESCRIPTION}. Restart Rails to load changes."
    end
  end
end
