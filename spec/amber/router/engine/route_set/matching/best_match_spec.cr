require "../../spec_helper"

private def expect_same_best_match(router, path : String)
  current = router.find(path)
  candidate = router.find_best(path)
  span_candidate = router.find_span(path)

  candidate.found?.should eq(current.found?)
  candidate.payload?.should eq(current.payload?)
  candidate.params.should eq(current.params)
  span_candidate.found?.should eq(current.found?)
  span_candidate.payload?.should eq(current.payload?)
  span_candidate.params.should eq(current.params)
end

describe "best-match routing" do
  it "matches fixed, variable, constrained, glob, encoded, and missing paths" do
    router = build do
      add "/get/domains/mine", :my_domains
      add "/get/domains/:id", :a_domain
      add "/get/posts/:page", :numeric_post, {page: :numeric}
      add "/get/products/*path", :products_slug
      add "/get/products/*path/with_name", :products_slug_with_name
      add "/get/books/:id/authors/:author_id", :book_author
      add "/get/categories/*categories/products/:id", :category_product
    end

    %w(
      /get
      /get/domains/mine
      /get/domains/32
      /get/domains/hello%20world
      /get/posts/1
      /get/posts/foo
      /get/products/fancy/hairdo
      /get/products/fancy/hairdo/with_name
      /get/books/3/authors/7
      /get/books/3/pages
      /get/categories/hats/scarfs/mittens/products/88
      /get/categories/hats//scarfs///mittens/products/88
    ).each { |path| expect_same_best_match(router, path) }
  end

  it "preserves insertion-order precedence across route shapes" do
    router = build do
      add "/get/domains/:id", :a_domain
      add "/get/domains/mine", :my_domains
      add "/get/*path", :fallback
    end

    expect_same_best_match(router, "/get/domains/mine")
    expect_same_best_match(router, "/get/domains/32")
    expect_same_best_match(router, "/get/other/path")
  end

  it "matches optional and overlapping constrained routes" do
    router = build do
      add "/get/posts(/:id)", :optional_post
      add "/get/posts/:id/edit", :edit_post
      add "/get/items/:id", :generic_item
      add "/get/items/:page", :numeric_item, {page: :numeric}
      add "/get/items/:slug", :slug_item, {slug: :slug}
    end

    %w(
      /get/posts
      /get/posts/7
      /get/posts/7/edit
      /get/items/123
      /get/items/hello-world
      /get/items/plain
    ).each { |path| expect_same_best_match(router, path) }
  end
end

describe "RFC 3986 route comparison" do
  context "at the boundary: unreserved escapes and reserved delimiters" do
    it "compares decoded unreserved text before fixed and constrained lookup" do
      router = build do
        add "/get/~Az-._9/:id", :user, {id: :numeric}
      end
      path = "/get/%7e%41%7A%2D%2e%5f%39/%34%32"
      expect_same_best_match(router, path)
      router.find(path).payload?.should eq :user
      router.find_routes(path).first["id"].should eq "42"
      router.find_span("get", "/%7EAz-._9/%34%32")["id"].should eq "42"
      router.find_best("get", "/%7EAz-._9/%34%32")["id"].should eq "42"
    end

    it "keeps encoded reserved bytes distinct in variables and globs" do
      router = build do
        add "/get/u/:id", :variable
        add "/get/g/*path", :glob
      end
      reserved = "%3A%2F%3F%23%5B%5D%40%21%24%26%27%28%29%2A%2B%2C%3B%3D"
      expect_same_best_match(router, "/get/u/#{reserved}")
      router.find_span("/get/u/#{reserved}")["id"].should eq reserved
      expect_same_best_match(router, "/get/g/a%2fb/%3F/%252F")
      router.find("/get/g/a%2fb/%3F/%252F")["path"].should eq "a%2Fb/%3F/%252F"
      router.find("/get/u/a%20b")["id"].should eq "a b"
      router.find("/get/u/a/b").found?.should be_false
    end

    it "removes literal and escaped dot segments without walking above root" do
      router = build { add "/get/a/b", :target }
      {"/get/a/./b", "/get/a/c/../b", "/get/%2e/a/c/.%2E/b", "/../../get/a/b", "/get/a/b/."}.each do |path|
        expect_same_best_match(router, path)
        router.find(path).payload?.should eq :target
      end
      router.find_span("get", "/../a/b").payload?.should eq :target
      router.find_best("get", "/a/./b").payload?.should eq :target
    end
  end

  context "just past the boundary: incomplete or non-hexadecimal percent escapes" do
    it "returns no match for malformed input on every entry point" do
      router = build { add "/get/u/:id", :user }
      {"%", "%2", "%GG", "%+1", "% 1"}.each do |invalid|
        path = "/get/u/#{invalid}"
        expect_same_best_match(router, path)
        router.find(path).found?.should be_false
        router.find_routes(path).should be_empty
        router.find_span("get", "/u/#{invalid}").found?.should be_false
        router.find_best("get", "/u/#{invalid}").found?.should be_false
      end
    end
  end
end
