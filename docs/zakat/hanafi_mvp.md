# Hanafi Zakat Lens integration

The integration branch starts from the existing five-tab Sure frontend. It merges the cash engine from `feature/zakat-engine` at `2fa2e5028` and the Sure data and settings integration from `feature/zakat-backend` at `873e82800`. The two controller additions share one controller and one named Zakat route.

## Authoritative calculation architecture

- **Production UI, monthly estimates, saved assessments, and historical recalculation:** `Zakat::Assessment` is the sole authoritative calculation engine. Every integrated Zakat view (`ZakatController#show`, `#payment`, `#save_assessment`, and `Zakat::Snapshot.for_viewer`) runs `Zakat::Assessment` against effective-dated `Zakat::Position` records, materialized daily `Balance` rows, exact-day stored `ExchangeRate` rows, and dated `Zakat::MetalQuote` or Palestinian Nisab evidence.
- **Shared calculation primitives:** `Zakat::Calculator.monetary_hawl` (delegating to `Zakat::Hawl` and `Zakat::UmmAlQura`) and `Zakat::Calculator.monetary_due` (applying the 2.5% Hanafi rate with currency-specific precision rounding) are shared across live assessments, monthly estimates, and saved-cycle verification.
- **Separate cash-only programmatic interfaces:** `Zakat::Calculator.call(input)`, `Zakat::CashCalculation`, and `Zakat::FinancialData.call` remain available for backward compatibility as a standalone JOD cash-only Ruby contract (`palestinian_hanafi_cash_v1`). They are not invoked by the integrated Zakat UI and have intentionally narrower scope:
  - `CashCalculation` / `Calculator.call` evaluates pooled JOD cash only, stops at the first qualifying lunar anniversary (without scanning post-anniversary balance gaps), and does not run inter-account cross-date transfer-gap checks.
  - `FinancialData.call` reads legacy `Zakat::AccountSetting` rows rather than effective-dated `Zakat::Position` records, restricts inputs to manual depository accounts with no holdings, and does not run `inter_account_transfer_gap`.
  - Both `Zakat::Assessment` and `Zakat::Calculator.call` now share `Calculator.monetary_due` for JOD currency precision rounding (3 decimal places).

## Preview workflow

1. Apply the listed migrations to a development database you intend to use with the integration branch. They create the Zakat tables and do not change existing balance records.
2. Sign in, enable preview features under **Settings → Preferences**, and open **Zakat**.
3. In **Zakat → Settings**, select the assessment currency and Nisab standard. Enter the beginning of a verified period. Select confirmed initial crossing only when it is supported by an actual opening balance and threshold.
4. In **Assets & Accounts**, open an account and its Zakat review. Save verified beneficial ownership and relevant category facts with their effective date. Existing cash settings can prefill ownership. Confirm an effective date before using those settings in a historical assessment.
5. Select the assessment date. Check warnings and the source data needed for that date. A completed assessment can be saved once per user and qualifying due date. Record a payment already made against a saved assessment from **Payments & History**.

Apply the two Zakat table migrations and `20261205120100_add_balance_neutral_edit_to_entries.rb` before enabling the preview. The third migration tracks descriptive edits without altering the materialized financial balances. For an initialized development environment, use the repository's documented `bin/rails db:migrate` workflow on the intended database.

## Assessment policy

The extensible `hanafi_monetary_v1` rules use Sure's dated daily balances and exact-day stored FX quotes. Amounts stay decimal throughout. Only account IDs authorized for the viewer are selected before aggregation. Review records use the latest effective facts for each date, preserving earlier rows. Beneficial ownership is explicit. A user with read access does not automatically own any fraction of a shared account.

- Cash uses eligible end-of-day cash balances of the same owner as a pool. An identified impermissible-interest deduction applies only on the date confirmed. Restricted cash requires explicit access confirmation.
- A monetary obligation uses the net confirmed Zakatable base and a 2.5% rate at the verified lunar anniversary. The inherited Hawl follows the documented Umm al-Qura lookup. Temporary positive-balance dips do not terminate an active Hawl. A verified disappearance of gross Zakatable assets does. Internal transfers recorded the same day are handled by pooled balances. Cross-date recorded transfers require reconciliation.
- Nisab can use the inherited Palestinian decision table in JOD or a selected gold or silver standard with a dated pure-metal quote. The coded reference weights are 87.48 g for gold and 612.36 g for silver. Standards are explicit assessment settings. A missing quote or conversion is incomplete. Earlier quotes are flagged as stale and never substituted.
- Personal and operating property, vehicles and possessions require verified beneficial ownership and use. Rental property and vehicles are assessed separately from their retained cash income. Trade treatment requires both acquisition for resale and continued trade use. Agricultural assets are surfaced for a separate assessment.
- Gold and silver, including jewellery, require confirmed metal evidence. Supported options are a dated manual metal-only valuation and an explicitly selected fine-content method using weight, purity, and an exact-day quote. Stones and a duplicated underlying asset must be excluded from the supplied facts. Pure-content valuation is a configurable implementation choice that needs confirmation for disputed alloys.
- Inventory uses the verified Sure balance for assets purchased and held for resale. Operating equipment stays separate. The account review asks whether another record represents the same asset.
- Debt deductions require an explicit selected policy and a dated confirmation of actual eligible unpaid principal. Principal above the materialized debt balance requires review. A loan schedule can suggest principal for a selected period. Scheduled amounts, credit limits, and projected interest are not automatically deducted.
- Stored assessments retain their rule version, period, amounts, price evidence and account breakdown. A compatible saved period supplies the next opening anchor only after the current evidence verifies its saved amount, cycle dates, and breakdown. Earlier confirmed obligations stay visible when current wealth changes. Payments are records of payments already made and do not send money or create a Sure transaction.
- Each new result assesses one Hawl cycle. Later gaps warn that coverage is incomplete while a cycle supported by evidence through its due date remains visible. The outstanding total covers compatible-currency saved assessments and their recorded payments. Historical changes recalculate the live assessment while saved obligations remain records of what was confirmed at the time.

The mode and exact supporting evidence should be confirmed for the intended deployment. Sources include [Darul Ihsan's Hanafi Zakah Guidelines](https://darulihsan.com/index.php/q-a/zakat/item/5228-zakah-guidelines-hanafi), [National Zakat Foundation's published calculation principles](https://nzfworldwide.com/wp-content/uploads/2022/03/NZF_Zakat-Calculation-Principle-No.1.pdf#page=8), and the existing [cash rule sources](fiqh_rules.md).

## Coverage and limits

The seven supported account families are cash, metals, property, vehicles, personal possessions, liabilities, and inventory. Advanced securities, funds, cryptocurrencies, pensions, livestock, and other special categories stay visible as unsupported or requiring review. Receivables have no dedicated classification or collection policy. Daily valuations and effective-dated facts are required where they affect Hawl. A manual account's materialized history can end on its last posted entry. Select a covered assessment date or reconcile the account with a dated valuation supported by your records. Manual metal valuations and debt amounts apply to the exact date entered. The validated quote table is the manual source, with no external API key or new environment variable required. The upcoming estimate shows the next potential Hawl anniversary.

Do not treat the preview as a fully approved calculation for every case. Historical windows without evidence, uncertain transfer timing, the inherited calendar's unsupported dates, unresolved gold alloy and debt policies, and missing FX or metal prices require review. Authenticated users can opt in to the preview in deployed and local environments. Live price fetching, automatic validation of reported principal payments, and a bulk review workflow for historical confirmations remain outside the implementation.

## Data flow and access

Sure materializes dated balances after ledger additions, financial edits, deletions, CSV imports, and import reversals. Zakat checks synchronization and reads the dated balances for accounts the signed-in viewer can access. It combines those balances with dated ownership, classification, and price evidence. The live assessment feeds the overview and monthly views. Saving a completed cycle records its evidence and amount in a separate assessment. Payments remain attached to their original assessment. Automatic multi-year obligations, assessment supersession, and payment reallocation are outside this release. Confirmed transfers booked on different dates still require reconciliation, and large linked-provider scenarios remain unverified.

The feature requires authentication and per-user preview opt-in. Guests cannot write Zakat settings or payment records. Account settings and history are scoped to the current user and accessible accounts, including when shared access is revoked. Zakat responses set no-store and no-referrer headers, and Rails filters Zakat form data and search terms from parameter logs.

## Checks

Run the model and integration tests in `test/models/zakat`, `test/controllers/zakat_mvp_test.rb`, `test/controllers/zakat_controller_test.rb`, `test/controllers/zakat_backend_controller_test.rb`, and `test/integration/zakat_recalculation_test.rb`. The Chrome system tests are in `test/system/zakat_lens_test.rb` and `test/system/zakat_hanafi_workflow_test.rb`. Use the existing devcontainer Selenium service. See the repository testing guide for the full checks required before pushing or opening a PR.

## Integration-branch verification

- The scoped integration and regression run passed 413 tests with 2,367 assertions. It covered Zakat, existing transaction flows, the API transactions controller, and the Sure Chrome preview tests.
- The final focused run passed 76 tests with 498 assertions. Its Chrome workflow saved the assessment settings and an account review through the existing UI, selected a historical date, displayed the calculated amount, and saved the assessment.
- RuboCop and ERB lint passed for the Zakat implementation. The PostgreSQL test schema was isolated under sure_zakat_hanafi_test. Running the entire repository test suite and executing the development database upgrade are separate from these checks.

## File map

| Area | Main files |
| --- | --- |
| Calculation policy and engine | `app/models/zakat/calculator.rb`, `hanafi_rules.rb`, `hawl.rb`, `umm_al_qura.rb`, `palestinian_nisab.rb` |
| Authorized financial inputs and presentation mapping | `app/models/zakat/assessment.rb`, `financial_data.rb`, `prices.rb`, `snapshot.rb` |
| Settings and assessment persistence | `app/models/zakat/profile.rb`, `position.rb`, `metal_quote.rb`, `assessment_record.rb`, `payment.rb`, `account_setting.rb` |
| Rails actions and Zakat interface | `app/controllers/zakat_controller.rb`, `app/helpers/zakat_helper.rb`, `app/views/zakat/`, `config/routes.rb`, `config/locales/views/zakat/en.yml` |
| Schema and existing balance rebuild flows | `db/schema.rb`, the two migrations above, and the backend branch's transaction and import changes |

For the integrated changes relative to the frontend branch, run `git diff --name-status c326060d9 HEAD`.

### Reviewing a saved cycle after a correction

Open **Payments & History** for the original due date after account synchronization finishes. A saved cycle can match the current evidence, have a changed amount or date, or lack enough evidence to verify. Expand it to compare the saved and recalculated amounts. Confirmed zero is shown as zero. Unverifiable evidence leaves the recalculated amount unavailable. A cycle that changed or cannot be verified cannot anchor subsequent calculations. Saving is blocked while the overlapping saved history needs review. The original record and payment history remain intact. There is no replacement or refund workflow.

### Five-minute demonstration

1. In a synthetic family, create a JOD savings account with a JOD 8,100 opening balance on June 26, 2025 and a JOD 100 expense on June 16, 2026. Finish synchronization.
2. Configure the Palestinian Nisab standard, confirm the initial crossing on June 26, 2025, and record full beneficial ownership effective that day. Assess June 16, 2026. Verify the JOD 8,000 base, JOD 7,000 Nisab, and JOD 200.000 obligation.
3. Add a JOD 500 expense dated June 15, 2026 and finish synchronization. Reassess June 16 to verify the JOD 7,500 base and JOD 187.500 obligation. Save it.
4. Add a JOD 100 expense dated June 14, 2026 and finish synchronization. Verify the JOD 7,400 base. In **Payments & History**, expand the saved cycle and compare JOD 187.500 saved with JOD 185.000 recalculated.
5. Open **Monthly Breakdown** for June 16, 2026. Its row shows JOD 185.000 as an estimate.

### Monthly Breakdown

The last 12 lunar month starts through the selected assessment date are eligible for display when they fall within the configured history. Each row uses the same dated valuations, ownership, deductions, exact-day FX, and Nisab policy as the assessment. A row estimates 2.5% of its net balance if it reaches Nisab. These separate observations do not establish Hawl and must not be summed or recorded as obligations. Missing values or an unavailable threshold leave the estimate unavailable with dated warnings.
