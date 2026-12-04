# Hanafi Zakat Lens integration

The integration branch starts from the existing five-tab Sure frontend. It merges the cash engine from `feature/zakat-engine` at `2fa2e5028` and the Sure data and settings integration from `feature/zakat-backend` at `873e82800`. The two controller additions share one controller and one named Zakat route. The original calculation contract remains available through `Zakat::Calculator.call(input)` and the cash data provider remains available through `Zakat::FinancialData.call`.

## Preview workflow

Check out codex/zakat-hanafi-integration when setting up the integration locally.

1. Apply the listed migrations to a development database you intend to use with the integration branch. They create the Zakat tables and do not change existing balance records.
2. Sign in, enable preview features under **Settings → Preferences**, and open **Zakat**.
3. In **Zakat → Settings**, select the assessment currency and Nisab standard. Enter the beginning of a verified period. Select confirmed initial crossing only when it is supported by an actual opening balance and threshold.
4. In **Assets & Accounts**, open an account and its Zakat review. Save verified beneficial ownership and relevant category facts with their effective date. Existing cash settings can prefill ownership. Confirm an effective date before using those settings in a historical assessment.
5. Select the assessment date. Check warnings and the source data needed for that date. A completed assessment can be saved once per user and qualifying due date. Record a payment already made against a saved assessment from **Payments & History**.

The branch adds `20261205120000_create_zakat_assessment_records.rb` alongside the backend branch's `20261204120000_create_zakat_account_settings.rb`. The integration was exercised by loading the combined schema into a separate PostgreSQL test database. For an initialized development environment, apply the migrations with the repository's documented `bin/rails db:migrate` workflow when you are ready to update that database. Existing configured development data was not migrated during implementation.

## Assessment policy

The extensible `hanafi_monetary_v1` rules use Sure's dated daily balances and exact-day stored FX quotes. Amounts stay decimal throughout. Only account IDs authorized for the viewer are selected before aggregation. Review records use the latest effective facts for each date, preserving earlier rows. Beneficial ownership is explicit. A user with read access does not automatically own any fraction of a shared account.

- Cash uses eligible end-of-day cash balances of the same owner as a pool. An identified impermissible-interest deduction applies only on the date confirmed. Restricted cash requires explicit access confirmation.
- A monetary obligation uses the net confirmed Zakatable base and a 2.5% rate at the verified lunar anniversary. The inherited Hawl follows the documented Umm al-Qura lookup. Temporary positive-balance dips do not terminate an active Hawl. A verified disappearance of gross Zakatable assets does. Internal transfers recorded the same day are handled by pooled balances. Cross-date recorded transfers require reconciliation.
- Nisab can use the inherited Palestinian decision table in JOD or a selected gold or silver standard with a dated pure-metal quote. The coded reference weights are 87.48 g for gold and 612.36 g for silver. Standards are explicit assessment settings. A missing quote or conversion is incomplete. Earlier quotes are flagged as stale and never substituted.
- Personal and operating property, vehicles and possessions require verified beneficial ownership and use. Rental property and vehicles are assessed separately from their retained cash income. Trade treatment requires both acquisition for resale and continued trade use. Agricultural assets are surfaced for a separate assessment.
- Gold and silver, including jewellery, require confirmed metal evidence. Supported options are a dated manual metal-only valuation and an explicitly selected fine-content method using weight, purity, and an exact-day quote. Stones and a duplicated underlying asset must be excluded from the supplied facts. Pure-content valuation is a configurable implementation choice that needs confirmation for disputed alloys.
- Inventory uses the verified Sure balance for assets purchased and held for resale. Operating equipment stays separate. The account review asks whether another record represents the same asset.
- Debt deductions require an explicit selected policy and a dated confirmation of actual eligible unpaid principal, capped at the materialized debt balance. A loan schedule can suggest principal for a selected period. Scheduled amounts, credit limits, and projected interest are not automatically deducted.
- Stored assessments retain their rule version, period, amounts, price evidence and account breakdown. A compatible saved period provides the next opening anchor. Earlier confirmed obligations stay visible when current wealth changes. Payments are records of payments already made and do not send money or create a Sure transaction.

The mode and exact supporting evidence should be confirmed for the intended deployment. Sources include [Darul Ihsan's Hanafi Zakah Guidelines](https://darulihsan.com/index.php/q-a/zakat/item/5228-zakah-guidelines-hanafi), [National Zakat Foundation's published calculation principles](https://nzfworldwide.com/wp-content/uploads/2022/03/NZF_Zakat-Calculation-Principle-No.1.pdf#page=8), and the existing [cash rule sources](fiqh_rules.md).

## Coverage and limits

The seven supported account families are cash, metals, property, vehicles, personal possessions, liabilities, and inventory. Advanced securities, funds, cryptocurrencies, pensions, livestock, and other special categories stay visible as unsupported or requiring review. Daily valuations and effective-dated facts are required where they affect Hawl. Manual metal valuations and debt amounts apply to the exact date entered. There is no bundled production market feed in this branch. The validated quote table is the manual source, with no external API key or new environment variable required.

Do not treat the preview as a fully approved calculation for every case. Historical windows without evidence, uncertain transfer timing, the inherited calendar's unsupported dates, unresolved gold alloy and debt policies, and missing FX or metal prices require review. The branch demonstrates the workflow with verified data and retains the existing local preview gate. Live price fetching, automatic validation of reported principal payments, and a bulk review workflow for historical confirmations remain outside the implementation.

## Checks

Run the model and integration tests in `test/models/zakat`, `test/controllers/zakat_mvp_test.rb`, `test/controllers/zakat_controller_test.rb`, `test/controllers/zakat_backend_controller_test.rb`, and `test/integration/zakat_recalculation_test.rb`. The Chrome system tests are in `test/system/zakat_lens_test.rb` and `test/system/zakat_hanafi_workflow_test.rb`. Use the existing devcontainer Selenium service. See the repository testing guide for the full checks required before pushing or opening a PR.

## Verification results

- The scoped integration and regression run passed 413 tests with 2,367 assertions. It covered Zakat, existing transaction flows, the API transactions controller, and the Sure Chrome preview tests.
- The final focused run passed 76 tests with 498 assertions. Its Chrome workflow saved the assessment settings and an account review through the existing UI, selected a historical date, displayed the calculated amount, and saved the assessment.
- RuboCop and ERB lint passed for the Zakat implementation. The PostgreSQL test schema was isolated under sure_zakat_hanafi_test. Running the entire repository test suite and executing the development database upgrade are separate from these checks.

## File map

| Area | Main files |
| --- | --- |
| Calculation policy and engine | `app/models/zakat/calculator.rb`, `hanafi_rules.rb`, `hawl.rb`, `umm_al_qura.rb`, `palestinian_nisab.rb` |
| Authorized financial inputs and presentation mapping | `app/models/zakat/assessment.rb`, `financial_data.rb`, `prices.rb`, `snapshot.rb` |
| Settings and assessment persistence | `app/models/zakat/profile.rb`, `position.rb`, `metal_quote.rb`, `assessment_record.rb`, `payment.rb`, `account_setting.rb` |
| Rails actions and five-tab interface | `app/controllers/zakat_controller.rb`, `app/helpers/zakat_helper.rb`, `app/views/zakat/`, `config/routes.rb`, `config/locales/views/zakat/en.yml` |
| Schema and existing balance rebuild flows | `db/schema.rb`, the two migrations above, and the backend branch's transaction and import changes |

For the complete file list with additions and modifications, run `git diff --name-status c326060d9 codex/zakat-hanafi-integration`.
