# frozen_string_literal: true

require "digest"
require "json"

module TnextAssetBackup
  MANIFEST = "manifest.json"

  def self.assets(root)
    files = []
    ["backdrop_images", "message-attachments"].each do |folder|
      directory = File.join(root, folder)
      raise "Unsafe directory #{folder}" if File.symlink?(directory)
      next unless File.exist?(directory)

      Dir.children(directory).sort.each do |name|
        path = File.join(folder, name)
        if folder == "backdrop_images"
          next unless name.end_with?(".png")
        else
          owner = File.join(root, path)
          raise "Unsafe directory #{path}" if File.symlink?(owner)
          next unless File.directory?(owner)

          Dir.children(owner).sort.each do |id|
            next unless id.match?(/\A[0-9a-f]{32}\z/)

            files << File.join(path, id)
          end
          next
        end
        files << path
      end
    end
    files
  end

  def self.metadata(bytes)
    { "bytes" => bytes.bytesize, "sha256" => Digest::SHA256.hexdigest(bytes) }
  end

  def self.read(root, path)
    file = File.join(root, path)
    raise "Unsafe file #{path}" unless File.file?(file) && !File.symlink?(file)

    File.binread(file)
  end

  def self.copy_assets(source, destination)
    assets(source).each do |path|
      bytes = read(source, path)
      directory = destination
      File.dirname(path).split("/").each do |folder|
        directory = File.join(directory, folder)
        Dir.mkdir(directory, 0o700) unless File.directory?(directory)
      end
      File.binwrite(File.join(destination, path), bytes)
      yield path, bytes if block_given?
    end
  end

  def self.create(state, destination)
    Dir.mkdir(destination, 0o700)
    manifest = {}
    copy_assets(state, destination) { |path, bytes| manifest[path] = metadata(bytes) }
    File.binwrite(File.join(destination, MANIFEST), JSON.generate(manifest))
  end

  def self.verify(root)
    manifest = JSON.parse(read(root, MANIFEST))
    raise "Invalid #{MANIFEST}" unless manifest.is_a?(Hash)

    paths = assets(root).to_h { |path| [path, true] }
    manifest.each do |path, expected|
      raise "Missing #{path}" unless paths.include?(path)
      raise "Changed #{path}" unless metadata(read(root, path)) == expected
    end
    extra = paths.keys - manifest.keys
    raise "Unexpected #{extra.first}" unless extra.empty?

    manifest
  rescue JSON::ParserError
    raise "Invalid #{MANIFEST}"
  end
end
