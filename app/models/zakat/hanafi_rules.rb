module Zakat
  class HanafiRules
    ID = "hanafi_monetary_v2"
    RATE = BigDecimal("0.025")
    NISAB_GOLD_GRAMS = BigDecimal("85")

    def self.rule_for(row)
      return "H-CASH-1" if row[:reason] == :owned_cash_balance
      return "H-ELIG-2" if %i[unknown_ownership restricted_funds not_owned].include?(row[:reason])
      return "H-TRADE-1" if row[:reason] == :trade_inventory
      return "H-INV-5" if row[:reason] == :restricted_retirement
      return "H-AGRI-1" if row[:reason] == :unsupported_category && row[:position].facts["current_purpose"] == "agricultural"
      return "H-EXEMPT-2" if row[:position].facts["current_purpose"] == "rental"

      { "metals" => "H-METAL-2", "debt" => "H-DEBT-1", "investment" => "H-INV-1", "crypto" => "H-INV-4" }.fetch(row[:category], "H-EXEMPT-1")
    end

    def self.classify(account, position)
      candidate = candidate_category(account)
      return [ "unsupported", :unsupported_category ] unless candidate && (!position || Position::ACCOUNT_TYPES.fetch(position.category, []).include?(account.accountable_type))
      return [ "needs_review", :missing_configuration ] unless position
      return [ "unsupported", :unsupported_category ] if position.category == "unsupported"
      return [ "needs_review", :unknown_ownership ] if position.ownership_fraction.nil?
      return [ "exempt", :not_owned ] if position.ownership_fraction.zero?

      case position.category
      when "cash"
        return [ "conditional", :restricted_funds ] if account.accountable&.subtype == "hsa" && !position.confirmed?("unrestricted")

        [ "zakatable", :owned_cash_balance ]
      when "investment"
        treatment = Investment::SUBTYPES.dig(account.accountable.subtype, :tax_treatment)
        return [ "conditional", :restricted_retirement ] if %i[tax_deferred tax_advantaged].include?(treatment) && !position.confirmed?("unrestricted")

        [ "zakatable", :investment_holdings ]
      when "crypto"
        [ "zakatable", :crypto_assumption ]
      when "metals"
        [ "special_calculation", :precious_metal ]
      when "debt"
        [ "deductible", :eligible_debt ]
      when "property", "vehicle", "personal", "inventory"
        classify_purpose(position)
      end
    end

    def self.candidate_category(account)
      case account.accountable_type
      when "Depository" then "cash"
      when "Property" then "property"
      when "Vehicle" then "vehicle"
      when "OtherAsset" then "personal"
      when "Loan", "CreditCard", "OtherLiability" then "debt"
      when "Investment" then account.accountable&.subtype == "gold" ? "metals" : "investment"
      when "Crypto" then "crypto"
      end
    end

    def self.classify_purpose(position)
      original, current = position.facts.values_at("original_purpose", "current_purpose")
      return [ "conditional", :unknown_purpose ] if [ original, current ].any? { |purpose| purpose.nil? || purpose == "mixed" }
      return [ "unsupported", :unsupported_category ] if current == "agricultural"
      return [ "zakatable", :trade_inventory ] if original == "resale" && current == "resale"

      [ "exempt", :operating_or_personal_use ]
    end
    private_class_method :classify_purpose
  end
end
