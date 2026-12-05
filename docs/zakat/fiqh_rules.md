# Zakat Lens cash rules

> **Scope note:** This document specifies the standalone JOD cash-only programmatic Ruby contract (`Zakat::Calculator.call(input)` / `Zakat::CashCalculation`). For the integrated multi-category Zakat UI, monthly estimates, saved assessments, and historical recalculation, [`Zakat::Assessment`](hanafi_mvp.md#authoritative-calculation-architecture) is the authoritative engine.

`Zakat::Calculator.call(input)` accepts the normalized Ruby hash with
symbol keys. Set `rule_set_id` to `palestinian_hanafi_cash_v1` and
`currency` to `JOD`. Provide ISO dates from `history_from` through
`valuation_date`, decimal balances before applying ownership, and the
daily balances of all included cash accounts for one owner. Convert each
balance into JOD on its own date in the financial data provider.

## Starting evidence

Start the history at a confirmed day when the owner's eligible cash
total was zero, or at the owner's confirmed initial nisab crossing.
For a confirmed crossing pass `confirmed_hawl_started_on` equal to
`history_from`. The engine checks the balance against that day's nisab.
An opening balance below nisab but above zero could belong to an earlier
active hawl. Treat a history window with ambiguous starting evidence as
incomplete.

## Calculation

The engine multiplies daily cash values by their ownership fractions
and adds the owned amounts before evaluating nisab and hawl. The
Palestinian nisab table uses the latest recorded decision in effect on
the day being tested. Within a year with a recorded decision, dates before its
publication use the preceding decision when available. Dates beyond the latest
published Gregorian year return incomplete until new evidence is added. The
published amounts are market-based estimates that Dar Al-Ifta can revise.

A positive balance below nisab between the start and the anniversary
keeps the hawl active. A confirmed zero resets it. At the Umm al-Qura
anniversary, a balance at or above nisab produces zakat at 2.5% of that
day's owned cash, rounded to JOD currency precision (3 decimal places) via
`Zakat::Calculator.monetary_due`. A shortfall on the anniversary resets the hawl, so
the engine looks for a later crossing. Deposits are reflected in the
daily pooled balances. Internal transfers are reflected in the pooled
balance on their recorded dates.

For example, a JOD 8,000 checking balance with 50% ownership and fully
owned JOD 3,000 savings make JOD 7,000 in owned cash. With a verified
start on 2025-06-26 and the same total on the 2026-06-16 anniversary,
zakat is JOD 175. A missing savings balance on a required date makes
the amount unknown.

## Umm al-Qura coverage

The month-start table covers 1 Muharram 1420 AH (April 17, 1999) up to
the exclusive boundary at 1 Muharram 1501 AH (November 17, 2077). Its
973 boundaries match ICU's `islamic-umalqura` calendar. Anniversary
calculations require the target month and its closing boundary. A
start on lunar day 30 remains unresolved when its anniversary month
has only 29 days. The preview preserves this policy pending approval
of a religious rule for that case. Calendar coverage does not extend
the validity of the Palestinian Nisab decisions.

## Result and limits

A completed calculation returns `status: :complete`, a decimal string
for the amount (including zero), and the account contributions, sources,
and nisab and hawl states. When a hawl completes, the contributions are
taken on the anniversary. For a zero result with no completed hawl,
they show the valuation-date balances. An incomplete result uses
`zakat_due: nil` and gives warning codes. Provider-reported data issues
make the calculation incomplete. Absent daily balances and invalid
ownership values also prevent a final amount.

The calculation covers eligible bank cash for one owner. It stops at
the first qualifying anniversary in the supplied history. Debt
deductions, investments, physical assets, paid-zakat reconciliation,
and multiple years of liability are outside this version. Liabilities
or other categories in the payload produce an incomplete result. The
calculation assumes the included accounts represent the owner's eligible
cash, and uses end-of-day balances. Transfer dates that temporarily
remove money from the recorded accounts can distort that history.
Dates outside the supported nisab or Hijri calendar data can produce
an incomplete result.

## Sources

- [Darul Ihsan Hanafi Zakah Guidelines](https://darulihsan.com/index.php/q-a/zakat/item/5228-zakah-guidelines-hanafi) for nisab at the ends of the year, temporary fluctuations, zero balances, and acquired funds.
- [Palestinian nisab decision 225/1](https://www.darifta.ps/majles/show.php?id=462) for JOD 5,600 from 2025-02-20, as recorded in the app's decision table.
- [Palestinian nisab decision 235/1](https://www.darifta.ps/majles/show.php?id=481) for JOD 7,000 from 2026-02-12, as recorded in the app's decision table.

## Example payload for integration

```ruby
start = Date.new(2025, 6, 26)
anniversary = Date.new(2026, 6, 16)
account = lambda do |id, balance, fraction|
  {
    account_id: id, kind: "asset", category: "cash",
    ownership_fraction: fraction,
    valuations: (start..anniversary).map { |date| { date: date.iso8601, amount: balance } }
  }
end

input = {
  valuation_date: anniversary.iso8601,
  history_from: start.iso8601,
  confirmed_hawl_started_on: start.iso8601,
  currency: "JOD",
  rule_set_id: "palestinian_hanafi_cash_v1",
  accounts: [account.call("checking", "8000", "0.5"), account.call("savings", "3000", "1")],
  data_issues: []
}

result = Zakat::Calculator.call(input)
# result[:status] == :complete
# result[:zakat_due] == "175.0"
# result[:zakat_base] == "7000.0"

input[:accounts].last[:valuations].pop
result = Zakat::Calculator.call(input)
# result[:status] == :incomplete
# result[:zakat_due].nil?
# result.dig(:warnings, 0, :code) == :missing_or_invalid_balance
```
