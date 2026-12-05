require "application_system_test_case"

class ZakatHanafiWorkflowTest < ApplicationSystemTestCase
  test "reviews an account in Sure and sees an engine calculation" do
    user = users(:empty)
    user.update!(preferences: user.preferences.merge("preview_features_enabled" => true))
    user.family.update!(auto_sync_on_login: false)
    account = Account.create!(family: user.family, owner: user, name: "Verified savings", currency: "JOD", balance: 8000,
      accountable: Depository.new(subtype: "savings"))
    opening = Date.new(2025, 6, 26)
    anniversary = Date.new(2026, 6, 16)
    Sync.create!(syncable: account, status: "completed", completed_at: Time.current)
    Balance.insert_all!((opening..anniversary).map do |date|
      { account_id: account.id, currency: "JOD", date: date, balance: 8000, start_cash_balance: 8000 }
    end)

    [ opening, anniversary ].each do |date|
      Zakat::MetalQuote.create!(user: user, metal: "gold", currency: "JOD", priced_on: date, price_per_gram: 70, source: "Test quote")
    end
    sign_in user
    visit zakat_path
    assert_text "Set the assessment dates and policies in Zakat settings."
    within "main" do
      click_link "Settings"
    end

    find_field("Display currency").find("option[value='JOD']").select_option
    fill_in "Zakat year anchor date", with: opening
    select "This is my known zakat date (I had at least nisab on this date)", from: "Starting evidence"
    click_button "Save assessment settings"

    within "nav[aria-label='Zakat sections']" do
      click_link "Assets & Accounts"
    end
    within "#asset-#{account.id}" do
      find("summary", text: "Verified savings").click
      find("summary", text: "Review Zakat treatment").click
      fill_in "Information applies from", with: opening
      fill_in "Beneficial ownership fraction (0–1)", with: "1"
      click_button "Save account review"
    end
    assert_current_path zakat_path(tab: "assets", asset: account.id)

    within "nav[aria-label='Zakat sections']" do
      click_link "Overview"
      assert_selector "a[aria-current='true']", text: "Overview"
    end
    fill_in "Assessment date", with: anniversary
    click_button "Apply date"
    assert_selector "[data-testid='zakat-outstanding']", text: /200/
    assert_selector "#zakat-breakdown", text: /Verified savings/
    click_button "Save assessment"
    assert_selector "h2", text: "Payments & History"
    assert_equal BigDecimal("200"), Zakat::AssessmentRecord.find_by!(user: user, due_on: anniversary).amount
  end
end
