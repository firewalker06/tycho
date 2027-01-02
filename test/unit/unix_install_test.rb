# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require "tmpdir"

Dir.mktmpdir("tycho-install-") do |home|
  tools = File.join(home, "tools")
  FileUtils.mkdir_p([tools, "#{home}/bin"])
  File.write("#{tools}/uname", <<~SH)
    #!/bin/sh
    case "$1" in
      -s) echo "$SYSTEM" ;;
      -m) echo "$CPU" ;;
    esac
  SH
  File.write("#{tools}/curl", <<~SH)
    #!/bin/sh
    set -eu
    test "$8" = "https://github.com/firewalker06/tycho/releases/download/$VERSION/$7"
    cp "$HOME/$7" "$7"
  SH
  FileUtils.chmod(0o755, Dir["#{tools}/*"])
  env = { "HOME" => home, "PATH" => "#{tools}:#{ENV.fetch("PATH")}" }
  link = "#{home}/.local/bin/tycho"
  run = lambda do |version, success|
    env["VERSION"] = version
    out, err, status = Open3.capture3(env, "packaging/install.ps1", version)
    raise "#{version} #{out} #{err}" unless status.success? == success
  end

  File.write("#{home}/state", "user data")
  guide = File.read("docs/UNIX_INSTALL.md")
  manual = guide.split("## Manual Linux installation").fetch(1).split("```sh\n").fetch(1).split("```").first
  Dir.mktmpdir("manual-", home) do |directory|
    name = "Tycho-v0.18.0-linux-x64.tar.gz"
    destination = "#{directory}/.local/share/tycho-v0.18.0"
    check = lambda do |success|
      _, error, status = Open3.capture3(env.merge("HOME" => directory), "sh", "-c", manual, chdir: directory)
      raise error unless status.success? == success && File.directory?(destination) == success
    end
    File.write("#{tools}/sha256sum", "#!/bin/sh\nexit 1\n", perm: 0o755)
    check.call(false)
    File.write("#{directory}/#{name}.sha256", "")
    check.call(false)
    File.write("#{home}/bin/tycho", "#!/bin/sh\necho 0.18.0\n", perm: 0o755)
    raise unless system("tar", "-czf", "#{directory}/#{name}", "bin", chdir: home)
    digest = Digest::SHA256.file("#{directory}/#{name}").hexdigest
    File.write("#{directory}/#{name}.sha256", "#{digest}  #{name}\n")
    check.call(false)
    File.write("#{tools}/sha256sum", "#!/bin/sh\nprintf 'invalid  %s\\n' \"$1\"\n", perm: 0o755)
    File.write("#{directory}/#{name}.sha256", "invalid  #{name}\n")
    check.call(false)
    File.unlink("#{tools}/sha256sum")
    check.call(false)
    File.write("#{directory}/#{name}.sha256", "#{digest}  #{name}\n")
    check.call(true)
  end
  env["SYSTEM"] = "Linux"
  env["CPU"] = "arm64"
  env["VERSION"] = "v0.18.0"
  name = "Tycho-v0.18.0-linux-arm64.tar.gz"
  raise unless system("tar", "-czf", name, "bin", chdir: home)
  File.write("#{home}/#{name}.sha256", "#{Digest::SHA256.file("#{home}/#{name}").hexdigest}  #{name}\n")
  out, err, status = Open3.capture3(env, "sh", "packaging/install.ps1")
  raise err unless status.success? && out.include?("Installed Tycho v0.18.0")
  env["SYSTEM"] = "Darwin"
  run.call("--uninstall", false)
  raise unless File.symlink?(link)
  env["SYSTEM"] = "Linux"
  run.call("--uninstall", true)
  targets = { "linux-arm64" => %w[Linux aarch64],
              "linux-x64" => %w[Linux x86_64] }
  targets.each do |target, platform|
    env["SYSTEM"], env["CPU"] = platform
    %w[v1.0.0 v1.1.0].each do |version|
      name = "Tycho-#{version}-#{target}.tar.gz"
      File.write("#{home}/bin/tycho", "#!/bin/sh\necho #{version.delete_prefix("v")}\n", perm: 0o755)
      raise unless system("tar", "-czf", name, "bin", chdir: home)
      checksum = "#{Digest::SHA256.file("#{home}/#{name}").hexdigest}  #{name}\n"
      File.write("#{home}/#{name}.sha256", checksum)
      if File.symlink?(link)
        old = File.realpath(link)
        File.write("#{home}/#{name}.sha256", "bad checksum")
        run.call(version, false)
        raise unless File.realpath(link) == old
        File.write("#{home}/#{name}.sha256", checksum)
      end
      run.call(version, true)
      raise if old && File.exist?(old)
      raise unless IO.popen([link, "--version"], &:read).strip == version.delete_prefix("v")
    end
    run.call("--uninstall", true)
    raise if File.symlink?(link) || File.read("#{home}/state") != "user data"
  end
  formula = ["ruby", "packaging/unix/formula.rb", "v1.1.0", home]
  content, error, status = Open3.capture3(*formula)
  raise error unless status.success?
  targets.each_key do |target|
    name = "Tycho-v1.1.0-#{target}.tar.gz"
    raise unless content.include?(name) && content.include?(Digest::SHA256.file("#{home}/#{name}").hexdigest)
  end
  File.write("#{home}/tycho.rb", content)
  raise unless system("ruby", "-c", "#{home}/tycho.rb")
  File.write("#{home}/Tycho-v1.1.0-linux-x64.tar.gz.sha256", "invalid")
  raise if Open3.capture3(*formula).last.success?

  File.write("#{tools}/brew", <<~SH, perm: 0o755)
    #!/bin/sh
    case "$*" in
      "list --versions tycho") echo "tycho $BREW_VERSION" ;;
      "uninstall tycho")
        test "$HOMEBREW_NO_AUTOREMOVE" = 1 || exit 1
        touch "$HOME/removed" ;;
      *) exit 1 ;;
    esac
  SH
  env["VERSION"] = "v1.0.0"
  env["HOMEBREW_NO_AUTOREMOVE"] = nil
  install = lambda do |answer, success|
    out, err, status = Open3.capture3(env, "packaging/install.ps1", env["VERSION"], stdin_data: answer)
    raise err unless status.success? == success
    raise if err.include?("[y/N]") != (success && env["BREW_VERSION"] == "0.17.0")
    raise if File.exist?("#{home}/removed") != (success && answer == "y\n" && env["BREW_VERSION"] == "0.17.0")
    raise unless File.read("#{home}/state") == "user data"
    FileUtils.rm_f("#{home}/removed")
  end
  env["BREW_VERSION"] = "0.17.0"
  install.call("n\n", true)
  install.call("", true)
  install.call("y\n", true)
  env["VERSION"] = "v1.1.0"
  install.call("y\n", false)
  env["VERSION"] = "v9.9.9"
  install.call("y\n", false)
  env["VERSION"] = "v1.0.0"
  %w[0.18.0 1.0.0 unknown].each do |version|
    env["BREW_VERSION"] = version
    install.call("y\n", true)
  end
  run.call("--uninstall", true)
  env["SYSTEM"] = "unsupported"
  run.call("v1.0.0", false)
  env["SYSTEM"] = "Linux"
  env["CPU"] = "unsupported"
  run.call("v1.0.0", false)
  env["CPU"] = "x86_64"
  run.call("../invalid", false)
  raise if Open3.capture3(env, "packaging/install.ps1", "v1.0.0", "extra").last.success?
  raise if File.exist?(link)
  File.write(link, "other")
  run.call("--uninstall", false)
  raise unless File.read(link) == "other"
end
