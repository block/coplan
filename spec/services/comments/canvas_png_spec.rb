require "rails_helper"

RSpec.describe Coplan::Comments::CanvasPng do
  it "keeps the pixel stream from a canvas and drops optional image metadata" do
    png = file_fixture("sample.png").binread
    # tEXt is an ordinary, optional PNG comment.
    text = "Description\0Checkout"
    metadata = [ text.bytesize ].pack("N") + "tEXt" + text + [ Zlib.crc32("tEXt" + text) ].pack("N")
    Tempfile.create([ "canvas", ".png" ], binmode: true) do |file|
      file.write(png.dup.insert(33, metadata))
      file.rewind
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "canvas.png", type: "image/png")
      expect(described_class.new(upload).io.read).to eq(png)
    end
  end

  def chunk(type, data)
    [ data.bytesize ].pack("N") + type + data + [ Zlib.crc32(type + data) ].pack("N")
  end

  def png(width: 1, height: 1, depth: 8, color: 6, interlace: 0, pixels: "\0" * 5, metadata: "")
    header = [ width, height, depth, color, 0, 0, interlace ].pack("NNC5")
    described_class::SIGNATURE + chunk("IHDR", header) + metadata + chunk("IDAT", Zlib.deflate(pixels)) + described_class::END_CHUNK
  end

  {
    "zero width" => { width: 0 }, "oversized width" => { width: 1537 }, "oversized height" => { height: 1537 },
    "unsupported depth" => { depth: 16 }, "unsupported color" => { color: 3 }, "interlace" => { interlace: 1 },
    "unknown scanline filter" => { pixels: "\5" + "\0" * 4 },
    "a short scanline" => { pixels: "\0" * 4 }, "one extra inflated byte" => { pixels: "\0" * 6 }
  }.each do |property, options|
    it "rejects #{property}" do
      expect { validate(png(**options)) }.to raise_error(described_class::Invalid)
    end
  end

  it "rejects a wrong checksum, bytes after IEND, excessive chunks, and an oversized upload" do
    corrupt = png.dup
    corrupt.setbyte(32, corrupt.getbyte(32) ^ 1)
    [ corrupt, png + "x", png(metadata: chunk("tEXt", "") * 4096) ].each do |bytes|
      expect { validate(bytes) }.to raise_error(described_class::Invalid)
    end
    expect { validate(png, size: 4.megabytes + 1) }.to raise_error(described_class::Invalid)
  end

  def validate(bytes, size: bytes.bytesize)
    Tempfile.create([ "canvas", ".png" ], binmode: true) do |file|
      file.write(bytes)
      file.rewind
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "canvas.png")
      allow(upload).to receive(:size).and_return(size)
      described_class.new(upload)
    end
  end
end
