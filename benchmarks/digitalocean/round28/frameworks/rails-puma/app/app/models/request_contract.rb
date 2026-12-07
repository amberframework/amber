# The P1 request as an ActiveModel record: the same fields and rules as Amber's RequestContract
# in benchmarks/schema_contract_http_server.cr (lengths, uuid, email, quantity 1..100, priority in
# 1/2/3, every field required). Unknown keys are refused before this record is built (strong
# parameters raise on them; see Bench::ValidatedController).
class RequestContract
  include ActiveModel::Model
  include ActiveModel::Attributes

  FIELDS = %i[request_id account_id email quantity active priority tags note].freeze
  # Crystal's UUID.new accepts the hyphenated form, 32 bare hex digits, and the urn:uuid: prefix.
  UUID_FORMAT = /\A(?:urn:uuid:)?(?:\h{8}-\h{4}-\h{4}-\h{4}-\h{12}|\h{32})\z/
  # Amber's loose email: one @, no whitespace, and a dot with text on both sides after the @.
  EMAIL_FORMAT = /\A[^@\s]+@[^@\s]+\.[^@\s]+\z/

  attribute :request_id, :string
  attribute :account_id, :string
  attribute :email, :string
  attribute :quantity, :integer
  attribute :active, :boolean
  attribute :priority, :integer
  attribute :tags
  attribute :note, :string

  validates :request_id, presence: true, length: { in: 20..40 }
  validates :account_id, presence: true, format: { with: UUID_FORMAT }
  validates :email, presence: true, format: { with: EMAIL_FORMAT }
  validates :quantity, numericality: { only_integer: true, in: 1..100 }
  validates :active, inclusion: { in: [ true, false ] }
  validates :priority, inclusion: { in: [ 1, 2, 3 ] }
  validates :note, length: { maximum: 200 }, exclusion: { in: [ nil ] }
  validate :tags_are_a_list_of_strings

  private
    def tags_are_a_list_of_strings
      errors.add(:tags, "must be a list of strings") unless tags.is_a?(Array) && tags.all?(String)
    end
end
