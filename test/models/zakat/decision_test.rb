require "test_helper"

class Zakat::DecisionTest < ActiveSupport::TestCase
  test "G27 H-YEAR-1 calendar references, extended range and leap day" do
    assert_equal [ 1446, 9, 1 ], Zakat::UmmAlQura.to_hijri(Date.new(2025, 3, 1))
    assert_equal [ 1447, 1, 1 ], Zakat::UmmAlQura.to_hijri(Date.new(2025, 6, 26))
    assert_equal [ 1448, 1, 1 ], Zakat::UmmAlQura.to_hijri(Date.new(2026, 6, 16))
    assert Zakat::UmmAlQura.anniversary(Date.new(2010, 1, 1))
    assert Zakat::UmmAlQura.anniversary(Date.new(2028, 2, 29))
    assert_nil Zakat::UmmAlQura.anniversary(Date.new(2090, 1, 1))
  end

  test "G13 H-YEAR-2 clamps day 30 to the last day of the anniversary month" do
    assert_equal Date.new(2026, 7, 14), Zakat::UmmAlQura.anniversary(Date.new(2025, 7, 25))
  end

  test "every warning has a translation and an explicit severity" do
    Zakat::Warnings::CODES.each do |code, severity|
      assert_includes %i[blocking assumption info], severity
      assert I18n.exists?("zakat.warnings.codes.#{code}", :en), code
    end
  end
end
