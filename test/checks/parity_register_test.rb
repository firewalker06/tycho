# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "parity_register"

ROOT = ParityRegister::ROOT
REGISTER = File.join(__dir__, "parity_register.rb")
RUBY = RbConfig.ruby

def expect_rejection(message, *command)
  output, status = Open3.capture2e(*command, chdir: ROOT)
  unless status.exitstatus == 1 && output.include?(message)
    abort "Expected #{message.inspect} (exit 1), got #{status.inspect}:\n#{output}"
  end

  puts "Rejected: #{message}"
end

abort "The parity register did not validate" unless system(RUBY, REGISTER)

Dir.mktmpdir("tnext-parity-controls-") do |dir|
  input = File.join(dir, "register.json")
  corrupt = lambda do |message, &change|
    copy = JSON.parse(File.read(ParityRegister::DEFAULT))
    change.call(copy.fetch("requirements").first)
    File.write(input, JSON.generate(copy))
    expect_rejection(message, RUBY, REGISTER, "--register", input)
  end

  corrupt.call('missing ["A01"], extra [], duplicate ["A02"]') { |row| row["id"] = "A02" }
  corrupt.call("A01 missing or invalid fixture: test/browser/nonexistent-parity-fixture.cjs") do |row|
    row.fetch("checks").first["fixture"] = "test/browser/nonexistent-parity-fixture.cjs"
  end
  corrupt.call("A01 fixture test/http/host_runtime_test.rb is outside host runner group focus") do |row|
    row.fetch("checks").first["group"] = "focus"
  end
  corrupt.call("A01 CI scope must agree with its offline bindings") { |row| row["ci_scope"] = nil }

  # Named additions use the sibling directory of the selected register. They
  # cannot shadow a numbered ID or skip the usual fixture validation.
  FileUtils.cp(ParityRegister::DEFAULT, input)
  entries = File.join(dir, "register")
  Dir.mkdir(entries)
  entry = File.join(entries, "cli-example.json")
  row = JSON.parse(File.read(input)).fetch("requirements").first
  File.write(entry, JSON.generate(row))
  expect_rejection("cli-example.json must contain one requirement without an id", RUBY, REGISTER, "--register", input)
  row.delete("id")
  row.fetch("checks").first["group"] = "focus"
  File.write(entry, JSON.generate(row))
  expect_rejection("cli-example fixture test/http/host_runtime_test.rb is outside host runner group focus",
                   RUBY, REGISTER, "--register", input)
  File.rename(entry, File.join(entries, "E17.json"))
  expect_rejection("Invalid parity filename: E17.json", RUBY, REGISTER, "--register", input)

  # Change one response in a disposable process. The suite still starts the
  # real app and makes its normal requests. The source files stay untouched.
  fault = File.join(dir, "focus_revision_fault.rb")
  File.write(fault, <<~'RUBY')
    require File.expand_path("app/focus_routes.rb")

    module WrongFocusRevision
      def dispatch(client, request, catalog_path, runs)
        if request.method == "GET" && TnextFocusRoutes::DOCUMENT.match?(request.path)
          TnextHost.write_json(client, 200, { "focus" => { "revision" => 27 } })
          return true
        end

        super
      end
    end

    TnextFocusRoutes.singleton_class.prepend(WrongFocusRevision)
  RUBY
  expect_rejection("actual: 27,", "node", "test/http/focus_http_test.cjs", RUBY, "-r", fault,
                   File.join(ROOT, "app/server.rb"))
end
