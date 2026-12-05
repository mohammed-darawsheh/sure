require "application_system_test_case"

class AccountTypeReviewSystemTest < ApplicationSystemTestCase
  test "an Other Asset can be reviewed, cancelled with Escape and changed on the same account" do
    user = users(:family_admin)
    user.update!(preferences: user.preferences.merge("preview_features_enabled" => true), ai_enabled: false)
    account = Account.create!(family: user.family, owner: user, name: "Sample apartment", currency: "USD",
      balance: 10000, accountable: OtherAsset.new)
    sign_in user
    visit account_path(account)

    click_link "Review account type"
    assert_selector "dialog[open]", text: "Sample apartment"
    find("dialog[open]").send_keys(:escape)
    assert_no_selector "dialog[open]", text: "Sample apartment"
    assert_equal "OtherAsset", account.reload.accountable_type

    current_window.resize_to(428, 850)
    click_link "Review account type"
    within "dialog[open]" do
      select "Property", from: "Account type"
      click_button "Confirm account type"
    end
    assert_current_path account_path(account)
    assert_text "Account type changed"
    assert_equal "Property", account.reload.accountable_type
  end
end
