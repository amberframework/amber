require "../spec_helper"

describe Amber::Assets do
  fixture = File.expand_path("../support/assets/manifest.json", __DIR__)

  before_each do
    Amber::Assets.configure(manifest_path: fixture)
  end

  after_each do
    Amber::Assets.configure
  end

  it "loads and resolves a persisted production manifest" do
    Amber::Assets.path("images/amber-crystal.svg").should eq "/assets/images/amber-crystal-0123456789abcdef0123456789abcdef.svg"
    Amber::Assets.integrity("stylesheets/app.css").should eq "sha256-EREiIjMzREQRESIiMzNERBERIiIzM0REEREiIjMzREQ="
    Amber::Assets.entry("fonts/amber.woff2").content_type.should eq "font/woff2"
  end

  it "normalizes Windows separators in logical paths" do
    Amber::Assets.path("images\\amber-crystal.svg").should eq "/assets/images/amber-crystal-0123456789abcdef0123456789abcdef.svg"
  end

  it "passes already-public and external references through" do
    references = [
      "/uploads/photo.jpg",
      "https://cdn.example.test/app.css",
      "//cdn.example.test/app.js",
      "data:image/svg+xml;base64,PHN2Zy8+",
      "blob:https://example.test/id",
      "#icon",
    ]

    references.each do |reference|
      Amber::Assets.resolve(reference).should eq reference
    end
  end

  it "treats an http or https scheme in any case as a public reference" do
    Amber::Assets.public_reference?("HTTPS://cdn.example.test/app.js").should be_true
    Amber::Assets.public_reference?("Http:x").should be_true
    Amber::Assets.public_reference?("httpſ://x").should be_true
    Amber::Assets.public_reference?("httpx://x").should be_false
    Amber::Assets.public_reference?("ftp://x").should be_false
  end

  it "does not treat text that is not valid UTF-8 as a public reference" do
    Amber::Assets.public_reference?(String.new(Bytes[0x68, 0x74, 0x74, 0x70, 0x3A, 0xFF])).should be_false
  end

  describe ".sha256_hex_digest?" do
    it "accepts exactly 64 lowercase hex digits" do
      Amber::Assets.sha256_hex_digest?("0123456789abcdef" * 4).should be_true
    end

    it "rejects uppercase digits, other lengths, and a trailing newline" do
      Amber::Assets.sha256_hex_digest?("0123456789ABCDEF" * 4).should be_false
      Amber::Assets.sha256_hex_digest?("a" * 63).should be_false
      Amber::Assets.sha256_hex_digest?("a" * 65).should be_false
      Amber::Assets.sha256_hex_digest?("a" * 64 + "\n").should be_false
      Amber::Assets.sha256_hex_digest?("g" + "a" * 63).should be_false
    end
  end

  describe ".sha256_integrity?" do
    it "accepts sha256- then 43 base64 characters then =" do
      Amber::Assets.sha256_integrity?("sha256-" + "Az09+/" * 7 + "A=").should be_true
    end

    it "rejects other lengths, URL-safe base64, and other algorithms" do
      Amber::Assets.sha256_integrity?("sha256-" + "A" * 42 + "=").should be_false
      Amber::Assets.sha256_integrity?("sha256-" + "A" * 44 + "=").should be_false
      Amber::Assets.sha256_integrity?("sha256-" + "A" * 42 + "_=").should be_false
      Amber::Assets.sha256_integrity?("sha384-" + "A" * 43 + "=").should be_false
      Amber::Assets.sha256_integrity?("sha256-" + "A" * 43 + "=\n").should be_false
    end
  end

  it "collapses slash runs in a public path" do
    Amber::Assets.normalize_public_path("/static///assets//").should eq "/static/assets"
  end

  it "does not treat executable URL schemes as public asset references" do
    Amber::Assets.public_reference?("javascript:alert(1)").should be_false
    expect_raises(Amber::Assets::MissingAsset, %(Asset "javascript:alert(1)" is missing from the asset manifest. Add the file under app/assets and rebuild assets.)) do
      Amber::Assets.resolve("javascript:alert(1)")
    end
  end

  it "fails clearly when an asset is missing" do
    error = expect_raises(Amber::Assets::MissingAsset, /missing\.png/) do
      Amber::Assets.path("images/missing.png")
    end

    error.message.to_s.should contain "rebuild assets"
  end

  it "rejects paths that can escape the logical asset root" do
    expect_raises(Amber::Assets::MissingAsset, %(Asset "../secrets.txt" is missing from the asset manifest. Add the file under app/assets and rebuild assets.)) do
      Amber::Assets.path("../secrets.txt")
    end
  end

  it "fails clearly when the manifest was not built" do
    Amber::Assets.configure(manifest_path: "spec/support/assets/does-not-exist.json")

    expect_raises(Amber::Assets::ManifestNotFound, /Run the asset build/) do
      Amber::Assets.manifest
    end
  end

  it "rejects unsupported or unsafe manifest data" do
    invalid_manifest = File.tempname("invalid-asset-manifest", ".json")
    File.write(invalid_manifest, <<-JSON)
      {
        "schema_version": 2,
        "public_path": "/assets",
        "assets": {}
      }
      JSON

    begin
      expect_raises(Amber::Assets::InvalidManifest, /unsupported schema_version/) do
        Amber::Assets::Manifest.load(invalid_manifest)
      end
    ensure
      File.delete?(invalid_manifest)
    end
  end

  it "rejects a noncanonical fingerprinted path" do
    invalid_manifest = File.tempname("invalid-asset-path", ".json")
    contents = File.read(fixture).sub(
      "/assets/images/amber-crystal-0123456789abcdef0123456789abcdef.svg",
      "/assets/images/amber-crystal-not-the-digest.svg"
    )
    File.write(invalid_manifest, contents)

    begin
      expect_raises(Amber::Assets::InvalidManifest, /noncanonical path/) do
        Amber::Assets::Manifest.load(invalid_manifest)
      end
    ensure
      File.delete?(invalid_manifest)
    end
  end
end

# Writes the fixture manifest with `javascript/app.js`'s `bytes` set to
# *bytes* (written as is), and returns its path.
private def manifest_with_asset_bytes(bytes : String) : String
  fixture = File.read(File.expand_path("../support/assets/manifest.json", __DIR__))
  path = File.tempname("asset_bytes_manifest", ".json")
  File.write(path, fixture.sub(%("bytes": 64), %("bytes": #{bytes})))
  path
end

describe Amber::Assets::Manifest do
  describe "#validate!" do
    it "passes an asset's bytes, read as a UInt64, when the manifest loads" do
      path = manifest_with_asset_bytes("64")
      Amber::Assets::Manifest.load(path).entry("javascript/app.js").bytes.should eq 64_u64
    ensure
      File.delete(path) if path
    end

    context "at the boundary: 0 and 9223372036854775807 bytes (Int64::MAX, the largest file size)" do
      it "reads both" do
        {0_u64, 9_223_372_036_854_775_807_u64}.each do |bytes|
          path = manifest_with_asset_bytes(bytes.to_s)
          Amber::Assets::Manifest.load(path).entry("javascript/app.js").bytes.should eq bytes
          File.delete(path)
        end
        Amber::Assets::Entry::LARGEST_BYTES.should eq Int64::MAX.to_u64
      end
    end

    context "just past the boundary: 9223372036854775808 and -1 bytes, and 18446744073709551616, which no UInt64 holds" do
      it "raises InvalidManifest for each" do
        path = manifest_with_asset_bytes("9223372036854775808")
        expect_raises(Amber::Assets::InvalidManifest, %(Asset manifest at #{path.inspect} is invalid: "javascript/app.js" has invalid response metadata)) do
          Amber::Assets::Manifest.load(path)
        end
        File.delete(path)
        {"-1", "18446744073709551616"}.each do |written|
          path = manifest_with_asset_bytes(written)
          expect_raises(Amber::Assets::InvalidManifest, /\AAsset manifest at #{Regex.escape(path.inspect)} is invalid: Can't read UInt64/) do
            Amber::Assets::Manifest.load(path)
          end
          File.delete(path)
        end
      ensure
        File.delete(path) if path && File.exists?(path)
      end
    end
  end
end
