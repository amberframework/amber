require "../../../spec_helper"

# A store for a request that carried the `Cookie` header *cookie_header*.
private def store_for(cookie_header : String) : Amber::Router::Cookies::Store
  store = Amber::Router::Cookies::Store.new
  store.update(Amber::Router::Cookies::Store.from_headers(HTTP::Headers{"Cookie" => cookie_header}))
  store
end

private def set_cookie_headers(store : Amber::Router::Cookies::Store) : Array(String)
  headers = HTTP::Headers.new
  store.write(headers)
  headers.get?("Set-Cookie") || [] of String
end

private def expiration_of(wire_name : String) : String
  "#{wire_name}=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT"
end

describe Amber::Router::Cookies::Store, "deleting by the name given to #set" do
  {
    "a plain name"   => {"theme", "theme"},
    "a space"        => {"my theme", "my+theme"},
    "a percent sign" => {"100%", "100%25"},
  }.each do |description, (name, wire_name)|
    it "expires a cookie set on this response under #{description}" do
      store = Amber::Router::Cookies::Store.new
      store.set(name, "dark")

      store.delete(name).should eq "dark"

      store.deleted?(name).should be_true
      store[wire_name].should be_nil
      set_cookie_headers(store).should eq [expiration_of(wire_name)]
    end

    it "expires a cookie the browser sent back under #{description}" do
      store = store_for("#{wire_name}=dark")

      store.delete(name).should eq "dark"

      store.deleted?(name).should be_true
      store[wire_name].should be_nil
      set_cookie_headers(store).should eq [expiration_of(wire_name)]
    end
  end

  it "still expires a cookie named in its encoded form" do
    store = store_for("my+theme=dark")

    store.delete("my+theme").should eq "dark"

    store.deleted?("my+theme").should be_true
    set_cookie_headers(store).should eq [expiration_of("my+theme")]
  end

  it "expires a browser's cookie whose own name holds a percent sign" do
    store = store_for("100%=dark")

    store.delete("100%").should eq "dark"

    store.deleted?("100%").should be_true
    set_cookie_headers(store).should eq [expiration_of("100%")]
  end

  it "expires the cookie #set wrote and keeps another that has the given name on the wire" do
    store = store_for("100%=other; 100%25=dark")

    store.delete("100%").should eq "dark"

    store.deleted?("100%").should be_true
    store["100%25"].should be_nil
    store["100%"].should eq "other"
    set_cookie_headers(store).should eq [expiration_of("100%25")]
    store.deleted?("100%").should be_false
    store["100%"].should eq "other"
  end

  it "is no longer deleted once set again under the same name" do
    store = store_for("my+theme=dark")
    store.delete("my theme").should eq "dark"
    store.deleted?("my theme").should be_true
    store["my+theme"].should be_nil

    store.set("my theme", "light")

    store["my+theme"].should eq "light"
    store.deleted?("my theme").should be_false
    set_cookie_headers(store).should eq ["my+theme=light; path=/"]
    store.deleted?("my theme").should be_false
    store.has_cookies_to_write?.should be_false
  end

  it "expires nothing for a name the store does not hold" do
    store = store_for("theme=dark")

    store.delete("my theme").should be_nil

    store.deleted?("my theme").should be_false
    set_cookie_headers(store).should be_empty
  end

  context "state transitions across repeated calls" do
    it "expires the literal cookie on a second delete after the encoded one is already gone" do
      store = store_for("100%=other; 100%25=dark")

      store.delete("100%").should eq "dark"
      store.deleted?("100%").should be_true
      store["100%25"].should be_nil
      store["100%"].should eq "other"

      store.delete("100%").should eq "other"
      store.deleted?("100%").should be_true
      store["100%"].should be_nil

      store.delete("100%").should be_nil
      store.deleted?("100%").should be_true
      set_cookie_headers(store).should eq [expiration_of("100%25"), expiration_of("100%")]
      store.deleted?("100%").should be_false
      store.has_cookies_to_write?.should be_false
    end

    it "keeps a pending expiration when delete is called again for the same encoded name" do
      store = store_for("my+theme=dark")

      store.delete("my theme").should eq "dark"
      store.deleted?("my theme").should be_true
      store["my+theme"].should be_nil

      store.delete("my theme").should be_nil
      store.deleted?("my theme").should be_true

      set_cookie_headers(store).should eq [expiration_of("my+theme")]
      store.deleted?("my theme").should be_false
      set_cookie_headers(store).should be_empty
    end

    it "forgets a queued encoded-name expiration after discard_waiting" do
      store = store_for("my+theme=dark")

      store.delete("my theme").should eq "dark"
      store.deleted?("my theme").should be_true
      store["my+theme"].should be_nil

      store.discard_waiting

      store.deleted?("my theme").should be_false
      store["my+theme"].should be_nil
      store.has_cookies_to_write?.should be_false
      set_cookie_headers(store).should be_empty
    end
  end

  context "at the boundary: 1-byte cookie names" do
    {
      "a plain token"  => {"a", "a"},
      "a space"        => {" ", "+"},
      "a percent sign" => {"%", "%25"},
    }.each do |description, (name, wire_name)|
      it "expires a 1-byte response cookie for #{description}" do
        store = Amber::Router::Cookies::Store.new
        store.set(name, "dark")

        store.delete(name).should eq "dark"

        store.deleted?(name).should be_true
        store[wire_name].should be_nil
        set_cookie_headers(store).should eq [expiration_of(wire_name)]
        store.deleted?(name).should be_false
      end

      it "expires a 1-byte request cookie for #{description}" do
        store = store_for("#{wire_name}=dark")

        store.delete(name).should eq "dark"

        store.deleted?(name).should be_true
        store[wire_name].should be_nil
        set_cookie_headers(store).should eq [expiration_of(wire_name)]
        store.deleted?(name).should be_false
      end
    end
  end

  context "just past the boundary: empty cookie name" do
    it "returns nil and queues nothing for an empty name on #delete and #deleted?" do
      store = store_for("theme=dark")

      store.delete("").should be_nil
      store.deleted?("").should be_false
      store["theme"].should eq "dark"
      store.has_cookies_to_write?.should be_false
      set_cookie_headers(store).should be_empty

      expect_raises(IO::Error, "Invalid cookie name") do
        store.set("", "dark")
      end
      store["theme"].should eq "dark"
      store.has_cookies_to_write?.should be_false
    end
  end

  context "operation-breaking names: invalid UTF-8 and control bytes" do
    {
      "invalid UTF-8" => {String.new(Bytes[0xFF_u8]), "%FF"},
      "CRLF"          => {"\r\n", "%0D%0A"},
      "a NUL byte"    => {"\0", "%00"},
    }.each do |description, (name, wire_name)|
      it "returns nil and queues nothing when #{description} is absent" do
        store = store_for("theme=dark")

        store.delete(name).should be_nil
        store.deleted?(name).should be_false
        store["theme"].should eq "dark"
        store.has_cookies_to_write?.should be_false
        set_cookie_headers(store).should be_empty
      end

      it "expires the percent-encoded wire name without raw bytes when #{description} was set" do
        store = Amber::Router::Cookies::Store.new
        store.set(name, "dark")

        store.delete(name).should eq "dark"

        store.deleted?(name).should be_true
        store[wire_name].should be_nil
        set_cookie_headers(store).should eq [expiration_of(wire_name)]
        store.deleted?(name).should be_false
      end
    end
  end

  context "literal wire names written by wrapper stores" do
    it "expires cookies written by signed, encrypted and permanent stores" do
      store = Amber::Router::Cookies::Store.new
      store.signed.set("sig", "v1")
      store.encrypted.set("enc", "v2")
      store.permanent.set("perm", "v3")

      {"sig", "enc", "perm"}.each do |name|
        store.delete(name).should_not be_nil
        store.deleted?(name).should be_true
        store[name].should be_nil
      end

      set_cookie_headers(store).should eq [
        expiration_of("sig"),
        expiration_of("enc"),
        expiration_of("perm"),
      ]
      {"sig", "enc", "perm"}.each do |name|
        store.deleted?(name).should be_false
      end
    end
  end

  context "deletion attribute boundaries on encoded names" do
    it "accepts 1024-byte path and domain when expiring an encoded name" do
      store = Amber::Router::Cookies::Store.new
      path = "/" + "p" * 1023
      domain = "d" * 1024
      store.set("my theme", "dark")

      store.delete("my theme", path: path, domain: domain).should eq "dark"

      store.deleted?("my theme").should be_true
      store["my+theme"].should be_nil
      set_cookie_headers(store).should eq [
        "my+theme=; domain=#{domain}; path=#{path}; expires=Thu, 01 Jan 1970 00:00:00 GMT",
      ]
      store.deleted?("my theme").should be_false
    end

    it "refuses a 1025-byte path or domain alone without dropping the encoded cookie" do
      store = Amber::Router::Cookies::Store.new
      store.set("my theme", "dark")

      expect_raises(ArgumentError, "Path exceeds 1024 bytes") do
        store.delete("my theme", path: "/" + "p" * 1024)
      end
      store["my+theme"].should eq "dark"
      store.deleted?("my theme").should be_false

      expect_raises(ArgumentError, "Domain exceeds 1024 bytes") do
        store.delete("my theme", domain: "d" * 1025)
      end
      store["my+theme"].should eq "dark"
      store.deleted?("my theme").should be_false

      set_cookie_headers(store).should eq ["my+theme=dark; path=/"]
    end
  end
end

private enum ProofMove : UInt8
  SetApp1
  SetApp2
  DeleteCaller
  DeleteEncoded
  DeleteBadPath
  AssignLiteralRaw
  DiscardWaiting
  Write
end

private record ProofNameFamily,
  caller : String,
  encoded : String,
  literal : String,
  literal_on_wire : Bool

private record ProofStoreState,
  encoded_cookie : String?,
  literal_cookie : String?,
  encoded_set : String?,
  literal_set : String?,
  encoded_delete : Bool,
  literal_delete : Bool

private def assert_proof_rule(rule : String, held : Bool, detail : String) : Nil
  fail "Rule failed: #{rule} (#{detail})" unless held
end

private def build_proof_store(initial_header : String?, moves : Array(ProofMove), family : ProofNameFamily) : Amber::Router::Cookies::Store
  store = initial_header ? store_for(initial_header) : Amber::Router::Cookies::Store.new
  moves.each do |move|
    case move
    in .set_app1?       then store.set(family.caller, "app1")
    in .set_app2?       then store.set(family.caller, "app2")
    in .delete_caller?  then store.delete(family.caller)
    in .delete_encoded? then store.delete(family.encoded)
    in .delete_bad_path? then begin
      store.delete(family.caller, path: "/" + "p" * 1024)
    rescue ArgumentError
    end
    in .assign_literal_raw? then store[family.literal] = HTTP::Cookie.new(family.literal, "wrap")
    in .discard_waiting?    then store.discard_waiting
    in .write?              then set_cookie_headers(store)
    end
  end
  store
end

private def expected_headers_for(state : ProofStoreState, family : ProofNameFamily) : Array(String)
  headers = [] of String
  if value = state.encoded_set
    headers << "#{family.encoded}=#{value}; path=/"
  end
  if family.literal != family.encoded
    if value = state.literal_set
      headers << "#{family.literal}=#{value}"
    end
  end
  headers << expiration_of(family.encoded) if state.encoded_delete
  if family.literal != family.encoded && state.literal_delete
    headers << expiration_of(family.literal)
  end
  headers.sort
end

private def proof_moves_for(family : ProofNameFamily) : Array(ProofMove)
  moves = [
    ProofMove::SetApp1,
    ProofMove::SetApp2,
    ProofMove::DeleteCaller,
    ProofMove::DeleteBadPath,
    ProofMove::DiscardWaiting,
    ProofMove::Write,
  ]
  moves << ProofMove::DeleteEncoded if family.encoded != family.caller
  moves << ProofMove::AssignLiteralRaw if family.literal_on_wire && family.literal != family.encoded
  moves
end

private def proof_initial_states_for(family : ProofNameFamily) : Array({String?, ProofStoreState})
  empty = ProofStoreState.new(nil, nil, nil, nil, false, false)
  encoded_only = ProofStoreState.new("req_e", nil, nil, nil, false, false)
  entries = [
    {nil, empty},
    {"#{family.encoded}=req_e", encoded_only},
  ] of {String?, ProofStoreState}

  if family.literal_on_wire && family.literal != family.encoded
    literal_only = ProofStoreState.new(nil, "req_l", nil, nil, false, false)
    both = ProofStoreState.new("req_e", "req_l", nil, nil, false, false)
    entries << {"#{family.literal}=req_l", literal_only}
    entries << {"#{family.literal}=req_l; #{family.encoded}=req_e", both}
  end
  entries
end

describe Amber::Router::Cookies::Store, "proof of wire-key rule and state space" do
  it "declares all four presence facts in WIRE_KEY_RULE matching the issue contract" do
    facts_table = {
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: false, has_literal: false),
        Amber::Router::Cookies::Store::WireKeyChoice::Absent,
        "an absent name resolves to absent",
      },
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: false, has_literal: true),
        Amber::Router::Cookies::Store::WireKeyChoice::Literal,
        "when only the literal wire name is present, resolve to the literal key",
      },
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: true, has_literal: false),
        Amber::Router::Cookies::Store::WireKeyChoice::Encoded,
        "when only the encoded name is present, resolve to the encoded key",
      },
      {
        Amber::Router::Cookies::Store::WireKeyFacts.new(has_encoded: true, has_literal: true),
        Amber::Router::Cookies::Store::WireKeyChoice::Encoded,
        "when both encoded and literal names are present, prefer the encoded key that #set wrote",
      },
    }

    assert_proof_rule(
      "WIRE_KEY_RULE covers every combination of encoded and literal presence",
      Amber::Router::Cookies::Store::WIRE_KEY_RULE.size == 4_u8,
      "got size=#{Amber::Router::Cookies::Store::WIRE_KEY_RULE.size}"
    )

    facts_table.each do |facts, expected_choice, rule|
      actual_choice = Amber::Router::Cookies::Store::WIRE_KEY_RULE[facts]
      assert_proof_rule(rule, actual_choice == expected_choice, "facts=#{facts}, got=#{actual_choice}, expected=#{expected_choice}")
    end
  end

  it "walks every reachable state for plain, space and colliding percent names and checks every plain-word rule after every step" do
    families = [
      ProofNameFamily.new(caller: "theme", encoded: "theme", literal: "theme", literal_on_wire: true),
      ProofNameFamily.new(caller: "my theme", encoded: "my+theme", literal: "my theme", literal_on_wire: false),
      ProofNameFamily.new(caller: "100%", encoded: "100%25", literal: "100%", literal_on_wire: true),
    ]

    total_states : UInt8 = 0_u8
    total_steps : UInt16 = 0_u16

    families.each do |family|
      allowed_moves = proof_moves_for(family)
      visited = {} of ProofStoreState => {String?, Array(ProofMove)}
      queue = Deque(ProofStoreState).new

      proof_initial_states_for(family).each do |initial_header, initial_state|
        next if visited.has_key?(initial_state)
        visited[initial_state] = {initial_header, [] of ProofMove}
        queue.push(initial_state)
      end

      while state = queue.shift?
        initial_header, path = visited[state]

        allowed_moves.each do |move|
          total_steps += 1_u16
          store = build_proof_store(initial_header, path, family)
          step_label = "family=#{family.caller.inspect}, init=#{initial_header.inspect}, path=#{path}, move=#{move}"

          next_state = case move
                       in .set_app1?, .set_app2?
                         val = move.set_app1? ? "app1" : "app2"
                         store.set(family.caller, val)
                         if state.encoded_cookie != val || !state.encoded_set.nil?
                           ProofStoreState.new(
                             encoded_cookie: val,
                             literal_cookie: state.literal_cookie,
                             encoded_set: val,
                             literal_set: state.literal_set,
                             encoded_delete: false,
                             literal_delete: state.literal_delete
                           )
                         else
                           state
                         end
                       in .delete_caller?
                         returned = store.delete(family.caller)
                         if previous = state.encoded_cookie
                           assert_proof_rule(
                             "delete prefers the encoded cookie set wrote over a literal cookie with the same caller name",
                             returned == previous,
                             "#{step_label}, got=#{returned.inspect}, expected=#{previous.inspect}"
                           )
                           ProofStoreState.new(
                             encoded_cookie: nil,
                             literal_cookie: state.literal_cookie,
                             encoded_set: nil,
                             literal_set: state.literal_set,
                             encoded_delete: true,
                             literal_delete: state.literal_delete
                           )
                         elsif family.literal != family.encoded && (previous_literal = state.literal_cookie)
                           assert_proof_rule(
                             "delete falls back to the literal wire cookie when the encoded cookie is absent",
                             returned == previous_literal,
                             "#{step_label}, got=#{returned.inspect}, expected=#{previous_literal.inspect}"
                           )
                           ProofStoreState.new(
                             encoded_cookie: state.encoded_cookie,
                             literal_cookie: nil,
                             encoded_set: state.encoded_set,
                             literal_set: nil,
                             encoded_delete: state.encoded_delete,
                             literal_delete: true
                           )
                         else
                           assert_proof_rule(
                             "delete returns nil and queues nothing when neither encoded nor literal cookie is present",
                             returned.nil?,
                             "#{step_label}, got=#{returned.inspect}, expected=nil"
                           )
                           state
                         end
                       in .delete_encoded?
                         returned = store.delete(family.encoded)
                         if previous = state.encoded_cookie
                           assert_proof_rule(
                             "delete given the encoded wire name expires that cookie and leaves a literal sibling alone",
                             returned == previous,
                             "#{step_label}, got=#{returned.inspect}, expected=#{previous.inspect}"
                           )
                           ProofStoreState.new(
                             encoded_cookie: nil,
                             literal_cookie: state.literal_cookie,
                             encoded_set: nil,
                             literal_set: state.literal_set,
                             encoded_delete: true,
                             literal_delete: state.literal_delete
                           )
                         else
                           assert_proof_rule(
                             "delete returns nil and queues nothing when neither encoded nor literal cookie is present",
                             returned.nil?,
                             "#{step_label}, got=#{returned.inspect}, expected=nil"
                           )
                           state
                         end
                       in .delete_bad_path?
                         any_present = !state.encoded_cookie.nil? || !state.literal_cookie.nil?
                         if any_present
                           raised_expected = false
                           begin
                             store.delete(family.caller, path: "/" + "p" * 1024)
                           rescue ex : ArgumentError
                             raised_expected = ex.message == "Path exceeds 1024 bytes"
                           end
                           assert_proof_rule(
                             "a refused delete leaves cookies, queued sets and queued expirations unchanged",
                             raised_expected,
                             "#{step_label}, expected ArgumentError(\"Path exceeds 1024 bytes\")"
                           )
                         else
                           returned = store.delete(family.caller, path: "/" + "p" * 1024)
                           assert_proof_rule(
                             "delete returns nil and queues nothing when neither encoded nor literal cookie is present",
                             returned.nil?,
                             "#{step_label}, got=#{returned.inspect}, expected=nil"
                           )
                         end
                         state
                       in .assign_literal_raw?
                         store[family.literal] = HTTP::Cookie.new(family.literal, "wrap")
                         ProofStoreState.new(
                           encoded_cookie: state.encoded_cookie,
                           literal_cookie: "wrap",
                           encoded_set: state.encoded_set,
                           literal_set: "wrap",
                           encoded_delete: state.encoded_delete,
                           literal_delete: false
                         )
                       in .discard_waiting?
                         store.discard_waiting
                         ProofStoreState.new(
                           encoded_cookie: state.encoded_cookie,
                           literal_cookie: state.literal_cookie,
                           encoded_set: nil,
                           literal_set: nil,
                           encoded_delete: false,
                           literal_delete: false
                         )
                       in .write?
                         emitted = set_cookie_headers(store).sort
                         expected_emitted = expected_headers_for(state, family)
                         assert_proof_rule(
                           "write emits each queued set and expiration once and drains both queues",
                           emitted == expected_emitted && set_cookie_headers(store).empty?,
                           "#{step_label}, got=#{emitted.inspect}, expected=#{expected_emitted.inspect}"
                         )
                         ProofStoreState.new(
                           encoded_cookie: state.encoded_cookie,
                           literal_cookie: state.literal_cookie,
                           encoded_set: nil,
                           literal_set: nil,
                           encoded_delete: false,
                           literal_delete: false
                         )
                       end

          # Post-step plain-word invariants checked after every move.
          assert_proof_rule(
            "stored value at the encoded wire key matches the state after the move",
            store[family.encoded] == next_state.encoded_cookie,
            "#{step_label}, got=#{store[family.encoded].inspect}, expected=#{next_state.encoded_cookie.inspect}"
          )
          if family.literal != family.encoded
            assert_proof_rule(
              "a distinct literal wire cookie keeps its expected value across every move",
              store[family.literal] == next_state.literal_cookie,
              "#{step_label}, got=#{store[family.literal].inspect}, expected=#{next_state.literal_cookie.inspect}"
            )
          end
          expected_caller_deleted = next_state.encoded_delete || next_state.literal_delete
          assert_proof_rule(
            "deleted? answers true whenever the encoded or literal cookie is queued for expiration, and false otherwise",
            store.deleted?(family.caller) == expected_caller_deleted,
            "#{step_label}, got=#{store.deleted?(family.caller)}, expected=#{expected_caller_deleted}"
          )
          if family.encoded != family.caller
            assert_proof_rule(
              "deleted? given the encoded wire name answers only for that wire key",
              store.deleted?(family.encoded) == next_state.encoded_delete,
              "#{step_label}, got=#{store.deleted?(family.encoded)}, expected=#{next_state.encoded_delete}"
            )
          end
          expected_pending = !next_state.encoded_set.nil? || !next_state.literal_set.nil? ||
                             next_state.encoded_delete || next_state.literal_delete
          assert_proof_rule(
            "has_cookies_to_write? reflects queued sets and expirations exactly",
            store.has_cookies_to_write? == expected_pending,
            "#{step_label}, got=#{store.has_cookies_to_write?}, expected=#{expected_pending}"
          )

          # The store is built anew for each step, so its queues are written out last.
          waiting = set_cookie_headers(store).sort
          waiting_names = waiting.map(&.partition('=').first)
          assert_proof_rule(
            "a wire key is never both queued to set and queued to expire",
            waiting_names.uniq.size == waiting_names.size,
            "#{step_label}, got=#{waiting.inspect}"
          )
          expected_waiting = expected_headers_for(next_state, family)
          assert_proof_rule(
            "the queued sets and expirations after a move are exactly the ones its rules allow",
            waiting == expected_waiting,
            "#{step_label}, got=#{waiting.inspect}, expected=#{expected_waiting.inspect}"
          )

          unless visited.has_key?(next_state)
            visited[next_state] = {initial_header, path + [move]}
            queue.push(next_state)
          end
        end
      end

      total_states += visited.size.to_u8
    end

    assert_proof_rule(
      "the in-memory walk explores every reachable state across all three name families",
      total_states == 46_u8 && total_steps == 347_u16,
      "total_states=#{total_states}, total_steps=#{total_steps}"
    )
  end
end
