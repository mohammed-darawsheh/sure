require "application_system_test_case"

class ZakatHanafiWorkflowTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  test "reviews an account in Sure and sees an engine calculation" do
    user = users(:empty)
    user.update!(preferences: user.preferences.merge("preview_features_enabled" => true))
    user.family.update!(auto_sync_on_login: false, auto_generate_transaction_names: true, currency: "JOD")
    expense_category = user.family.categories.create!(name: "Demo expense")
    opening = Date.new(2025, 6, 26)
    anniversary = Date.new(2026, 6, 16)
    account = Account.create_and_sync({
      family: user.family, owner: user, name: "Verified savings", currency: "JOD", balance: 8100,
      accountable_type: "Depository", accountable_attributes: { subtype: "savings" }
    }, opening_balance_date: opening)
    closing_expense = account.entries.create!(name: "Anniversary expense", amount: 100, currency: "JOD",
      date: anniversary, entryable: Transaction.new)
    closing_expense.sync_account_later
    perform_enqueued_jobs(only: SyncJob)
    assert_predicate account.syncs.ordered.first!, :completed?
    assert_equal 8000, account.balances.find_by!(date: anniversary, currency: "JOD").end_cash_balance

    sign_in user
    visit zakat_path
    assert_text "Set the assessment dates and policies in Zakat settings."
    within "main" do
      click_link "Settings"
    end

    find_field("Display currency").find("option[value='USD']").select_option
    select "Palestinian published Nisab (JOD)", from: "Nisab standard"
    assert_field "Display currency", with: "JOD", disabled: true
    select "Gold", from: "Nisab standard"
    assert_field "Display currency", disabled: false
    select "Palestinian published Nisab (JOD)", from: "Nisab standard"
    assert_field "Display currency", with: "JOD", disabled: true
    fill_in "Verified history starts on", with: opening
    select "I have confirmed the initial Nisab crossing on this date", from: "Starting evidence"
    click_button "Save assessment settings"

    within "nav[aria-label='Zakat sections']" do
      click_link "Needs Review"
    end
    click_link "Review account"
    within "#asset-#{account.id}" do
      assert_field "Information applies from", with: opening.iso8601
      assert_field "Beneficial ownership fraction (0–1)", with: /\A1(?:\.0)?\z/
      click_button "Save account review"
    end
    assert_current_path zakat_path(tab: "assets", asset: account.id)

    within "nav[aria-label='Zakat sections']" do
      click_link "Overview"
      assert_selector "a[aria-current='true']", text: "Overview"
    end
    fill_in "Assessment date", with: anniversary
    click_button "Apply date"
    assert_selector "[data-testid='zakat-outstanding']", text: /(?<!\d)200[.,]000(?!\d)/
    assert_selector "#zakat-nisab_group-monetary", text: /7[,\s]?000[.,]000/
    assert_selector "#zakat-breakdown", text: /Verified savings/

    visit account_path(account, tab: "activity")
    within "[data-testid='activity-menu']" do
      click_on "New"
      click_on "New transaction"
    end
    within "dialog[open]" do
      fill_in "Amount", with: "500"
      fill_in "Date", with: anniversary - 1.day
      find("[data-category-select-target='button']").click
      find("[data-category-select-target='option'][data-category-id='#{expense_category.id}']").click
      click_button "Add transaction"
    end
    assert_no_selector "dialog[open]"
    within "##{dom_id(account, :entries)}" do
      assert_text expense_category.name
    end
    assert_equal 500, account.entries.transactions.find_by!(date: anniversary - 1.day).amount
    perform_enqueued_jobs(only: SyncJob)
    assert_equal 7500, account.balances.find_by!(date: anniversary, currency: "JOD").end_cash_balance

    visit zakat_path(valuation_date: anniversary)
    assert_selector "[data-testid='zakat-outstanding']", text: /(?<!\d)187[.,]500(?!\d)/
    click_button "Save assessment"
    assert_selector "h2", text: "Payments & History"
    assert_equal BigDecimal("187.50"), Zakat::AssessmentRecord.find_by!(user: user, due_on: anniversary).amount

    saved = Zakat::AssessmentRecord.find_by!(user: user, due_on: anniversary)
    correction = account.entries.create!(name: "Backdated correction", amount: 100, currency: "JOD",
      date: anniversary - 2.days, entryable: Transaction.new)
    correction.sync_account_later
    perform_enqueued_jobs(only: SyncJob)
    assert_equal 7400, account.balances.find_by!(date: anniversary, currency: "JOD").end_cash_balance
    visit zakat_path(tab: "payments", valuation_date: anniversary)
    find("summary", text: I18n.l(anniversary, format: :long)).click
    assert_text(/Saved assessment: .*187[.,]500.*Recalculated assessment: .*185[.,]000.*Payments remain/m)
    assert_equal BigDecimal("187.50"), saved.reload.amount

    click_link "Monthly Breakdown"
    assert_text "These estimates are separate from obligations"
    assert_selector "tr", text: /June 16, 2026.*185[.,]000/m

    visit zakat_path(valuation_date: opening - 1.day)
    assert_text "Account history is incomplete."
    assert_selector "[data-testid='zakat-outstanding']", text: "—"

    page.current_window.resize_to(390, 844)
    assert_selector "[data-testid='zakat-outstanding']", text: "—"
    assert_operator page.evaluate_script("document.documentElement.scrollWidth"), :<=, page.evaluate_script("window.innerWidth")
  end
end
