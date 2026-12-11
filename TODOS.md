# TODOS

Deferred work captured during engineering and product reviews. Each item includes
enough context to pick up in 3+ months without losing the reasoning.

---

## TODO: Index-based internal transfer detection

**What:** Replace the row-cap O(n²) scan with a DB-indexed approach for detecting
internal transfers between own accounts.

**Why:** The current plan caps the scan at min(30 days, 1,000 rows) to bound runtime.
This silently misses bi-monthly or quarterly transfers (rent deposits, quarterly tax
payments) outside the 30-day window. A DB index on `(slot_id, betrag, buchungsdatum)`
combined with a counterpartyIBAN lookup eliminates the false-negative window entirely
and makes the query O(1) per candidate instead of O(n).

**Current state:** Unified Inbox ships with the 30-day/1,000-row cap. The bound is
documented in code with a comment. Tagging is non-destructive.

**Pros:** Correct for all date ranges; scales to any transaction volume.

**Cons:** Requires a DB migration (v10) to add the composite index; slight schema
coupling between IBAN and transfer detection logic.

**How to start:** Add `CREATE INDEX IF NOT EXISTS idx_tx_transfer ON transactions
(betrag, buchungsdatum, slot_id)` in a v10 migration. Rewrite `detectInternalTransfers`
to use a GRDB join instead of in-memory comparison. Remove the 30/1,000 cap comment.

**Depends on:** Unified inbox core shipped.

---

## TODO: Cross-account analytics and budgeting

**What:** Cross-account spending analytics: "you spent €800 more this month than last,
mostly at Sparkasse." Net savings ring across all accounts. Income cluster detection
("income cluster on the 1st and 15th"). Category breakdown per bank.

**Why:** Transforms simplebanking from a balance viewer into a financial intelligence
tool. The unified inbox gives users the data — analytics gives them the insight.
All transaction data is already in the DB after unified inbox ships.

**Current state:** Not started. Unified inbox is the required foundation.

**Pros:** High user value; no new data collection required (data is already local);
fits the macOS menu bar app format (summary view in flyout).

**Cons:** Significant product scope — needs its own design session (/office-hours)
before engineering. Category and merchant data quality matters a lot for analytics
accuracy.

**How to start:** Run /office-hours on "cross-account analytics for simplebanking."
Key questions: what's the primary metric (net savings? spending delta? category totals)?
What's the UI surface (flyout extension? separate panel? weekly digest notification)?

**Depends on:** Unified inbox core shipped.

---

## TODO: Per-account switch "include pending debits in the balance"

**What:** A per-account setting (default off) that makes the main balance show
booked minus pending debits, instead of only offering that figure as the
"Verfügbar" position in the subtitle. Planned for after 2.5.1.

**Why:** User request (2026-12-11). Some banking apps (Finom, ING) already show the
reduced balance, so the two apps disagree at first glance. The "Verfügbar" line exists
but is hard to find: it only appears after clicking through the subtitle icon.

**Current state:** The maths is done and tested: `AvailableBalance.compute`, pending
credits deliberately excluded. Shown in flyout and transaction list via
`BalanceSubtitleSwitch` (style 4). The main number is always the booked balance.

**Watch out:**
- *Double deduction.* Balance and transactions are fetched separately, and
  `loadTransactionsOnStart` is off by default. A pending debit that has since been
  booked would be subtracted twice while the list is stale. Only deduct when the
  transactions are at least as recent as the balance; otherwise show the booked balance.
- *Bank already deducts.* If the bank reports a balance that already nets pending
  debits, the switch would subtract them again. Check what YAXI delivers for Finom first.
- *One number everywhere.* `simplebanking.cachedBalance.<slotId>` is read by the menu
  bar, flyout, sidebar, all-accounts view, App Intents, CLI and MCP. Keep that key as
  the booked balance and derive the displayed figure in one shared place.
- *Movement arrow.* `Saldobewegung` compares consecutive balances. It must keep comparing
  booked balances, or a new pending debit triggers it and the booking triggers it again.
- *Open recurring costs.* "Verfügbar bis Gehalt" subtracts open fixed costs. Check that a
  pending fixed cost is not subtracted both there and in the reduced balance.

**How to start:** Add a `Bool` to `BankSlotSettings` (decode with default `false`, like
`creditLimitIncluded`) and a toggle next to the overdraft override in `SettingsPanel`.
Put the decision in a pure function (booked, pending, both timestamps, setting) and test
it, including the stale-list case. When active, hide the "Verfügbar" subtitle, which
would repeat the main number.

**Depends on:** 2.5.1 shipped.
