module Zakat
  class Assessment
    Result = Data.define(:snapshot, :record)

    def initialize(viewer, date)
      @viewer, @date = viewer, date || Date.current
      @currency = viewer.family.primary_currency_code
      @warnings = Warnings.new
      @records = {}
    end

    def call
      options = ApplicationRecord.connection.transaction_open? ? {} : { isolation: :repeatable_read }
      ApplicationRecord.transaction(**options) { assess }
    end

    def self.ready?
      Profile.table_exists? && AssessmentRecord.column_names.include?("inputs_digest")
    end

    private
      def assess
        unless self.class.ready?
          @warnings.add(:zakat_schema_required, nil, @date)
          return result(:unavailable)
        end
        @accounts = @viewer.accessible_accounts.includes(:accountable).order(:name, :id).to_a
        ids = @accounts.map(&:id)
        @saved = AssessmentRecord.authorized_for(@viewer, through: @date).to_a
        return result(:empty) if ids.empty? && @saved.empty?

        balances = Balance.joins(:account).where(account_id: ids, date: ..@date)
          .where("balances.currency = accounts.currency").order(:date).group_by(&:account_id)
        positions = Position.where(user: @viewer, account_id: ids).order(:effective_on).group_by(&:account_id)
        @profile = Profile.find_by(user: @viewer)
        unless @profile
          @warnings.add(:missing_zakat_profile, nil, @date)
          owned_dates = @accounts.filter_map do |account|
            position = positions.fetch(account.id, []).first
            eligible = if position
              %w[zakatable deductible special_calculation].include?(HanafiRules.classify(account, position).first)
            else
              account.owned_by?(@viewer) && %w[cash investment crypto metals debt].include?(HanafiRules.candidate_category(account))
            end
            balances[account.id]&.first&.date || position&.effective_on if eligible
          end
          from = owned_dates.min || @date
          @profile = Profile.new(user: @viewer, currency: @currency, history_from: from)
        end
        @currency = @profile.currency
        from = @profile.history_from
        if from > @date
          @warnings.add(:missing_history, nil, @date)
          return result(:incomplete)
        end
        currencies = @accounts.map(&:currency) + positions.values.flatten.filter_map { |p| p.facts["valuation_currency"] }
        @prices = Prices.new(user: @viewer, window: from..@date, currency: @currency, account_currencies: currencies)
        @ledger = Ledger.new(accounts: @accounts, viewer: @viewer, profile: @profile, date: @date,
          warnings: @warnings, prices: @prices, positions: positions, balances: balances)
        included = @accounts.select do |account|
          position = @ledger.position_on(account, @date)
          %w[zakatable deductible special_calculation].include?(HanafiRules.classify(account, position).first)
        end.map(&:id)
        check_sync(included, balances)
        payments = Payment.where(zakat_assessment_id: @saved.map(&:id), paid_on: ..@date).order(:paid_on, :id).to_a
        @payments = payments.group_by(&:zakat_assessment_id)
        by_due = @saved.select { |row| row.superseded_at.nil? && row.currency == @currency }
          .to_h { |row| [ row.due_on, @payments.fetch(row.id, []) ] }
        @tracker = HawlTracker.new(quantity_positive: @ledger.method(:quantity_positive?), valuation: method(:valuation),
          nisab: method(:nisab), warnings: @warnings, currency: @currency, payments: by_due)
        @tracker.walk(from: from, through: @date, confirmed: @profile.confirmed_start?)
        calculate
      end

      def check_sync(ids, balances)
        return if ids.empty?

        family_syncs = Sync.where(syncable: @viewer.family)
        latest = family_syncs.ordered.first
        @warnings.add(:last_sync_failed, nil, @date) if latest && (latest.failed? || latest.stale? || latest.cancel_requested_at)
        if family_syncs.incomplete.where(cancel_requested_at: nil).exists?
          @warnings.add(:pending_sync, nil, @date)
        end
        syncs = Sync.where(syncable_type: "Account", syncable_id: ids)
        syncs.incomplete.where(cancel_requested_at: nil).distinct.pluck(:syncable_id).each { |id| @warnings.add(:pending_sync, id, @date) }
        changes = Entry.where(account_id: ids, date: ..@date).group(:account_id).maximum(:updated_at)
        changes.each do |id, changed_at|
          materialized = balances.fetch(id, []).map(&:updated_at).max
          @warnings.add(:balances_may_be_outdated, id, @date) if !materialized || materialized < changed_at
        end
      end

      def valuation(date, search: false)
        day, evidence = @prices.with_evidence { @ledger.valuation(date, search: search) }
        day.merge(price_evidence: evidence)
      end

      def nisab(date, search: false)
        reference, evidence = @prices.with_evidence do
          @prices.nisab(date, search: search) { |code| @warnings.add(code, nil, date) }
        end
        reference.merge(price_evidence: evidence)
      end

      def calculate
        years = @tracker.completed
        last = years.last
        if last && last[:completed_on] < @date
          current, current_status = @warnings.separately { @tracker.value_on(@date) }
          threshold, = @warnings.separately { nisab(@date) }
          current = current.merge(net: nil) if current_status == :incomplete
        else
          current = @tracker.value_on(@date)
          threshold = nisab(@date)
        end
        @warnings.add(:missing_nisab, nil, @date) if !threshold[:amount] && !last && current[:gross].positive?
        status = @warnings.status
        reliable = %i[complete estimated].include?(status)
        years.each do |year|
          @records[year[:completed_on]] = record_attributes(year) if %i[complete estimated].include?(year[:status])
        end
        hawl = last || { started_on: @tracker.started_on }
        amount = (last&.fetch(:amount) || Ledger::ZERO) if reliable
        day = last&.fetch(:day) || current
        open_estimate = if reliable && current[:net] && @tracker.started_on && threshold[:amount]
          projected = current[:net] >= threshold[:amount] ? HawlTracker.due(current[:net], @currency) : Ledger::ZERO
          remaining = [ UmmAlQura.month_index(@tracker.expected_due_on) - UmmAlQura.month_index(@date), 1 ].max
          { date: @tracker.expected_due_on, amount: projected, monthly: projected / remaining }
        end
        result(status, record: (@records.values.last if reliable), assets: display_assets(current), zakat_due: amount,
          nisab_groups: [ nisab_group(threshold, current[:net]) ], summary: current.slice(:gross, :net, :deductions),
          lots: hawl_lots(hawl, day, status), assessment_hawl: hawl.slice(:started_on, :completed_on),
          upcoming: open_estimate, assessment_contributions: assessment_contributions(day),
          completed_years: @records.values, monthly: (status == :pending_sync ? [] : monthly_rows(last)))
      end

      def monthly_rows(last)
        starts = [ last&.fetch(:started_on), @tracker.started_on ].compact
        return [] if starts.empty?

        UmmAlQuraData.select { |date| date.between?(starts.min, @date) }.filter_map do |date|
          next unless starts.any? { |start| date.between?(start, UmmAlQura.anniversary(start) || @date) }

          values, status = @warnings.separately do
            day = @tracker.value_on(date)
            [ day[:net], nisab(date)[:amount] ]
          end
          net, threshold = values
          amount = (net >= threshold ? HawlTracker.due(net, @currency) : Ledger::ZERO) if threshold && status != :incomplete
          { date: date, net: (net unless status == :incomplete), nisab: threshold, amount: amount }
        end
      end

      def nisab_group(reference, balance)
        threshold = reference[:amount]
        status = threshold && balance ? (balance >= threshold ? "met" : "not_met") : "unknown"
        {
          id: "monetary", name: I18n.t("zakat.methodology.combined_wealth"), status: status,
          balance: balance, threshold: threshold, remaining: (threshold - balance if status == "not_met"),
          gold_price: reference[:price], gold_currency: reference[:currency], gold_weight: reference[:weight],
          metal: reference[:metal], price_status: reference[:price_status], source: reference[:source], priced_at: reference[:priced_at], age: reference[:age]
        }
      end

      def display_assets(current = nil)
        @accounts.map do |account|
          position = @ledger.position_on(account, @date)
          classification, reason = HanafiRules.classify(account, position)
          classified = current&.fetch(:rows, {})&.fetch(account.id, nil)
          amount = classified&.fetch(:amount)
          classification, reason = classified.values_at(:status, :reason) if classified
          category = position&.category || HanafiRules.candidate_category(account)
          balance = @ledger.balance_on(account, @date)&.end_balance&.abs
          value = @prices.convert(balance, account.currency, @date) if balance
          if amount.nil? && classified && !%w[unsupported conditional needs_review].include?(classification)
            classification = "needs_review"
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
        return [] unless %i[complete estimated].include?(status) && hawl[:started_on]

        daily[:rows].filter_map do |id, row|
          next unless row[:amount]&.positive? && row[:status] != "deductible"

          { id: "#{id}-#{hawl[:started_on]}", asset_id: id, source: "existing_balance",
            status: hawl[:completed_on] ? "completed" : "pending", remaining: row[:amount],
            started: hawl[:started_on], maturity: hawl[:completed_on] || UmmAlQura.anniversary(hawl[:started_on]) }
        end
      end

      def assessment_contributions(day)
        day[:rows].filter_map do |id, row|
          next unless row[:amount]&.positive? && row[:status] != "exempt"

          { asset_id: id, included: row[:amount], classification: row[:status] }
        end
      end

      def record_attributes(year)
        day, threshold = year.values_at(:day, :reference)
        breakdown = {
          account_ids: @accounts.map(&:id).sort, policy: { nisab_standard: "gold", debt_policy: @profile.debt_policy || "next_lunar_year",
            metal_policy: @profile.metal_policy || "pure_content" }, contributions: assessment_contributions(day),
          assets: day[:gross], deductions: day[:deductions], base: day[:net], prior_zakat: day[:prior_zakat],
          nisab: threshold[:amount], nisab_source: threshold[:source], priced_at: threshold[:priced_at],
          price: threshold[:price], price_currency: threshold[:currency], rate: HanafiRules::RATE, start_reason: year[:start_reason],
          rows: day[:rows].sort.map { |id, row| { id: id, category: row[:category], reason: row[:reason], ownership: row[:position].ownership_fraction, amount: row[:amount], rule: HanafiRules.rule_for(row) } }
        }
        ends = [ year[:opening], day ].map do |valuation|
          rows = valuation[:rows].sort.map do |id, row|
            [ id, row[:amount], row[:category], row[:status], row[:position].ownership_fraction, row[:position].facts.sort ]
          end
          [ rows, valuation[:price_evidence].sort_by(&:to_json) ]
        end
        digest = Digest::SHA256.hexdigest([ HanafiRules::ID, @currency, year[:started_on], year[:completed_on], ends,
          breakdown.except(:contributions), threshold, nisab(year[:started_on]) ].to_json)
        { period_started_on: year[:started_on], due_on: year[:completed_on], currency: @currency,
          amount: year[:amount], rule_set_id: HanafiRules::ID, breakdown: breakdown, inputs_digest: digest }
      end

      def review_items(assets)
        assets.filter_map do |asset|
          next if (asset[:statuses] & %w[needs_review conditional unsupported special_calculation]).empty?

          { id: asset[:id], asset_id: asset[:id], title: asset[:name], explanation: asset[:explanation],
            amount: asset[:value], status: asset[:statuses].first }
        end
      end

      def result(status, record: nil, **attributes)
        allowed = Array(@accounts).map(&:id).to_set
        history = Array(@saved).map do |saved|
          visible, hidden = saved.breakdown.fetch("contributions", []).partition { |row| allowed.include?(row["asset_id"]) }
          contributions = visible.map { |row| row.symbolize_keys.merge(included: BigDecimal(row.fetch("included")), currency: saved.currency) }
          if hidden.any?
            contributions << { asset_id: nil, included: hidden.sum { |row| BigDecimal(row.fetch("included")) }, currency: saved.currency }
          end
          live = @records[saved.due_on]
          comparable = (live || %i[complete estimated].include?(status)) && (saved.breakdown.fetch("account_ids", []) - allowed.to_a).empty? && saved.currency == @currency
          { id: saved.id, date: saved.due_on, amount: saved.amount, currency: saved.currency, confirmed: true,
            superseded: saved.superseded_at.present?, stale: comparable && saved.superseded_at.nil? && saved.inputs_digest != (live&.fetch(:inputs_digest) || "withdrawn"),
            revised_amount: live&.fetch(:amount) || Ledger::ZERO, contributions: contributions }
        end
        payments = Array(@saved).flat_map do |saved|
          (@payments || {}).fetch(saved.id, []).map do |payment|
            { id: payment.id, obligation_id: saved.id, amount: payment.amount, currency: saved.currency,
              date: payment.paid_on, note: payment.note, status: "confirmed" }
          end
        end
        snapshot = Snapshot.new(currency: @currency, as_of: @date, status: status, warnings: @warnings.list,
          historical_assessments: self.class.ready?, methodology: { name: "Hanafi", nisab_basis: I18n.t("zakat.configuration.standards.gold"), calendar: "Umm al-Qura" },
          obligations: history, payments: payments, reviews: review_items(attributes.fetch(:assets, [])), **attributes)
        Result.new(snapshot: snapshot, record: record)
      end
  end
end
