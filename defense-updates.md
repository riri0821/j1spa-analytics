# Defense deck and script updates

Measured from the live system on **1 December 2026**, after the November fill (data now runs
2 Nov → 30 Nov) and with the forecast fixes in commit `a2a9350`.
**The forecast and advisory numbers below only match the live screens once the 4 commits are
pushed and deployed** (Vercel for the app, Render for the forecasting service).

Rule kept throughout: slide order stays, each slide change has its matching script lines in the
same place, and every number in the script equals the number on the slide.

---

> **Status (1 Dec):** the script Google Doc is updated (Slide 11 text, Slide 13 margin, the Q&A
> table, the Tools section removed, Thank You renumbered to Slide 15). The deck now has 14 pages
> (the Tools slide was removed), so after the new page 11 it has 15, matching the script.
> Still to do in Canva: add new page 11, and on the UAT slide change box 4 to
> "Comments recorded; no corrections needed".

## The one structural fix: add the missing slide

The deck has 15 pages and the script 16. **Results: Forecasting and Decision Support** (script
Slide 11) is not in the deck. Insert it as **new page 11**, between *Results: Stress Test* and
*User Acceptance Testing*. After that the deck has 16 pages, and deck page N = script Slide N
all the way through. No other renumbering is needed.

### New page 11: Results: Forecasting and Decision Support

**Subtitle bar:** Best of five models chosen per item by lowest MSE; every advisory shows its reason

**Left table: Forecasting models**

| Model | How it works | Best for | Items selected |
|---|---|---|---|
| Moving Average | Average of recent months | Stable demand | 93 |
| Weighted Moving Average | Recent months count more | Slowly shifting demand | 50 |
| Linear Regression | Straight-line trend | Steadily rising or falling demand | 149 |
| ARIMA(1,1,1) | Past values and past errors | Irregular demand | 145 |
| Holt-Winters | Level, trend and season | Seasonal demand | 137 |

Caption: *574 items with at least 24 months of history, 6-month back-test, lowest MSE wins.*

**Right table: Decision support rules**

| Advisory | Raised when | Action |
|---|---|---|
| Low Stock | Stock is at or below the reorder point (R-01) | Reorder now |
| Demand Spike | 30-day forecast is more than 30% above the 12-week average, and at least 5 units (R-04 to R-06) | Check supply, stock up |
| Overstock | Stock is over 3× the reorder point, and the item is slow-moving or has more than 90 days of supply (R-07 to R-09) | Hold orders, promote |
| No Action Needed | None of the above | Nothing changes |

**Callout cards:**
- **J1-0455 SND brake pad:** 5 in stock, reorder point 2 → forecast **7.05 units** in 30 days → runs out in **about 21 days** → **stockout risk**
- **52 Low Stock · 19 Demand Spike · 33 Overstock · 472 No Action** (576 products)

### Script for Slide 11 (replaces the current Slide 11 text)

> For forecasting and decision support: the best of five models is chosen per item by the lowest MSE, and every advisory shows its reason.
>
> On the left are the five forecasting models. [Point to each row.]
>
> The Moving Average takes the average of recent months. It is best for stable demand.
>
> The Weighted Moving Average counts recent months more. It is best for demand that shifts slowly.
>
> Linear Regression fits a straight-line trend. It is best for demand that is steadily rising or falling.
>
> ARIMA(1,1,1) uses past values and past errors. It is best for irregular demand.
>
> Holt-Winters tracks level, trend and season. It is best for seasonal demand.
>
> Each item is back-tested on the last six months, and the model with the lowest MSE is selected. In our results, no single model won everywhere. Across the 574 items with at least 24 months of history, Linear Regression was selected for 149 items, ARIMA for 145, Holt-Winters for 137, Moving Average for 93 and Weighted Moving Average for 50.
>
> On the right are the decision support rules. [Point to each row.]
>
> Low Stock is raised when the stock is at or below the reorder point. The suggested action is to reorder now.
>
> Demand Spike is raised when the 30-day forecast is more than 30 percent above the 12-week average, and at least 5 units. The action is to check supply and stock up.
>
> Overstock is raised when the stock is over three times the reorder point, and the item is slow-moving or has more than 90 days of supply. The action is to hold orders and promote the item.
>
> No Action Needed means none of the above, so nothing changes.
>
> Every advisory shows its rule trace, and the owner can override it. For example, the SND brake pad, J1-0455, has 5 in stock, above its reorder point of 2. But its forecast is 7.05 units for the next 30 days, so the stock runs out in about 21 days, and the system flags a stockout risk.
>
> Across all 576 products, the module gave 52 Low Stock, 19 Demand Spike, 33 Overstock and 472 No Action Needed.

**Why the rule wording changed (not just the numbers):** the old script said Low Stock is also
raised when an item "runs out within the 30-day lead time", and that Overstock needs "more than
90 days of supply". The system does not work that way: Low Stock fires on stock ≤ reorder point
only (the 30-day checks R-02/R-03 appear in the trace but do not raise it), and Overstock fires on
slow-moving **or** more than 90 days of supply. A panelist opening Decision Support would see
J1-0455 with no Low Stock advisory, which would contradict the old wording. The new wording matches
the code; the stockout-risk flag in the example comes from the Forecasting screen.

---

## Other slides

| Deck page | Change on the slide | Change in the script |
|---|---|---|
| 1–8 | None | None |
| 9 Results: Testing | None. Its figures are the 13 Nov test run, and "0 production vulnerabilities" is true again once the Next.js 16.4.6 commit is deployed | None |
| 10 Results: Stress Test | None | None |
| **11 (new)** | Add the slide above | Replace Slide 11 text as above |
| 12 User Acceptance Testing | **Decision needed:** box 4 says "Comments recorded and corrections made"; the script says "no correction was needed". Make them agree | Same |
| 13 Conclusions | Card 2 can stay as is | Objective two: "On 1 December, it showed a 29.79 percent gross profit margin over the last 90 days." (was 28.06 on 13 November) |
| 14 Recommendation | None | None |
| 15 Recommendation: Tools | **Decision needed:** fill it from the script's Slide 15 text, or remove it. Either way fix the typo "algorithims" → "algorithms" | If removed, delete the Slide 15 section |
| 16 Thank You | None | None |

## Likely panel questions (script table)

| Question | New short answer |
|---|---|
| Why is a demand spike rare (only **19**)? | Rule R-06 needs at least 5 units of expected demand, so a change of one or two units on a slow item is not reported as a spike. |
| Why is the margin **29.79%** when the yearly margin is 25.9%? | Services started in October 2026 and earn revenue at no cost, which lifts the recent 90-day margin. (2025's full-year margin is 25.93%; 2026 so far is 27.13%.) |

All other answers still hold.

---

## Live figures, for reference (1 Dec 2026)

| Figure | Value |
|---|---|
| 90-day gross profit margin (dashboard) | 29.79% (+3.86% vs previous 90 days) |
| Total units in stock | 3,546 |
| Restocking items (critical) | 52 |
| November 2026 gross / net | ₱737,014.00 / ₱238,811.43 |
| 2026 so far gross / net | ₱6,923,776.50 / ₱1,878,307.49 (27.13%) |
| 2025 gross / net | ₱6,608,068.50 / ₱1,713,294.66 (25.93%) |
| Product ledgers consistent | 576 of 576, 0 negative balances |
| Data range | through 30 Nov 2026 17:48; nothing dated 1 Dec or later |

## Demo tips

- The dashboard's **Gross & Net Sales** chart opens on the current month. In December it shows
  **₱0.00** because nothing is recorded yet. Click the **‹** (previous period) arrow once to
  show November before presenting it.
- **Warm up the forecasts before you present.** On Render, the first forecast for an item takes
  about **30–40 seconds** (the ARIMA and Holt-Winters fits run on Render's slow shared CPU; the
  same fit takes under half a second on a normal PC). After that the result is cached and comes
  back in about **3 seconds**, and the keep-warm ping every 5 minutes keeps the cache alive. So,
  30 minutes before the defense, open **Forecasting → Run comparison** once for every item you
  plan to show (at least **J1-0455**), with the same horizon you will use (30 days).
- Measured after deploying on 1 Dec: J1-0455 → Linear Regression, 7.05 units, 21.3 days,
  stockout risk; Decision Support → 52 / 19 / 33 / 472. These match the slide numbers above.
