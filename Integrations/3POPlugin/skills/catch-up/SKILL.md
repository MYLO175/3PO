---
name: catch-up
description: Summarise what has come in by email and WhatsApp through 3PO since a time the human names (default since yesterday), grouped by matter - what needs a reply or decision, dates not yet in Calendar or Reminders, and what is just for information. Use for "catch me up", "what did I miss", "summarise my emails/messages", "sources summary".
---

# Catch up on email and WhatsApp

Follow the [3PO operating contract](../../references/3po-contract.md).

Read only until the human asks for a change. Never send, dismiss or mark anything.

## What the tools can reach

- **Mail.** 3PO's tools cannot list a whole inbox. 3PO's own background pass assesses new mail; `read_attention` returns those assessments (email follow-ups and Review acknowledgements, each with what the email asked) and `read_review_inbox` the open items. For anything else, `search_mail` matches sender and subject keywords only (one to five terms, at least two letters each), at most three previews per call; `read_email` reads one message by its issued ID.
- **WhatsApp.** `list_whatsapp_chats`, then `search_whatsapp` with an empty query for recent messages (30 per page, newest first, up to 90 days). If access is off, say it can be turned on in 3PO under Settings, Sources, WhatsApp, PA chat access.

## Steps

1. **Window.** From the time the human gives; default the start of yesterday.
2. **Mail 3PO assessed.** `read_attention` and `read_review_inbox` (offset 0, then `nextOffset`). Keep items received or acknowledged inside the window, plus any older follow-up still open.
3. **Mail by matter.** For people, organisations or topics the human names, or that are clearly live (named in step 2, in their current projects, or in the saved brief), run `search_mail` over the window on inbox and sent. Sent mail shows whether they already replied. Read the few emails that matter with `read_email`. Stop when the matters are covered; do not trawl.
4. **WhatsApp.** `search_whatsapp` with `chat: null`, empty query, the window as start and end, `page: "0"`, then later pages while messages are still inside the window (maximum page 9).
5. **Already captured?** `read_calendar` from today for 60 days and `read_reminders`, so a date already there is not reported as missing.
6. **Group by matter**, not by source: one person, thread, organisation or event is one matter, and an email and a WhatsApp about the same thing merge.
7. **Sort each matter:**
   - **Needs you:** a question, request, decision or deadline aimed at the human that is still unanswered.
   - **Dates to add:** a dated commitment not yet in Calendar or Reminders.
   - **For information:** worth knowing, nothing to do.
   - Newsletters, promotions and automated notices with nothing to do: count them in one line, don't list them.

## Write

- **Opening line:** the window and what was covered, for example "Since yesterday morning: 5 emails 3PO assessed, 3 searched threads, 2 WhatsApp chats."
- **Needs you**, most urgent first: **who:** what they want, by when. One line each.
- **Dates to add:** date, what, and the natural destination (event or reminder).
- **For information:** one line each.
- **Coverage:** one line on gaps (Mail refresh incomplete, WhatsApp off, older than a tool reaches).

## After

Offer the obvious next steps: "Add these dates?", "Draft a reply to Sam?". On the human's yes, add items with the add method and draft replies with the reply method.
