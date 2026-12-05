module Zakat
  class HanafiRules
    ID = "hanafi_monetary_v1"
    RATE = BigDecimal("0.025")
    NISAB_WEIGHTS = { "gold" => BigDecimal("87.48"), "silver" => BigDecimal("612.36") }.freeze

    def self.classify(account, position, type: account.accountable_type)
      candidate = candidate_category(account, type: type)
      if position&.category == "excluded"
        return [ "excluded", candidate ? :excluded_from_estimate : :unsupported_excluded_from_estimate ]
      end
      return [ "unsupported", :unsupported_category ] unless candidate
      return [ "needs_review", :missing_configuration ] unless position
      return [ "unsupported", :unsupported_category ] if position.category == "unsupported"
      return [ "needs_review", :unknown_ownership ] if position.ownership_fraction.nil?
      return [ "exempt", :not_owned ] if position.ownership_fraction.zero?

      case position.category
      when "cash"
        return [ "conditional", :restricted_cash ] if account.accountable&.subtype == "hsa" && !position.confirmed?("unrestricted")

        [ "zakatable", :owned_cash_balance ]
      when "metals"
        [ "special_calculation", :precious_metal ]
      when "debt"
        [ "deductible", :eligible_debt ]
      when "property", "vehicle", "personal", "inventory"
        classify_purpose(position)
      end
    end

    def self.candidate_category(account, type: account.accountable_type)
      case type
      when "Depository" then "cash"
      when "Property" then "property"
      when "Vehicle" then "vehicle"
      when "OtherAsset" then "personal"
      when "Loan", "CreditCard", "OtherLiability" then "debt"
      when "Investment" then "metals" if account.accountable&.subtype == "gold"
      end
    end

    def self.classify_purpose(position)
      original, current = position.facts.values_at("original_purpose", "current_purpose")
      return [ "conditional", :unknown_purpose ] if [ original, current ].any? { |purpose| purpose.nil? || purpose == "mixed" }
      return [ "special_calculation", :agricultural_review ] if current == "agricultural"
      return [ "zakatable", :trade_inventory ] if original == "resale" && current == "resale"

      [ "exempt", :operating_or_personal_use ]
    end
    private_class_method :classify_purpose
  end
end
