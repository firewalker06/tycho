# frozen_string_literal: true

require_relative "result_markdown"
require_relative "server_views"
require_relative "connection_diagnostics"
require_relative "setup_routes"
require_relative "harness_settings_view"
require_relative "configuration_views"
require_relative "appearance_view"
require_relative "push_browser"
require_relative "skill_views"
require_relative "skills"

class TnextSettingsView
  PATH = "/ui/fragments/settings"
  SECTIONS = [
    ["connection", "Connection"], ["servers", "Servers"], ["notifications", "Notifications"],
    ["automation", "Automation"], ["skills", "Skills"], ["configuration", "Configuration"]
  ].freeze

  def initialize(address, catalog_path, runs, peers, lifecycle, schedules, github)
    @catalog_path = catalog_path
    @harnesses = runs.harnesses
    @result_schema = runs.result_schema
    @connection = TnextConnectionDiagnostics.new(address, catalog_path, runs)
    @peers = peers
    @lifecycle = lifecycle
    @schedules = schedules
    @github = github
  end

  def summary
    server = @lifecycle.metadata
    github = @github ? @github.capability : { "enabled" => false }
    { "setup" => @connection.summary.merge("display_time_zone" => TnextDisplayTime.preference(File.dirname(@catalog_path)),
      "server" => server, "build" => { "version" => server["version"] }, "github" => github) }
  end

  def render
    state = TnextProjectCatalog.read_state(@catalog_path)
    hidden = state.fetch("projects").count { |project| TnextProjectCatalog.hidden?(state, project) }
    jumps = SECTIONS.map do |pair|
      key, title = pair
      current = key == "connection" ? "location" : "false"
      %(<button type="button" data-settings-jump="#{key}" aria-controls="settings-#{key}" aria-current="#{current}">#{title}</button>)
    end.join
    <<~HTML
      <nav class="settings-section-nav ui-section-nav" aria-label="Jump to Settings section" data-hidden-projects="#{hidden}">#{jumps}</nav>
      <p class="settings-feedback" role="status" data-settings-feedback></p>
      #{section("connection", "Connection", @connection.connection)}
      #{TnextServerViews.section(@peers.metadata)}
      #{section("notifications", "Notifications", TnextPushBrowser::SETTINGS)}
      #{section("automation", "Automation", session_loops + TnextHarnessSettingsView.automation(self))}
      #{section("skills", "Skills", %(<div data-skill-settings>#{TnextSkillViews.render(TnextSkills.statuses(@harnesses))}</div>))}
      #{section("configuration", "Configuration", configuration(state))}
    HTML
  end

  def harness_rows
    TnextHarnessSettingsView.rows(harness_profiles) + automation_checks
  end

  def harness_profiles
    @harnesses.profiles(true)
  end

  def automation_checks
    TnextHarnessSettingsView.checks(schema_readiness, @lifecycle.metadata, @harnesses.tools)
  end

  def schema_readiness
    @result_schema.readiness
  end

  private

  def configuration(state)
    <<~HTML
      <div class="configuration-card">
        <label class="ui-field">Display time zone
          <select class="ui-input" data-display-zone></select>
        </label>
        <p>Applies to this host and connected servers. Schedule execution stays the same.</p>
        <span role="status"></span>
      </div>
      #{TnextAppearanceView.render}
      <div class="settings-config-grid">
        <div>#{TnextHarnessSettingsView.quick_default(TnextSetupRoutes.quick_settings(@catalog_path, state))}</div>
        #{response_style}
      </div>
      #{TnextConfigurationViews.managed_prompts(TnextManagedPrompts.new(TnextLocalState.new(File.dirname(@catalog_path))).settings)}
      #{@connection.project_facts(state)}
      #{@connection.storage_details}
    HTML
  end

  def session_loops
    TnextConfigurationViews.loop_settings(@schedules.loop_settings)
  rescue TnextScheduleStore::Error => error
    %(<div class="configuration-card"><h3>Session loops</h3><p role="alert">#{TnextResultHTML.escape(error.message)}</p></div>)
  end

  def response_style
    TnextConfigurationViews.response_style(TnextResponseStyle.new(File.dirname(@catalog_path)).settings)
  rescue TnextResponseStyle::Error => error
    %(<div class="configuration-card"><h3>Response style</h3><p role="alert">#{TnextResultHTML.escape(error.message)}</p></div>)
  end

  def section(key, title, body)
    <<~HTML
      <section id="settings-#{key}" class="settings-section ui-section-panel" aria-labelledby="settings-#{key}-heading">
        <div class="settings-section-heading">
          <h2 id="settings-#{key}-heading" class="ui-heading" tabindex="-1">#{title}</h2>
        </div>
        <div class="settings-section-card ui-surface">#{body}</div>
      </section>
    HTML
  end
end
