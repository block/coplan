module Coplan
  class Current < ActiveSupport::CurrentAttributes
    attribute :user, :document_processor
  end
end
