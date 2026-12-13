---
name: daily-brief
description: Give the human's daily brief from 3PO for today or a named day - schedule and free time, reminders and project tasks due, email and messages that need them, Review items and weather. Use for "brief me", "daily brief", "what's on today/tomorrow", "plan my day". Use weekly-brief for the week ahead and catch-up for only email and WhatsApp.
---

# Daily brief

Follow the [3PO operating contract](../../references/3po-contract.md).

Read only; never save, dismiss or change anything while briefing.

## Gather

1. **The day.** Today unless the human names another ("tomorrow", "Friday"). Use the conversation's current date and the human's local time.
2. **Their rules.** `read_instructions` with target `brief`. The human's Brief instructions decide what to include and how it reads; they win over the defaults below.
3. **3PO's saved brief.** `read_attention`. Use its brief as background and its coverage lines to judge freshness; it is saved, not a fresh scan. `reviewAcknowledgements` are already dismissed.
4. **Schedule.** `read_calendar` from the day to four days after it (end is exclusive). The day itself is the brief; the next three days feed "Coming up".
5. **Due.** `read_reminders`: keep reminders due on the day and overdue ones. `read_life_items` overview (see the contract) and keep project tasks due within the next seven days.
6. **Needs you.** `read_review_inbox` from offset 0 for open Review items. From `read_attention`'s `emails`, keep only ones that still ask something of the human and whose date (in the summary or evidence) is today or later.
7. **Messages.** If `list_whatsapp_chats` works, `search_whatsapp` with an empty query, `chat: null`, `page: "0"`, from the day before to the day after. Note only messages that ask the human something.
8. **Weather.** `read_weather` when the day is today or tomorrow.

## Connect

Link items about the same thing across sources before writing: a reminder to order something and a booked delivery, an email and the event it set up, an overdue task and the deadline behind it. Say what the link means ("probably already done").

## Write

Default shape (skip any section with nothing in it):

- **One line** on the shape of the day: clear, busy, or built around one thing.
- **Schedule:** all-day items, then timed events in order with start-end times and place when known. Flag clashes, back-to-back runs and gaps of an hour or more.
- **Due:** reminders due today, then overdue ones marked with how overdue. Project tasks due this week with their project.
- **Needs you:** one line each: who, what they want, by when. Include open Review items.
- **Coming up:** the two or three most notable things in the next three days.
- **Weather:** one line, only when it affects plans.
- **Email and WhatsApp:** one line on what was checked and what stood out, in the wording the Brief instructions ask for; include gaps such as an incomplete Mail refresh or WhatsApp being off.

Keep it short and plain. No IDs, no source dumps. Say "nothing in the calendar" rather than inventing structure.

## After

Offer at most two concrete next steps that follow from the brief, such as "Move the overdue reminder to Tuesday?" or "Draft a reply to Sam?". Make a change only when the human asks, using the add method for Calendar, Reminders and tasks.
