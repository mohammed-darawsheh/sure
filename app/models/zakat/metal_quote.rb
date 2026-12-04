module Zakat
  class MetalQuote < ApplicationRecord
    self.table_name = "zakat_metal_quotes"

    belongs_to :user
    validates :metal, inclusion: { in: %w[gold silver] }, uniqueness: { scope: %i[user_id priced_on] }
    validates :priced_on, presence: true, comparison: { less_than_or_equal_to: -> { Date.current } }
    validates :currency, inclusion: { in: ->(_) { Money::Currency.as_options.map(&:iso_code) } }
    validates :price_per_gram, presence: true, numericality: { greater_than: 0 }
    validates :source, presence: true, length: { maximum: 160 }
  end
end
