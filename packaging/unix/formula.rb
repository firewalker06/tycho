# frozen_string_literal: true

require "digest"

version, directory = ARGV
abort "Usage: formula.rb vX.Y.Z DIRECTORY" unless version&.match?(/\Av\d+\.\d+\.\d+\z/) && directory

def asset(version, directory, target)
  name = "Tycho-#{version}-#{target}.tar.gz"
  file = File.join(directory, name)
  digest = Digest::SHA256.file(file).hexdigest
  abort "Checksum mismatch for #{name}" unless File.read("#{file}.sha256").chomp == "#{digest}  #{name}"

  url = "https://github.com/firewalker06/tycho/releases/download/#{version}/#{name}"
  "url \"#{url}\"\n    sha256 \"#{digest}\""
end

puts <<~FORMULA
  class Tycho < Formula
    desc "Manage coding agents from a local web interface"
    homepage "https://github.com/firewalker06/tycho"
    version "#{version.delete_prefix("v")}"
    license "MIT"

    on_macos do
      depends_on arch: :arm64
      depends_on macos: :sequoia
      #{asset(version, directory, "macos-arm64")}
    end

    on_linux do
      depends_on "curl"
      depends_on "openssl@3"
      depends_on "sqlite"
      on_arm do
        #{asset(version, directory, "linux-arm64").gsub("\n", "\n  ")}
      end
      on_intel do
        #{asset(version, directory, "linux-x64").gsub("\n", "\n  ")}
      end
    end

    def install
      libexec.install Dir["*"]
      bin.install_symlink libexec/"bin/tycho"
    end

    test do
      assert_equal version.to_s, shell_output("\#{bin}/tycho --version").strip
    end
  end
FORMULA
