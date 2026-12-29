# frozen_string_literal: true

require "digest"
require "json"
require_relative "backdrop_png"
require_relative "local_state"

class TnextBackdropLibrary
  ID = /\A[a-z][a-z0-9-]{0,39}\z/
  LIMIT = 20
  BODY_LIMIT = 7 * 1024 * 1024

  class Error < StandardError
    attr_reader :status

    def initialize(status, message)
      @status = status
      super(message)
    end
  end

  def initialize(state_dir)
    @root = File.join(state_dir, "backdrop_images")
    @state = TnextLocalState.new(state_dir)
  end

  def list
    @state.all("backdrop-image")
  end

  def put(id, body)
    invalid = Error.new(422, "Supply a name and a base64 PNG image up to 5 MiB.")
    raise invalid unless body.is_a?(Hash) && body.keys.sort == ["data", "name"]

    name = body["name"]
    data = body["data"]
    unless name.is_a?(String) && !name.strip.empty? && name.length <= 120 && !name.match?(/[[:cntrl:]]/) &&
           data.is_a?(String) && !data.empty? && data.bytesize <= ((TnextBackdropPNG::MAX_BYTES + 2) / 3) * 4
      raise invalid
    end
    begin
      bytes = data.unpack1("m0")
    rescue ArgumentError
      raise invalid
    end
    raise invalid unless [bytes].pack("m0") == data

    validate_id(id)
    png, width, height = TnextBackdropPNG.clean(bytes)
    meta = { "id" => id, "name" => name.strip, "mime" => "image/png", "bytes" => png.bytesize,
             "version" => Digest::SHA256.hexdigest(png), "width" => width, "height" => height }
    with_lock do
      previous = @state.read("backdrop-image", id)
      raise Error.new(422, "The image library holds up to 20 images.") if !previous && list.length >= LIMIT

      target = path(id, meta.fetch("version"))
      TnextAgentRunPlatform.replace(target, png)
      @state.write("backdrop-image", id, meta)
      remove_blob(previous) if previous && previous["version"] != meta["version"]
    end
    meta
  rescue TnextBackdropPNG::Invalid
    raise Error.new(422, "The PNG is invalid, damaged, or exceeds the image limits.")
  end

  def read(id, include_blob = true)
    validate_id(id)
    meta = @state.read("backdrop-image", id)
    raise missing unless meta

    png = "".b
    if include_blob
      with_lock do
        meta = @state.read("backdrop-image", id)
        raise missing unless meta

        filename = path(id, meta.fetch("version"))
        raise missing if File.symlink?(filename) || !File.file?(filename)

        bytes = meta.fetch("bytes")
        png = File.binread(filename, bytes + 1)
        raise invalid_record unless png && png.bytesize == bytes && Digest::SHA256.hexdigest(png) == meta["version"]
      end
    end
    [meta, png]
  rescue Errno::ENOENT
    raise missing
  end

  def remove(id)
    validate_id(id)
    with_lock do
      meta = @state.read("backdrop-image", id)
      next unless meta

      @state.delete("backdrop-image", id)
      remove_blob(meta)
    end
  end

  private

  def remove_blob(meta)
    File.unlink(path(meta.fetch("id"), meta.fetch("version")))
  rescue Errno::ENOENT
    nil
  end

  def directory?
    raise IOError if File.symlink?(@root)

    File.directory?(@root)
  end

  def validate_id(id)
    raise Error.new(422, "Use a valid image id.") unless id.match?(ID)
  end

  def path(id, version)
    validate_id(id)
    raise invalid_record unless version.match?(/\A[a-f0-9]{64}\z/)

    File.join(@root, "#{id}-#{version}.png")
  end

  def missing
    Error.new(404, "Image not found.")
  end

  def invalid_record
    Error.new(500, "The saved image is damaged.")
  end

  def with_lock
    unless directory?
      begin
        Dir.mkdir(@root, 0o700)
      rescue Errno::EEXIST
        raise IOError unless directory?
      end
    end
    lock_path = File.join(@root, ".write-lock")
    raise IOError if File.symlink?(lock_path)

    lock = File.open(lock_path, File::RDWR | File::CREAT, 0o600)
    raise IOError unless lock.flock(File::LOCK_EX)

    yield
  ensure
    lock.close if lock
  end
end

module TnextBackdropRoutes
  ROOT = "/appearance/images"
  IMAGE = %r{\A/appearance/images/([^/]+)(/blob)?\z}
  LIBRARY_HEADERS = "Cache-Control: no-store\r\n"

  def self.dispatch(client, request, state_dir)
    match = IMAGE.match(request.path)
    return false unless request.path == ROOT || match

    store = TnextBackdropLibrary.new(state_dir)
    method = request.method
    if request.path == ROOT && (method == "GET" || method == "HEAD")
      body = JSON.generate({ "images" => store.list })
      TnextHost.write_response(client, 200, TnextHost::JSON_TYPE, body, method == "HEAD", LIBRARY_HEADERS)
    elsif match && !match[2] && method == "PUT"
      body = TnextHost.read_json_body(client, request, TnextBackdropLibrary::BODY_LIMIT)
      TnextHost.write_json(client, 200, { "image" => store.put(match[1], body) })
    elsif match && !match[2] && method == "DELETE"
      store.remove(match[1])
      TnextHost.write_json(client, 200, { "removed" => match[1] })
    elsif match && match[2] && (method == "GET" || method == "HEAD")
      meta, bytes = store.read(match[1])
      headers = "Cache-Control: private, no-cache\r\nX-Content-Type-Options: nosniff\r\nETag: \"#{meta["version"]}\"\r\n"
      TnextHost.write_response(client, 200, "image/png", bytes, method == "HEAD", headers)
    else
      TnextHost.reject_request(client, request, 404)
    end
    true
  rescue TnextBackdropLibrary::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message }, request.method == "HEAD")
    true
  rescue SystemCallError, IOError
    TnextHost.write_json(client, 500, { "error" => "The image library is unavailable." }, request.method == "HEAD")
    true
  end
end
