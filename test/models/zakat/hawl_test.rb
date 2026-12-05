# frozen_string_literal: true

require "test_helper"

class HawlTest < ActiveSupport::TestCase
  setup do
    @start = Date.new(2025, 6, 26)
    @anniversary = Date.new(2026, 6, 16)
  end

  test "completes on the Umm Al Qura anniversary at exactly nisab" do
    result = evaluate(@anniversary, daily_balances(@anniversary, "7000"))

    assert_equal({ status: :completed, started_on: @start, completed_on: @anniversary }, result)
  end

  test "does not complete one day before the anniversary" do
    day_before = @anniversary - 1

    assert_equal({ status: :not_completed, started_on: @start }, evaluate(day_before, daily_balances(day_before, "7000")))
  end

  test "a higher nisab does not interrupt an active hawl before the anniversary" do
    decision_date = Date.new(2026, 2, 12)
    balances = daily_balances(@anniversary, "6000")
    balances[@anniversary] = "7000"

    assert_equal({ status: :not_completed, started_on: @start }, evaluate(decision_date, balances))
    assert_equal({ status: :completed, started_on: @start, completed_on: @anniversary }, evaluate(@anniversary, balances))
  end

  test "restarts after the balance reaches zero during the hawl" do
    balances = daily_balances(@anniversary, "7000")
    balances[@start + 1] = "0"

    assert_equal({ status: :not_completed, started_on: @start + 2 }, evaluate(@anniversary, balances))
  end

  test "starts a fresh hawl when nisab is reached after a shortfall at the anniversary" do
    next_day = @anniversary + 1
    balances = daily_balances(next_day, "7000")
    balances[@anniversary] = "6999"

    assert_equal({ status: :not_completed, started_on: nil }, evaluate(@anniversary, balances))
    assert_equal({ status: :not_completed, started_on: next_day }, evaluate(next_day, balances))
  end

  test "a missing daily balance leaves hawl incomplete" do
    missing_date = @anniversary - 1
    balances = daily_balances(@anniversary, "7000")
    balances.delete(missing_date)

    assert_equal({ status: :incomplete, reason: :missing_or_invalid_balance, date: missing_date }, evaluate(@anniversary, balances))
  end

  test "leaves an anniversary on an absent thirtieth day unresolved" do
    start = Date.new(2025, 7, 25)
    result = Zakat::Hawl.call(started_on: start, valuation_date: @anniversary, balances: daily_balances(@anniversary, "7000"))

    assert_equal({ status: :incomplete, reason: :unresolved_anniversary, date: start }, result)
  end

  test "supports expanded calendar boundaries without extrapolating the next year" do
    calendar = Zakat::UmmAlQura
    first = Date.new(1999, 4, 17)
    assert calendar.covers?(first)
    assert_equal Date.new(2000, 4, 6), calendar.anniversary(first)
    assert_nil calendar.anniversary(first - 1)
    assert calendar.covers?(Date.new(2077, 11, 16))
    assert_nil calendar.anniversary(Date.new(2077, 11, 16))
    assert_not calendar.covers?(Date.new(2077, 11, 17))
  end

  test "unknown gross wealth cannot continue a Hawl despite a supplied net observation" do
    result = Zakat::Hawl.call(started_on: @start, valuation_date: @start, balances: { @start => 7000 }, wealth_balances: {})
    assert_equal :missing_or_invalid_balance, result[:reason]
  end

  private
    def daily_balances(through, amount)
      (@start..through).to_h { |date| [ date, amount ] }
    end

    def evaluate(date, balances)
      Zakat::Hawl.call(started_on: @start, valuation_date: date, balances: balances)
    end
end
