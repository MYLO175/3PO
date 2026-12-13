---
name: monthly-brief
description: Give a monthly brief from 3PO - the month ahead week by week (big dates, deadlines, trips, busy weeks, project milestones) plus things to sort and a short look back at the past month. Use for "monthly brief", "what's coming up this month", "plan January", end-of-month reviews. Use weekly-brief for the next seven days.
---

# Monthly brief

Follow the [3PO operating contract](../../references/3po-contract.md).

Read only; propose changes, make them only when asked.

## Gather

1. **The month.** A named month is that calendar month. "This month" is the rest of the calendar month when ten or more days remain, otherwise the next 30 days; say which you used. The look back is the month (or 30 days) before.
2. **Their rules.** `read_instructions` with target `brief`: its tone and fixed lines apply here too.
3. **Calendar.** `read_calendar` for the month ahead and, separately, the month behind (each at most 90 days, end exclusive).
4. **Due.** `read_reminders`: dated ones inside the month, overdue ones and undated ones. One `read_life_items` overview (see the contract) for project milestones and tasks due in the month.
5. **Dates in mail.** `read_attention`: `emails` whose date (in the summary or evidence) falls inside the month. Check each against the calendar and reminders.
6. **Bookings (optional).** When the human asks about travel or events, `search_mail` on inbox only, the last 14 days, two terms per call (for example `booking`, `confirmation`), `continue_mail` until complete. Stop after a failed call and note it in Coverage.

## Write

Skip any section with nothing in it.

- **One line** on the month: its shape and its biggest date.
- **Week by week:** for each week, the notable things only. Group recurring and routine items ("6 lectures, 2 lessons") and call out the busiest week.
- **Key dates and deadlines:** date, what, days left.
- **Projects:** milestones and deadlines falling in the month, with their project.
- **To sort:** dates found in mail but missing from the calendar; overdue or undated items that need a date; decisions waiting; repeating events that look out of place (a term-time series continuing through a holiday, say).
- **Last month:** three bullets on what happened and what is still open.
- **Email and WhatsApp / coverage:** one line, including anything that couldn't be checked.

Link items about the same thing across sources, as in the daily brief.

## After

Offer to add the missing dates, set reminders ahead of deadlines or tidy the odd repeating events. Save only on the human's yes, using the add method.
