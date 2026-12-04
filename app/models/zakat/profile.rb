module Zakat
  class Profile < ApplicationRecord
    self.table_name = "zakat_profiles"

    NISAB_STANDARDS = %w[palestinian gold silver].freeze
    DEBT_POLICIES = %w[currently_due next_lunar_year].freeze
    METAL_POLICIES = %w[confirmed_value pure_content].freeze

    belongs_to :user
    validates :user_id, uniqueness: true
    validates :history_from, presence: true, comparison: { less_than_or_equal_to: -> { Date.current } }
    validates :nisab_standard, inclusion: { in: NISAB_STANDARDS }
    validates :debt_policy, inclusion: { in: DEBT_POLICIES }, allow_nil: true
    validates :metal_policy, inclusion: { in: METAL_POLICIES }, allow_nil: true
    validates :currency, inclusion: { in: ->(_) { Money::Currency.as_options.map(&:iso_code) } }
    validates :currency, inclusion: { in: %w[JOD] }, if: -> { nisab_standard == "palestinian" }
  end
end
