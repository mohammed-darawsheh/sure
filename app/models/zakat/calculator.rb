# frozen_string_literal: true

require "bigdecimal"

module Zakat
  class Calculator
    RATE = BigDecimal("0.025")
    private_constant :RATE

    # Daily JOD balances already reflect the owner's share of eligible cash.
    def self.call(input = nil, started_on: nil, valuation_date: nil, balances: nil)
      return CashCalculation.new(input).call unless input.nil?

      calculate_cash(started_on: started_on, valuation_date: valuation_date, balances: balances)
    end

    def self.monetary_hawl(history_from:, valuation_date:, confirmed_start:, daily:, nisab_lookup:)
      opening = daily.call(history_from)
      if opening[:gross].positive? && opening[:net]
        threshold = nisab_lookup.call(history_from)[:amount]
        return { status: :incomplete, reason: :unconfirmed_start, date: history_from } unless confirmed_start && threshold && opening[:net] >= threshold
      end

      Hawl.call(started_on: history_from, valuation_date: valuation_date,
                balances: ->(date) { daily.call(date)[:net] },
                wealth_balances: ->(date) { daily.call(date)[:gross] }, nisab_lookup: nisab_lookup)
    end

    def self.monetary_due(base, currency:)
      (base * HanafiRules::RATE).round(Money::Currency.new(currency).default_precision)
    end

    def self.calculate_cash(started_on:, valuation_date:, balances:)
      hawl = Hawl.call(started_on: started_on, valuation_date: valuation_date, balances: balances)

      case hawl.fetch(:status)
      when :incomplete
        { status: :incomplete, currency: "JOD", zakat_due: nil, hawl: hawl }
      when :not_completed
        { status: :not_due, currency: "JOD", zakat_due: BigDecimal("0"), hawl: hawl }
      when :completed
        due_on = hawl.fetch(:completed_on)
        base = BigDecimal(balances.fetch(due_on).to_s)

        {
          status: :due,
          currency: "JOD",
          zakat_base: base,
          zakat_due: base * RATE,
          nisab: PalestinianNisab.call(valuation_date: due_on),
          hawl: hawl
        }
      end
    end
    private_class_method :calculate_cash
  end
end
