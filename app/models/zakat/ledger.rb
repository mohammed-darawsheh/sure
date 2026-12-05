module Zakat
  class Ledger
    ZERO = BigDecimal("0")

    def initialize(accounts:, viewer:, profile:, date:, warnings:, prices:, positions:, balances:)
      @accounts, @profile, @warnings, @prices = accounts, profile, warnings, prices
      @positions, @balances = positions, balances
      @loan_schedules = {}
      @defaults = accounts.index_with do |account|
        category = HanafiRules.candidate_category(account) || "unsupported"
        Position.new(category: category, ownership_fraction: account.owned_by?(viewer) ? 1 : 0,
          facts: { "original_purpose" => "personal", "current_purpose" => "personal" })
      end
      ids = accounts.map(&:id)
      @transfers = Transfer.confirmed
        .joins("JOIN entries AS src ON src.entryable_type = 'Transaction' AND src.entryable_id = transfers.outflow_transaction_id")
        .joins("JOIN entries AS dst ON dst.entryable_type = 'Transaction' AND dst.entryable_id = transfers.inflow_transaction_id")
        .where(src: { account_id: ids }, dst: { account_id: ids })
        .where("src.date <> dst.date AND LEAST(src.date, dst.date) <= ? AND GREATEST(src.date, dst.date) > ?", date, profile.history_from)
        .pluck(Arel.sql("src.account_id, dst.account_id, src.date, dst.date, src.amount, src.currency, dst.amount, dst.currency"))
      @by_id = accounts.index_by(&:id)
    end

    def position_on(account, date)
      positions = @positions.fetch(account.id, [])
      if positions.empty?
        position = @defaults.fetch(account)
        code = if position.ownership_fraction.zero?
          :shared_account_not_counted
        elsif account.accountable_type == "OtherAsset"
          :review_other_asset
        elsif !%w[Property Vehicle].include?(account.accountable_type)
          :default_classification
        end
        @warnings.add(code, account.id, date) if code
        return position
      end
      position = positions.reverse_each.find { |item| item.effective_on <= date }
      @warnings.add(:classification_applied_retroactively, account.id, date) unless position
      position || positions.first
    end

    def balance_on(account, date)
      rows = @balances.fetch(account.id, [])
      index = rows.bsearch_index { |row| row.date > date } || rows.size
      rows[index - 1] if index.positive?
    end

    # H-HAWL-3: an active year needs only evidence that some owned quantity remains.
    def quantity_positive?(date)
      adjustments = transfer_amounts(date, native: true)
      @accounts.any? do |account|
        position = position_on(account, date)
        status, = HanafiRules.classify(account, position)
        next false unless %w[zakatable special_calculation].include?(status)

        if position.category == "metals"
          next false unless %w[gold silver].include?(position.facts["metal"])
          if low_purity?(position)
            trade_metal?(position) && balance_on(account, date)&.end_balance&.positive?
          elsif @profile.metal_policy == "confirmed_value"
            position.facts["valuation_currency"].present? && position.decimal("confirmed_value")&.positive?
          else
            metal_quantity(position).positive?
          end
        else
          balance = balance_on(account, date)
          amount = local_asset(account, position, balance, date)
          amount * position.ownership_fraction + adjustments.fetch([ account.id, account.currency ], ZERO) > 0
        end
      end || adjustments.any? { |(id, currency), value| currency != @by_id.fetch(id).currency && value.positive? }
    end

    def valuation(date, search: false)
      rows = @accounts.to_h do |account|
        position = position_on(account, date)
        status, reason = HanafiRules.classify(account, position)
        balance = balance_on(account, date)
        if %w[zakatable deductible special_calculation].include?(status)
          series = @balances.fetch(account.id, [])
          unless position.category == "metals"
            if series.empty?
              @warnings.add(:no_balance_data, account.id, date)
            elsif !balance
              @warnings.add(:account_history_starts, account.id, series.first.date)
            elsif balance == series.last && date - balance.date > 3
              @warnings.add(:stale_balance, account.id, date)
            end
          end
          currency = account.currency
          case status
          when "special_calculation"
            local, currency, exclusion = metal_value(account, position, date, search)
            status, reason = "conditional", exclusion if exclusion
          when "deductible"
            local = debt_value(account, position, balance, date)
          else
            local = local_asset(account, position, balance, date)
            if local.negative?
              status, reason, local = "deductible", :eligible_debt, -local
            end
          end
          amount = @prices.convert(local * position.ownership_fraction, currency, date, search: search) do |code|
            @warnings.add(code, account.id, date)
          end
          @warnings.add(:missing_fx_rate, account.id, date) unless amount
        else
          amount = ZERO
          @warnings.add(reason, account.id, date) if Warnings::CODES.key?(reason)
        end
        [ account.id, { status: status, reason: reason, category: position.category, account_type: account.accountable_type, position: position, amount: amount } ]
      end
      gross = rows.values.reject { |row| row[:status] == "deductible" }.sum(ZERO) { |row| row[:amount] || ZERO }
      transfer_amounts(date).each do |(id, currency), amount|
        converted = @prices.convert(amount, currency, date, search: search) { |code| @warnings.add(code, id, date) }
        @warnings.add(:missing_fx_rate, id, date) unless converted
        gross += converted || ZERO
      end
      debts = rows.values.select { |row| row[:status] == "deductible" }.sum(ZERO) { |row| row[:amount] || ZERO }
      { gross: gross, deductions: debts, net: [ gross - debts, ZERO ].max, rows: rows }
    end

    private
      def transfer_amounts(date, native: false)
        adjustments = Hash.new(ZERO)
        @transfers.each do |source, destination, outgoing, incoming, amount, currency, received, received_currency|
          next unless date >= [ outgoing, incoming ].min && date < [ outgoing, incoming ].max

          src = @by_id.fetch(source)
          dst = @by_id.fetch(destination)
          position = position_on(src, date)
          next unless [ [ src, position ], [ dst, position_on(dst, date) ] ].all? { |args| HanafiRules.classify(*args).first == "zakatable" }

          id, sign = outgoing < incoming ? [ source, 1 ] : [ destination, -1 ]
          amount, currency = received, received_currency if native && sign.negative?
          adjustments[[ id, currency ]] += sign * amount.abs * position.ownership_fraction
          @warnings.add(:transfer_in_transit, source, date)
        end
        adjustments
      end

      def local_asset(account, position, balance, date)
        return ZERO unless balance

        case position.category
        when "cash"
          value = balance.end_non_cash_balance.zero? ? balance.end_cash_balance : balance.end_balance
          return value if value.negative? # H-CASH-1: an overdraft is a debt.

          [ value - (position.decimal("ineligible_cash") || ZERO), ZERO ].max
        when "investment"
          holdings = balance.end_non_cash_balance
          ratio = position.decimal("zakatable_ratio") if position.facts["holding_purpose"] == "long_term"
          if !holdings.zero? && !ratio && position.facts["holding_purpose"] != "trade"
            @warnings.add(:precautionary_full_value, account.id, date)
          end
          balance.end_cash_balance + holdings * (ratio || 1)
        else
          @warnings.add(:crypto_assumption, account.id, date) if position.category == "crypto"
          balance.end_balance
        end
      end

      def low_purity?(position)
        purity = position.decimal("purity") || position.decimal("karat")&./(24)
        purity && purity < BigDecimal("0.5")
      end

      def trade_metal?(position)
        position.facts.values_at("original_purpose", "current_purpose") == %w[resale resale]
      end

      def metal_quantity(position)
        purity = position.decimal("purity") || position.decimal("karat")&./(24)
        weight = position.decimal("weight")
        return ZERO unless purity && weight && %w[g kg].include?(position.facts["unit"])

        weight * purity * (position.facts["unit"] == "kg" ? 1000 : 1)
      end

      def metal_value(account, position, date, search)
        metal = position.facts["metal"]
        if !%w[gold silver].include?(metal)
          code = :missing_metal_type
        elsif low_purity?(position)
          if trade_metal?(position)
            return [ balance_on(account, date)&.end_balance || ZERO, account.currency ]
          end
          code = :low_purity_metal
        elsif @profile.metal_policy == "confirmed_value"
          if (value = position.decimal("confirmed_value")) && position.facts["valuation_currency"].present?
            @warnings.add(:stale_manual_metal_value, account.id, date) if date - position.effective_on > 30
            return [ value, position.facts["valuation_currency"] ]
          end
          code = :missing_metal_valuation
        elsif metal_quantity(position).positive?
          quote = @prices.quote_at(metal, date, search: search) { |warning| @warnings.add(warning, account.id, date) }
          return [ metal_quantity(position) * quote.price_per_gram, quote.currency ] if quote

          code = metal == "silver" ? :missing_silver_price : :missing_nisab
        else
          code = :missing_metal_valuation
        end
        @warnings.add(code, account.id, date)
        [ ZERO, account.currency, code ]
      end

      # H-DEBT-1..3: cap eligible principal at the observed liability, before applying ownership.
      def debt_value(account, position, balance, date)
        outstanding = balance&.end_balance&.abs || ZERO
        return outstanding unless account.accountable_type == "Loan"
        manual = position.decimal("debt_principal")
        return [ manual, outstanding ].min if manual
        return outstanding if @profile.debt_policy == "full_balance"

        @warnings.add(:default_debt_policy, account.id, date) unless @profile.debt_policy
        schedule = @loan_schedules.fetch(account.id) { @loan_schedules[account.id] = account.accountable.amortization_schedule }
        due = UmmAlQura.anniversary(date)
        if schedule && due
          principal = schedule.payments.select { |payment| payment.date > date && payment.date <= due }.sum(ZERO) { |payment| payment.principal.amount }
          [ outstanding, principal ].min
        else
          @warnings.add(:loan_schedule_unavailable, account.id, date)
          outstanding
        end
      end
  end
end
