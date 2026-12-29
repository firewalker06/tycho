# frozen_string_literal: true

require "fileutils"
require "open3"
require "pathname"
require "tmpdir"

# Use native tab visibility and focus in a disposable copy of Playwright Firefox.
def copy_browser(executable, target)
  mac = RUBY_PLATFORM.include?("darwin")
  source = mac ? executable.dirname.parent.parent : executable.dirname
  overlay = target / source.basename
  FileUtils.mkdir_p(target)
  overlay.mkdir
  FileUtils.copy_entry(source, overlay, true)
  archive = overlay / (mac ? "Contents/Resources/omni.ja" : "omni.ja")
  entry = "chrome/juggler/content/content/main.js"
  content, status = Open3.capture2("unzip", "-p", archive.to_s, entry, binmode: true)
  raise "Expected Playwright script in #{archive}" unless status.success?
  ["  docShell.overrideHasFocus = true;\n", "  docShell.forceActiveState = true;\n"].each do |line|
    raise "Expected one automation override for #{line.strip}" unless content.scan(line).size == 1
    content.sub!(line, "")
  end

  Dir.mktmpdir("tnext-firefox-") do |dir|
    script = Pathname(dir) / entry
    FileUtils.mkdir_p(script.dirname)
    script.binwrite(content)
    system("zip", "-q", archive.to_s, entry, chdir: dir, exception: true)
  end
  overlay / executable.relative_path_from(source)
end

abort "Usage: firefox_observed_tabs.rb FIREFOX_EXECUTABLE DISPOSABLE_DIRECTORY" unless ARGV.size == 2
puts copy_browser(*ARGV.map { |arg| Pathname(arg).expand_path })
