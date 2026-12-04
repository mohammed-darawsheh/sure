require "test_helper"

class Zakat::HanafiRulesTest < ActiveSupport::TestCase
  test "classifies all supported categories without using property subtype or app access as ownership" do
    examples = [
      [ "Depository", "cash", {}, "zakatable", :owned_cash_balance ],
      [ "Investment", "metals", { "metal" => "gold" }, "special_calculation", :precious_metal ],
      [ "OtherAsset", "metals", { "metal" => "silver" }, "special_calculation", :precious_metal ],
      [ "Property", "property", purpose("personal", "personal"), "exempt", :operating_or_personal_use ],
      [ "Property", "property", purpose("rental", "rental"), "exempt", :operating_or_personal_use ],
      [ "Property", "property", purpose("resale", "resale"), "zakatable", :trade_inventory ],
      [ "Property", "property", purpose("personal", "resale"), "exempt", :operating_or_personal_use ],
      [ "Property", "property", purpose("agricultural", "agricultural"), "special_calculation", :agricultural_review ],
      [ "Vehicle", "vehicle", purpose("personal", "personal"), "exempt", :operating_or_personal_use ],
      [ "Vehicle", "vehicle", purpose("rental", "rental"), "exempt", :operating_or_personal_use ],
      [ "Vehicle", "vehicle", purpose("resale", "resale"), "zakatable", :trade_inventory ],
      [ "Vehicle", "vehicle", {}, "conditional", :unknown_purpose ],
      [ "OtherAsset", "personal", purpose("personal", "personal"), "exempt", :operating_or_personal_use ],
      [ "OtherAsset", "inventory", purpose("operations", "operations"), "exempt", :operating_or_personal_use ],
      [ "OtherAsset", "inventory", purpose("resale", "resale"), "zakatable", :trade_inventory ],
      [ "CreditCard", "debt", {}, "deductible", :eligible_debt ],
      [ "Loan", "debt", {}, "deductible", :eligible_debt ],
      [ "Crypto", "cash", {}, "unsupported", :unsupported_category ]
    ]
    examples.each do |type, category, facts, status, reason|
      account = Struct.new(:accountable_type, :accountable).new(type, Struct.new(:subtype).new(type == "Investment" ? "gold" : nil))
      position = Zakat::Position.new(category: category, facts: facts, ownership_fraction: 1)
      assert_equal [ status, reason ], Zakat::HanafiRules.classify(account, position), [ type, category, facts ].inspect
    end

    vehicle = Struct.new(:accountable_type).new("Vehicle")
    assert_equal [ "needs_review", :missing_configuration ], Zakat::HanafiRules.classify(vehicle, nil)
    assert_equal [ "exempt", :not_owned ], Zakat::HanafiRules.classify(vehicle, Zakat::Position.new(category: "vehicle", ownership_fraction: 0))
  end

  private
    def purpose(original, current)
      { "original_purpose" => original, "current_purpose" => current }
    end
end
