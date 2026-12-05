require "test_helper"

class ZakatHelperTest < ActionView::TestCase
  include ApplicationHelper

  test "formats JOD amounts with ISO code, 3 decimal places, thousands separator, and negative sign" do
    @snapshot = Zakat::Snapshot.new(currency: "JOD")

    assert_equal "200.000 JOD", zakat_money(BigDecimal("200"))
    assert_equal "7,000.000 JOD", zakat_money(BigDecimal("7000"))
    assert_equal "-500.000 JOD", zakat_money(BigDecimal("-500"))
    assert_equal "187.500 JOD", zakat_money(BigDecimal("187.5"))
    assert_equal "0.000 JOD", zakat_money(BigDecimal("0"))

    [ 200, 7000, -500, 187.5 ].each do |amount|
      formatted = zakat_money(amount)
      assert_not_includes formatted, "د.أ"
      assert_not_includes formatted, "د.ا"
      assert_no_match(/\bJD\b/, formatted)
    end
  end

  test "preserves standard formatting for non-JOD currencies and nil amounts" do
    @snapshot = Zakat::Snapshot.new(currency: "USD")

    assert_equal "$100.00", zakat_money(BigDecimal("100"))
    assert_equal "-$500.00", zakat_money(BigDecimal("-500"))
    assert_equal "—", zakat_money(nil)
  end
end
