module Zakat
  class HawlTracker
    attr_reader :completed, :started_on, :expected_due_on

    def initialize(quantity_positive:, valuation:, nisab:, warnings:, currency:, payments:)
      @quantity_positive, @valuation, @nisab = quantity_positive, valuation, nisab
      @warnings, @currency, @payments = warnings, currency, payments
      @completed = []
    end

    # H-HAWL-1..7: price the ends of a lunar year and test only gross ownership in between.
    def walk(from:, through:, confirmed:)
      (from..through).each do |date|
        unless @quantity_positive.call(date)
          @warnings.add(:anchor_below_nisab, nil, date) if confirmed && date == from
          @started_on = @expected_due_on = nil
          next
        end
        next if started_on && date != expected_due_on

        search = started_on.nil? && !(confirmed && date == from)
        day = value_on(date, search: search)
        reference = @nisab.call(date, search: search)
        unless reference[:amount]
          @warnings.add(:missing_nisab, nil, date)
          break
        end
        if day[:net] < reference[:amount]
          @warnings.add(:anchor_below_nisab, nil, date) if confirmed && date == from
          @started_on = @expected_due_on = nil
          next
        end

        if search
          day = value_on(date, search: false)
          reference = @nisab.call(date, search: false)
          unless reference[:amount]
            @warnings.add(:missing_nisab, nil, date)
            break
          end
        end
        if started_on
          @completed << { started_on: started_on, completed_on: date, opening: @opening, day: day, reference: reference,
            amount: self.class.due(day[:net], @currency), start_reason: @start_reason, status: @warnings.status }
        end
        @start_reason = if date == from && confirmed
          :known
        elsif date == from
          @warnings.add(:assumed_hawl_start, nil, date)
          :assumed
        else
          :crossing
        end
        @started_on, @opening = date, day
        @expected_due_on = UmmAlQura.anniversary(date)
        unless expected_due_on
          @warnings.add(:unresolved_anniversary, nil, date)
          break
        end
      end
      self
    end

    def value_on(date, search: false)
      day = @valuation.call(date, search: search)
      # H-DEBT-4/5: payments already reflected in cash reduce the matching unpaid debt.
      prior = completed.sum(BigDecimal("0")) do |year|
        next 0 unless year[:completed_on] < date

        paid = @payments.fetch(year[:completed_on], []).sum(BigDecimal("0")) { |row| row.paid_on <= date ? row.amount : 0 }
        [ year[:amount] - paid, 0 ].max
      end
      day.merge(deductions: day[:deductions] + prior, prior_zakat: prior, net: [ day[:net] - prior, BigDecimal("0") ].max)
    end

    # H-RATE-1: one rounding at the settlement currency's minor unit.
    def self.due(net, currency)
      (net * HanafiRules::RATE).round(Money::Currency.new(currency).default_precision, BigDecimal::ROUND_HALF_UP)
    end
  end
end
