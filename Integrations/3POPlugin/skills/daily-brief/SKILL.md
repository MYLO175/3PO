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
3. **3PO's saved brief.** `read_attention`. Use its brief, email follow-ups and Review acknowledgements as background, and its coverage lines to judge freshness. It is saved, not a fresh scan.
4. **Schedule.** `read_calendar` from the day to four days after it (end is exclusive). The day itself is the brief; the next three days feed "Coming up".
5. **Due.** `read_reminders`: keep reminders due on the day and overdue ones. `read_life_items` with `unfinished: true`, `dueBefore` seven days after the day, blank `query`, `root: null`, `deleted: false`, `maxMinutes: null`: project tasks due soon.
6. **Needs you.** `read_review_inbox` from offset 0 for open Review items. From `read_attention`, keep only follow-ups that still ask something of the human and are not yet past.
7. **Messages.** If `list_whatsapp_chats` works, `search_whatsapp` with an empty query, `chat: null`, `page: "0"`, from the day before to the day after. Note only messages that ask the human something. If WhatsApp access is off, mention it once in the coverage line.
8. **Weather.** `read_weather` when the day is today or tomorrow.

## Write

Default shape (skip any section with nothing in it):

- **One line** on the shape of the day: clear, busy, or built around one thing.
- **Schedule:** all-day items, then timed events in order with start-end times and place when known. Flag clashes, back-to-back runs and gaps of an hour or more.
- **Due:** reminders due today, then overdue ones marked with how overdue. Project tasks due this week with their project.
- **Needs you:** one line each: who, what they want, by when. Include open Review items.
- **Coming up:** the two or three most notable things in the next three days.
- **Weather:** one line, only when it affects plans.
- **Coverage:** one short line only when something was missing or stale (Mail refresh incomplete, WhatsApp off).

Keep it short and plain. No IDs, no source dumps. Say "nothing in the calendar" rather than inventing structure.

## After

Offer at most two concrete next steps that follow from the brief, such as "Move the overdue reminder to Tuesday?" or "Draft a reply to Sam?". Make a change only when the human asks, using the add method for Calendar, Reminders and tasks.
