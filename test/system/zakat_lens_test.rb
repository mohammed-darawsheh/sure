require "application_system_test_case"

class ZakatLensTest < ApplicationSystemTestCase
  setup do
    user = users(:family_admin)
    user.update!(preferences: user.preferences.merge("preview_features_enabled" => true))
    sign_in user
  end

  test "signs back in after logging out from the Zakat page" do
    visit zakat_path
    find("[data-testid='user-menu'] button[aria-label='Open account menu']", match: :first).click
    click_button "Log out"
    assert_selector "head meta[name='turbo-visit-control'][content='reload']", visible: :all

    within "form[action='#{sessions_path}']" do
      find("input[type='email']").set(users(:family_admin).email)
      find("input[type='password']").set(user_password_test)
      find("[type='submit']").click
    end

    assert_selector "h1", text: users(:family_admin).first_name
  end

  test "keeps the selected assessment across tabs and the payment dialog" do
    assessment_date = Date.current - 7
    snapshot = Zakat::Snapshot.new(
      currency: "USD", status: :incomplete, as_of: assessment_date, historical_assessments: true,
      warnings: [ { code: "missing_history" } ], payments: [],
      obligations: [ { id: "historical", date: assessment_date, amount: 125, confirmed: true } ]
    )
    Zakat::Snapshot.stubs(:for_viewer).returns(snapshot)

    visit zakat_path
    fill_in "Assessment date", with: assessment_date
    click_button "Apply date"
    assert_current_path zakat_path(tab: "overview", valuation_date: assessment_date)
    assert_selector "[data-testid='zakat-outstanding']", text: "$125.00"
    assert_text "Account history is incomplete."

    within "nav[aria-label='Zakat sections']" do
      click_link "Assets & Accounts"
    end
    assert_current_path zakat_path(tab: "assets", valuation_date: assessment_date)
    click_button "Apply filters"
    assert_field "Assessment date", with: assessment_date.iso8601

    within "nav[aria-label='Zakat sections']" do
      click_link "Payments & History"
    end
    assert_current_path zakat_path(tab: "payments", valuation_date: assessment_date)

    within "main section header" do
      click_link "Record payment"
    end
    within "dialog[open]" do
      assert_text "Saving will be available when Zakat is connected."
      assert_button "Record payment", disabled: true
    end
    page.send_keys(:escape)
    assert_no_selector "dialog[open]"
  end

  test "shows pending synchronization without inventing an amount due" do
    Zakat::Snapshot.stubs(:for_viewer).returns(Zakat::Snapshot.new(currency: "USD", status: :pending_sync))

    visit zakat_path
    assert_text "Zakat is waiting for account synchronization."
    assert_selector "[data-testid='zakat-outstanding']", text: "—"

    within "nav[aria-label='Zakat sections']" do
      click_link "Hawl Tracker"
    end
    assert_text "Zakat is waiting for account synchronization."
    assert_selector "h2", text: "Hawl Tracker"
  end
end
