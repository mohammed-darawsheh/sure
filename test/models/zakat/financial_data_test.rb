require "test_helper"

class Zakat::FinancialDataTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @account = accounts(:depository)
    @setting = select_account(@account)
    @from = Date.new(2020, 1, 1)
    @to = @from + 10.days
  end

  test "exact private payload preserves decimal amounts, sparse dates and unapplied ownership" do
    observe(@to, "0")
    observe(@from, "15.125")
    observe(@from, "999", currency: "CAD")
    assert_equal({
      valuation_date: @to.iso8601, currency: "USD", rule_set_id: "cash_test",
      history_from: @from.iso8601, accounts: [
        { account_id: @account.id, kind: "asset", category: "cash", ownership_fraction: "0.25",
          valuations: [ { date: @from.iso8601, amount: "15.125" }, { date: @to.iso8601, amount: "0.0" } ] }
      ], data_issues: []
    }, payload)
  end

  test "unknown and zero ownership preserve full cash values" do
    observe(@to, "5")
    [ [ nil, nil ], [ "0", "0.0" ] ].each do |value, expected|
      @setting.update!(ownership_fraction: value)
      row = payload.fetch(:accounts).sole
      if expected.nil?
        assert_nil row[:ownership_fraction]
      else
        assert_equal expected, row[:ownership_fraction]
      end
      assert_equal "5.0", row[:valuations].sole[:amount]
    end
  end

  test "explicit cash selection on a savings depository preserves dated FX and unknown ownership" do
    @account.accountable.update!(subtype: "savings")
    @setting.update!(included: false, ownership_fraction: nil)
    observe(@from, "0")
    observe(@to, "12.50")
    quote(@from, "1.1")
    assert_empty payload(currency: "CAD")[:accounts]

    @setting.update!(included: true)
    partial = payload(currency: "CAD")
    assert_equal [ issue("missing_fx_rate", @to) ], partial[:data_issues]
    assert_equal [ { date: @from.iso8601, amount: "0.0" } ], partial[:accounts].sole[:valuations]

    quote(@to, "1.2")
    complete = payload(currency: "CAD")
    assert_empty complete[:data_issues]
    row = complete[:accounts].sole
    assert_equal "cash", row[:category]
    assert_equal "asset", row[:kind]
    assert_nil row[:ownership_fraction]
    assert_equal [ { date: @from.iso8601, amount: "0.0" }, { date: @to.iso8601, amount: "15.0" } ], row[:valuations]
  end

  test "an inaccessible selected liability neither leaks nor blocks the user's cash calculation" do
    member = users(:family_member)
    card = accounts(:credit_card)
    select_account(@account, member)
    select_account(card, member)
    assert_raises(Zakat::FinancialData::Unavailable) { payload(user: member) }

    card.account_shares.find_by!(user: member).destroy!
    input = payload(user: member)
    assert_equal [ @account.id ], input[:accounts].pluck(:account_id)
    assert input[:data_issues].all? { |item| item[:account_id] == @account.id }
  end

  test "includes multiple selected manual accounts and ignores excluded settings" do
    other = @user.family.accounts.create!(owner: @user, name: "Savings", balance: 0, currency: "USD", accountable: Depository.new)
    other.syncs.create!(status: "completed", completed_at: Time.current)
    select_account(other)
    select_account(accounts(:investment)).update!(included: false)
    assert_equal [ @account.id, other.id ].sort, payload[:accounts].pluck(:account_id)
  end

  test "reads only the effective user's own settings and currently accessible accounts" do
    member = users(:family_member)
    assert_empty payload(user: member)[:accounts]
    personal = select_account(@account, member)
    share = account_shares(:depository_shared_with_member)
    share.update!(include_in_finances: false)
    assert_equal [ @account.id ], payload(user: member)[:accounts].pluck(:account_id)
    share.destroy!
    assert_empty payload(user: member)[:accounts]
    # Simulate a stale setting after a family reassignment, bypassing write validation.
    personal.update_column(:user_id, users(:empty).id)
    assert_empty payload(user: users(:empty))[:accounts]
  end

  test "missing current and historical observations remain distinguishable from zero" do
    assert_equal [ issue("missing_history", nil), issue("missing_valuation", @to) ], payload[:data_issues]
    observe(@from + 1.day, "0")
    assert_equal [ issue("missing_valuation", @to) ], payload[:data_issues]
  end

  test "converts with each observation's exact stored quote" do
    observe(@from, "10")
    observe(@to, "10")
    quote(@from, "1.125")
    quote(@to, "1.5")
    result = payload(currency: "CAD")
    assert_empty result[:data_issues]
    assert_equal %w[11.25 15.0], result[:accounts].sole[:valuations].pluck(:amount)
  end

  test "older and future quotes cannot fill a missing rate" do
    observe(@to, "25")
    quote(@to - 1.day, "2")
    quote(@to + 1.day, "3")
    result = payload(currency: "CAD", history_from: @to)
    assert_equal [ issue("missing_fx_rate", @to) ], result[:data_issues]
    assert_empty result[:accounts].sole[:valuations]
  end

  test "an unusable quote yields a dated issue" do
    observe(@to, "1")
    # PostgreSQL rejects invalid persisted quotes. Inject the bad feed at the lookup boundary.
    Zakat::FinancialData.any_instance.stubs(:stored_rates).returns({ [ "USD", @to ] => BigDecimal("NaN") })
    assert_equal [ issue("missing_fx_rate", @to) ], payload(currency: "CAD", history_from: @to)[:data_issues]
  end

  test "negative assets are reported without flipping their sign" do
    observe(@to, "-1")
    result = payload(history_from: @to)
    assert_empty result[:accounts].sole[:valuations]
    assert_equal [ issue("unsupported_balance_sign", @to) ], result[:data_issues]
  end

  test "unsupported selected accounts block the calculation" do
    %i[connected investment crypto property vehicle other_asset loan credit_card other_liability].each do |fixture|
      account = accounts(fixture)
      setting = select_account(account)
      assert_unavailable :unsupported_account
      setting.destroy!
    end
  end

  test "holdings and noncash components cannot be counted as cash" do
    balance = observe(@to, "2")
    balance.update!(start_non_cash_balance: 3)
    assert_unavailable :unverified_source
    balance.update!(start_non_cash_balance: 0)
    holdings(:one).update!(account: @account)
    assert_unavailable :unverified_source
  end

  test "foreign movements before the requested window also undermine provenance" do
    entries(:transaction).update_columns(currency: "CAD", date: @from - 1.day)
    assert_unavailable :unverified_source
  end

  test "a surviving backdated edit newer than the materialization prevents calculation" do
    entries(:transaction).update_columns(date: @from, updated_at: syncs(:account).completed_at + 1.minute)
    assert_unavailable :unverified_sync
  end

  test "pending account or family work and failed or stale sync prevent calculation" do
    account_sync = syncs(:account)
    %w[pending syncing failed stale].each do |status|
      account_sync.update_column(:status, status)
      assert_unavailable(%w[pending syncing].include?(status) ? :pending_sync : :unverified_sync)
    end
    account_sync.update_column(:status, "completed")
    syncs(:family).update_column(:status, "pending")
    assert_unavailable :pending_sync
  end

  test "rereads committed observations and never fetches FX or writes during calculation" do
    balance = observe(@to, "2")
    quote(@to, "2")
    ExchangeRate.expects(:find_or_fetch_rate).never
    writes = []
    listener = ->(*args) do
      sql = args.last[:sql]
      writes << sql if sql.match?(/\b(?:INSERT|UPDATE|DELETE|TRUNCATE)\b/i)
    end
    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
      assert_equal "4.0", payload(currency: "CAD")[:accounts].sole[:valuations].sole[:amount]
    end
    assert_empty writes
    balance.update!(start_cash_balance: "3")
    assert_equal "6.0", payload(currency: "CAD")[:accounts].sole[:valuations].sole[:amount]
  end

  test "rejects invalid user dates currency and rule context" do
    [ { user: nil }, { valuation_date: "invalid" }, { history_from: @to + 1.day },
      { currency: "ZZ_UNKNOWN" }, { rule_set_id: "" } ].each do |overrides|
      assert_raises(ArgumentError) { payload(**overrides) }
    end
  end

  private
    def payload(**overrides)
      context = { user: @user, valuation_date: @to, history_from: @from, currency: "USD", rule_set_id: "cash_test" }
      Zakat::FinancialData.call(**context.merge(overrides))
    end

    def select_account(account, user = @user)
      user.zakat_account_settings.create!(account: account, included: true, category: "cash", ownership_fraction: "0.25")
    end

    def observe(date, amount, currency: "USD")
      @account.balances.create!(date: date, currency: currency, balance: amount, start_cash_balance: amount)
    end

    def quote(date, rate)
      ExchangeRate.create!(from_currency: "USD", to_currency: "CAD", date: date, rate: rate)
    end

    def issue(code, date)
      { code: code, account_id: @account.id, date: date&.iso8601 }
    end

    def assert_unavailable(reason)
      error = assert_raises(Zakat::FinancialData::Unavailable) { payload }
      assert_equal reason, error.reason
    end
end
