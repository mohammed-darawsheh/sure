module Zakat
  class Profile < ApplicationRecord
    self.table_name = "zakat_profiles"

    NISAB_STANDARDS = %w[gold].freeze
    DEBT_POLICIES = %w[full_balance next_lunar_year].freeze
    METAL_POLICIES = %w[confirmed_value pure_content].freeze

    attribute :nisab_standard, :string, default: "gold"
    attribute :debt_policy, :string, default: "next_lunar_year"
    attribute :metal_policy, :string, default: "pure_content"

    belongs_to :user
    validates :user_id, uniqueness: true
    validates :history_from, presence: true, comparison: { less_than_or_equal_to: -> { Date.current } }
    validates :nisab_standard, inclusion: { in: NISAB_STANDARDS }
    validates :debt_policy, inclusion: { in: DEBT_POLICIES }, allow_nil: true
    validates :metal_policy, inclusion: { in: METAL_POLICIES }, allow_nil: true
    validates :currency, inclusion: { in: ->(_) { Money::Currency.as_options.map(&:iso_code) } }
  end
end
