require "test_helper"

class AccountTypeReviewTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @owner = users(:family_admin)
    @account = Account.create_and_sync({ family: @owner.family, owner: @owner, name: "Rental house",
      currency: "USD", balance: 18000, accountable_type: "OtherAsset" }, opening_balance_date: Date.current - 20)
    @account.entries.create!(entryable: Transaction.new, name: "Maintenance", currency: "USD", amount: 200, date: Date.current - 5)
    result = Account::ReconciliationManager.new(@account).reconcile_balance(balance: 17500, date: Date.current)
    assert result.success?
    perform_enqueued_jobs(only: SyncJob)
    @account.reload
    @review = @account.create_account_type_review!(state: "pending", fingerprint: AccountTypeReview.fingerprint(@account))
  end

  test "conversion keeps entries and historical financial components through a full sync" do
    other = users(:family_member)
    @account.account_shares.find_or_initialize_by(user: other).update!(permission: "read_only")
    transfer = Transfer::Creator.new(family: @owner.family, source_account_id: accounts(:depository).id,
      destination_account_id: @account.id, amount: 100, date: Date.current - 3).create
    @account.sync_later
    perform_enqueued_jobs(only: SyncJob)
    original_transfer_kind = transfer.reload.outflow_transaction.kind
    positions = [ [ @owner, 1 ], [ other, "0.25" ] ].map do |user, fraction|
      Zakat::Position.create!(account: @account, user: user, effective_on: Date.current - 15, category: "inventory",
        ownership_fraction: fraction, facts: { original_purpose: "resale", current_purpose: "resale", verified_balance: "1", same_asset_not_counted: "1" })
    end
    obligation = Zakat::AssessmentRecord.create!(user: @owner, period_started_on: Date.current - 366,
      due_on: Date.current - 1, currency: "USD", amount: 50, rule_set_id: Zakat::HanafiRules::ID,
      breakdown: { account_ids: [ @account.id ] })
    payment = Zakat::Payment.create!(assessment_record: obligation, paid_on: Date.current, amount: 20, request_id: SecureRandom.uuid)
    entries = @account.entries.order(:id).pluck(:id, :date, :amount, :entryable_id)
    balances = dated_balances

    confirm("property")
    assert_equal "Property", @account.reload.accountable_type
    assert_equal "OtherAsset", @account.accountable_type_on(Date.current)
    assert_equal "Property", @account.accountable_type_on(Date.current.tomorrow)
    assert_equal entries, @account.entries.order(:id).pluck(:id, :date, :amount, :entryable_id)
    assert_equal balances, dated_balances
    @account.sync_later
    perform_enqueued_jobs(only: SyncJob)
    assert_equal balances, dated_balances
    assert_equal @account.id, transfer.reload.inflow_transaction.entry.account_id
    assert_equal original_transfer_kind, transfer.outflow_transaction.kind
    assert_equal [ "inventory", "inventory" ], positions.map { |position| position.reload.category }
    assert_equal [ BigDecimal("1"), BigDecimal("0.25") ], positions.map(&:ownership_fraction)
    assert_equal 50, obligation.reload.amount
    assert_equal 20, payment.reload.amount
    assert_equal "read_only", @account.account_shares.find_by!(user: other).permission
  end

  test "a failure after creating a target rolls back the pointer and target" do
    OtherAsset.any_instance.expects(:destroy!).raises(ActiveRecord::RecordNotDestroyed)
    assert_no_difference("Vehicle.count") do
      assert_raises(ActiveRecord::RecordNotDestroyed) { confirm("vehicle") }
    end
    assert_equal "OtherAsset", @account.reload.accountable_type
    assert_equal "pending", @review.reload.state
  end

  test "suggestions are reused, failed safely when stale and never convert" do
    expected = @review.fingerprint
    actor = @owner
    AccountTypeSuggestion.expects(:call).twice.returns(
      { decision: "suggest_change", target: "property", reason: "Rental property", question: nil },
      nil
    )
    2.times { @review.request_suggestion!(actor: actor, expected: expected, locale: :en, description: "") }
    assert_equal "suggested", @review.reload.state
    assert_equal "OtherAsset", @account.reload.accountable_type
    @account.update!(name: "House")
    assert_raises(AccountTypeReview::Stale) do
      @review.request_suggestion!(actor: actor, expected: expected, locale: :en, description: "")
    end
    @review.request_suggestion!(actor: actor, expected: AccountTypeReview.fingerprint(@account), locale: :en, description: "")
    assert_equal "failed", @review.reload.state
    assert_equal "OtherAsset", @account.reload.accountable_type
  end

  test "live Zakat replay preserves the original facts through conversion and takes new facts on their own date" do
    owner = users(:empty)
    opening = Date.new(2025, 6, 26)
    due = Date.new(2026, 6, 16)
    next_day = due + 1
    travel_to due do
      account = Account.create_and_sync({ family: owner.family, owner: owner, name: "House held for sale",
        currency: "JOD", balance: 8000, accountable_type: "OtherAsset" }, opening_balance_date: opening)
      reconcile = Account::ReconciliationManager.new(account).reconcile_balance(balance: 8000, date: due)
      assert reconcile.success?
      perform_enqueued_jobs(only: SyncJob)
      Zakat::Profile.create!(user: owner, currency: "JOD", nisab_standard: "palestinian", history_from: opening, confirmed_start: true)
      Zakat::Position.create!(user: owner, account: account, effective_on: opening, category: "inventory", ownership_fraction: 1,
        facts: { original_purpose: "resale", current_purpose: "resale", same_asset_not_counted: "1", verified_balance: "1" })
      original = Zakat::Assessment.new(owner, due).call
      assert_equal 200, original.snapshot.zakat_due, original.snapshot.warnings.inspect
      saved = Zakat::AssessmentRecord.create!(original.record.merge(user: owner))
      AccountTypeReview.confirm(account: account, actor: owner, expected: AccountTypeReview.fingerprint(account),
        choice: "property", confirmation_id: SecureRandom.uuid)
      assert_equal 200, Zakat::Assessment.new(owner, due).call.snapshot.zakat_due
      @converted_account, @saved_assessment = account, saved
    end

    travel_to next_day do
      account = @converted_account.reload
      Zakat::Position.create!(user: owner, account: account, effective_on: next_day, category: "property", ownership_fraction: 1,
        facts: { original_purpose: "personal", current_purpose: "personal" })
      snapshot = Zakat::Assessment.new(owner, next_day).call.snapshot
      assert_equal "exempt", snapshot.assets.sole[:statuses].sole
      assert_equal 200, @saved_assessment.reload.amount
      assert_equal 200, Zakat::Assessment.new(owner, due).call.snapshot.zakat_due
    end
  end

  private
    def confirm(choice)
      AccountTypeReview.confirm(account: @account, actor: @owner, expected: @review.fingerprint, choice: choice, confirmation_id: SecureRandom.uuid)
    end

    def dated_balances
      @account.balances.order(:date, :currency).pluck(:date, :currency, :end_balance, :end_cash_balance, :end_non_cash_balance)
    end
end
