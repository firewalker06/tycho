# frozen_string_literal: true

require "fiddle/import"
require "json"
require "open3"

abort "The Dock check requires macOS." unless RUBY_PLATFORM.include?("darwin")

module MacDockAccess
  extend Fiddle::Importer
  dlload "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
         "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
         "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
         "/System/Library/Frameworks/Foundation.framework/Foundation",
         "/usr/lib/libobjc.A.dylib"

  extern "char AXIsProcessTrusted()"
  extern "void* AXUIElementCreateApplication(int)"
  extern "int AXUIElementCopyAttributeValue(void*, void*, void*)"
  extern "char CGPreflightPostEventAccess()"
  extern "char CGPreflightScreenCaptureAccess()"
  extern "void* CGWindowListCopyWindowInfo(unsigned int, unsigned int)"
  extern "void* CFPropertyListCreateData(void*, void*, long, unsigned long, void*)"
  extern "long CFDataGetLength(void*)"
  extern "void* CFDataGetBytePtr(void*)"
  extern "long CFArrayGetCount(void*)"
  extern "void* CFArrayGetValueAtIndex(void*, long)"
  extern "unsigned long CFGetTypeID(void*)"
  extern "void* CFStringCreateWithCString(void*, char*, unsigned int)"
  extern "char CFStringGetCString(void*, char*, long, unsigned int)"
  extern "unsigned long CFURLGetTypeID()"
  extern "void* CFURLCopyFileSystemPath(void*, int)"
  extern "void CFRelease(void*)"
  extern "void* NSSearchPathForDirectoriesInDomains(unsigned long, unsigned long, char)"
  extern "void* objc_msgSend(void*, void*)"
  extern "void* sel_registerName(char*)"

  def self.ax_children_status(pid)
    application = AXUIElementCreateApplication(pid)
    attribute = CFStringCreateWithCString(nil, "AXChildren", 0x08000100)
    pointer = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP)
    status = AXUIElementCopyAttributeValue(application, attribute, pointer)
    CFRelease(pointer[0, Fiddle::SIZEOF_VOIDP].unpack1("J")) if status.zero?
    status
  ensure
    CFRelease(attribute) if attribute && !attribute.null?
    CFRelease(application) if application && !application.null?
  end

  def self.attribute(element, name)
    attribute = CFStringCreateWithCString(nil, name, 0x08000100)
    pointer = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP)
    return unless AXUIElementCopyAttributeValue(element, attribute, pointer).zero?

    value = pointer[0, Fiddle::SIZEOF_VOIDP].unpack1("J")
    yield value
  ensure
    CFRelease(value) if value && !value.zero?
    CFRelease(attribute) if attribute && !attribute.null?
  end

  def self.string(value)
    bytes = Fiddle::Pointer.malloc(4096)
    bytes.to_s.force_encoding(Encoding::UTF_8) if CFStringGetCString(value, bytes, 4096, 0x08000100) != 0
  end

  def self.dock_item(element, bundle_path)
    path = attribute(element, "AXURL") do |url|
      next unless CFGetTypeID(url) == CFURLGetTypeID

      value = CFURLCopyFileSystemPath(url, 0)
      unless value.null?
        begin
          string(value)
        ensure
          CFRelease(value)
        end
      end
    end
    if path && File.exist?(path) && File.realpath(path) == bundle_path
      return { title: attribute(element, "AXTitle") { |value| string(value) },
        status_label: attribute(element, "AXStatusLabel") { |value| string(value) } }
    end

    attribute(element, "AXChildren") do |children|
      CFArrayGetCount(children).times do |index|
        found = dock_item(CFArrayGetValueAtIndex(children, index), bundle_path)
        return found if found
      end
      nil
    end
  end

  def self.find_dock_item(pids, bundle_path)
    return unless AXIsProcessTrusted != 0

    pids.each do |pid|
      application = AXUIElementCreateApplication(pid)
      begin
        found = dock_item(application, bundle_path)
        return found if found
      ensure
        CFRelease(application)
      end
    end
    nil
  end

  def self.dock_windows(dock_pids)
    windows = CGWindowListCopyWindowInfo(0, 0)
    return [] if windows.null?

    plist = CFPropertyListCreateData(nil, windows, 200, 0, nil)
    return [] if plist.null?

    data = CFDataGetBytePtr(plist)[0, CFDataGetLength(plist)]
    json, status = Open3.capture2("/usr/bin/plutil", "-convert", "json", "-o", "-", "-", stdin_data: data, binmode: true)
    return [] unless status.success?

    dock = JSON.parse(json).select { |window| dock_pids.include?(window["kCGWindowOwnerPID"]) }
    dock.map do |window|
      { id: window["kCGWindowNumber"], onscreen: window["kCGWindowIsOnscreen"] == true,
        layer: window["kCGWindowLayer"], bounds: window["kCGWindowBounds"] }
    end
  ensure
    CFRelease(plist) if plist && !plist.null?
    CFRelease(windows) if windows && !windows.null?
  end

  def self.applications_folder
    paths = NSSearchPathForDirectoriesInDomains(1, 1, 1)
    path = objc_msgSend(paths, sel_registerName("firstObject"))
    objc_msgSend(path, sel_registerName("UTF8String")).to_s
  end
end

if ARGV == ["--applications-folder"]
  puts MacDockAccess.applications_folder
  exit
end

console_uid = File.stat("/dev/console").uid
dock, = Open3.capture2("/usr/bin/pgrep", "-u", Process.uid.to_s, "-x", "Dock")
pids = dock.lines.map(&:to_i)
if ARGV.first == "--dock-item"
  puts JSON.generate(MacDockAccess.find_dock_item(pids, File.realpath(ARGV.fetch(1))))
  exit
end

autohide, preference_status = Open3.capture2e("/usr/bin/defaults", "read", "com.apple.dock", "autohide")
screen = MacDockAccess.CGPreflightScreenCaptureAccess != 0
puts JSON.pretty_generate(
  console_user_matches: console_uid == Process.uid,
  dock_running: !pids.empty?,
  dock_autohides: preference_status.success? ? autohide.strip == "1" : nil,
  accessibility_trusted: MacDockAccess.AXIsProcessTrusted != 0,
  dock_ax_children_status: pids.map { |pid| MacDockAccess.ax_children_status(pid) },
  screen_capture_authorized: screen,
  native_input_authorized: MacDockAccess.CGPreflightPostEventAccess != 0,
  dock_windows: screen ? MacDockAccess.dock_windows(pids) : []
)
