require "mica/deflate"
require "mica/brotli"

module Amber
  module Pipe
    # Compresses a pipeline's responses with Brotli, gzip or deflate, whichever
    # the client accepts best (RFC 9110, section 12.5.3: q-values are honored,
    # and on a tie Brotli comes first, then gzip, then deflate).
    #
    # The compressors are Mica's Brotli and DEFLATE encoders in Crystal (the
    # Mica shard, pinned by commit and checksum in `shard.lock`), so the pipe
    # compresses the same way in a program built with `-Dwithout_zlib`, and
    # links no libz and no libbrotlienc. Each response's DEFLATE encoder
    # keeps its tables (about 270 KB) in `malloc` memory, outside the
    # garbage-collected heap, and frees them when the response closes.
    #
    # A body shorter than 1,024 bytes is sent without a content coding, and
    # a response that already has a `Content-Encoding` passes through.
    #
    # A request with a `Range` header is answered uncompressed, because a
    # byte range refers to the uncompressed body. A request that
    # `BreachGuard` marks as cross-site (BREACH, CVE-2013-3587) is answered
    # uncompressed. Every other response through the pipe carries `Vary`
    # with `Accept-Encoding` and the fetch metadata fields
    # (`BreachGuard::VARY_FIELDS`). A response that already has a
    # `Content-Encoding` (for example a pre-gzipped page from the page cache)
    # passes through unchanged.
    #
    # ```
    # pipeline :web do
    #   plug Amber::Pipe::Compression.new
    #   plug Amber::Pipe::Error.new
    # end
    # ```
    #
    # *level* is the gzip and deflate level, from 0 (stored, no compression)
    # through 1 (fastest) to 9 (smallest); -1 selects the default, 6.
    # *brotli_quality* is the Brotli quality, 0 to 11 (default 5, the
    # quality the Brotli authors suggest for dynamic responses), or nil to
    # offer gzip and deflate only.
    class Compression < Base
      include Amber::Contract::Enforced

      # The level -1 selects.
      DEFAULT_LEVEL = 6_i8
      # The Brotli quality used unless another is given.
      DEFAULT_BROTLI_QUALITY = 5_u8

      # The level every gzip or deflate response is compressed at, 0 to 9.
      getter level : Int8
      # The quality every Brotli response is compressed at, 0 to 11, or nil
      # when Brotli is not offered.
      getter brotli_quality : UInt8?

      # Both bounds are the contracts below; a value outside one raises
      # `Amber::Contract::BoundaryError`.
      def initialize(@[Amber::Contract::Range(min: -1, max: 9)] level : Int8 = -1,
                     @[Amber::Contract::Range(min: 0, max: 11, nil_means: "offer gzip and deflate only")] brotli_quality : UInt8? = DEFAULT_BROTLI_QUALITY)
        @level = level == -1 ? DEFAULT_LEVEL : level
        @brotli_quality = brotli_quality
      end

      def call(context : HTTP::Server::Context)
        return call_next(context) if context.request.headers.has_key?("Range")
        context.response.headers.add("Vary", BreachGuard::VARY_FIELDS)
        return call_next(context) unless BreachGuard.may_compress_response_to?(context.request)

        context.response.output = CompressedOutput.new(context.response.output, context, @level, @brotli_quality)
        call_next(context)
      end
    end
  end
end
