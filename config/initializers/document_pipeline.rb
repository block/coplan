# Example-host switches. Gem consumers configure these through Coplan.configure.
Coplan.configure do |config|
  %w[document_backend document_write_backend].each do |setting|
    key = "COPLAN_#{setting.upcase}"
    config.public_send("#{setting}=", ENV.fetch(key).to_sym) if ENV.key?(key)
  end
  if ENV.key?("COPLAN_PREPARE_DOCUMENT_WRITES")
    config.prepare_document_writes = ENV.fetch("COPLAN_PREPARE_DOCUMENT_WRITES") == "1"
  end
end
