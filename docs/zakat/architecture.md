# Assessment data flow

```mermaid
flowchart LR
  Entries[Entries and imports] --> Sync[Account sync]
  Sync --> Balances[Daily balances]
  Balances --> Ledger
  Positions[Viewer's dated positions] --> Ledger
  Quotes[Stored FX and metal quotes] --> Prices
  Ledger --> HawlTracker
  Prices --> HawlTracker
  Payments --> HawlTracker
  HawlTracker --> Snapshot
  Snapshot --> Overview
  Snapshot --> History[Saved assessment comparison]
```

The controller resolves the assessment date and viewer. Assessment reads committed inputs under repeatable read, or participates in the caller's transaction. Ledger indexes dated balances by account and uses binary search. The tracker checks positive quantities midyear and values the endpoints. Monthly figures are calculated separately so their missing observations cannot invalidate a completed obligation.

| Table | Data used |
| --- | --- |
| zakat_profiles | User, reporting currency, anchor, anchor confirmation, metal and loan policies |
| zakat_positions | User, accessible account ID, effective date, category, ownership fraction, facts |
| zakat_metal_quotes | User, metal, date, price per gram, currency, source |
| balances, exchange_rates, transfers, syncs | Materialized balances, dated conversions, confirmed transfer legs and sync state |
| zakat_assessments | User, opening and due date, currency, amount, stored breakdown, rule version, input digest, supersession links |
| zakat_payments | Assessment, payment date, amount, request ID, note |
| zakat_account_settings | Older cash settings can prefill the ownership field when creating a dated review. |

An add, edit, delete or import reserves a balance sync. If deletion happens after a worker has materialized history, a successor rebuild is required. The existing family sync toast refreshes each signed-in viewer’s own page. Live assessments reread the rebuilt balances. A saved year is compared with its recalculated inputs. Recalculation under the user lock creates a successor and moves payments atomically. The original version remains available in history.

All live balances, transfers and positions are restricted to the viewer’s accessible accounts. Profiles, quotes, payments and saved history are per user. Historical contributions from accounts no longer accessible are grouped without names or IDs. Guest and preview restrictions apply to the controller.

| Test location | Coverage |
| --- | --- |
| test/models/zakat/golden_test.rb | Named G scenarios cover the rate, pooling, holding period, assets, debts, quotes, transfers, ownership and sync states. |
| test/models/zakat/decision_test.rb | G13 and G27 cover Hijri reference dates, clamp, range and leap day. The registry test checks translations and severities. |
| test/models/zakat/assessment_test.rb and hanafi_rules_test.rb | Mixed assets, excluded categories, classification, dated facts and valuation. |
| test/controllers/zakat_mvp_test.rb | G17 and G20 cover authorization, versions, idempotent saving and recording payments. |
| test/integration/zakat_recalculation_test.rb | Real entry changes, imports, balance sync, worker races, FX and ownership. |
| test/system/zakat_hanafi_workflow_test.rb | Browser workflow from settings through assessment and saving. |
