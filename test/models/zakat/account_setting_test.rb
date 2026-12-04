require "test_helper"

class Zakat::AccountSettingTest < ActiveSupport::TestCase
  setup do
    @account = accounts(:depository)
    @user = users(:family_admin)
    @setting = @user.zakat_account_settings.build(account: @account)
  end

  test "unconfigured settings default to excluded with unknown category and ownership" do
    @setting.save!
    @setting.reload
    assert_equal false, @setting.included
    assert_nil @setting.category
    assert_nil @setting.ownership_fraction
  end

  test "included cash settings preserve exact ownership including zero and one" do
    @setting.assign_attributes(included: true, category: "cash")
    %w[0 0.375 1].each do |fraction|
      @setting.update!(ownership_fraction: fraction)
      assert_equal BigDecimal(fraction), @setting.reload.ownership_fraction
    end
    @setting.update!(ownership_fraction: nil)
    assert_nil @setting.reload.ownership_fraction
  end

  test "rejects out of range malformed and nonfinite ownership before casting" do
    [ "-0.01", "1.00001", "abc", "0.5oops", "NaN", "Infinity", "-Infinity", BigDecimal("NaN"), BigDecimal("Infinity") ].each do |value|
      @setting.ownership_fraction = value
      assert_invalid_attribute :ownership_fraction
    end
  end

  test "only cash is supported and inclusion requires a category" do
    [ "", " ", "investment" ].each do |value|
      @setting.category = value
      assert_invalid_attribute :category
    end
    @setting.assign_attributes(category: nil, included: true)
    assert_invalid_attribute :category
  end

  test "rejects ambiguous inclusion values" do
    @setting.category = "cash"
    [ nil, "", "occasionally", "2" ].each do |value|
      @setting.included = value
      assert_invalid_attribute :included
    end
  end

  test "one setting per user and account while shared users configure independently" do
    @setting.save!
    duplicate = @setting.dup
    assert_not duplicate.valid?
    assert duplicate.errors.of_kind?(:account_id, :taken)

    member = users(:family_member)
    personal = member.zakat_account_settings.create!(account: @account, included: true, category: "cash")
    assert_equal [ personal ], Zakat::AccountSetting.accessible_to(member).to_a
    assert_not @setting.reload.included?
  end

  test "rejects cross-family settings" do
    @setting.user = users(:empty)
    assert_invalid_attribute :account
  end

  test "revoked access hides the setting and prevents updates" do
    @setting.user = users(:family_member)
    @setting.save!
    account_shares(:depository_shared_with_member).destroy!
    assert_empty Zakat::AccountSetting.accessible_to(@setting.user)
    assert_not @setting.update(included: true, category: "cash")
    assert @setting.errors[:account].present?
  end

  test "removing an account removes its settings" do
    @setting.save!
    @account.destroy!
    assert_not Zakat::AccountSetting.exists?(@setting.id)
  end

  test "removing a user removes only their settings on a shared account" do
    @setting.save!
    member = users(:family_member)
    personal = member.zakat_account_settings.create!(account: @account)
    member.destroy!
    assert_not Zakat::AccountSetting.exists?(personal.id)
    assert Zakat::AccountSetting.exists?(@setting.id)
  end

  private
    def assert_invalid_attribute(attribute)
      assert_not @setting.valid?
      assert @setting.errors[attribute].present?
    end
end
