module Zakat
  class Position < ApplicationRecord
    self.table_name = "zakat_positions"

    CATEGORIES = %w[cash metals property vehicle personal debt inventory unsupported excluded].freeze
    PURPOSES = %w[personal rental operations resale agricultural mixed].freeze
    FACT_FIELDS = %i[original_purpose current_purpose metal weight unit purity karat confirmed_value valuation_currency
                     ineligible_cash debt_principal policy same_asset_not_counted verified_balance unrestricted].freeze
    AMOUNT_FIELDS = %w[weight purity karat confirmed_value ineligible_cash debt_principal].freeze
    ACCOUNT_TYPES = {
      "cash" => %w[Depository], "metals" => %w[Investment OtherAsset],
      "property" => %w[Property], "vehicle" => %w[Vehicle], "personal" => %w[OtherAsset],
      "debt" => %w[Loan CreditCard OtherLiability], "inventory" => %w[OtherAsset], "unsupported" => %w[OtherAsset],
      "excluded" => Accountable::TYPES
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

    def validate_facts
      unless facts.is_a?(Hash) && facts.keys.all? { |key| FACT_FIELDS.map(&:to_s).include?(key) }
        errors.add(:facts, :invalid)
        return
      end

      AMOUNT_FIELDS.each do |key|
        next unless facts[key].present?

        amount = decimal(key)
        limit = { "purity" => 1, "karat" => 24 }[key]
        errors.add(:facts, :invalid) unless amount && amount >= 0 && (!limit || (amount.positive? && amount <= limit))
      end
      { "original_purpose" => PURPOSES, "current_purpose" => PURPOSES, "metal" => %w[gold silver],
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

    def metal_details_confirmed?
      return false unless category == "metals" && confirmed?("same_asset_not_counted") && facts["metal"].in?(%w[gold silver])
      return true if decimal("confirmed_value")&.positive? && facts["valuation_currency"].present?

      purity = decimal("purity") || (decimal("karat") if facts["metal"] == "gold")
      facts["unit"].in?(%w[g kg]) && decimal("weight")&.positive? && purity&.positive?
    end

    private
      def validate_account_access
        return unless user && account

        errors.add(:account, :invalid) unless user.accessible_accounts.exists?(id: account.id)
        errors.add(:category, :invalid) unless ACCOUNT_TYPES.fetch(category, []).include?(effective_on && account.accountable_type_on(effective_on))
        if category == "metals" && account.accountable_type == "Investment" && account.accountable&.subtype != "gold"
          errors.add(:category, :invalid)
        end
      end
  end
end
