# frozen_string_literal: true

require "bigdecimal"

module Zakat
  class Hawl
    # Dates are Date values. Daily JOD balances already reflect the owner's
    # share. The caller confirms the history and the initial crossing date.
    def self.call(started_on:, valuation_date:, balances:, wealth_balances: balances,
                       nisab_lookup: ->(date) { PalestinianNisab.call(valuation_date: date) })
      if started_on.nil? || started_on > valuation_date
        return { status: :incomplete, reason: :unconfirmed_start }
      end

      current_start = nil
      anniversary = nil

      (started_on..valuation_date).each do |date|
        balance = observation(balances[date])
        gross = balances.equal?(wealth_balances) ? balance : observation(wealth_balances[date])
        unless balance && gross
          return { status: :incomplete, reason: :missing_or_invalid_balance, date: date }
        end

        if gross.zero?
          current_start = anniversary = nil
          next
        end

        # During an active hawl, only the anniversary requires a nisab check.
        next if current_start && date != anniversary

        nisab = nisab_lookup.call(date)
        if nisab.fetch(:status) == :incomplete
          return { status: :incomplete, reason: :missing_nisab, date: date }
        end

        if balance < nisab.fetch(:amount)
          current_start = anniversary = nil
          next
        end

        unless current_start
          current_start = date
          anniversary = UmmAlQura.anniversary(date)
          unless anniversary
            return { status: :incomplete, reason: :unresolved_anniversary, date: date }
          end
        end

        if anniversary == date
          return { status: :completed, started_on: current_start, completed_on: date }
        end
      end

      { status: :not_completed, started_on: current_start }
    end

    def self.observation(value)
      amount = value.is_a?(BigDecimal) ? value : BigDecimal(value.to_s, exception: false)
      amount if amount&.finite? && amount >= 0
    end
    private_class_method :observation
  end
end
