module Zakat
  class HanafiRules
    ID = "hanafi_monetary_v2"
    RATE = BigDecimal("0.025")
    NISAB_GOLD_GRAMS = BigDecimal("85")

    def self.rule_for(row)
      position = row.fetch(:position)
      case row[:reason]
      when :owned_cash_balance then "H-CASH-1"
      when :eligible_debt then row[:account_type] == "Loan" ? "H-DEBT-3" : "H-DEBT-2"
      when :unknown_ownership, :restricted_funds, :not_owned then "H-ELIG-2"
      when :trade_inventory then "H-TRADE-1"
      when :restricted_retirement then "H-INV-5"
      when :investment_holdings then position.facts["holding_purpose"] == "trade" ? "H-INV-2" : "H-INV-3"
      when :crypto_assumption then "H-INV-4"
      when :low_purity_metal then "H-METAL-3"
      when :precious_metal, :missing_metal_valuation, :missing_metal_type, :missing_silver_price then "H-METAL-2"
      when :operating_or_personal_use then position.facts["current_purpose"] == "rental" ? "H-EXEMPT-2" : "H-EXEMPT-1"
      when :unsupported_category then "H-AGRI-1" if position.facts["current_purpose"] == "agricultural"
      end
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
