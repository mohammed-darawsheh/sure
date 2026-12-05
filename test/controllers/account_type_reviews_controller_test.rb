require "test_helper"

class AccountTypeReviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:family_admin)
    @owner.update!(preferences: @owner.preferences.merge("preview_features_enabled" => true), ai_enabled: false)
    @account = Account.create!(family: @owner.family, owner: @owner, name: "سيارتي تويوتا كورولا 2018", notes: "Personal car",
      currency: "USD", balance: 6000, accountable: OtherAsset.new)
    sign_in @owner
  end

  test "review renders without calling Gemini and displays the manual fallback" do
    AccountTypeSuggestion.expects(:call).never
    2.times do
      get account_type_review_path(@account), headers: { "Turbo-Frame" => "modal" }
      assert_response :success
      assert_select "select[name='choice'] option[value='vehicle']"
      assert_select "select[name='choice'] option[value='property']"
      assert_select "select[name='choice'] option[value='gold']", count: 0
    end
    get zakat_path
    assert_response :success
    assert_select "a[href=?]", account_type_review_path(@account)
    assert_nil @account.reload.account_type_review
  end

  test "gold review opens the existing dated form without changing the account" do
    date = Date.new(2026, 6, 16)
    get account_type_review_path(@account, valuation_date: date), headers: { "Turbo-Frame" => "modal" }
    assert_response :success
    target = nil
    assert_select "a", text: "Review as gold for Zakat" do |links|
      target = links.first["href"]
    end
    assert_includes target, "valuation_date=#{date}"
    get target
    assert_response :success
    assert_select "select[name='zakat_position[category]'] option[selected][value='metals']"
    assert_select "select[name='zakat_position[facts][metal]'] option[selected][value='gold']"
    assert_equal "OtherAsset", @account.reload.accountable_type
    assert_empty Zakat::Position.where(account: @account)
    Zakat::Position.create!(account: @account, user: @owner, category: "metals", effective_on: date, ownership_fraction: 1,
      facts: { metal: "gold", weight: "20", karat: "24", unit: "g", same_asset_not_counted: "1" })
    get zakat_path(valuation_date: date)
    assert_select "a[href=?]", account_type_review_path(@account, valuation_date: date), count: 0
  end

  test "confirmation changes the same account and repeat submissions are idempotent" do
    original = @account.accountable
    input = confirmation("vehicle")
    assert_no_difference("Account.count") do
      assert_difference("Vehicle.count", 1) do
        2.times do
          patch account_type_review_path(@account), params: input
          assert_redirected_to account_path(@account)
        end
      end
    end
    assert_equal "Vehicle", @account.reload.accountable_type
    assert_equal @owner.id, @account.owner_id
    assert_equal 6000, @account.balance
    assert_not OtherAsset.exists?(original.id)
    assert_equal @owner.id, @account.account_type_review.actor_id
  end

  test "rejects forged and stale choices and suppresses reminder after keeping Other" do
    patch account_type_review_path(@account), params: confirmation("Loan")
    assert_response :unprocessable_entity
    input = confirmation("keep_other")
    @account.update!(notes: "Updated")
    patch account_type_review_path(@account), params: input
    assert_response :conflict
    patch account_type_review_path(@account), params: confirmation("keep_other")
    assert_redirected_to account_path(@account)
    assert_equal "kept", @account.reload.account_type_review.state
    get zakat_path
    assert_select "a[href=?]", account_type_review_path(@account), count: 0
  end

  test "ordinary account updates cannot write the native type" do
    patch other_asset_path(@account), params: { account: { name: "Changed name", accountable_type: "Vehicle" } }
    assert_response :redirect
    assert_equal "OtherAsset", @account.reload.accountable_type
    assert_equal "Changed name", @account.name
  end

  test "annotation permission and user consent do not authorize mutations" do
    post suggest_account_type_review_path(@account), params: { fingerprint: AccountTypeReview.fingerprint(@account) }
    assert_response :redirect
    assert_nil @account.reload.account_type_review

    member = users(:family_member)
    member.update!(preferences: member.preferences.merge("preview_features_enabled" => true))
    sign_in member
    get account_type_review_path(@account)
    assert_response :not_found
    @account.share_with!(member, permission: "read_write")
    patch account_type_review_path(@account), params: confirmation("property")
    assert_response :forbidden
    assert_equal "OtherAsset", @account.reload.accountable_type

    @account.account_shares.find_by!(user: member).update!(permission: "full_control")
    patch account_type_review_path(@account), params: confirmation("property")
    assert_redirected_to account_path(@account)
    assert_equal "Property", @account.reload.accountable_type
  end

  private
    def confirmation(choice)
      { choice: choice, fingerprint: AccountTypeReview.fingerprint(@account), confirmation_id: SecureRandom.uuid }
    end
end
