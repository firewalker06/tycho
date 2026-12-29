# frozen_string_literal: true

module TnextInquiryAttachments
  MAX_FILES = 4
  MAX_BYTES = 256 * 1024

  private

  def prepare_inquiry_attachments(uploads)
    return [] if uploads.nil?
    unless uploads.is_a?(Array) && uploads.length <= MAX_FILES
      raise ArgumentError, "Attach at most #{MAX_FILES} files."
    end

    total = 0
    uploads.each_with_index.map do |upload, index|
      raise ArgumentError, "The attached file could not be read." unless upload.is_a?(Hash)

      encoded = upload["content_base64"]
      limit = ((MAX_BYTES + 2) / 3) * 4
      unless encoded.is_a?(String) && encoded.bytesize <= limit
        raise ArgumentError, "The attached files must fit within 256 KiB."
      end
      bytes = encoded.unpack1("m0")
      total += bytes.bytesize
      raise ArgumentError, "The attached files must fit within 256 KiB." if total > MAX_BYTES

      title = upload["filename"].to_s.split(/[\\\/]/).last.to_s.gsub(/[[:cntrl:]]/, "").slice(0, 160)
      title = "Attachment #{index + 1}" if title.empty? || %w[. ..].include?(title)
      filename = title.gsub(/[^a-zA-Z0-9._-]/, "_").slice(0, 120)
      { "type" => "file", "title" => title, "filename" => "#{index + 1}-#{filename}",
        "size_bytes" => bytes.bytesize, "content_base64" => encoded }
    end
  end

  def write_inquiry_attachments(record, prompt)
    entry = current_queue_entry(record)
    files = entry && entry["inquiry_attachments"]
    return prompt if !files || files.empty?

    root = turn_file(record, "inquiry-files")
    make_directory(root)
    paths = files.map do |item|
      path = File.join(root, item["filename"])
      TnextAgentRunPlatform.replace(path, item.fetch("content_base64").unpack1("m0"))
      { "title" => item["title"], "path" => path }
    end
    "#{prompt}\n\n[INQUIRY FILE ATTACHMENTS]\n#{JSON.generate(paths)}"
  end
end
