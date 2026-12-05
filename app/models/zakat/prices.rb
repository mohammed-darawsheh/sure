module Zakat
  class Prices
    def initialize(user:, window:, currency:, account_currencies:)
      @currency = currency
      @quotes = MetalQuote.where(user: user, priced_on: ..window.end).order(:priced_on).group_by(&:metal)
      currencies = account_currencies + @quotes.values.flatten.map(&:currency)
      pairs = ExchangeRate.where(from_currency: currencies, to_currency: currency)
      @rates = pairs.or(ExchangeRate.where(from_currency: currency, to_currency: currencies))
        .where(date: (window.begin - ExchangeRate::Provided::NEAREST_RATE_LOOKBACK_DAYS)..window.end)
        .order(:date).group_by { |rate| [ rate.from_currency, rate.to_currency ] }
    end

    def with_evidence
      previous = @evidence
      @evidence = []
      value = yield
      [ value, @evidence.uniq ]
    ensure
      @evidence = previous
    end

    def quote_at(metal, date, search: false)
      quotes = @quotes.fetch(metal, [])
      index = quotes.bsearch_index { |quote| quote.priced_on > date } || quotes.size
      earlier = quotes[index - 1] if index.positive?
      if earlier && date - earlier.priced_on <= 30
        age = date - earlier.priced_on
        yield(age > 7 ? :stale_metal_price : :earlier_metal_price) if age.positive? && block_given?
        @evidence << [ metal, earlier.priced_on, earlier.currency, earlier.price_per_gram, earlier.source ] if @evidence
        return earlier
      end
      if search
        closest = [ earlier, quotes[index] ].compact.min_by { |quote| (quote.priced_on - date).abs }
        yield(:estimated_start_price) if closest && block_given?
        closest
      end
    end

    def convert(amount, from, date, search: false)
      return amount if amount.zero? || from == @currency

      [ [ from, @currency ], [ @currency, from ] ].each do |pair|
        rates = @rates.fetch(pair, [])
        index = rates.bsearch_index { |rate| rate.date > date } || rates.size
        earlier = rates[index - 1] if index.positive?
        next unless earlier && date - earlier.date <= ExchangeRate::Provided::NEAREST_RATE_LOOKBACK_DAYS && ExchangeRate.valid_rate?(earlier.rate)

        yield(:fx_rate_from_earlier_date) if earlier.date < date && block_given?
        @evidence << [ *pair, earlier.date, earlier.rate ] if @evidence
        return pair.first == from ? amount * earlier.rate : amount / earlier.rate
      end
      if search
        nearby = [ [ from, @currency ], [ @currency, from ] ].flat_map { |pair| @rates.fetch(pair, []) }
          .select { |row| ExchangeRate.valid_rate?(row.rate) }.min_by { |row| (row.date - date).abs }
        if nearby
          yield(:estimated_start_price) if block_given?
          return nearby.from_currency == from ? amount * nearby.rate : amount / nearby.rate
        end
      end
      nil
    end

    # H-NISAB-1..3: one pure-gold threshold for the combined monetary pool.
    def nisab(date, search: false, &warning)
      quote = quote_at("gold", date, search: search, &warning)
      return { price_status: "unavailable_gold", metal: "gold" } unless quote

      weight = HanafiRules::NISAB_GOLD_GRAMS
      amount = convert(quote.price_per_gram * weight, quote.currency, date, search: search, &warning)
      { amount: amount, metal: "gold", price: quote.price_per_gram, currency: quote.currency,
        weight: weight, source: quote.source, priced_at: quote.priced_on, age: (date - quote.priced_on).to_i }
    end
  end
end
