# frozen_string_literal: true

require "zlib"
require_relative "prism_asset"
require_relative "display_time_browser"
require_relative "draft_attachments_browser"

module TnextBrowserAssets
  PREFIX = "/ui-feature/"
  FEATURES = %w[agent lifecycle review settings schedules workspace project-changes new-project hidden notification trace prism].freeze

  def self.shell
    TnextDisplayTimeBrowser::SCRIPT + TnextShellSurfaces::SCRIPT + TnextTaskViews::CREATE_MENU_SCRIPT + TnextCatalogViews::SCRIPT +
      TnextProjectChangeBrowser::ROUTES + TnextScheduleBrowser::ROUTES + TnextReviewBrowser::ROUTES +
      TnextShellNavigation::SCRIPT + TnextSetupBrowser::SCRIPT + TnextServerBrowser::SCRIPT +
      TnextLiveBrowser::SCRIPT + TnextAgentSwitcherBrowser::SCRIPT + TnextBackdropBrowser::SCRIPT +
      TnextNotificationBrowser::SCRIPT + TnextNotificationBrowser::BADGE + TnextDraftAttachmentsBrowser::SCRIPT
  end

  def self.script(name)
    case name
    when "agent"
      TnextTaskViews::SCRIPT + TnextPromptQueueBrowser::SCRIPT + TnextPromptOutboxBrowser::SCRIPT +
        TnextInquiryBrowser::SCRIPT + TnextAttachmentBrowser::SCRIPT + TnextComposerFilesBrowser::SCRIPT +
        TnextComposerSkillsBrowser::SCRIPT + TnextComposerSpeechBrowser::SCRIPT +
        TnextFocusBrowser::SCRIPT + TnextAgentPanelBrowser::SCRIPT
    when "lifecycle" then TnextAgentLifecycleBrowser::SCRIPT
    when "review" then TnextReviewBrowser::SCRIPT
    when "settings"
      TnextServerBrowser::SETTINGS + TnextSetupBrowser::SETTINGS + TnextConfigurationBrowser::SCRIPT +
        TnextSkillViews::SCRIPT + TnextAppearanceBrowser::SETTINGS + TnextStartupAppearance::SETTINGS +
        TnextPushBrowser::SCRIPT + TnextNotificationBrowser::DEBUGGER_SCRIPT
    when "schedules" then TnextScheduleBrowser::SCRIPT
    when "workspace" then TnextWorkspaceBrowser::SCRIPT
    when "project-changes" then TnextProjectChangeBrowser::SCRIPT + TnextProjectDeletionBrowser::SCRIPT
    when "new-project" then TnextProjectViews::SCRIPT
    when "hidden" then TnextProjectVisibilityBrowser::SCRIPT
    when "notification" then TnextNotificationBrowser::ROUTE
    when "trace" then TnextNotificationTrace::SCRIPT
    when "prism" then TnextPrismAsset::SCRIPT
    end
  end

  def self.fingerprint
    FEATURES.map { |name| name + "\n" + script(name) }.join
  end

  def self.versioned_script(path, version)
    suffix = "-#{version}.js"
    return nil unless path.start_with?(PREFIX) && path.end_with?(suffix)

    script(path.delete_prefix(PREFIX).delete_suffix(suffix))
  end

  def self.preferred_encoding(header)
    quality = {}
    header.to_s.split(",").each do |item|
      coding, weight = item.downcase.split(";", 2).map(&:strip)
      next unless coding == "deflate" || coding == "identity" || coding == "*"

      quality[coding] = weight ? weight.delete_prefix("q=").to_f : 1.0
    end
    deflate = quality.fetch("deflate", quality.fetch("*", 0.0))
    identity = quality.fetch("identity", quality["*"])
    return "deflate" if deflate > 0 && (identity.nil? || deflate >= identity)

    "identity" if identity.nil? || identity > 0
  end

  def self.compressed_script(path, body)
    @compressed_scripts ||= {}
    @compressed_scripts[path] ||= Zlib::Deflate.deflate(body)
  end

  LOADER = <<~'JS'
    function fetchFeatureScript(version, name) {
      const script = document.createElement("script");
      script.src = "/ui-feature/" + name + "-" + version + ".js";
      return new Promise((resolve, reject) => {
        script.onload = resolve;
        script.onerror = () => reject(new Error("Could not load " + name + "."));
        document.head.append(script);
      }).finally(() => script.remove());
    }
  JS
end
