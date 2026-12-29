# frozen_string_literal: true

require "zlib"

# Spinel's inflater is one-shot. Count the decoded bytes before invoking it so
# a small upload cannot allocate more than the scanlines declared by its PNG.
class TnextDeflateSize
  class Invalid < StandardError; end

  ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15].freeze
  LENGTHS = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258].freeze
  LENGTH_BITS = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0].freeze
  DISTANCES = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577].freeze

  def initialize(bytes, limit)
    @input = bytes
    @end = bytes.bytesize - 4
    @offset = 2
    @bits = 0
    @count = 0
    @size = 0
    @limit = limit
  end

  def check
    raise Invalid if @end < 3

    fixed_codes = huffman(Array.new(144, 8) + Array.new(112, 9) + Array.new(24, 7) + Array.new(8, 8))
    fixed_distances = huffman(Array.new(32, 5))
    loop do
      last = read(1) == 1
      kind = read(2)
      if kind == 0
        @count = 0
        @bits = 0
        length = read(16)
        raise Invalid unless read(16) == (length ^ 65535)

        @offset += length
        raise Invalid if @offset > @end

        add(length)
      elsif kind == 1
        compressed(fixed_codes, fixed_distances)
      elsif kind == 2
        codes, distances = dynamic
        compressed(codes, distances)
      else
        raise Invalid
      end
      break if last
    end
    raise Invalid unless @size == @limit && @offset == @end
  end

  private

  def read(width)
    while @count < width
      raise Invalid if @offset >= @end

      @bits |= @input.getbyte(@offset) << @count
      @offset += 1
      @count += 8
    end
    value = @bits & ((1 << width) - 1)
    @bits >>= width
    @count -= width
    value
  end

  def huffman(lengths)
    counts = Array.new(16, 0)
    lengths.each { |length| counts[length] += 1 if length > 0 }
    codes = Array.new(16, 0)
    1.upto(15) do |length|
      codes[length] = (codes[length - 1] + counts[length - 1]) << 1
      raise Invalid if codes[length] + counts[length] > 1 << length
    end
    table = {}
    lengths.each_with_index do |length, symbol|
      next if length == 0

      table[(1 << length) + codes[length]] = symbol
      codes[length] += 1
    end
    table
  end

  def symbol(table)
    code = 1
    15.times do
      code = (code << 1) | read(1)
      value = table[code]
      return value unless value.nil?
    end
    raise Invalid
  end

  def dynamic
    code_count = read(5) + 257
    distance_count = read(5) + 1
    count = code_count + distance_count
    header = Array.new(19, 0)
    (read(4) + 4).times { |i| header[ORDER[i]] = read(3) }
    dictionary = huffman(header)
    lengths = []
    while lengths.length < count
      code = symbol(dictionary)
      case code
      when 16
        raise Invalid if lengths.empty?

        lengths.concat(Array.new(read(2) + 3, lengths.last))
      when 17
        lengths.concat(Array.new(read(3) + 3, 0))
      when 18
        lengths.concat(Array.new(read(7) + 11, 0))
      else
        lengths << code
      end
    end
    raise Invalid unless lengths.length == count && lengths[256] > 0

    [huffman(lengths[0, code_count]), huffman(lengths[code_count, distance_count])]
  end

  def compressed(codes, distances)
    loop do
      code = symbol(codes)
      break if code == 256

      if code < 256
        add(1)
      else
        index = code - 257
        raise Invalid if index >= LENGTHS.length

        length = LENGTHS[index] + read(LENGTH_BITS[index])
        distance = symbol(distances)
        raise Invalid if distance >= DISTANCES.length

        bits = distance < 4 ? 0 : (distance / 2) - 1
        raise Invalid if DISTANCES[distance] + read(bits) > @size

        add(length)
      end
    end
  end

  def add(bytes)
    @size += bytes
    raise Invalid if @size > @limit
  end
end

module TnextBackdropPNG
  SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze
  MAX_BYTES = 5 * 1024 * 1024
  MAX_RAW = 64 * 1024 * 1024
  CHANNELS = { 0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4 }.freeze
  DEPTHS = { 0 => [1, 2, 4, 8, 16], 2 => [8, 16], 3 => [1, 2, 4, 8], 4 => [8, 16], 6 => [8, 16] }.freeze
  PASSES = [[0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4], [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]].freeze

  class Invalid < StandardError; end

  def self.clean(bytes)
    raise Invalid unless bytes.bytesize <= MAX_BYTES && bytes.start_with?(SIGNATURE)

    header = "".b
    palette = "".b
    transparency = "".b
    image_data = +"".b
    offset = 8
    finished = false
    ended_data = false
    while offset + 12 <= bytes.bytesize
      length = bytes.byteslice(offset, 4).unpack1("N")
      last = offset + length + 12
      raise Invalid if last > bytes.bytesize

      type = bytes.byteslice(offset + 4, 4)
      check = bytes.byteslice(last - 4, 4).unpack1("N")
      raise Invalid unless type.match?(/\A[A-Za-z]{4}\z/) && Zlib.crc32(bytes.byteslice(offset + 4, length + 4)) == check
      raise Invalid if offset == 8 && type != "IHDR"

      data = bytes.byteslice(offset + 8, length)
      ended_data = true if !image_data.empty? && type != "IDAT"
      case type
      when "IHDR"
        raise Invalid unless header.empty? && length == 13

        header = data
      when "PLTE"
        raise Invalid unless palette.empty? && image_data.empty? && transparency.empty? && length > 0 && length <= 768 && length % 3 == 0

        palette = data
      when "tRNS"
        raise Invalid unless transparency.empty? && image_data.empty? && length > 0 && length <= 256

        transparency = data
      when "IDAT"
        raise Invalid if ended_data

        image_data << data
      when "IEND"
        raise Invalid unless length == 0 && last == bytes.bytesize

        finished = true
        break
      else
        raise Invalid if type.getbyte(0) < 97
      end
      offset = last
    end
    raise Invalid unless finished && !image_data.empty?

    width, height, depth, color, compression, filter, interlace = header.unpack("NNC5")
    raise Invalid unless width > 0 && height > 0 && width <= 4096 && height <= 4096 && width * height <= 12000000
    raise Invalid unless DEPTHS.fetch(color, []).include?(depth) && compression == 0 && filter == 0 && interlace <= 1
    raise Invalid if color == 3 && (palette.empty? || palette.bytesize / 3 > (1 << depth))
    raise Invalid if [0, 4].include?(color) && !palette.empty?
    unless transparency.empty?
      limit = { 0 => 2, 2 => 6, 3 => palette.bytesize / 3 }.fetch(color, 0)
      raise Invalid if color == 3 ? transparency.bytesize > limit : transparency.bytesize != limit
    end

    scanlines = layout(width, height, depth * CHANNELS.fetch(color), interlace)
    expected = 0
    scanlines.each { |pass| expected += pass[0] * pass[1] }
    raise Invalid if expected > MAX_RAW

    TnextDeflateSize.new(image_data, expected).check
    raw = Zlib.inflate(image_data)
    raise Invalid unless raw.bytesize == expected && Zlib.adler32(raw) == image_data.byteslice(-4, 4).unpack1("N")

    row = 0
    scanlines.each do |pass|
      pass[1].times do
        raise Invalid if raw.getbyte(row) > 4

        row += pass[0]
      end
    end
    cleaned = +SIGNATURE
    cleaned << chunk("IHDR", header)
    cleaned << chunk("PLTE", palette) unless palette.empty?
    cleaned << chunk("tRNS", transparency) unless transparency.empty?
    cleaned << chunk("IDAT", image_data)
    cleaned << chunk("IEND", "".b)
    [cleaned, width, height]
  rescue TnextDeflateSize::Invalid, Zlib::Error
    raise Invalid
  end

  def self.layout(width, height, bits, interlace)
    passes = interlace == 0 ? [[0, 0, 1, 1]] : PASSES
    rows = []
    passes.each do |pass|
      x, y, dx, dy = pass
      next if width <= x || height <= y

      columns = (width - x + dx - 1) / dx
      rows << [1 + (columns * bits + 7) / 8, (height - y + dy - 1) / dy]
    end
    rows
  end

  def self.chunk(type, data)
    body = type.b + data
    [data.bytesize].pack("N") + body + [Zlib.crc32(body)].pack("N")
  end
end
