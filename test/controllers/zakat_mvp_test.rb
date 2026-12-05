require "test_helper"

class ZakatMvpTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:empty)
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    @user.family.update!(auto_sync_on_login: false)
    @opening = Date.new(2025, 6, 26)
    @anniversary = Date.new(2026, 6, 16)
    sign_in @user
  end

  test "invalid account review keeps the form and its errors visible" do
    account = Account.create!(family: @user.family, owner: @user, name: "Review test", currency: "JOD", balance: 100,
      accountable: Depository.new(subtype: "checking"))

    patch save_position_zakat_path(valuation_date: @anniversary), params: {
      zakat_position: { account_id: account.id, effective_on: @opening, category: "cash", ownership_fraction: "2" }
    }

    assert_response :unprocessable_entity
    assert_select "details#asset-#{account.id}[open]" do
      assert_select "button", text: "Save account review"
    end
  end

  test "configures a combined assessment, persists it once and records a partial payment once" do
    create_cash("Checking", 8000, "0.5")
    create_cash("Savings", 3000, "1")

    get zakat_path
    assert_response :success
    assert_select "main", text: /Set the assessment dates and policies/

    patch save_profile_zakat_path, params: { zakat_profile: {
      history_from: @opening, nisab_standard: "palestinian", currency: "JOD", confirmed_start: true
    } }
    assert_response :see_other

    snapshot = Zakat::Snapshot.for_viewer(@user, assessment_date: @anniversary)
    assert_equal :complete, snapshot.status, snapshot.warnings.inspect
    assert_equal BigDecimal("175"), snapshot.zakat_due
    assert_equal BigDecimal("7000"), snapshot.summary[:net]

    get zakat_path(valuation_date: @anniversary)
    assert_response :success
    assert_select "[data-testid='zakat-outstanding']", text: "175.000 JOD"
    assert_select "main", text: /Hawl ending #{Regexp.escape(I18n.l(@anniversary, format: :long))}/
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

  test "a changed calculation cannot silently replace a paid assessment or report an unchanged save" do
    account = create_cash("Checking", 10000, "1")
    patch save_profile_zakat_path, params: { zakat_profile: {
      history_from: @opening, nisab_standard: "palestinian", currency: "JOD", confirmed_start: true
    } }
    assert_response :see_other
    post save_assessment_zakat_path(valuation_date: @anniversary)
    assert_response :see_other
    record = Zakat::AssessmentRecord.find_by!(user: @user, due_on: @anniversary)
    assert_equal 250, record.amount
    post record_payment_zakat_path, params: { zakat_payment: {
      obligation_id: record.id, request_id: SecureRandom.uuid, amount: "225", paid_on: @anniversary
    } }
    assert_response :see_other
    original = record.reload.attributes
    payment = Zakat::Payment.find_by!(zakat_assessment_id: record.id)
    original_payment = payment.attributes

    patch save_position_zakat_path, params: { zakat_position: {
      account_id: account.id, category: "cash", effective_on: @opening, ownership_fraction: "0.80"
    } }
    assert_response :see_other
    assert_equal BigDecimal("200"), Zakat::Assessment.new(@user, @anniversary).call.record.fetch(:amount)
    assert_no_difference([ "Zakat::AssessmentRecord.count", "Zakat::Payment.count" ]) do
      post save_assessment_zakat_path(valuation_date: @anniversary)
      assert_response :conflict
    end
    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_response :success
    assert_select "p", text: /Saved assessment: .*250.*Recalculated assessment: .*200.*Payments remain/m
    assert_equal original, record.reload.attributes
    assert_equal original_payment, payment.reload.attributes
  end

  test "rejects account position writes for another family" do
    assert_no_difference("Zakat::Position.count") do
      patch save_position_zakat_path, params: {
        zakat_position: { account_id: accounts(:depository).id, category: "cash", effective_on: @opening, ownership_fraction: "1" }
      }
      assert_response :not_found
    end
  end

  test "zero and unverifiable recalculations cannot be saved over an earlier assessment" do
    account = create_cash("Checking", 9000, "1")
    Zakat::Profile.create!(user: @user, currency: "JOD", nisab_standard: "palestinian", history_from: @opening, confirmed_start: true)
    post save_assessment_zakat_path(valuation_date: @anniversary)
    assert_response :see_other
    saved = Zakat::AssessmentRecord.find_by!(user: @user, due_on: @anniversary)
    valuation = account.balances.find_by!(date: @anniversary, currency: "JOD")

    valuation.update!(balance: 0, start_cash_balance: 0)
    assert_no_difference("Zakat::AssessmentRecord.count") do
      post save_assessment_zakat_path(valuation_date: @anniversary)
      assert_response :conflict
    end
    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_select "p", text: /Recalculated assessment: .*0[.,]000/

    valuation.destroy!
    assert_no_difference("Zakat::AssessmentRecord.count") do
      post save_assessment_zakat_path(valuation_date: @anniversary)
      assert_response :conflict
    end
    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_select "p", text: /Current evidence cannot verify this cycle/
    assert_equal 225, saved.reload.amount
  end

  test "an earlier assessment date cannot hide an overlapping saved cycle from protection" do
    account = create_cash("Checking", 9000, "1")
    profile = Zakat::Profile.create!(user: @user, currency: "JOD", nisab_standard: "palestinian", history_from: @opening, confirmed_start: true)
    post save_assessment_zakat_path(valuation_date: @anniversary)
    assert_response :see_other
    saved = Zakat::AssessmentRecord.find_by!(user: @user, due_on: @anniversary)

    earlier_opening = @opening - 1.day
    earlier_due = Zakat::UmmAlQura.anniversary(earlier_opening)
    assert_operator earlier_due, :<, @anniversary
    profile.update!(history_from: earlier_opening)
    position = Zakat::Position.find_by!(account: account, user: @user)
    position.update!(effective_on: earlier_opening)
    account.balances.create!(date: earlier_opening, balance: 9000, start_cash_balance: 9000, currency: "JOD")

    assert_no_difference("Zakat::AssessmentRecord.count") do
      post save_assessment_zakat_path(valuation_date: earlier_due)
      assert_response :conflict
    end
    assert_equal @anniversary, saved.reload.due_on
  end

  test "saving an account review preserves the selected historical assessment" do
    create_cash("Checking", 8000, "1")
    account = @user.accessible_accounts.find_by!(name: "Checking")

    patch save_position_zakat_path(valuation_date: @anniversary), params: { zakat_position: {
      account_id: account.id, category: "cash", effective_on: @opening, ownership_fraction: "0.5"
    } }

    assert_redirected_to zakat_path(tab: "assets", asset: account.id, valuation_date: @anniversary)
    assert_equal BigDecimal("0.5"), Zakat::Position.find_by!(account: account, user: @user).ownership_fraction
  end

  test "an opted-in guest cannot write assessment settings" do
    guest = family_guest
    guest.update!(preferences: guest.preferences.merge("preview_features_enabled" => true))
    sign_in guest

    assert_no_difference("Zakat::Profile.count") do
      patch save_profile_zakat_path, params: { zakat_profile: {
        currency: "JOD", nisab_standard: "palestinian", history_from: @opening
      } }
      assert_redirected_to accounts_path
    end
  end

  test "a family member cannot record a payment against another user's assessment" do
    owner = users(:family_admin)
    member = users(:family_member)
    member.update!(preferences: member.preferences.merge("preview_features_enabled" => true))
    record = Zakat::AssessmentRecord.create!(user: owner, amount: 175, currency: "JOD", rule_set_id: Zakat::HanafiRules::ID,
      period_started_on: @opening, due_on: @anniversary, breakdown: { account_ids: [ accounts(:depository).id ] })
    sign_in member

    assert_no_difference("Zakat::Payment.count") do
      post record_payment_zakat_path, params: { zakat_payment: {
        obligation_id: record.id, request_id: SecureRandom.uuid, amount: "50", paid_on: @anniversary
      } }
      assert_response :not_found
      assert_empty response.body
    end
  end

  test "revoking a shared account hides previously saved assessments and blocks payment recording" do
    member = users(:family_member)
    member.update!(preferences: member.preferences.merge("preview_features_enabled" => true))
    member.family.update!(auto_sync_on_login: false)
    shared_account = accounts(:depository)
    record = Zakat::AssessmentRecord.create!(user: member, amount: 175, currency: "JOD", rule_set_id: Zakat::HanafiRules::ID,
      period_started_on: @opening, due_on: @anniversary, breakdown: { account_ids: [ shared_account.id ] })
    sign_in member

    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_response :success
    assert_select "details#zakat-obligation-#{record.id}"

    account_shares(:depository_shared_with_member).destroy!

    get zakat_path(tab: "payments", valuation_date: @anniversary)
    assert_response :success
    assert_select "details#zakat-obligation-#{record.id}", count: 0

    assert_no_difference("Zakat::Payment.count") do
      post record_payment_zakat_path, params: { zakat_payment: {
        obligation_id: record.id, request_id: SecureRandom.uuid, amount: "50", paid_on: @anniversary
      } }
      assert_response :not_found
      assert_empty response.body
    end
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
