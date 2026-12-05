# frozen_string_literal: true

require "test_helper"

class CalculatorTest < ActiveSupport::TestCase
  setup do
    @start = Date.new(2025, 6, 26)
    @due_on = Date.new(2026, 6, 16)
  end

  test "calculates on the owned balance on the due date" do
    valuation_date = @due_on + 1
    balances = (@start..@due_on).to_h { |date| [ date, "8000.20" ] }
    balances[valuation_date] = "6000"

    result = calculate(valuation_date, balances)

    assert_equal :due, result.fetch(:status)
    assert_equal "JOD", result.fetch(:currency)
    assert_equal BigDecimal("8000.20"), result.fetch(:zakat_base)
    assert_equal BigDecimal("200.005"), result.fetch(:zakat_due)
    assert_equal @due_on, result.fetch(:hawl).fetch(:completed_on)
    assert_equal "235/1", result.fetch(:nisab).fetch(:decision_number)
  end

  test "rounds JOD zakat_due to currency precision using monetary_due" do
    balances = (@start..@due_on).to_h { |date| [ date, "7000.02" ] }

    result = calculate(@due_on, balances)

    assert_equal :due, result.fetch(:status)
    assert_equal BigDecimal("7000.02"), result.fetch(:zakat_base)
    assert_equal BigDecimal("175.001"), result.fetch(:zakat_due)
  end

  test "returns zero when the hawl has not completed" do
    valuation_date = @due_on - 1
    balances = (@start..valuation_date).to_h { |date| [ date, "8000" ] }

    result = calculate(valuation_date, balances)

    assert_equal :not_due, result.fetch(:status)
    assert_equal BigDecimal("0"), result.fetch(:zakat_due)
  end

  test "leaves the amount empty when a daily balance is missing" do
    balances = (@start...@due_on).to_h { |date| [ date, "8000" ] }

    result = calculate(@due_on, balances)

    assert_equal :incomplete, result.fetch(:status)
    assert_nil result.fetch(:zakat_due)
    assert_equal @due_on, result.fetch(:hawl).fetch(:date)
  end

  private
    def calculate(date, balances)
      Zakat::Calculator.call(started_on: @start, valuation_date: date, balances: balances)
    end
end
