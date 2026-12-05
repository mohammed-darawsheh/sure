module Zakat
  class UmmAlQura
    def self.month_index(date)
      boundary = UmmAlQuraData.bsearch_index { |first| first > date }
      boundary - 1 if boundary && boundary.positive?
    end

    def self.to_hijri(date)
      index = month_index(date)
      return unless index

      [ 1420 + index.div(12), index % 12 + 1, (date - UmmAlQuraData[index]).to_i + 1 ]
    end

    # H-YEAR-1, H-YEAR-2: preserve the lunar day, clamped to the last day of the target month.
    def self.anniversary(date)
      index = month_index(date)
      return unless index && UmmAlQuraData[index + 13]

      [ UmmAlQuraData[index + 12] + (date - UmmAlQuraData[index]), UmmAlQuraData[index + 13] - 1 ].min
    end

    def self.format(date)
      year, month, day = to_hijri(date)
      "#{day} #{I18n.t('zakat.month_names').fetch(month - 1)} #{year}" if year
    end
  end
end
