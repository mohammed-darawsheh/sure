# frozen_string_literal: true

require "test_helper"

class PalestinianNisabTest < ActiveSupport::TestCase
  test "day before 2026 decision uses 2025 decision" do
    result = Zakat::PalestinianNisab.call(valuation_date: "2026-02-11")

    assert_equal({
      status: :complete,
      amount: 5600,
      currency: "JOD",
      decision_date: Date.new(2025, 2, 20),
      decision_number: "225/1",
      source_url: "https://www.darifta.ps/majles/show.php?id=462"
    }, result)
  end

  test "2026 decision applies on its issue date" do
    result = Zakat::PalestinianNisab.call(valuation_date: Date.new(2026, 2, 12))

    assert_equal({
      status: :complete,
      amount: 7000,
      currency: "JOD",
      decision_date: Date.new(2026, 2, 12),
      decision_number: "235/1",
      source_url: "https://www.darifta.ps/majles/show.php?id=481"
    }, result)
  end

  test "date before first decision has incomplete data" do
    result = Zakat::PalestinianNisab.call(valuation_date: "2025-02-19")

    assert_equal({ status: :incomplete }, result)
  end

  test "does not carry the latest published estimate into an unpublished year" do
    assert_equal 7000, Zakat::PalestinianNisab.call(valuation_date: "2026-12-31")[:amount]
    assert_equal({ status: :incomplete }, Zakat::PalestinianNisab.call(valuation_date: "2027-01-01"))
  end
end
