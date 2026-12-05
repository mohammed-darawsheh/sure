require "test_helper"

class Zakat::GoldenTest < ActiveSupport::TestCase
  setup do
    travel_to Date.new(2027, 7, 1)
    @user = users(:empty)
    @start = Date.new(2025, 6, 26)
    @due = Date.new(2026, 6, 16)
    @profile = Zakat::Profile.create!(user: @user, currency: "JOD", history_from: @start, confirmed_start: true)
    [ @start, @due ].each { |date| quote(date) }
  end

  test "G1 G2 G4 H-HAWL-2 H-HAWL-5 H-RATE-1 pool new money despite midyear dips" do
    account = cash(10_000)
    assert_due "250"
    balance(account, @start + 10, 100)
    assert_due "250"
    balance(account, @start, 6000)
    assert_due "250"
  end

  test "G3 H-HAWL-3 total loss restarts the lunar year" do
    account = cash(10_000)
    date = Date.new(2025, 12, 2)
    balance(account, date - 1, 0)
    balance(account, date, 10_000)
    quote(date)
    snapshot = assess
    assert_equal 0, snapshot.zakat_due
    assert_equal Date.new(2026, 11, 21), snapshot.upcoming[:date]
    assert_equal 250, snapshot.upcoming[:amount]
  end

  test "G5 H-HAWL-4 insufficient anniversary wealth resets the year" do
    account = cash(10_000)
    balance(account, @due, 5000)
    assert_due "0"
  end

  test "G6 G7 H-DEBT-2 H-DEBT-5 short-term debts reduce the base" do
    cash(10_000)
    card = asset(CreditCard.new, "debt", 2000)
    assert_due "200"
    balance(card, @due, 4500)
    assert_due "0"
  end

  test "G8 G8b G9 H-NISAB-1 H-NISAB-3 H-METAL-1 H-METAL-2 gold jewellery and cash combine" do
    metal = asset(OtherAsset.new, "metals", 0, facts: { metal: "gold", weight: "80", unit: "g", karat: "18" })
    assert_due "0", status: :estimated
    position = Zakat::Position.find_by!(account: metal)
    position.update!(facts: position.facts.merge("weight" => "120"))
    assert_due "157.500"
    position.update!(facts: position.facts.merge("weight" => "80"))
    cash(2000)
    assert_due "155"
  end

  test "G9b H-NISAB-3 missing silver price excludes only silver" do
    cash(6000)
    asset(OtherAsset.new, "metals", 0, facts: { metal: "silver", weight: "500", unit: "g", purity: "1" })
    assert_due "150", status: :estimated, warning: :missing_silver_price
    [ @start, @due ].each { |date| quote(date, "silver", "0.60") }
    assert_due "157.500"
  end

  test "G10 H-ELIG-2 owned share only" do
    cash(8000, share: "0.5")
    cash(3000)
    assert_due "175"
  end

  test "G11 H-NISAB-2 look back for direct or inverse FX and block a missing decision rate" do
    cash(10_000, currency: "USD")
    [ @start, @due ].each { |date| ExchangeRate.create!(from_currency: "USD", to_currency: "JOD", date: date - 2, rate: "0.709") }
    assert_due "177.250", warning: :fx_rate_from_earlier_date
    ExchangeRate.where(from_currency: "USD", to_currency: "JOD", date: @due - 2).delete_all
    assert_equal :incomplete, assess.status
    assert_includes assess.warnings.pluck(:code), :missing_fx_rate
  end

  test "G12 H-HAWL-6 H-DEBT-4 unpaid zakat reduces the following year's obligation once" do
    account = cash(10_000)
    next_due = Date.new(2027, 6, 6)
    quote(next_due)
    balance(account, next_due, 10_000)
    assert_equal [ 250, BigDecimal("243.750") ], assess(next_due).completed_years.pluck(:amount)
    saved = Zakat::AssessmentRecord.create!(Zakat::Assessment.new(@user, @due).call.record.merge(user: @user))
    Zakat::Payment.create!(assessment_record: saved, paid_on: @due + 15, request_id: SecureRandom.uuid, amount: 250)
    balance(account, next_due, 9750)
    assert_equal BigDecimal("243.750"), assess(next_due).zakat_due
  end

  test "G15 G19 H-ELIG-3 first review applies retroactively and carries interest forward" do
    account = cash(10_000)
    Zakat::Position.find_by!(account: account).update!(effective_on: Date.current, facts: { ineligible_cash: "100" })
    assert_due "247.500", warning: :classification_applied_retroactively
  end

  test "G18 H-HAWL-1 prehistory is zero and a later crossing is observed" do
    @profile.update!(confirmed_start: false)
    first = Date.new(2025, 9, 1)
    maturity = Date.new(2026, 8, 22)
    account = cash(10_000)
    account.balances.delete_all
    [ first, maturity ].each { |date| balance(account, date, 10_000); quote(date) }
    snapshot = assess(maturity)
    assert_equal first, snapshot.assessment_hawl[:started_on]
    assert_equal 250, snapshot.zakat_due
    assert_not_includes snapshot.warnings.pluck(:code), :assumed_hawl_start
  end

  test "G21 H-EXEMPT-1 H-EXEMPT-2 H-TRADE-1 use and acquisition intention" do
    cash(10_000)
    asset(Property.new, "property", 50_000, facts: { original_purpose: "resale", current_purpose: "resale" })
    asset(Vehicle.new, "vehicle", 8000, facts: { original_purpose: "personal", current_purpose: "personal" })
    asset(Property.new, "property", 90_000, facts: { original_purpose: "rental", current_purpose: "rental" })
    assert_due "1500"
  end

  test "G22 H-INV-5 restricted retirement" do
    cash(10_000)
    asset(Investment.new(subtype: "401k"), "investment", 20_000)
    assert_due "250", status: :estimated, warning: :restricted_retirement
  end

  test "G23 H-INV-1 H-INV-2 H-INV-3 holdings ratios apply only to investments" do
    cash(10_000)
    account = asset(Investment.new(subtype: "brokerage"), "investment", 0, facts: { holding_purpose: "trade" })
    account.balances.update_all(start_non_cash_balance: 5000)
    assert_due "375"
    position = Zakat::Position.find_by!(account: account)
    position.update!(facts: { holding_purpose: "long_term", zakatable_ratio: "0.30" })
    assert_due "287.500"
    position.update!(facts: { holding_purpose: "unknown" })
    assert_due "375", status: :estimated, warning: :precautionary_full_value
  end

  test "G24 H-NISAB-2 quote tolerance applies on decision dates" do
    cash(10_000)
    last = Zakat::MetalQuote.find_by!(user: @user, priced_on: @due)
    last.update!(priced_on: @due - 3)
    assert_due "250", warning: :earlier_metal_price
    last.update!(priced_on: @due - 12)
    assert_due "250", status: :estimated, warning: :stale_metal_price
    last.update!(priced_on: @due - 31)
    snapshot = assess
    assert_nil snapshot.zakat_due
    assert_equal @due, snapshot.warnings.find { |warning| warning[:code] == :missing_nisab }[:date]
  end

  test "G25 pending account and failed family sync have distinct severities" do
    account = cash(10_000)
    Sync.create!(syncable: @user.family, status: "failed")
    assert_due "250", warning: :last_sync_failed
    Sync.create!(syncable: account, status: "pending")
    assert_equal :pending_sync, assess.status
    assert_nil assess.headline_amount
  end

  test "G26 H-DEBT-3 deduct only scheduled principal within the lunar year" do
    cash(10_000)
    asset(Loan.new, "debt", 30_000)
    payment = Struct.new(:date, :principal)
    rows = [ @start + 1, @due + 1 ].map { |date| payment.new(date, Money.new(3000, "JOD")) }
    Loan.any_instance.stubs(:amortization_schedule).returns(Struct.new(:payments).new(rows))
    assert_due "175"
    @profile.update!(debt_policy: "full_balance")
    assert_due "0", status: :estimated
  end

  test "G28 H-NISAB-1 legacy standard never changes the threshold" do
    @profile.update_column(:nisab_standard, "silver")
    cash(10_000)
    assert_due "250"
    assert_equal 5950, assess.nisab_groups.sole[:threshold]
  end

  test "G14 H-HAWL-3 confirmed cross-date transfer remains in the pool" do
    destination = cash(6000)
    source = cash(4000)
    outgoing = source.entries.create!(name: "Transfer out", amount: 4000, date: @due - 1, currency: "JOD", entryable: Transaction.new)
    incoming = destination.entries.create!(name: "Transfer in", amount: -4000, date: @due + 1, currency: "JOD", entryable: Transaction.new)
    Transfer.create!(outflow_transaction: outgoing.entryable, inflow_transaction: incoming.entryable, status: "confirmed")
    balance(source, @due - 1, 0)
    balance(source, @due, 0)
    destination.balances.touch_all
    assert_due "250", warning: :transfer_in_transit
  end

  test "G16 H-ELIG-2 a shared account needs a declared ownership share" do
    @user = users(:family_member)
    @profile.update!(user: @user)
    account = accounts(:depository)
    snapshot = assess
    assert_includes snapshot.warnings.select { |warning| warning[:account_id] == account.id }.pluck(:code), :shared_account_not_counted
    assert_equal 0, snapshot.assets.find { |row| row[:id] == account.id }[:eligible]
  end

  test "first visit estimates owned cash without writing settings and loads balances once for a three-year window" do
    @user.family.update!(currency: "JOD")
    @profile.destroy!
    first = @start.prev_year(2)
    quote(first)
    15.times do
      account = cash(1000)
      balance(account, first, 1000)
    end
    Zakat::Position.where(user: @user).delete_all
    assert_no_difference("Zakat::Profile.count") do
      assert_queries_match(/FROM "balances"/, count: 1) do
        result = assess
        assert_includes result.warnings.pluck(:code), :missing_zakat_profile
        assert_includes result.warnings.pluck(:code), :default_classification
      end
    end
    @user.accessible_accounts.each { |account| account.balances.where(date: first).delete_all }
    assert_due "375", status: :estimated, warning: :assumed_hawl_start
  end

  test "H-CASH-1 H-DEBT-2 overdrafts reduce the pool and inverse FX uses the actual rate" do
    cash(10_000)
    cash(-1000, currency: "USD")
    [ @start, @due ].each { |date| ExchangeRate.create!(from_currency: "JOD", to_currency: "USD", date: date, rate: "2") }
    assert_due "237.5"
  end

  test "H-METAL-3 excluded low-purity jewellery cannot preserve a cash hawl" do
    account = cash(10_000)
    asset(OtherAsset.new, "metals", 0, facts: { metal: "gold", unit: "g", weight: "100", karat: "9" })
    balance(account, @due - 2, 0)
    assert_due "0", status: :estimated, warning: :low_purity_metal
  end

  private
    def assess(date = @due)
      Zakat::Assessment.new(@user, date).call.snapshot
    end

    def assert_due(amount, status: :complete, warning: nil)
      snapshot = assess
      assert_equal status, snapshot.status, snapshot.warnings.inspect
      assert_equal BigDecimal(amount), snapshot.zakat_due
      assert_includes snapshot.warnings.pluck(:code), warning if warning
    end

    def cash(value, **options)
      asset(Depository.new(subtype: "checking"), "cash", value, **options)
    end

    def asset(type, category, value, share: 1, currency: "JOD", facts: {})
      account = Account.create!(name: category, owner: @user, family: @user.family, accountable: type,
        currency: currency, balance: value)
      Zakat::Position.create!(user: @user, account: account, category: category,
        ownership_fraction: share, effective_on: @start, facts: facts)
      [ @start, @due ].each { |date| balance(account, date, value) }
      account
    end

    def balance(account, date, value)
      account.balances.find_or_initialize_by(date: date, currency: account.currency)
        .update!(balance: value, start_cash_balance: value)
    end

    def quote(date, metal = "gold", price = "70")
      Zakat::MetalQuote.find_or_initialize_by(user: @user, metal: metal, priced_on: date)
        .update!(currency: "JOD", source: "Test quote", price_per_gram: price)
    end
end
