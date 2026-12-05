class AccountTypeReview < ApplicationRecord
  TARGETS = { "vehicle" => Vehicle, "property" => Property }.freeze
  STATES = %w[pending requesting suggested needs_details kept converted failed].freeze
  INPUT_VERSION = 1
  REQUEST_LEASE = 45.seconds

  class Forbidden < StandardError; end
  class Stale < StandardError; end
  class Unsupported < StandardError; end

  belongs_to :account
  belongs_to :actor, class_name: "User", optional: true
  validates :state, inclusion: { in: STATES }

  def self.fingerprint(account)
    Digest::SHA256.hexdigest([ INPUT_VERSION, account.accountable_id, account.name, account.notes ].to_json)
  end

  def self.manageable?(account, actor)
    !actor.guest? && actor.family_id == account.family_id && AccountPolicy.new(actor, account).update?
  end

  def self.pending_for?(account, actor)
    return false unless account.accountable_type == "OtherAsset" && manageable?(account, actor)

    review = account.account_type_review
    !review || review.state != "kept" || !review.current_for?(account)
  end

  def self.targets(account)
    return {} unless account.accountable_type == "OtherAsset" && account.manual?
    return {} if account.entries.trades.exists? || account.holdings.exists?

    TARGETS
  end

  def current_for?(account)
    fingerprint == self.class.fingerprint(account)
  end

  def request_suggestion!(actor:, expected:, locale:, description:)
    claim = account.with_lock do
      assert_manageable!(actor)
      assert_current!(expected)
      reload if persisted?
      eligible = self.class.targets(account).keys
      raise Unsupported if eligible.empty?

      unless new_record? || !current_for?(account) || state.in?(%w[pending failed]) ||
          (state == "requesting" && updated_at < REQUEST_LEASE.ago) ||
          (state == "needs_details" && description.present?)
        next
      end

      request_id = SecureRandom.uuid
      update!(actor: actor, fingerprint: expected, state: "requesting", request_id: request_id,
        decision: nil, target: nil, reason: nil, question: nil)
      [ request_id, account.name, description.presence || account.notes, eligible ]
    end
    return unless claim

    request_id, name, details, eligible = claim
    result = AccountTypeSuggestion.call(actor: actor, name: name, description: details, locale: locale, allowed_targets: eligible)
    account.with_lock do
      assert_manageable!(actor)
      assert_current!(expected)
      reload
      next unless self.request_id == request_id && state == "requesting"

      if result
        update!(result.merge(state: result.fetch(:decision) == "needs_details" ? "needs_details" : "suggested"))
      else
        update!(state: "failed")
      end
    end
  end

  def self.confirm(account:, **confirmation)
    account.with_lock do
      review = account.account_type_review || account.build_account_type_review
      review.send(:confirm_under_lock!, **confirmation)
    end
  end

  private
    def confirm_under_lock!(actor:, expected:, choice:, confirmation_id:)
      assert_manageable!(actor)
      if %w[converted kept].include?(state) && request_id == confirmation_id && target == choice
        return self
      end

      assert_current!(expected)
      allowed = self.class.targets(account)
      raise Unsupported unless choice == "keep_other" || allowed.key?(choice)
      raise Unsupported unless confirmation_id.to_s.match?(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i)

      unless choice == "keep_other"
        original = account.accountable
        account.update!(accountable: allowed.fetch(choice).create!)
        original.destroy!
      end

      update!(actor: actor, fingerprint: expected, target: choice, decision: nil, reason: nil, question: nil,
        state: choice == "keep_other" ? "kept" : "converted", request_id: confirmation_id, confirmed_at: Time.current,
        effective_on: (Date.current.tomorrow unless choice == "keep_other"))
      self
    end

    def assert_manageable!(actor)
      raise Forbidden unless self.class.manageable?(account, actor)
    end

    def assert_current!(expected)
      raise Stale unless account.accountable_type == "OtherAsset" && expected == self.class.fingerprint(account)
    end
end
