# frozen_string_literal: true

module TnextMessageAttachments
  MAX_FILES = 5
  MAX_FILE_BYTES = 20 * 1024 * 1024
  MAX_TOTAL_BYTES = 25 * 1024 * 1024

  private

  def prepare_message_attachments(uploads)
    return [] if uploads.nil?
    unless uploads.is_a?(Array) && uploads.length <= MAX_FILES
      raise ArgumentError, "Attach at most #{MAX_FILES} files."
    end

    total = 0
    uploads.each_with_index.map do |upload, index|
      raise ArgumentError, "The attached file could not be read." unless upload.is_a?(Hash)

      encoded = upload["content_base64"]
      unless encoded.is_a?(String) && encoded.bytesize <= ((MAX_FILE_BYTES + 2) / 3) * 4
        raise ArgumentError, "Each attached file must fit within 20 MiB."
      end
      encoded = encoded.split(",", 2).last.to_s if encoded.start_with?("data:")
      bytes = encoded.unpack1("m0")
      unless bytes && [bytes].pack("m0") == encoded
        raise ArgumentError, "The attached file is not valid Base64."
      end
      total += bytes.bytesize
      if bytes.bytesize > MAX_FILE_BYTES || total > MAX_TOTAL_BYTES
        raise ArgumentError, "Use files of at most 20 MiB each and 25 MiB total."
      end

      title = upload["filename"].to_s.split(/[\\\/]/).last.to_s.gsub(/[[:cntrl:]]/, "").slice(0, 160)
      title = "Attachment #{index + 1}" if title.empty? || %w[. ..].include?(title)
      [title, bytes]
    end
  rescue ArgumentError => error
    raise TnextAgentRuns::RequestError.new(400, error.message, true)
  end

  def message_prompt_with_attachments(record, prompt)
    current = current_queue_entry(record)
    entries = current ? [current] : []
    batch = run_queue_batch(record, current)
    entries.concat(unresolved_entries(record, batch)) if batch
    items = entries.uniq.flat_map { |entry| @attachments.uploads(record, entry) }
    return prompt if items.empty?

    context = items.map { |item| "- file #{item['title']}: #{item['path']}" }
    heading = "Attachments are available as files or links. Use the targets below when you need to inspect them:"
    [prompt, "", heading, *context].join("\n")
  end
end
