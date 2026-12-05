# Zakat Lens

Enable **Settings → Preferences → Preview features** and open **Zakat**. The assessment pools your accessible, owned monetary assets in one currency. It uses 85 g of pure gold for nisab and a 2.5% rate at an Umm al-Qura lunar anniversary.

1. Open **Zakat → Settings**. Choose a currency and a zakat year anchor. Confirm the date if you know you held nisab then. Otherwise the app looks for a crossing in your balance history.
2. Add the price per gram of pure gold, its currency, observation date and source. Enter silver prices if you own silver. The date beside a warning identifies the observation needed.
3. Under **Assets & Accounts**, review beneficial ownership, acquisition purpose, debts and metal content. A shared account needs your explicit ownership fraction. The earliest review applies to the account's tracked history.
4. Apply an assessment date. Expand each completed year under **Overview** for the calculation. **Monthly estimates** shows how the position changed during the year.
5. Save the assessment to record an obligation. Under **Payments & History**, record payments you already made. When earlier records change, review the recalculated amount before replacing the saved version.

| Result | Meaning |
| --- | --- |
| Complete | The available evidence supports the result, including zero. |
| Estimated | The amount uses one or more listed assumptions. |
| Incomplete | Required evidence is missing. Follow the warning for the affected date. |
| Pending sync | Balances are being rebuilt. |
| Empty | The viewer has no accounts or saved obligations. |
| Unavailable | The installation needs the Zakat schema. |

[Rule register](rules.md) · [Assumptions and limits](assumptions-and-limits.md) · [Architecture and verification](architecture.md)

## Run the example

Use a development user dedicated to the demonstration. The task sets that user's profile and two manual gold quotes. Run `bin/rails "zakat:demo[email@example.com]"`, allow the queued syncs to finish, then apply **2026-06-16** as the assessment date. With the demo accounts alone, the base is JOD 12,100.000 and zakat is JOD 302.500. Rerunning the task reuses the same accounts and entries.

Screenshot placeholders for the overview, account review and payment history.
