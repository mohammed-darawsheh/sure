require "test_helper"

class ZakatRecalculationTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @user = users(:empty)
    # A family import also syncs provider items. Keep this cash-only scenario isolated.
    @family = Family.create!(name: "Cash history", currency: "USD", auto_sync_on_login: false)
    @family.start_trial_subscription!
    @user.update!(family: @family)
    sign_in @user
    @today = Time.current.in_time_zone(@family.resolved_time_zone).to_date
    @opening = @today - 5.days
    @account = Account.create_and_sync({
      family: @family, owner: @user, name: "Cash history", currency: "USD",
      balance: 100, accountable_type: "Depository"
    }, opening_balance_date: @opening)
    @setting = @user.zakat_account_settings.create!(account: @account, included: true, category: "cash")
    Zakat::Profile.create!(user: @user, currency: "USD", nisab_standard: "gold", history_from: @opening, confirmed_start: true)
    Zakat::Position.create!(user: @user, account: @account, category: "cash", ownership_fraction: 1, effective_on: @opening)
    [ @opening, @today ].each do |date|
      Zakat::MetalQuote.create!(user: @user, metal: "gold", priced_on: date, currency: "USD", price_per_gram: 1, source: "Synthetic test quote")
    end
    # A real current-day expense keeps today within the materialized range.
    expense("Today's expense", @today, "1")
    finish_sync
    assert_points(@opening => 100, @today => 99)
  end

  test "backdated create, amount edit, date move and delete restate cash exactly once" do
    early = @opening + 1.day
    later = @opening + 3.days
    entry = expense("Backdated expense", later, "10")
    finish_sync
    assert_points(early => 100, later => 90, @today => 89)

    patch transaction_path(entry), params: { entry: { amount: "20" } }
    assert_response :redirect
    finish_sync
    assert_points(early => 100, later => 80, @today => 79)

    patch transaction_path(entry), params: { entry: { date: early } }
    assert_response :redirect
    finish_sync
    assert_points(early => 80, later => 80, @today => 79)

    patch transaction_path(entry), params: { entry: { date: later } }
    assert_response :redirect
    finish_sync
    assert_points(early => 100, later => 80, @today => 79)
    incremental = payload
    @account.sync_later
    finish_sync
    assert_equal incremental, payload

    delete transaction_path(entry)
    assert_response :redirect
    assert_not Entry.exists?(entry.id)
    finish_sync
    assert_points(early => 100, later => 100, @today => 99)
  end

  test "historical reconciliation edits preserve earlier observations and dated reporting quotes" do
    day = @opening + 2.days
    post valuations_path, params: { entry: { account_id: @account.id, date: day, amount: "140" } }
    assert_response :redirect
    finish_sync
    assert_points(@opening => 100, day => 140, @today => 139)

    entry = @account.entries.valuations.find_by!(date: day)
    patch valuation_path(entry), params: { entry: { date: day, amount: "130" } }
    assert_response :redirect
    finish_sync
    assert_points(@opening => 100, day => 130, @today => 129)

    [ [ day, "1.25" ], [ @today, "1.5" ] ].each do |date, rate|
      ExchangeRate.find_or_initialize_by(from_currency: "USD", to_currency: "CAD", date: date).update!(rate: rate)
    end
    converted = observations(payload(currency: "CAD"))
    assert_equal BigDecimal("162.5"), converted.fetch(day)
    assert_equal BigDecimal("193.5"), converted.fetch(@today)
  end

  test "publishing and reverting a historical transaction import rebuild the family's selected account" do
    day = @opening + 2.days
    import = @family.imports.create!(type: "TransactionImport", account: @account,
      date_format: "%Y-%m-%d", amount_type_strategy: "signed_amount", signage_convention: "inflows_negative")
    import.rows.create!(date: day.iso8601, amount: "7", name: "Imported expense", currency: "USD", source_row_number: 1)
    import.publish
    assert_predicate import.reload, :complete?, import.error
    assert_equal 1, import.entries.count
    finish_import_sync
    assert_points(@opening => 100, day => 93, @today => 92)

    import.revert
    assert_predicate import.reload, :pending?, import.error
    assert_empty import.entries
    finish_import_sync
    assert_points(@opening => 100, day => 100, @today => 99)
  end

  test "same-day transfers conserve owned cash and cross-date transfers require review" do
    savings = Account.create_and_sync({
      family: @family, owner: @user, name: "Transfer destination", currency: "USD",
      balance: 25, accountable_type: "Depository"
    }, opening_balance_date: @opening)
    Zakat::Position.create!(user: @user, account: savings, category: "cash", ownership_fraction: 1, effective_on: @opening)
    outflow = expense("Transfer out", @today, "10")
    inflow = savings.entries.create!(name: "Transfer in", amount: -10, currency: "USD", date: @today, entryable: Transaction.new)
    inflow.sync_account_later
    Transfer.create!(outflow_transaction: outflow.transaction, inflow_transaction: inflow.transaction, status: "confirmed")
    finish_sync

    assert_equal 89, @account.balances.find_by!(date: @today, currency: "USD").end_cash_balance
    assert_equal 35, savings.balances.find_by!(date: @today, currency: "USD").end_cash_balance
    snapshot = Zakat::Snapshot.for_viewer(@user, assessment_date: @today)
    assert_equal :complete, snapshot.status, snapshot.warnings.inspect
    assert_equal 124, snapshot.summary[:net]

    patch transaction_path(inflow), params: { entry: { date: @today - 1.day } }
    assert_response :redirect
    perform_enqueued_jobs(only: SyncJob)
    snapshot = Zakat::Snapshot.for_viewer(@user, assessment_date: @today)
    assert_equal :incomplete, snapshot.status
    assert_includes snapshot.warnings.pluck(:code), :transfer_timing
    assert_nil snapshot.headline_amount
  end

  test "failed and stale runs withhold the old history until a successful rebuild" do
    expense("Unprocessed expense", @opening + 1.day, "8")
    run = @account.syncs.ordered.first
    run.start!
    run.fail!
    error = assert_raises(Zakat::FinancialData::Unavailable) { payload }
    assert_equal :unverified_sync, error.reason

    retry_run = @account.sync_later
    retry_run.mark_stale!
    error = assert_raises(Zakat::FinancialData::Unavailable) { payload }
    assert_equal :unverified_sync, error.reason

    @account.sync_later
    finish_sync
    assert_points(@opening => 100, @today => 91)
  end

  test "note-only and no-op edits preserve freshness without hiding a subsequent financial edit" do
    entry = expense("Expense with notes", @opening + 1.day, "8")
    finish_sync
    assert_points(@today => 91)

    travel 2.seconds do
      assert_no_difference(-> { @account.syncs.count }) do
        patch transaction_path(entry), params: { entry: { notes: "Receipt filed" } }
        assert_response :redirect
        patch transaction_path(entry), params: { entry: { notes: "Receipt filed" } }
        assert_response :redirect
      end
      assert_equal "Receipt filed", entry.reload.notes
      assert_points(@today => 91)
    end

    travel 4.seconds do
      entry.update!(amount: 9)
      error = assert_raises(Zakat::FinancialData::Unavailable) { payload }
      assert_equal :unverified_sync, error.reason
      entry.sync_account_later
      finish_sync
      assert_points(@today => 90)
    end
  end

  test "deletion after a worker materializes requires a later full rebuild" do
    entry = expense("Concurrent expense", @opening + 1.day, "8")
    finish_sync
    assert_points(@opening => 100, @today => 91)

    # Pause the real worker lifecycle after it writes the pre-deletion balance.
    running = @account.sync_later
    running.start!
    @account.perform_sync(running)
    delete transaction_path(entry)
    assert_response :redirect
    successor = @account.syncs.ordered.first!
    assert_not_equal running.id, successor.id
    assert_predicate successor, :pending?
    assert_nil successor.window_start_date
    assert_nil successor.window_end_date

    running.finalize_if_all_children_finalized
    assert_predicate running.reload, :completed?
    assert_equal 91, @account.reload.balance
    finish_sync
    assert_points(@opening => 100, @today => 99)
  end

  test "editing after a worker materializes requests a successor rebuild" do
    entry = expense("Expense during sync", @opening + 1.day, "8")
    finish_sync
    running = @account.sync_later
    running.start!
    @account.perform_sync(running)

    patch transaction_path(entry), params: { entry: { amount: "12" } }
    assert_response :redirect
    assert_predicate running.reload, :full_resync_requested?
    running.finalize_if_all_children_finalized

    successor = @account.syncs.ordered.first!
    assert_not_equal running.id, successor.id
    assert_predicate successor, :pending?
    assert_nil successor.window_start_date
    finish_sync
    assert_points(@opening => 100, @today => 87)
  end

  test "bulk deletion reuses a pending full rebuild and counts both deletions once" do
    first = expense("Bulk expense one", @opening + 1.day, "3")
    second = expense("Bulk expense two", @opening + 2.days, "4")
    finish_sync
    assert_points(@opening => 100, @today => 92)
    assert_difference(-> { @account.syncs.count }, 1) do
      post transactions_bulk_deletion_path, params: { bulk_delete: { entry_ids: [ first.id, second.id ] } }
    end
    assert_response :redirect
    finish_sync
    assert_points(@opening => 100, @today => 99)
  end

  test "settings edits change selection and ownership without changing cash or exposing the account" do
    [ @user, users(:family_member) ].each { |user| user.update!(preferences: user.preferences.merge("preview_features_enabled" => true)) }
    patch zakat_path, params: { zakat_account_setting: { account_id: @account.id, ownership_fraction: "0.25" } }
    assert_response :see_other
    assert_equal "0.25", payload[:accounts].sole[:ownership_fraction]
    assert_points(@today => 99)
    assert_empty payload(user: users(:family_member))[:accounts]

    patch zakat_path, params: { zakat_account_setting: { account_id: @account.id, included: false } }
    assert_response :see_other
    assert_empty payload[:accounts]
  end

  private
    def expense(name, date, amount)
      post transactions_path, params: {
        entry: { account_id: @account.id, date: date, amount: amount, currency: "USD",
                 nature: "outflow", name: name, entryable_type: "Transaction", entryable_attributes: { kind: "standard" } }
      }
      assert_redirected_to account_path(@account)
      @account.entries.find_by!(name: name)
    end

    def finish_import_sync
      parent = @family.syncs.ordered.first!
      assert_predicate parent, :pending?
      finish_sync
      child = @account.syncs.ordered.first!
      assert_equal parent.id, child.parent_id
      assert_predicate parent.reload, :completed?
      assert_not_nil child.completed_at
      assert_not_nil parent.completed_at
    end

    def finish_sync
      error = assert_raises(Zakat::FinancialData::Unavailable) { payload }
      assert_equal :pending_sync, error.reason
      # A family job enqueues its account child while executing. Drain both
      # generations using the real sync jobs.
      perform_enqueued_jobs(only: SyncJob)
      perform_enqueued_jobs(only: SyncJob)
      latest = @account.syncs.ordered.first
      assert_predicate latest, :completed?, latest.error
    end

    def payload(user: @user, currency: "USD")
      Zakat::FinancialData.call(user: user, history_from: @opening, valuation_date: @today,
        currency: currency, rule_set_id: "integration_cash")
    end

    def observations(input)
      account = input.fetch(:accounts).sole
      assert_equal @account.id, account.fetch(:account_id)
      values = account.fetch(:valuations)
      dates = values.pluck(:date)
      assert_equal dates.uniq.sort, dates
      values.to_h { |row| [ Date.iso8601(row.fetch(:date)), BigDecimal(row.fetch(:amount)) ] }
    end

    def assert_points(expected)
      input = payload
      assert_empty input.fetch(:data_issues)
      actual = observations(input)
      expected.each { |date, amount| assert_equal amount, actual.fetch(date), date.iso8601 }
      assert_equal expected.fetch(@today), @account.reload.balance
      snapshot = Zakat::Snapshot.for_viewer(@user, assessment_date: @today)
      assert_equal :complete, snapshot.status, snapshot.warnings.inspect
      assert_equal expected.fetch(@today), snapshot.summary.fetch(:net)
    end
end
