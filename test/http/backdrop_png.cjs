"use strict";

const { crc32, deflateSync } = require("node:zlib");

function chunk(type, data = Buffer.alloc(0)) {
  const size = Buffer.alloc(4), crc = Buffer.alloc(4);
  const body = Buffer.concat([Buffer.from(type), data]);
  size.writeUInt32BE(data.length);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([size, body, crc]);
}

function png({ width = 128, height = 64, pixel = 87, rawSize, level, metadata = true } = {}) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8;
  header[9] = 2;
  const row = 1 + width * 3;
  const image = Buffer.alloc(rawSize || row * height, pixel);
  for (let offset = 0; offset < image.length; offset += row) image[offset] = 0;
  const ancillary = metadata ? chunk("tEXt", Buffer.from("Comment\0Fixture strip on upload")) : Buffer.alloc(0);
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", header), ancillary,
    chunk("IDAT", deflateSync(image, { level })), chunk("IEND")]);
}

module.exports = png;
