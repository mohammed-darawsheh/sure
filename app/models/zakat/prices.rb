module Zakat
  class Prices
    def initialize(user:, window:, currency:, valuation_currencies:)
      @currency = currency
      @quotes = MetalQuote.where(user: user, priced_on: window).index_by { |quote| [ quote.metal, quote.priced_on ] }
      currencies = (valuation_currencies + @quotes.values.map(&:currency)).uniq - [ currency ]
      @rates = ExchangeRate.where(from_currency: currencies, to_currency: currency, date: window)
        .pluck(:from_currency, :date, :rate).to_h { |from, date, rate| [ [ from, date ], rate ] }
    end

    def quote_at(metal, date)
      @quotes[[ metal, date ]]
    end

    def convert(amount, from, date)
      return amount if from == @currency

      rate = @rates[[ from, date ]]
      amount * rate if ExchangeRate.valid_rate?(rate)
    end

    def nisab(standard, date)
      return { status: :incomplete } unless date
      if standard == "palestinian"
        decision = PalestinianNisab.call(valuation_date: date)
        return decision.merge(source: decision[:source_url], priced_at: decision[:decision_date])
      end

      quote = quote_at(standard, date)
      unless quote
        earlier = @quotes.values.any? { |candidate| candidate.metal == standard && candidate.priced_on < date }
        return { status: :incomplete, price_status: (earlier ? "stale_gold" : "unavailable_gold"), metal: standard }
      end

      weight = HanafiRules::NISAB_WEIGHTS.fetch(quote.metal)
      amount = convert(quote.price_per_gram * weight, quote.currency, date)
      { status: amount ? :complete : :incomplete, amount: amount, metal: quote.metal,
        price: quote.price_per_gram, currency: quote.currency, weight: weight, source: quote.source, priced_at: date }
    end
  end
end
