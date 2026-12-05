class Zakat::FinancialData
  # Application readiness stays outside the calculator's input contract.
  class Unavailable < StandardError
    attr_reader :reason

    def initialize(reason)
      @reason = reason
      super(reason.to_s)
    end
  end

  def self.call(user:, valuation_date:, history_from:, currency:, rule_set_id:)
    raise ArgumentError, "a persisted user is required" unless user.is_a?(User) && user.persisted?
    raise ArgumentError, "rule_set_id is required" unless rule_set_id.is_a?(String) && rule_set_id.present?

    from, to = [ history_from, valuation_date ].map do |value|
      date = Date.iso8601(value.to_s)
      raise ArgumentError, "expected YYYY-MM-DD" unless date.iso8601 == value.to_s
      date
    end
    raise ArgumentError, "history starts after valuation" if from > to

    new(user, from..to, Money::Currency.new(currency).iso_code, rule_set_id).payload
  end

  def self.inter_account_transfer_gap(ids, window)
    # A cross-date transfer can make pooled recorded wealth appear to disappear or double.
    Transfer.confirmed
      .joins("INNER JOIN entries AS zakat_outflow ON zakat_outflow.entryable_id = transfers.outflow_transaction_id AND zakat_outflow.entryable_type = 'Transaction'")
      .joins("INNER JOIN entries AS zakat_inflow ON zakat_inflow.entryable_id = transfers.inflow_transaction_id AND zakat_inflow.entryable_type = 'Transaction'")
      .where(zakat_outflow: { account_id: ids }, zakat_inflow: { account_id: ids })
      .where("zakat_outflow.date != zakat_inflow.date AND LEAST(zakat_outflow.date, zakat_inflow.date) <= ? AND GREATEST(zakat_outflow.date, zakat_inflow.date) > ?", window.end, window.begin)
      .minimum(Arel.sql("LEAST(zakat_outflow.date, zakat_inflow.date)"))
  end

  def self.sync_status_for(user, ids, valuation_date)
    syncs = Sync.where(syncable_type: "Account", syncable_id: ids)
    pending = syncs.incomplete.distinct.pluck(:syncable_id).to_set
    family = Sync.where(syncable: user.family)
    pending_family = family.incomplete.exists?
    latest_family = family.ordered.first
    latest = syncs.ordered.reorder(:syncable_id, created_at: :desc, id: :desc)
      .select("DISTINCT ON (syncable_id) syncs.*").index_by(&:syncable_id)
    freshness = Arel.sql("CASE WHEN updated_at = balance_neutral_edited_at THEN balance_neutral_previous_at ELSE updated_at END")
    changes = Entry.where(account_id: ids, date: ..valuation_date).group(:account_id).maximum(freshness)
    ids.index_with do |id|
      next :pending_sync if pending_family || pending.include?(id)
      next :unverified_sync if latest_family && (!latest_family.completed? || latest_family.cancel_requested_at)

      sync = latest[id]
      next :unverified_sync unless sync&.completed? && sync.completed_at && !sync.cancel_requested_at
      next :unverified_sync if changes[id] && changes[id] > (sync.syncing_at || sync.completed_at)
    end
  end

  def initialize(user, window, currency, rule_set_id)
    @user, @window, @currency, @rule_set_id = user, window, currency, rule_set_id
    @issues = []
  end

  def payload
    # Use one committed snapshot for authorization, sync state, balances and quotes.
    # A caller already in a transaction supplies its own isolation level.
    options = ApplicationRecord.connection.transaction_open? ? {} : { isolation: :repeatable_read }
    ApplicationRecord.transaction(**options) do
      settings = Zakat::AccountSetting.accessible_to(@user).where(included: true).preload(:account).order(:account_id).to_a
      ids = settings.map(&:account_id)
      unless ids.empty?
        check_supported!(settings, ids)
        check_source!(ids)
        check_sync!(ids)
      end
      balances = Balance.joins(:account).where(account_id: ids, date: @window)
        .where("balances.currency = accounts.currency").order(:date).group_by(&:account_id)
      rates = stored_rates(settings.map { |setting| setting.account.currency }.uniq - [ @currency ])
      accounts = settings.map { |setting| account_input(setting, balances.fetch(setting.account_id, []), rates) }
      { valuation_date: @window.end.iso8601, currency: @currency, rule_set_id: @rule_set_id,
        history_from: @window.begin.iso8601, accounts: accounts, data_issues: @issues }
    end
  end

  private
    def check_supported!(settings, ids)
      manual = @user.accessible_accounts.manual.where(id: ids, accountable_type: "Depository").pluck(:id).to_set
      unless settings.all? { |s| manual.include?(s.account_id) && s.category == "cash" && s.account.asset? }
        raise Unavailable.new(:unsupported_account)
      end
    end

    def check_sync!(ids)
      reasons = self.class.sync_status_for(@user, ids, @window.end).values.compact
      raise Unavailable.new(:pending_sync) if reasons.include?(:pending_sync)
      raise Unavailable.new(:unverified_sync) if reasons.any?
    end

    def check_source!(ids)
      # Earlier anchors/movements can affect every later row. Current FX cannot
      # establish whether a prior materialization skipped a foreign entry.
      entries = Entry.joins(:account).where(account_id: ids)
      if entries.where("entries.currency IS DISTINCT FROM accounts.currency").exists? ||
          entries.where(entryable_type: "Trade").exists? || Holding.where(account_id: ids).exists?
        raise Unavailable.new(:unverified_source)
      end
    end

    # Provisional exact-day policy. No provider fetch, inversion or future quote.
    def stored_rates(currencies)
      ExchangeRate.where(from_currency: currencies, to_currency: @currency, date: @window)
        .pluck(:from_currency, :date, :rate).to_h { |from, date, rate| [ [ from, date ], rate ] }
    end

    def account_input(setting, rows, rates)
      id = setting.account_id
      issue("missing_history", id, nil) if @window.begin < @window.end && rows.none? { |row| row.date < @window.end }
      issue("missing_valuation", id, @window.end) unless rows.any? { |row| row.date == @window.end }
      valuations = rows.filter_map do |row|
        raise Unavailable.new(:unverified_source) unless row.end_non_cash_balance&.zero?
        amount = row.end_cash_balance
        if amount.nil?
          issue("missing_valuation", id, row.date)
          next
        end
        unless amount.finite? && amount >= 0 && row.flows_factor == 1
          issue("unsupported_balance_sign", id, row.date)
          next
        end
        if row.currency != @currency
          rate = rates[[ row.currency, row.date ]]
          unless ExchangeRate.valid_rate?(rate)
            issue("missing_fx_rate", id, row.date)
            next
          end
          amount *= rate
        end
        { date: row.date.iso8601, amount: amount.to_s("F") }
      end
      { account_id: id.to_s, kind: setting.account.classification, category: setting.category,
        ownership_fraction: setting.ownership_fraction&.to_s("F"), valuations: valuations }
    end

    def issue(code, account_id, date)
      @issues << { code: code, account_id: account_id.to_s, date: date&.iso8601 }
    end
end
