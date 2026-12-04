require "json"

# The three messages AC4 measures (PLAN section 7): a game update of about
# 200 bytes, a record of about 2 KB, and a list of about 50 KB. Each has a
# typed form (`JSON::Serializable`, the house rule for incoming JSON) and the
# generic tree form (`Hash(String, JSON::Any)`) that Amber's schema parser
# builds from both JSON and CBOR request bodies. AC7 added the typed CBOR
# form (`Amber::Schema::CBOR::Serializable`) to the same types.
module Amber::Benchmarks::Codec
  struct GameUpdate
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter message_kind : String
    getter room_code : String
    getter seat_number : Int64
    getter tick_number : Int64
    getter position_x : Float64
    getter position_y : Float64
    getter velocity_x : Float64
    getter list_of_pressed_actions : Array(String)
    getter is_grounded : Bool

    def initialize(@message_kind, @room_code, @seat_number, @tick_number, @position_x, @position_y, @velocity_x,
                   @list_of_pressed_actions, @is_grounded)
    end
  end

  struct PostalAddress
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter street_line : String
    getter city_name : String
    getter region_code : String
    getter postal_code : String
    getter country_code : String

    def initialize(@street_line, @city_name, @region_code, @postal_code, @country_code)
    end
  end

  struct VisitEntry
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter visit_id : Int64
    getter visited_on : String
    getter reason : String
    getter weight_lb : Float64
    getter is_follow_up_needed : Bool

    def initialize(@visit_id, @visited_on, @reason, @weight_lb, @is_follow_up_needed)
    end
  end

  struct PetRecord
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter pet_id : Int64
    getter owner_account_id : String
    getter pet_name : String
    getter species : String
    getter breed : String
    getter born_on : String
    getter owner_first_name : String
    getter owner_last_name : String
    getter owner_email : String
    getter owner_phone : String
    getter home_address : PostalAddress
    getter list_of_tags : Array(String)
    getter care_notes : String
    getter list_of_visits : Array(VisitEntry)
    getter balance_cents : Int64
    getter is_active : Bool
    getter created_at : String
    getter updated_at : String

    def initialize(@pet_id, @owner_account_id, @pet_name, @species, @breed, @born_on, @owner_first_name,
                   @owner_last_name, @owner_email, @owner_phone, @home_address, @list_of_tags, @care_notes,
                   @list_of_visits, @balance_cents, @is_active, @created_at, @updated_at)
    end
  end

  struct PetSummary
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter pet_id : Int64
    getter pet_name : String
    getter species : String
    getter owner_last_name : String
    getter next_visit_on : String
    getter balance_cents : Int64
    getter weight_lb : Float64
    getter is_active : Bool
    getter list_of_tags : Array(String)

    def initialize(@pet_id, @pet_name, @species, @owner_last_name, @next_visit_on, @balance_cents, @weight_lb,
                   @is_active, @list_of_tags)
    end
  end

  struct PetSummaryPage
    include JSON::Serializable
    include Amber::Schema::CBOR::Serializable

    getter page_number : Int64
    getter per_page : Int64
    getter total_count : Int64
    getter list_of_pets : Array(PetSummary)

    def initialize(@page_number, @per_page, @total_count, @list_of_pets)
    end
  end

  CARE_NOTE_SENTENCE = "Takes the evening medication with food; prefers the quiet exam room and a slow approach. "

  def self.game_update : GameUpdate
    GameUpdate.new("position", "QX7K", 2_i64, 184_467_i64, 412.375, -96.5, 3.25, ["move", "jump"], true)
  end

  def self.pet_record : PetRecord
    list_of_visits = (1..6).map do |index|
      VisitEntry.new(70_000_i64 + index, "2026-0#{index}-1#{index}", "Annual wellness exam and booster shots",
        48.5 + index * 0.25, index.even?)
    end
    PetRecord.new(4_219_i64, "018f1e2d-3c4b-7a69-8f01-000000004219", "Biscuit", "dog", "Labrador retriever",
      "2019-04-22", "Morgan", "Ellison", "morgan.ellison@example.com", "+1-603-555-0142",
      PostalAddress.new("44 Old Mill Road", "Concord", "NH", "03301", "US"),
      ["senior", "allergies", "needs-muzzle-free-handling", "prefers-mornings"],
      CARE_NOTE_SENTENCE * 6, list_of_visits, 12_450_i64, true, "2021-06-01T14:03:22Z", "2026-11-30T09:41:07Z")
  end

  def self.pet_summary_page : PetSummaryPage
    list_of_pets = (1..230).map do |index|
      PetSummary.new(10_000_i64 + index, "Pet number #{index}", index.even? ? "dog" : "cat", "Ellison-#{index}",
        "2026-12-#{(index % 28 + 1).to_s.rjust(2, '0')}", index * 125_i64, 9.5 + index * 0.125, index % 7 != 0,
        ["indoor", "vaccinated"])
    end
    PetSummaryPage.new(1_i64, 230_i64, 4_219_i64, list_of_pets)
  end
end
