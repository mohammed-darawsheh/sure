module Zakat
  class Position < ApplicationRecord
    self.table_name = "zakat_positions"

    CATEGORIES = %w[cash metals property vehicle personal debt inventory investment crypto unsupported].freeze
    PURPOSES = %w[personal rental operations resale agricultural mixed].freeze
    FACT_FIELDS = %i[original_purpose current_purpose metal weight unit purity karat confirmed_value valuation_currency
                     ineligible_cash debt_principal policy holding_purpose zakatable_ratio same_asset_not_counted verified_balance unrestricted].freeze
    AMOUNT_FIELDS = %w[weight purity karat confirmed_value ineligible_cash debt_principal zakatable_ratio].freeze
    ACCOUNT_TYPES = {
      "investment" => %w[Investment], "crypto" => %w[Crypto], "cash" => %w[Depository], "metals" => %w[Investment OtherAsset],
      "property" => %w[Property], "vehicle" => %w[Vehicle], "personal" => %w[OtherAsset],
      "debt" => %w[Loan CreditCard OtherLiability], "inventory" => %w[OtherAsset], "unsupported" => %w[OtherAsset]
    }.freeze

    belongs_to :user
    belongs_to :account
    scope :accessible_to, ->(user) { where(user: user, account_id: user.accessible_accounts.select(:id)) }

    validates :effective_on, presence: true, comparison: { less_than_or_equal_to: -> { Date.current } }
    validates :account_id, uniqueness: { scope: %i[user_id effective_on] }
    validates :category, inclusion: { in: CATEGORIES }
    validates :ownership_fraction, numericality: { in: 0..1 }, allow_nil: true
    validate :validate_facts
    validate :validate_account_access

    def self.categories_for(account)
      categories = ACCOUNT_TYPES.select { |_, types| types.include?(account.accountable_type) }.keys
      return categories - [ "metals" ] if account.accountable_type == "Investment" && account.accountable.subtype != "gold"

      categories
    end

    def validate_facts
      unless facts.is_a?(Hash) && facts.keys.all? { |key| FACT_FIELDS.map(&:to_s).include?(key) }
        errors.add(:facts, :invalid)
        return
      end

      AMOUNT_FIELDS.each do |key|
        next unless facts[key].present?

        amount = decimal(key)
        errors.add(:facts, :invalid) if key == "zakatable_ratio" && amount && amount > 1
        limit = { "purity" => 1, "karat" => 24 }[key]
        errors.add(:facts, :invalid) unless amount && amount >= 0 && (!limit || (amount.positive? && amount <= limit))
      end
      { "holding_purpose" => %w[trade long_term unknown], "original_purpose" => PURPOSES, "current_purpose" => PURPOSES, "metal" => %w[gold silver],
        "unit" => %w[g kg], "policy" => Profile::DEBT_POLICIES }.each do |key, options|
        errors.add(:facts, :invalid) if facts[key].present? && !options.include?(facts[key])
      end
      if facts["valuation_currency"].present? && Money::Currency.as_options.none? { |currency| currency.iso_code == facts["valuation_currency"] }
        errors.add(:facts, :invalid)
      end
    end

    def decimal(key)
      number = BigDecimal(facts[key].to_s, exception: false)
      number if number&.finite?
    end

    def confirmed?(key)
      facts[key] == "1" || facts[key] == true
    end

    private
      def validate_account_access
        return unless user && account

        errors.add(:account, :invalid) unless user.accessible_accounts.exists?(id: account.id)
        errors.add(:category, :invalid) unless ACCOUNT_TYPES.fetch(category, []).include?(account.accountable_type)
        if category == "metals" && account.accountable_type == "Investment" && account.accountable&.subtype != "gold"
          errors.add(:category, :invalid)
        end
      end
  end
end
