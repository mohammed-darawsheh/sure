# Hanafi rule register

| Rule ID | Rule | Application behavior | Source |
| --- | --- | --- | --- |
| H-ELIG-1 | Personal eligibility | Assumes a fully responsible adult Muslim owner. | al-Hidāya |
| H-ELIG-2 | Full ownership | Apply the declared fraction. Shared accounts default to zero and restricted assets require review. | AAOIFI §3/2/1 |
| H-ELIG-3 | Interest | Subtract recorded ineligible cash from each applicable cash value, bounded at zero. | Fiqh al-Zakāh |
| H-RATE-1 | Lunar rate | Multiply net wealth by 0.025, then round half up to the currency’s minor unit. | Sunan Abi Dawud 1573 |
| H-YEAR-1 | Lunar year | Use civil dates and ICU Umm al-Qura month starts. | ICU islamic-umalqura |
| H-YEAR-2 | Absent anniversary day | Clamp day 30 to day 29 if necessary. | Application calendar convention |
| H-NISAB-1 | Gold threshold | Use 85 g of pure gold. | AAOIFI Standard 35 |
| H-NISAB-2 | Threshold value | Convert the gold quote into the assessment currency for the decision date. | AAOIFI Standard 35 |
| H-NISAB-3 | Pooling | Combine eligible metals, cash and trade wealth by value. | Radd al-Muḥtār |
| H-NISAB-4 | Choice of standard | The product uses gold for all monetary wealth. Hanafi opinions also favor silver for cash in the interests of recipients. | Radd al-Muḥtār and Fiqh al-Zakāh |
| H-HAWL-1 | Start | Open a year when eligible net wealth reaches nisab. | al-Hidāya |
| H-HAWL-2 | Two ends | A positive holding below nisab during an active year preserves the year. | al-Hidāya |
| H-HAWL-3 | Total loss | Reset the year on loss of the entire eligible pool. | al-Hidāya |
| H-HAWL-4 | Anniversary | Assess net wealth if the end threshold is met. Resume detection after a shortfall. | al-Hidāya |
| H-HAWL-5 | Acquired wealth | Pool eligible midyear acquisitions at the same anniversary. | al-Hidāya |
| H-HAWL-6 | Subsequent years | Each qualifying anniversary also starts the next year. | al-Hidāya |
| H-HAWL-7 | Known date | Accept a declared anchor subject to an opening valuation. | Personal date convention |
| H-DEBT-1 | Claimable debts | Deduct eligible liabilities when testing the net base. | al-Hidāya |
| H-DEBT-2 | Short-term debts | Deduct credit cards, other short-term liabilities and overdrafts. | al-Hidāya |
| H-DEBT-3 | Installments | Cap manual or scheduled principal at outstanding debt. Policy allows next-lunar-year principal or full balance. | Mufti Muhammad Taqi Usmani, Contemporary Fatawa |
| H-DEBT-4 | Unpaid zakat | Deduct earlier live obligations less matching payments through the valuation date. | al-Hidāya |
| H-DEBT-5 | Debt ceiling | Floor the net base at zero. | al-Hidāya |
| H-CASH-1 | Bank and cash balances | Apply ownership and eligible interest deductions to recorded balances. | AAOIFI §5/1/1 |
| H-METAL-1 | Jewellery | Include owned gold and silver, including personal jewellery. | Radd al-Muḥtār |
| H-METAL-2 | Fine content | Value weight times purity times price, or use a declared metal-only value. | AAOIFI §5/1/2 |
| H-METAL-3 | Alloys | Exclude below 50% purity unless bought and held for resale. | al-Hidāya, application purity convention |
| H-TRADE-1 | Trade intention | Require resale purpose at acquisition and assessment. Use market balance. | al-Hidāya |
| H-EXEMPT-1 | Personal assets | Exclude personal residences, vehicles and operating possessions. | al-Hidāya |
| H-EXEMPT-2 | Rental property | Exclude the building. Retained rents enter the cash pool. | AAOIFI §3/1/4 |
| H-AGRI-1 | Agriculture and livestock | Exclude identified agricultural activity. These assets need a separate calculation. | AAOIFI §3/1/2 |
| H-INV-1 | Investment cash | Include the owned cash component in full. | AAOIFI §5/1/1 |
| H-INV-2 | Trading holdings | Include current market value. | AAOIFI §4/2 |
| H-INV-3 | Income holdings | Use the declared zakatable fraction. Unknown fractions use a disclosed full-value estimate. | Contemporary Fatawa and application fallback |
| H-INV-4 | Crypto | Include market value with a disclosed assumption. | Application policy, subject to scholarly disagreement |
| H-INV-5 | Retirement | Exclude tax-deferred and tax-advantaged holdings unless the owner confirms access. | Application accessibility convention |
| H-RECV-1 | Receivables | Deferred for a future release. No receivable-specific treatment. | al-Hidāya |
| H-PAY-1 | Recordkeeping | Payments offset a saved obligation. Recording a payment creates no bank entry. | Application accounting convention |
| H-PAY-2 | Advances | Advance allocation to open years is outside the implemented payment workflow. | al-Hidāya |

The underlying obligation and recipients are discussed in Qur’an 9:34–35 and 9:60. The lunar holding period is also discussed in Sunan Ibn Majah 1792. For the classical references, see Kitāb al-Zakāt in al-Marghīnānī’s *al-Hidāya* and Ibn ʿĀbidīn’s *Radd al-Muḥtār*. Modern references include Yusuf al-Qaradawi’s *Fiqh al-Zakāh* and Mufti Muhammad Taqi Usmani’s *Contemporary Fatawa*. The rule register distinguishes the application’s modeling decisions from the cited principles.

[AAOIFI Standard 35](https://estandards.aaoifi.com/aaoifi-standards/ss-35-zakah) · [National Zakat Foundation calculation principles](https://nzfworldwide.com/wp-content/uploads/2022/03/NZF_Zakat-Calculation-Principle-No.1.pdf)
