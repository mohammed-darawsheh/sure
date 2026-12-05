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
    @today = Date.current
    @opening = @today - 5.days
    @account = Account.create_and_sync({
      family: @family, owner: @user, name: "Cash history", currency: "USD",
      balance: 100, accountable_type: "Depository"
    }, opening_balance_date: @opening)
    @profile = Zakat::Profile.create!(user: @user, currency: "USD", history_from: @opening, confirmed_start: true)
    Zakat::MetalQuote.create!(user: @user, currency: "USD", metal: "gold", priced_on: @opening, price_per_gram: 1, source: "Test quote")
    Zakat::Position.create!(user: @user, account: @account, effective_on: @opening, category: "cash", ownership_fraction: 1)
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
    incremental = snapshot.summary
    @account.sync_later
    finish_sync
    assert_equal incremental, snapshot.summary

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
    @profile.update!(currency: "CAD")
    assert_equal BigDecimal("162.5"), snapshot(day).assets.sole[:eligible]
    assert_equal BigDecimal("193.5"), snapshot.assets.sole[:eligible]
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

  test "failed and stale runs disclose potentially outdated balances until rebuilt" do
    expense("Unprocessed expense", @opening + 1.day, "8")
    run = @account.syncs.ordered.first
    run.start!
    run.fail!
    assert_includes snapshot.warnings.pluck(:code), :balances_may_be_outdated

    retry_run = @account.sync_later
    retry_run.mark_stale!
    assert_includes snapshot.warnings.pluck(:code), :balances_may_be_outdated

    @account.sync_later
    finish_sync
    assert_points(@opening => 100, @today => 91)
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

  test "ownership edits change the live result without exposing account history" do
    @user.update!(preferences: @user.preferences.merge("preview_features_enabled" => true))
    patch save_position_zakat_path, params: { zakat_position: { account_id: @account.id, category: "cash", effective_on: @opening, ownership_fraction: "0.25" } }
    assert_response :see_other
    assert_equal BigDecimal("24.75"), snapshot.assets.sole[:eligible]
    assert_equal 99, @account.reload.balance
    assert_not_includes Zakat::Assessment.new(users(:family_member), @today).call.snapshot.assets.pluck(:id), @account.id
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
      assert_equal :pending_sync, snapshot.status
      # A family job enqueues its account child while executing. Drain both
      # generations using the real sync jobs.
      perform_enqueued_jobs(only: SyncJob)
      perform_enqueued_jobs(only: SyncJob)
      latest = @account.syncs.ordered.first
      assert_predicate latest, :completed?, latest.error
    end

    def snapshot(date = @today)
      Zakat::Assessment.new(@user, date).call.snapshot
    end

    def assert_points(expected)
      expected.each do |date, amount|
        result = snapshot(date)
        assert_includes %i[complete estimated], result.status, result.warnings.inspect
        assert_equal amount, result.assets.sole[:eligible], date.iso8601
      end
      assert_equal expected.fetch(@today), @account.reload.balance
    end
end
