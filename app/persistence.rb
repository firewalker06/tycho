# frozen_string_literal: true

module TnextPersistence
  def self.sync_directory(path)
    # Ruby on Windows cannot open a directory for fsync.
    return if File::ALT_SEPARATOR == "\\"

    File.open(path, "r") { |directory| directory.fsync }
  end
end
