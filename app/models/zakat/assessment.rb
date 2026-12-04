module Zakat
  class Assessment
    Result = Data.define(:snapshot, :record)

    def initialize(viewer, date)
      @viewer, @date = viewer, date || Date.current
      @currency = viewer.family.primary_currency_code
    end

    def call
      options = ApplicationRecord.connection.transaction_open? ? {} : { isolation: :repeatable_read }
      ApplicationRecord.transaction(**options) { assess }
    end

    def self.ready?
      Profile.table_exists?
    end

    private
      def assess
        unless self.class.ready?
          return result(:unavailable, warnings: [ { code: :zakat_schema_required } ])
        end

        @accounts = @viewer.accessible_accounts.includes(:accountable).order(:name, :id).to_a
        @profile = Profile.find_by(user: @viewer)
        @positions = Position.accessible_to(@viewer).where(effective_on: ..@date)
          .order(:effective_on).group_by(&:account_id)
        @saved = AssessmentRecord.authorized_for(@viewer, through: @date)
        return result(:empty) if @accounts.empty? && @saved.empty?
        return result(:incomplete, assets: display_assets, warnings: [ { code: :missing_zakat_profile } ]) unless @profile

        @currency = @profile.currency
        if @profile.history_from > @date
          return result(:incomplete, assets: display_assets, warnings: [ { code: :missing_history } ])
        end

        last = @saved.reverse_each.find do |assessment|
          assessment.due_on < @date && assessment.due_on >= @profile.history_from &&
            assessment.currency == @currency && assessment.breakdown["policy"] == policy_snapshot
        end
        @history_from = last&.due_on || @profile.history_from
        @confirmed_start = last.present? || @profile.confirmed_start?
        load_evidence
        calculate
      end

      def load_evidence
        window = @history_from..@date
        @prices = Prices.new(user: @viewer, window: window, currency: @currency, account_currencies: @accounts.map(&:currency))
        @balances = Balance.joins(:account).where(account_id: @accounts.map(&:id), date: window)
          .where("balances.currency = accounts.currency").index_by { |row| [ row.account_id, row.date ] }
        @issues = {}
        @materialization = FinancialData.sync_status_for(@viewer, @accounts.map(&:id), @date)
        @unverified_cash_ids = Entry.joins(:account).where(account_id: @accounts.select { |account| account.accountable_type == "Depository" }.map(&:id))
          .where("entries.currency IS DISTINCT FROM accounts.currency OR entries.entryable_type = 'Trade'")
          .distinct.pluck(:account_id).to_set
        @transfer_gap = FinancialData.inter_account_transfer_gap(@accounts.map(&:id), window)
      end

      def calculate
        daily = {}
        day_at = ->(date) { daily[date] ||= day(date) }
        hawl = Calculator.monetary_hawl(
          history_from: @history_from, valuation_date: @date, confirmed_start: @confirmed_start,
          daily: day_at, nisab_lookup: ->(date) { nisab(date) }
        )
        current = day_at.call(@date)
        if hawl[:status] == :incomplete
          @issues[[ hawl[:reason], nil ]] ||= hawl[:date] || @history_from
        end

        threshold = nisab(@date)
        @issues[[ :missing_nisab, nil ]] ||= @date unless threshold[:amount]
        due_on = hawl[:completed_on]
        due_day = daily[due_on]
        status = if @issues.keys.any? { |code, _| code == :pending_sync }
          :pending_sync
        elsif @issues.any?
          :incomplete
        else
          :complete
        end
        if status == :complete
          amount = due_day ? Calculator.monetary_due(due_day[:net], currency: @currency) : 0
        end
        snapshot_inputs = {
          assets: display_assets(current), warnings: warnings, zakat_due: amount,
          nisab_groups: [ nisab_group(threshold, current[:net]) ],
          summary: { gross: (current[:gross] if current[:rows].values.any? { |row| !row[:amount].nil? && row[:status] != "deductible" }),
                     deductions: (current[:deductions] if current[:net] || current[:rows].values.any? { |row| !row[:amount].nil? && row[:status] == "deductible" }),
                     net: current[:net] },
          lots: hawl_lots(hawl, due_day || current, status),
          assessment_hawl: hawl,
          upcoming: (upcoming_estimate(hawl, current, threshold) if status == :complete),
          assessment_contributions: assessment_contributions(due_day || current)
        }
        record = record_attributes(amount, hawl, due_day, nisab(due_on)) if amount&.positive? && due_on
        result(status, record: record, **snapshot_inputs)
      end

      def day(date)
        @issues[[ :transfer_timing, nil ]] ||= @transfer_gap if @transfer_gap
        rows = @accounts.to_h do |account|
          position = position_on(account, date)
          classification, reason = HanafiRules.classify(account, position)
          amount = case classification
          when "zakatable" then asset_amount(account, position, date)
          when "special_calculation" then metal_amount(account, position, date) if reason == :precious_metal
          when "deductible" then debt_amount(account, position, date)
          when "exempt" then 0
          end
          @issues[[ reason, account.id ]] ||= date if amount.nil? && !@issues.keys.any? { |_, id| id == account.id }
          [ account.id, { category: position&.category || HanafiRules.candidate_category(account),
                          status: classification, reason: reason, amount: amount, position: position } ]
        end
        values = rows.values
        gross = values.reject { |row| row[:status] == "deductible" }.sum(BigDecimal("0")) { |row| row[:amount] || 0 }
        debts = values.select { |row| row[:status] == "deductible" }.sum(BigDecimal("0")) { |row| row[:amount] || 0 }
        { gross: gross, deductions: debts, net: ([ gross - debts, BigDecimal("0") ].max if !@transfer_gap && values.none? { |row| row[:amount].nil? }), rows: rows }
      end

      def asset_amount(account, position, date)
        if position.category == "cash" && @unverified_cash_ids.include?(account.id)
          return issue(:unverified_source, account, date)
        end

        if position.category != "cash" && !position.confirmed?("same_asset_not_counted")
          return issue(:possible_duplicate_asset, account, date)
        end

        row = balance_for(account, position, date)
        return unless row

        value = if position.category == "cash"
          return issue(:unverified_source, account, date) unless row.end_non_cash_balance&.zero? && row.flows_factor == 1

          row.end_cash_balance
        else
          row.end_balance
        end
        interest = position.decimal("ineligible_cash") if position.category == "cash"
        if interest&.positive? && position.effective_on != date
          return issue(:confirm_remaining_interest, account, date)
        end
        return issue(:missing_valuation, account, date) unless value && value >= (interest || 0)

        owned_amount = (value - (interest || 0)) * position.ownership_fraction
        @prices.convert(owned_amount, account.currency, date) || issue(:missing_fx_rate, account, date)
      end

      def metal_amount(account, position, date)
        return issue(:possible_duplicate_asset, account, date) unless position.confirmed?("same_asset_not_counted")
        return issue(:metal_policy_required, account, date) if @profile.metal_policy.nil?
        return issue(:missing_metal_type, account, date) unless %w[gold silver].include?(position.facts["metal"])

        if position.effective_on == date && (manual = position.decimal("confirmed_value"))
          currency = position.facts["valuation_currency"]
          return @prices.convert(manual * position.ownership_fraction, currency, date) || issue(:missing_fx_rate, account, date)
        end
        return issue(:missing_metal_valuation, account, date) unless @profile.metal_policy == "pure_content"

        weight = position.decimal("weight")
        purity = position.decimal("purity")
        purity ||= position.decimal("karat")&./(24) if position.facts["metal"] == "gold"
        unit = position.facts["unit"]
        return issue(:missing_metal_valuation, account, date) unless weight&.positive? && purity&.positive? && %w[g kg].include?(unit)

        quote = @prices.quote_at(position.facts["metal"], date)
        return issue(:missing_metal_price, account, date) unless quote

        value = weight * (unit == "kg" ? 1000 : 1) * purity * quote.price_per_gram * position.ownership_fraction
        @prices.convert(value, quote.currency, date) || issue(:missing_fx_rate, account, date)
      end

      def debt_amount(account, position, date)
        unless @profile.debt_policy && position.facts["policy"] == @profile.debt_policy
          return issue(:debt_policy_required, account, date)
        end

        principal = position.decimal("debt_principal") if position.effective_on == date
        return issue(:missing_debt_amount, account, date) if principal.nil?
        return 0 if principal.zero?

        row = balance_for(account, position, date)
        return unless row
        return issue(:unverified_debt_amount, account, date) unless row.end_balance && principal <= row.end_balance

        @prices.convert(principal * position.ownership_fraction, account.currency, date) || issue(:missing_fx_rate, account, date)
      end

      def balance_for(account, position, date)
        failure = @materialization[account.id]
        return issue(failure, account, date) if failure

        row = @balances[[ account.id, date ]]
        return issue(:missing_valuation, account, date) unless row
        if position.category != "cash" && !position.confirmed?("verified_balance")
          return issue(:unverified_source, account, date)
        end

        row
      end

      def position_on(account, date)
        @positions.fetch(account.id, []).reverse_each.find { |position| position.effective_on <= date }
      end

      def issue(code, account, date)
        @issues[[ code, account.id ]] ||= date
        nil
      end

      def warnings
        @issues.map { |(code, account_id), date| { code: code, account_id: account_id, date: date } }
      end

      def nisab(date)
        @prices.nisab(@profile.nisab_standard, date)
      end

      def nisab_group(reference, balance)
        threshold = reference[:amount]
        status = threshold && balance ? (balance >= threshold ? "met" : "not_met") : "unknown"
        {
          id: "monetary", name: I18n.t("zakat.methodology.combined_wealth"), status: status,
          balance: balance, threshold: threshold, remaining: (threshold - balance if status == "not_met"),
          gold_price: reference[:price], gold_currency: reference[:currency], gold_weight: reference[:weight],
          metal: reference[:metal], price_status: reference[:price_status], source: reference[:source], priced_at: reference[:priced_at]
        }
      end

      def display_assets(current = nil)
        @accounts.map do |account|
          position = position_on(account, @date)
          classification, reason = HanafiRules.classify(account, position)
          classified = current&.fetch(:rows, {})&.fetch(account.id, nil)
          amount = classified&.fetch(:amount)
          category = position&.category || HanafiRules.candidate_category(account)
          balance = @balances&.dig([ account.id, @date ])&.end_balance&.abs
          value = @prices.convert(balance, account.currency, @date) if balance
          if amount.nil? && classified && !%w[unsupported conditional needs_review].include?(classification)
            classification = "needs_review"
            reason = @issues.keys.find { |_, id| id == account.id }&.first || reason
          end
          {
            id: account.id, name: account.name, type: asset_type(account, category), icon: account.accountable&.class&.icon || "wallet",
            value: value, eligible: (amount unless classification == "deductible"),
            included: (amount if classification == "zakatable" || (classification == "special_calculation" && amount)),
            excluded: (value if classification == "exempt"), deduction: (amount if classification == "deductible"),
            statuses: [ classification ], group_id: ("monetary" if %w[zakatable special_calculation deductible].include?(classification)),
            explanation: I18n.t("zakat.rules.#{reason}", default: [ :"zakat.warnings.codes.#{reason}", I18n.t("zakat.warnings.other") ]),
            purpose: (I18n.t("zakat.configuration.purposes.#{position.facts['current_purpose']}") if position&.facts&.fetch("current_purpose", nil).present?), weight_grams: (position.decimal("weight") if position&.facts&.fetch("unit", nil) == "g"),
            purity: position&.facts&.fetch("purity", nil)
          }
        end
      end

      def asset_type(account, category)
        return "precious_metals" if category == "metals"
        return "liability" if account.liability?

        { "Depository" => "depository", "Property" => "property", "Vehicle" => "vehicle",
          "Investment" => "investment", "Crypto" => "crypto" }.fetch(account.accountable_type, "other_asset")
      end

      def hawl_lots(hawl, daily, status)
        return [] unless status == :complete && hawl[:started_on]

        daily[:rows].filter_map do |id, row|
          next unless row[:amount]&.positive? && row[:status] != "deductible"

          { id: "#{id}-#{hawl[:started_on]}", asset_id: id, source: "existing_balance",
            status: hawl[:completed_on] ? "completed" : "pending", remaining: row[:amount],
            started: hawl[:started_on], maturity: hawl[:completed_on] || UmmAlQura.anniversary(hawl[:started_on]) }
        end
      end

      def upcoming_estimate(hawl, current, threshold)
        return if hawl[:completed_on] || !hawl[:started_on]

        anniversary = UmmAlQura.anniversary(hawl[:started_on])
        return unless anniversary && anniversary > @date

        amount = Calculator.monetary_due(current[:net], currency: @currency) if current[:net] >= threshold[:amount]
        { date: anniversary, amount: amount }
      end

      def assessment_contributions(day)
        day[:rows].filter_map do |id, row|
          next unless row[:amount]&.positive? && row[:status] != "exempt"

          { asset_id: id, included: row[:amount], classification: row[:status] }
        end
      end

      def record_attributes(amount, hawl, due_day, threshold)
        contributions = assessment_contributions(due_day).map do |item|
          item.merge(included: item.fetch(:included).to_s("F"))
        end
        { period_started_on: hawl[:started_on], due_on: hawl[:completed_on], rule_set_id: HanafiRules::ID, currency: @currency,
          amount: amount, breakdown: {
            account_ids: @accounts.map(&:id), policy: policy_snapshot, contributions: contributions, assets: due_day[:gross].to_s("F"),
            deductions: due_day[:deductions].to_s("F"), base: due_day[:net].to_s("F"),
            nisab: threshold[:amount]&.to_s, nisab_source: threshold[:source], priced_at: threshold[:priced_at]&.iso8601,
            price: threshold[:price]&.to_s("F"), price_currency: threshold[:currency], rate: HanafiRules::RATE.to_s("F")
          } }
      end

      def policy_snapshot
        @profile.attributes.slice("nisab_standard", "debt_policy", "metal_policy")
      end

      def review_items(assets)
        assets.filter_map do |asset|
          next if (asset[:statuses] & %w[needs_review conditional unsupported special_calculation]).empty?

          { id: asset[:id], asset_id: asset[:id], title: asset[:name], explanation: asset[:explanation],
            amount: asset[:value], status: asset[:statuses].first }
        end
      end

      def recorded_payments
        return unless @saved

        currencies = @saved.to_h { |record| [ record.id, record.currency ] }
        Payment.where(zakat_assessment_id: currencies.keys, paid_on: ..@date).order(:paid_on, :id).map do |payment|
          { id: payment.id, obligation_id: payment.zakat_assessment_id, amount: payment.amount,
            currency: currencies.fetch(payment.zakat_assessment_id), date: payment.paid_on, note: payment.note, status: "confirmed" }
        end
      end

      def result(status, record: nil, **attributes)
        history = Array(@saved).map do |saved|
          { id: saved.id, date: saved.due_on, amount: saved.amount, currency: saved.currency, confirmed: true,
            contributions: saved.breakdown.fetch("contributions", []).map do |contribution|
              contribution.symbolize_keys.merge(included: BigDecimal(contribution.fetch("included")), currency: saved.currency)
            end }
        end
        snapshot = Snapshot.new(
          currency: @currency, as_of: @date, status: status, historical_assessments: self.class.ready?,
          methodology: { name: "Hanafi", nisab_basis: (@profile && I18n.t("zakat.configuration.standards.#{@profile.nisab_standard}")), calendar: "Umm al-Qura" },
          obligations: history, payments: recorded_payments, reviews: review_items(attributes.fetch(:assets, [])), **attributes
        )
        Result.new(snapshot: snapshot, record: record)
      end
  end
end
