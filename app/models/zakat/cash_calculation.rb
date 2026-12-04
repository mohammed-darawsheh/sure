# frozen_string_literal: true

require "bigdecimal"
require "date"

module Zakat
  class CashCalculation
    RULE_SET_ID = "palestinian_hanafi_cash_v1"
    HAWL_SOURCE = {
      id: "hanafi_hawl",
      title: "Zakah Guidelines (Hanafi)",
      url: "https://darulihsan.com/index.php/q-a/zakat/item/5228-zakah-guidelines-hanafi"
    }.freeze

    def initialize(input)
      @input = input
      @warnings = input.fetch(:data_issues, []).dup
      @valuation_date = parse_date(input[:valuation_date])
      @history_from = parse_date(input[:history_from])
    end

    def call
      return incomplete(:unsupported_rule_set) unless @input[:rule_set_id] == RULE_SET_ID
      return incomplete(:unsupported_currency) unless @input[:currency] == "JOD"
      return incomplete(:missing_history) unless @history_from && @valuation_date && @history_from <= @valuation_date

      accounts = @input.fetch(:accounts, [])
      return incomplete(:missing_accounts) if accounts.empty?

      ids = accounts.map { |account| account[:account_id] }
      return incomplete(:invalid_accounts) if ids.include?(nil) || ids.uniq != ids

      owned_balances = accounts.to_h do |account|
        [ account[:account_id], owned_history(account) ]
      end
      return result if @warnings.any?

      balances = (@history_from..@valuation_date).each_with_object({}) do |date, totals|
        amounts = owned_balances.values.map { |history| history[date] }
        totals[date] = amounts.sum if amounts.none?(&:nil?)
      end
      first_balance = balances[@history_from]
      return incomplete(:missing_valuation, date: @history_from) unless first_balance

      if first_balance.positive?
        first_nisab = PalestinianNisab.call(valuation_date: @history_from)
        return incomplete(:missing_nisab, date: @history_from) unless first_nisab[:amount]
        unless first_balance >= first_nisab[:amount] && parse_date(@input[:confirmed_hawl_started_on]) == @history_from
          return incomplete(:unconfirmed_start, date: @history_from)
        end
      end

      calculation = Calculator.call(started_on: @history_from, valuation_date: @valuation_date, balances: balances)
      hawl = calculation.fetch(:hawl)
      return incomplete(hawl.fetch(:reason), date: hawl[:date]) if calculation[:status] == :incomplete

      completed_on = hawl[:completed_on]
      assessed_on = completed_on || @valuation_date
      nisab = PalestinianNisab.call(valuation_date: assessed_on)
      sources = [ HAWL_SOURCE ]
      if nisab[:source_url]
        sources << { id: nisab[:decision_number], title: "Palestinian nisab decision #{nisab[:decision_number]}", url: nisab[:source_url] }
      end

      result.merge(
        status: :complete,
        zakat_due: decimal_string(calculation.fetch(:zakat_due)),
        zakat_base: decimal_string(calculation[:zakat_base]),
        nisab: nisab_result(nisab, balances.fetch(assessed_on), assessed_on),
        hawl: { status: hawl[:status], started_on: hawl[:started_on]&.iso8601, completed_on: completed_on&.iso8601 },
        details: owned_balances.map do |id, history|
          { account_id: id, code: :owned_cash_balance, amount: decimal_string(history.fetch(assessed_on)),
            source_ids: sources.map { |source| source.fetch(:id) } }
        end,
        sources: sources
      )
    end

    private

      def owned_history(account)
        id = account[:account_id]
        unless account[:kind] == "asset" && account[:category] == "cash"
          warn_of(:unsupported_category, account_id: id)
          return {}
        end

        fraction = parse_decimal(account[:ownership_fraction])
        unless fraction&.between?(0, 1)
          warn_of(:unknown_ownership, account_id: id)
          return {}
        end

        account.fetch(:valuations, []).each_with_object({}) do |point, history|
          date = parse_date(point[:date])
          amount = parse_decimal(point[:amount])
          if date && amount && amount >= 0 && !history.key?(date)
            history[date] = amount * fraction
          else
            warn_of(:invalid_valuation, account_id: id, date: date)
          end
        end
      end

      def nisab_result(nisab, balance, date)
        threshold = nisab[:amount]
        status = if threshold.nil?
          :unknown
        elsif balance >= threshold
          :met
        else
          :not_met
        end
        { status: status, threshold: decimal_string(threshold), date: date.iso8601 }
      end

      def result
        {
          status: :incomplete,
          currency: @input[:currency],
          valuation_date: @valuation_date&.iso8601,
          rule_set_id: @input[:rule_set_id],
          zakat_due: nil,
          zakat_base: nil,
          nisab: { status: :unknown, threshold: nil },
          hawl: { status: :unknown, started_on: nil },
          details: [],
          sources: [],
          warnings: @warnings
        }
      end

      def incomplete(code, date: nil)
        warn_of(code, date: date)
        result
      end

      def warn_of(code, account_id: nil, date: nil)
        @warnings << { code: code, account_id: account_id, date: date&.iso8601 }
      end

      def parse_date(value)
        return value if value.instance_of?(Date)
        return unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

        Date.iso8601(value)
      rescue Date::Error
        nil
      end

      def parse_decimal(value)
        amount = BigDecimal(value.to_s, exception: false)
        amount if amount&.finite?
      end

      def decimal_string(amount)
        amount && BigDecimal(amount.to_s).to_s("F")
      end
  end
end
