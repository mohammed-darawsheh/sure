# frozen_string_literal: true

require "test_helper"

class CashCalculationTest < ActiveSupport::TestCase
  setup do
    @start = Date.new(2025, 6, 26)
    @due_on = Date.new(2026, 6, 16)
    @input = {
      valuation_date: @due_on.iso8601,
      history_from: (@start - 1).iso8601,
      currency: "JOD",
      rule_set_id: "palestinian_hanafi_cash_v1",
      accounts: [ cash_account("checking", "8000", "0.5"), cash_account("savings", "3000", "1") ],
      data_issues: []
    }
  end

  test "pools owned cash and computes zakat at the lunar anniversary" do
    result = Zakat::Calculator.call(@input)

    assert_equal :complete, result[:status]
    assert_equal "7000.0", result[:zakat_base]
    assert_equal "175.0", result[:zakat_due]
    assert_equal @start.iso8601, result.dig(:hawl, :started_on)
    assert_equal @due_on.iso8601, result.dig(:hawl, :completed_on)
    assert_equal %w[4000.0 3000.0], result[:details].pluck(:amount)
  end

  test "rounds JOD zakat_due to 3 decimal places to match Assessment monetary_due" do
    @input[:accounts] = [ cash_account("checking", "7000.02", "1") ]

    result = Zakat::Calculator.call(@input)

    assert_equal :complete, result[:status]
    assert_equal "7000.02", result[:zakat_base]
    assert_equal "175.001", result[:zakat_due]
  end

  test "requires evidence for a hawl when the opening balance already meets nisab" do
    @input[:history_from] = @start.iso8601

    assert_equal :unconfirmed_start, Zakat::Calculator.call(@input).dig(:warnings, 0, :code)

    @input[:confirmed_hawl_started_on] = @start.iso8601

    assert_equal "175.0", Zakat::Calculator.call(@input)[:zakat_due]
  end

  test "reports missing valuations and propagates the provider's data issues" do
    @input[:accounts].last[:valuations].pop
    result = Zakat::Calculator.call(@input)
    assert_nil result[:zakat_due]
    assert_equal :missing_or_invalid_balance, result.dig(:warnings, 0, :code)

    issue = { code: :missing_fx_rate, account_id: "savings", date: @due_on.iso8601 }
    @input[:data_issues] << issue
    assert_equal [ issue ], Zakat::Calculator.call(@input)[:warnings]
  end

  test "returns incomplete for ownership that is unknown or liabilities that need debt rules" do
    @input[:accounts].first[:ownership_fraction] = nil
    @input[:accounts].last[:kind] = "liability"
    result = Zakat::Calculator.call(@input)

    assert_equal :incomplete, result[:status]
    assert_equal %i[unknown_ownership unsupported_category], result[:warnings].pluck(:code)
  end

  test "recalculates when a historical balance changes the crossing date" do
    @input[:accounts].first[:valuations][1][:amount] = "0"
    result = Zakat::Calculator.call(@input)

    assert_equal :complete, result[:status]
    assert_equal "0.0", result[:zakat_due]
    assert_equal (@start + 1).iso8601, result.dig(:hawl, :started_on)
  end

  private

    def cash_account(id, amount, fraction)
      {
        account_id: id, kind: "asset", category: "cash", ownership_fraction: fraction,
        valuations: ((@start - 1)..@due_on).map do |date|
          { date: date.iso8601, amount: date < @start ? "0" : amount }
        end
      }
    end
end
