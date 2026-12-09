require "coplan/version"
require "commonmarker"
require "coplan/native/coplan_document"
require "diffy"
require "openai"
require "rails-i18n"
require "coplan/configuration"
require "coplan/admin"
require "coplan/analytics"
require "coplan/engine"
require "coplan/markdown_document_title"
require "coplan/exceptions_app"

module Coplan
  class << self
    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield(configuration)
    end
  end
end
