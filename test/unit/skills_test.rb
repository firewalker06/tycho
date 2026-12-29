# frozen_string_literal: true

require "tmpdir"
require_relative "../support/assertions"
require_relative "../../app/skills"

include Assertions

ENV.delete("TYCHO_SKILL_SOURCE_MANIFEST")
source = TnextSkills.source
# Original Tycho's lib/hq/skill_assets.json. The file digest is computed by installed_state.
digest = "398798a02effca3337f085c6176fb7e3a28e407391bd55a941e717e5cce21b03"
marker = {
  "schema_version" => 1, "owner" => "tycho", "skill" => "tycho",
  "source" => "https://github.com/firewalker06/tycho/tree/main/lib/hq/skill_assets",
  "version" => "2026.11.28.1", "files" => { "SKILL.md" => digest }
}
equal(["installed", nil, marker], TnextSkills.marker_state(marker, source, digest))
equal("conflict", TnextSkills.marker_state(marker, source, "edited").first)
{ "owner" => "other", "skill" => "other", "schema_version" => 2, "version" => "other",
  "source" => "unknown", "files" => { "SKILL.md" => digest, "extra" => digest } }.each do |key, value|
  equal("conflict", TnextSkills.marker_state(marker.merge(key => value), source, digest).first)
end
edited = Digest::SHA256.hexdigest("edited")
forged = marker.merge("files" => { "SKILL.md" => edited })
equal("conflict", TnextSkills.marker_state(forged, source, edited).first)

Dir.mktmpdir do |home|
  ENV["TYCHO_SKILLS_HOME"] = home
  status = -> { TnextSkills.status("codex", "codex", "Codex")["status"] }
  equal("missing", status.call)
  TnextSkills.apply("codex", "codex", "install")
  equal("installed", status.call)
  path = File.join(home, ".agents/skills/tycho")
  file = File.join(path, "SKILL.md")
  ownership = File.join(path, ".tycho-owned.json")
  assert(File.read(file).include?("agent focus"))
  previous = JSON.parse(File.read(ownership)).merge("version" => "1")
  File.write(ownership, JSON.generate(previous))
  equal("outdated", status.call)
  TnextSkills.apply("codex", "codex", "update")
  equal("installed", status.call)
  File.write(File.join(path, "extra"), "local")
  equal("conflict", status.call)
  File.unlink(File.join(path, "extra"))
  File.write(file, "edited")
  File.write(ownership, JSON.generate(forged))
  equal("conflict", status.call)
  begin
    TnextSkills.apply("codex", "codex", "update")
    raise "Replaced a modified skill"
  rescue TnextSkills::Error
    equal("edited", File.read(file))
  end
  unless Gem.win_platform?
    File.rename(file, File.join(home, "other"))
    File.symlink(File.join(home, "other"), file)
    assert(TnextSkills.status("codex", "codex", "Codex")["detail"].include?("Symbolic link"))
  end
  ENV["TYCHO_SKILL_SOURCE_MANIFEST"] = File.join(home, "custom.json")
  File.write(ENV.fetch("TYCHO_SKILL_SOURCE_MANIFEST"), JSON.generate(source.merge("source" => "Custom")))
  equal("conflict", TnextSkills.marker_state(marker, TnextSkills.source, digest).first)
end

puts "PASS Tycho skill compatibility, local edits, bundle updates and source isolation"
