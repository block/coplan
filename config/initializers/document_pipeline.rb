# Example-host switches. Gem consumers configure these through Coplan.configure.
Coplan.configure do |config|
  %w[document_backend document_write_backend].each do |setting|
    key = "COPLAN_#{setting.upcase}"
    config.public_send("#{setting}=", ENV.fetch(key).to_sym) if ENV.key?(key)
  end
  %w[prepare_document_writes async_document_updates].each do |setting|
    key = "COPLAN_#{setting.upcase}"
    config.public_send("#{setting}=", ENV.fetch(key) == "1") if ENV.key?(key)
  end
end
