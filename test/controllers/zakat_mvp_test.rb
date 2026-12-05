require "test_helper"

class ZakatMvpTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Date.new(2027, 7, 1)
    @user = users(:empty)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    @user.family.update!(auto_sync_on_login: false)
    @opening = Date.new(2025, 6, 26)
    @anniversary = Date.new(2026, 6, 16)
    [ @opening, @anniversary ].each do |date|
      Zakat::MetalQuote.create!(user: @user, metal: "gold", priced_on: date, price_per_gram: 70, source: "Test quote", currency: "JOD")
    end
    sign_in @user
  end

  test "configures a combined assessment, persists it once and records a partial payment once" do
    create_cash("Checking", 8000, "0.5")
    create_cash("Savings", 3000, "1")

    get zakat_path
    assert_response :success
    assert_select "main", text: /Set the assessment dates and policies/

    patch save_profile_zakat_path, params: { zakat_profile: {
      history_from: @opening, currency: "JOD", confirmed_start: true
    } }
    assert_response :see_other

    snapshot = Zakat::Snapshot.for_viewer(@user, assessment_date: @anniversary)
    assert_equal :complete, snapshot.status, snapshot.warnings.inspect
    assert_equal BigDecimal("175"), snapshot.zakat_due
    assert_equal BigDecimal("7000"), snapshot.summary[:net]

    get zakat_path(valuation_date: @anniversary)
    assert_response :success
    assert_select "[data-testid='zakat-outstanding']", text: /175/
    assert_select "button", text: "Save assessment"
    assert_select "#zakat-breakdown", text: /Checking.*Savings/m
    get zakat_path(tab: "assets", asset: @user.accessible_accounts.find_by!(name: "Checking").id, valuation_date: @anniversary)
    assert_response :success
    assert_select "button", text: "Save account review"
    get zakat_path(panel: "settings")
    assert_response :success
    assert_select "button", text: "Save assessment settings"

    assert_difference("Zakat::AssessmentRecord.count", 1) do
      2.times do
        post save_assessment_zakat_path(valuation_date: @anniversary)
        assert_response :see_other
      end
    end
    record = Zakat::AssessmentRecord.find_by!(user: @user, due_on: @anniversary)
    assert_equal 175, record.amount

    get payment_zakat_path(obligation_id: record.id), headers: { "Turbo-Frame" => "modal" }
    assert_response :success
    assert_select "button[type='submit']:not([disabled])", text: "Record payment"
    token = SecureRandom.uuid
    assert_difference("Zakat::Payment.count", 1) do
      2.times do
        post record_payment_zakat_path, params: {
          zakat_payment: { obligation_id: record.id, request_id: token, amount: "50", paid_on: @anniversary }
        }
        assert_response :see_other
      end
    end
    snapshot = Zakat::Snapshot.for_viewer(@user, assessment_date: @anniversary)
    assert_equal BigDecimal("125"), snapshot.outstanding_total

    assert_no_difference("Zakat::Payment.count") do
      post record_payment_zakat_path, params: {
        zakat_payment: { obligation_id: record.id, request_id: SecureRandom.uuid, amount: "175", paid_on: @anniversary }
      }
      assert_response :unprocessable_entity
    end
  end

  test "rejects account position writes for another family" do
    assert_no_difference("Zakat::Position.count") do
      patch save_position_zakat_path, params: {
        zakat_position: { account_id: accounts(:depository).id, category: "cash", effective_on: @opening, ownership_fraction: "1" }
      }
      assert_response :not_found
    end
  end

  test "G17 H-PAY-1 other users cannot pay or replace an obligation" do
    record = Zakat::AssessmentRecord.create!(user: users(:family_admin), due_on: @anniversary, period_started_on: @opening,
      currency: "JOD", amount: 250, rule_set_id: Zakat::HanafiRules::ID)
    assert_no_difference("Zakat::AssessmentRecord.count") do
      post recalculate_assessment_zakat_path(obligation_id: record.id)
      assert_response :not_found
    end
    assert_no_difference("Zakat::Payment.count") do
      post record_payment_zakat_path, params: { zakat_payment: { obligation_id: record.id, amount: 1 } }
      assert_response :not_found
    end
  end

  test "saved history groups revoked contributions without disclosing names or IDs" do
    accounts = [ accounts(:depository), accounts(:credit_card) ]
    record = Zakat::AssessmentRecord.create!(user: @user, period_started_on: @opening, due_on: @anniversary,
      currency: "JOD", amount: 250, rule_set_id: Zakat::HanafiRules::ID,
      breakdown: { account_ids: accounts.map(&:id), contributions: accounts.map { |account| { asset_id: account.id, included: "5000" } } })
    snapshot = Zakat::Assessment.new(@user, @anniversary).call.snapshot
    assert_equal record.id, snapshot.obligations.sole[:id]
    assert_equal 10_000, snapshot.obligations.sole[:contributions].sole[:included]
    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_select "main", text: /An account you no longer have access to/
    accounts.each do |account|
      assert_not_includes response.body, account.id
      assert_select "main", text: /#{Regexp.escape(account.name)}/, count: 0
    end
  end

  test "G20 recalculation versions a changed obligation and moves its payments" do
    account = Account.create_and_sync({ family: @user.family, owner: @user, name: "Checking",
      currency: "JOD", balance: 10_000, accountable_type: "Depository" }, opening_balance_date: @opening)
    perform_enqueued_jobs(only: SyncJob)
    Zakat::Position.create!(account: account, user: @user, effective_on: @opening, category: "cash", ownership_fraction: 1)
    Zakat::Profile.create!(user: @user, confirmed_start: true, history_from: @opening, currency: "JOD")
    post save_assessment_zakat_path(valuation_date: @anniversary)
    assert_response :see_other
    record = Zakat::AssessmentRecord.active.find_by!(user: @user)
    payment = Zakat::Payment.create!(assessment_record: record, amount: 50, paid_on: @anniversary, request_id: SecureRandom.uuid)
    assert_equal 250, record.amount
    post transactions_path, params: { entry: { account_id: account.id, date: Date.new(2026, 6, 1),
      amount: "2000", currency: "JOD", nature: "outflow", name: "Backdated expense", entryable_type: "Transaction",
      entryable_attributes: { kind: "standard" } } }
    assert_redirected_to account_path(account)
    perform_enqueued_jobs(only: SyncJob)
    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_select "main", text: /Records changed since saved.*250.*200/m
    post recalculate_assessment_zakat_path(obligation_id: record.id)
    assert_response :see_other
    replacement = Zakat::AssessmentRecord.active.find_by!(user: @user)
    assert_equal 200, replacement.amount
    assert_equal replacement.id, record.reload.superseded_by_id
    assert_equal replacement.id, payment.reload.zakat_assessment_id
    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_select "main", text: /Previous version/
    assert_select "main", text: /Records changed since saved/, count: 0
  end

  private
    def create_cash(name, balance, fraction)
      account = Account.create!(family: @user.family, owner: @user, name: name, currency: "JOD", balance: balance,
        accountable: Depository.new(subtype: "checking"))
      Sync.create!(syncable: account, status: "completed", completed_at: Time.current)
      Balance.insert_all!((@opening..@anniversary).map do |date|
        { account_id: account.id, currency: "JOD", date: date, balance: balance, start_cash_balance: balance }
      end)
      patch save_position_zakat_path, params: {
        zakat_position: { account_id: account.id, category: "cash", effective_on: @opening, ownership_fraction: fraction }
      }
      assert_response :see_other
      account
    end
end
