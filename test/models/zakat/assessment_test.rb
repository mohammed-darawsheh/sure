require "test_helper"

class Zakat::AssessmentTest < ActiveSupport::TestCase
  setup do
    @user = users(:empty)
    @opening = Date.new(2025, 6, 26)
    @due = Date.new(2026, 6, 16)
    @days = (@opening..@due).to_a
    Zakat::Profile.create!(user: @user, currency: "JOD", nisab_standard: "palestinian", history_from: @opening,
      confirmed_start: true, metal_policy: "pure_content", debt_policy: "next_lunar_year")
  end

  test "assesses the seven categories and uses dated FX, actual metal content and confirmed principal" do
    cash = create_position(Depository.new(subtype: "checking"), "cash", 8000, currency: "USD")
    trade = create_position(Property.new, "property", 3000, facts: trade_facts)
    vehicle = create_position(Vehicle.new, "vehicle", 5000, facts: purposes("rental", "rental"))
    personal = create_position(OtherAsset.new, "personal", 500, facts: purposes("personal", "personal"))
    inventory = create_position(OtherAsset.new, "inventory", 2000, facts: trade_facts)
    gold = create_position(OtherAsset.new, "metals", 10000, facts: metal_facts("gold", "40", "0.75"))
    silver = create_position(OtherAsset.new, "metals", 300, facts: metal_facts("silver", "20", "1"))
    debt = create_position(Loan.new, "debt", 1200, facts: debt_facts)
    Zakat::Position.insert_all!(@days.drop(1).map do |date|
      { user_id: @user.id, account_id: debt.id, category: "debt", ownership_fraction: 1, effective_on: date, facts: debt_facts }
    end)
    ExchangeRate.insert_all!(@days.map { |date| { from_currency: "USD", to_currency: "JOD", date: date, rate: "0.5" } })
    Zakat::MetalQuote.insert_all!(@days.flat_map do |date|
      { "gold" => 100, "silver" => 1 }.map do |metal, price|
        { user_id: @user.id, metal: metal, priced_on: date, price_per_gram: price, source: "Test quote", currency: "JOD" }
      end
    end)

    result = Zakat::Assessment.new(@user, @due).call
    snapshot = result.snapshot
    assert_equal :complete, snapshot.status, snapshot.warnings.inspect
    assert_equal BigDecimal("11020"), snapshot.summary[:net]
    assert_equal BigDecimal("275.5"), snapshot.zakat_due
    amounts = snapshot.assets.index_by { |asset| asset[:id] }
    assert_equal 4000, amounts[cash.id][:eligible]
    assert_equal 3000, amounts[trade.id][:eligible]
    assert_equal 2000, amounts[inventory.id][:eligible]
    assert_equal 3000, amounts[gold.id][:eligible]
    assert_equal 20, amounts[silver.id][:eligible]
    assert_equal 1000, amounts[debt.id][:deduction]
    [ vehicle, personal ].each { |account| assert_includes amounts[account.id][:statuses], "exempt" }
    assert_equal "7000", result.record[:breakdown].fetch(:nisab)
  end

  test "an explicit exclusion shows an estimate without producing a payable record" do
    create_position(Depository.new(subtype: "checking"), "cash", 9000)
    excluded = create_position(Investment.new, "excluded", 2000)

    result = Zakat::Assessment.new(@user, @due).call

    assert_equal :estimated, result.snapshot.status
    assert_equal BigDecimal("225"), result.snapshot.headline_amount
    assert_nil result.record
    assert_includes result.snapshot.warnings, {
      code: :unsupported_excluded_from_estimate, severity: :assumption, account_id: excluded.id, date: @opening
    }
    assert_includes result.snapshot.assets.find { |asset| asset[:id] == excluded.id }[:statuses], "excluded"

    later = Zakat::Assessment.new(@user, @due + 1.day).call.snapshot
    assert_equal :incomplete, later.status
    assert_nil later.headline_amount
    assert_equal({ date: @due, amount: BigDecimal("225") }, later.previous_estimate)

    Zakat::Position.find_by!(account: excluded).destroy!
    result = Zakat::Assessment.new(@user, @due).call

    assert_equal :incomplete, result.snapshot.status
    assert_nil result.snapshot.headline_amount
    assert_includes result.snapshot.warnings.pluck(:code), :unsupported_category
  end

  test "shows an upcoming estimate separately from what is due today" do
    create_position(Depository.new(subtype: "checking"), "cash", 9000)
    snapshot = Zakat::Assessment.new(@user, @due - 1.day).call.snapshot

    assert_equal 0, snapshot.zakat_due
    assert_equal @due, snapshot.upcoming[:date]
    assert_equal BigDecimal("225"), snapshot.upcoming[:amount]
  end

  test "a later interior gap leaves coverage incomplete while preserving the verified cycle" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 9000)
    later = @due + 2.days
    account.balances.create!(date: later, currency: "JOD", balance: 9000, start_cash_balance: 9000)

    result = Zakat::Assessment.new(@user, later).call
    assert_equal :incomplete, result.snapshot.status
    assert_includes result.snapshot.warnings, { code: :missing_valuation, severity: :blocking, account_id: account.id, date: @due + 1.day }
    assert_equal BigDecimal("225"), result.snapshot.headline_amount
    assert_equal @due, result.record.fetch(:due_on)
  end

  test "a recalculated zero and shifted anniversary invalidate the saved anchor" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 9000)
    saved = save_assessment
    account.balances.find_by!(date: @opening + 1.day).update!(balance: 0, start_cash_balance: 0)
    later = @due + 1.day
    account.balances.create!(date: later, currency: "JOD", balance: 9000, start_cash_balance: 9000)

    snapshot = Zakat::Assessment.new(@user, later).call.snapshot
    obligation = snapshot.obligations.sole
    assert_equal :stale, obligation.fetch(:verification)
    assert_equal 0, obligation.fetch(:recalculated_amount)
    assert_operator obligation.fetch(:prospective_due_on), :>, @due
    assert snapshot.history_requires_review?
    assert_equal 225, saved.reload.amount
  end

  test "a reverified saved cycle supplies the next opening anchor" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 9000)
    save_assessment
    later = @due + 1.day
    account.balances.create!(date: later, currency: "JOD", balance: 9000, start_cash_balance: 9000)

    snapshot = Zakat::Assessment.new(@user, later).call.snapshot
    assert_equal :saved, snapshot.obligations.sole.fetch(:verification)
    assert_not snapshot.history_requires_review?
    assert_equal @due, snapshot.assessment_hawl.fetch(:started_on)
  end

  test "a missing required observation makes a saved cycle unverifiable and leaves payment history intact" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 9000)
    saved = save_assessment
    payment = Zakat::Payment.create!(assessment_record: saved, paid_on: @due, amount: 25, request_id: SecureRandom.uuid)
    account.balances.find_by!(date: @opening + 2.days).destroy!

    result = Zakat::Assessment.new(@user, @due).call
    obligation = result.snapshot.obligations.sole
    assert_equal :unverifiable, obligation.fetch(:verification)
    assert_nil obligation[:recalculated_amount]
    assert_includes obligation.fetch(:verification_warnings).pluck(:code), :missing_valuation
    assert_equal 200, result.snapshot.outstanding_total
    assert_equal payment.id, result.snapshot.payments.sole.fetch(:id)
    assert_nil result.record
  end

  test "monthly estimates use dated valuations, with zero and missing observations kept distinct" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 9000)
    missing = Date.new(2026, 2, 18)
    zero = Date.new(2026, 3, 20)
    account.balances.find_by!(date: missing).destroy!
    account.balances.find_by!(date: zero).update!(balance: 0, start_cash_balance: 0)

    snapshot = Zakat::Assessment.new(@user, @due, monthly: true).call.snapshot
    rows = snapshot.monthly.index_by { |row| row.fetch(:date) }
    assert_nil rows.fetch(missing).fetch(:amount)
    assert_includes rows.fetch(missing).fetch(:warnings).pluck(:severity), :blocking
    assert_equal 0, rows.fetch(zero).fetch(:amount)
    assert_equal 225, rows.fetch(@due).fetch(:amount)
    assert_nil snapshot.zakat_due
    assert_operator rows.size, :<=, 12
  end

  test "prior rules cannot supply opening evidence and records without account provenance stay hidden" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 9000)
    profile = Zakat::Profile.find_by!(user: @user)
    profile.update!(confirmed_start: false)
    older = Zakat::AssessmentRecord.create!(user: @user, currency: "JOD", amount: 225, rule_set_id: "earlier_rules",
      period_started_on: @opening - 1.year, due_on: @opening + 1.day,
      breakdown: { account_ids: [ account.id ], policy: profile.attributes.slice("nisab_standard", "debt_policy", "metal_policy") })
    Zakat::AssessmentRecord.create!(user: @user, currency: "JOD", amount: 999, rule_set_id: Zakat::HanafiRules::ID,
      period_started_on: @opening - 1.year, due_on: @opening + 2.days)

    result = Zakat::Assessment.new(@user, @due).call
    assert_equal :incomplete, result.snapshot.status
    assert_includes result.snapshot.warnings.pluck(:code), :unconfirmed_start
    assert_equal [ older.id ], result.snapshot.obligations.pluck(:id)
    assert_nil result.record
  end

  test "an unavailable FX observation never becomes a zero or a final amount" do
    create_position(Depository.new(subtype: "checking"), "cash", 9000, currency: "USD")
    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal :incomplete, snapshot.status
    assert_nil snapshot.headline_amount
    assert_includes snapshot.warnings.pluck(:code), :missing_fx_rate
  end

  test "loads exact-day FX for a manual metal valuation in a third currency" do
    create_position(OtherAsset.new, "metals", 10_000,
      facts: { "metal" => "gold", "same_asset_not_counted" => "1", "confirmed_value" => "10000", "valuation_currency" => "USD" })
    ExchangeRate.create!(from_currency: "USD", to_currency: "JOD", date: @opening, rate: "0.7")

    snapshot = Zakat::Assessment.new(@user, @opening).call.snapshot
    assert_equal :complete, snapshot.status, snapshot.warnings.inspect
    assert_equal 7000, snapshot.summary[:net]
  end

  test "calendar dates outside the supported range are incomplete before loading daily evidence" do
    create_position(Depository.new(subtype: "checking"), "cash", 9000)
    Zakat::Profile.find_by!(user: @user).update!(history_from: Date.new(1900, 1, 1))
    Zakat::Prices.expects(:new).never

    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal :incomplete, snapshot.status
    assert_nil snapshot.zakat_due
    assert_includes snapshot.warnings.pluck(:code), :unresolved_anniversary
  end

  test "a later personal asset review is not applied to an earlier assessment" do
    account = create_position(Property.new, "property", 9000, facts: trade_facts)
    Zakat::Position.create!(user: @user, account: account, category: "property", ownership_fraction: 1,
      effective_on: @due + 1.day, facts: purposes("resale", "personal"))

    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal 9000, snapshot.assets.sole[:eligible]
    assert_equal BigDecimal("225"), snapshot.zakat_due
  end

  test "requires a duplicate-free manual metal valuation and does not substitute a stale quote" do
    profile = Zakat::Profile.find_by!(user: @user)
    profile.update!(nisab_standard: "gold")
    account = create_position(OtherAsset.new, "metals", 9000, facts: metal_facts("gold", "100", "1"))
    Zakat::MetalQuote.create!(user: @user, metal: "gold", currency: "JOD", priced_on: @opening,
      price_per_gram: 100, source: "Test quote")
    Zakat::Position.find_by!(account: account).update!(facts: metal_facts("gold", "100", "1").except("same_asset_not_counted"))

    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal :incomplete, snapshot.status
    assert_nil snapshot.headline_amount
    assert_equal "stale_gold", snapshot.nisab_groups.sole[:price_status]
    assert_includes snapshot.warnings.pluck(:code), :possible_duplicate_asset
    assert_includes snapshot.warnings.pluck(:code), :missing_nisab
  end

  test "removes only dated confirmed ineligible interest from the owner's cash" do
    account = create_position(Depository.new(subtype: "checking"), "cash", 8000, facts: { "ineligible_cash" => "100" })
    Zakat::Position.insert_all!(@days.drop(1).map do |date|
      { user_id: @user.id, account_id: account.id, category: "cash", ownership_fraction: 1,
        effective_on: date, facts: { "ineligible_cash" => "100" } }
    end)

    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal :complete, snapshot.status
    assert_equal BigDecimal("7900"), snapshot.summary[:net]
    assert_equal BigDecimal("197.5"), snapshot.zakat_due
    assert_equal 8000, account.reload.balance
  end

  test "negative cash balances fail closed with unsupported_balance_sign and preserve negative display value" do
    overdrawn = create_position(Depository.new(subtype: "checking"), "cash", 8000)
    overdrawn.balances.find_by!(date: @due).update!(balance: BigDecimal("-500"), start_cash_balance: BigDecimal("-500"))
    debt = create_position(Loan.new, "debt", 1200, facts: debt_facts)
    Zakat::Position.insert_all!(@days.drop(1).map do |date|
      { user_id: @user.id, account_id: debt.id, category: "debt", ownership_fraction: 1, effective_on: date, facts: debt_facts }
    end)

    result = Zakat::Assessment.new(@user, @due).call
    snapshot = result.snapshot
    assert_equal :incomplete, snapshot.status
    assert_nil snapshot.zakat_due
    assert_nil snapshot.headline_amount
    assert_nil result.record
    assert_includes snapshot.warnings, { code: :unsupported_balance_sign, severity: :blocking, account_id: overdrawn.id, date: @due }
    assert_not_includes snapshot.warnings.pluck(:code), :missing_valuation

    assets = snapshot.assets.index_by { |asset| asset[:id] }
    assert_equal BigDecimal("-500"), assets[overdrawn.id][:value]
    assert_nil assets[overdrawn.id][:eligible]
    assert_equal [ "needs_review" ], assets[overdrawn.id][:statuses]
    assert_equal I18n.t("zakat.warnings.codes.unsupported_balance_sign"), assets[overdrawn.id][:explanation]
    assert_equal BigDecimal("1200"), assets[debt.id][:value]
  end

  private
    def save_assessment
      result = Zakat::Assessment.new(@user, @due).call
      Zakat::AssessmentRecord.create!(result.record.merge(user: @user))
    end

    def create_position(accountable, category, value, facts: {}, currency: "JOD")
      account = Account.create!(name: "#{category}-#{Account.count}", owner: @user, family: @user.family,
        accountable: accountable, currency: currency, balance: value)
      Zakat::Position.create!(user: @user, account: account, category: category, ownership_fraction: 1, effective_on: @opening, facts: facts)
      Sync.create!(syncable: account, status: "completed", completed_at: Time.current)
      Balance.insert_all!(@days.map do |date|
        { account_id: account.id, date: date, balance: value, start_cash_balance: value, currency: currency }
      end)
      account
    end

    def purposes(original, current)
      { "original_purpose" => original, "current_purpose" => current }
    end

    def trade_facts
      purposes("resale", "resale").merge("verified_balance" => "1", "same_asset_not_counted" => "1")
    end

    def metal_facts(metal, weight, purity)
      { "metal" => metal, "weight" => weight, "unit" => "g", "purity" => purity, "same_asset_not_counted" => "1" }
    end

    def debt_facts
      { "debt_principal" => "1000", "policy" => "next_lunar_year", "verified_balance" => "1" }
    end
end
