require "mkmf"
require "rb_sys/mkmf"

create_rust_makefile("coplan/native/coplan_document") do |config|
  config.auto_install_rust_toolchain = false
  config.extra_cargo_args = [ "--locked" ]
end
