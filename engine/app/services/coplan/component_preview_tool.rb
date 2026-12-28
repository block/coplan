require "coplan/component_frame"

module Coplan
  # The downloaded script is a self-contained snapshot of public host code.
  # Appending JSON after Ruby's __END__ keeps even host-supplied code inert.
  class ComponentPreviewTool
    def self.build
      tools = Engine.root.join("agent_tools")
      catalog = Coplan.configuration.component_catalog
      runtime = {
        catalog: { types: catalog.types, libraries: catalog.libraries },
        component: ContentRegions::Split::COMPONENT.source, presentation: ContentRegions::Split::OPEN.source,
        labels: (Coplan.configuration.ui_locales | [ :en ]).index_with { |locale| labels(locale) },
        page: tools.join("component_preview.html").read,
        frame: ComponentFrame::SHELL.sub("<head>") do
          %(<head><meta http-equiv="Content-Security-Policy" content="#{ComponentFrame.script_policy('COMPONENT_SCRIPT_NONCE')}">)
        end
      }
      tools.join("coplan-preview").read.sub("# COMPONENT_IMPORTS") { Engine.root.join("lib/coplan/component_imports.rb").read } +
        JSON.generate(runtime)
    end

    def self.labels(locale)
      errors = {
        unknown_type: I18n.t("coplan.client.components.unknown_type", locale:),
        unknown_library: I18n.t("coplan.client.components.unknown_library", locale:),
        conflict: I18n.t("coplan.client.components.conflict", locale:),
        name: I18n.t("coplan.client.components.name", locale:),
        error_line: I18n.t("coplan.client.components.error_line", locale:),
        error_block: I18n.t("coplan.client.components.error_block", locale:)
      }
      controls = %i[back open reset scenario zoom_in zoom_out play replay pause previous next].to_h do |key|
        [ key.to_s.camelize(:lower), I18n.t("coplan.client.components.diagram_#{key}", locale:) ]
      end
      I18n.t("coplan.component_preview", locale:).merge(errors).merge(messages: { diagram: controls })
    end
  end
end
