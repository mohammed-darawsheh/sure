require "test_helper"

class Zakat::AssessmentTest < ActiveSupport::TestCase
  setup do
    travel_to Date.new(2027, 7, 1)
    @user = users(:empty)
    @opening = Date.new(2025, 6, 26)
    @due = Date.new(2026, 6, 16)
    @days = (@opening..@due).to_a
    Zakat::Profile.create!(user: @user, currency: "JOD", nisab_standard: "gold", history_from: @opening,
      confirmed_start: true, metal_policy: "pure_content", debt_policy: "next_lunar_year")
    [ @opening, @due - 1, @due ].each do |date|
      Zakat::MetalQuote.create!(user: @user, metal: "gold", priced_on: date, price_per_gram: 70, source: "Test quote", currency: "JOD")
    end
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
    Zakat::MetalQuote.where(user: @user).delete_all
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
    assert_equal 8500, result.record[:breakdown].fetch(:nisab)
  end

  test "shows an upcoming estimate separately from what is due today" do
    create_position(Depository.new(subtype: "checking"), "cash", 9000)
    snapshot = Zakat::Assessment.new(@user, @due - 1.day).call.snapshot

    assert_equal 0, snapshot.zakat_due
    assert_equal @due, snapshot.upcoming[:date]
    assert_equal BigDecimal("225"), snapshot.upcoming[:amount]
  end

  test "an unavailable FX observation never becomes a zero or a final amount" do
    create_position(Depository.new(subtype: "checking"), "cash", 9000, currency: "USD")
    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal :incomplete, snapshot.status
    assert_nil snapshot.headline_amount
    assert_includes snapshot.warnings.pluck(:code), :missing_fx_rate
  end

  test "a later personal asset review is not applied to an earlier assessment" do
    account = create_position(Property.new, "property", 9000, facts: trade_facts)
    Zakat::Position.create!(user: @user, account: account, category: "property", ownership_fraction: 1,
      effective_on: @due + 1.day, facts: purposes("resale", "personal"))

    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal 9000, snapshot.assets.sole[:eligible]
    assert_equal BigDecimal("225"), snapshot.zakat_due
  end

  test "withholds the result when the gold quote is older than thirty days" do
    profile = Zakat::Profile.find_by!(user: @user)
    profile.update!(nisab_standard: "gold")
    account = create_position(OtherAsset.new, "metals", 9000, facts: metal_facts("gold", "100", "1"))
    Zakat::MetalQuote.where(user: @user).delete_all
    Zakat::MetalQuote.create!(user: @user, metal: "gold", currency: "JOD", priced_on: @opening,
      price_per_gram: 100, source: "Test quote")
    Zakat::Position.find_by!(account: account).update!(facts: metal_facts("gold", "100", "1").except("same_asset_not_counted"))

    snapshot = Zakat::Assessment.new(@user, @due).call.snapshot
    assert_equal :incomplete, snapshot.status
    assert_nil snapshot.headline_amount
    assert_equal "unavailable_gold", snapshot.nisab_groups.sole[:price_status]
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

  private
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
