---
name: catch-up
description: Summarise what has come in by email and WhatsApp through 3PO since a time the human names (default since yesterday), from the list of mail received, grouped by matter - what needs a reply or decision, dates not yet in Calendar or Reminders, and what is just for information. Use for "catch me up", "what did I miss", "summarise my emails/messages", "sources summary".
---

# Catch up on email and WhatsApp

Follow the [3PO operating contract](../../references/3po-contract.md), especially its rules for reading 3PO's data and searching mail.

Read only until the human asks for a change. Never send, dismiss or mark anything.

## What can be covered

A catch-up covers four things, and must say so:

1. **Mail that arrived.** `list_mail` lists the Inbox mail 3PO has collected in the window: sender, subject, time, To/Cc and whether the human replied. It reaches back 30 days; it doesn't include Sent, Archive or mail that arrived after 3PO's last check.
2. **What 3PO already assessed.** 3PO's background pass reads new mail and keeps what matters: `read_attention` (`emails` still being followed up, and the saved brief's take on mail) and `read_review_inbox` (open items).
3. **Matters searched by name.** `search_mail` on people, organisations and topics, mainly sent mail, so you can see whether the human already replied, and for mail older than 30 days.
4. **WhatsApp**, when access is on: recent messages from selected chats.

## Steps

1. **Window.** From the time the human gives; default the start of yesterday.
2. **List the mail.** `list_mail` with the window's start date, end null (or the day after the window), offset 0; then `nextOffset` until it is null. Note each account's `lastArrivalCheck` from coverage. If 3PO has no `list_mail` (an older version), skip this step and rely on steps 3 to 5.
3. **3PO's assessments.** `read_attention` and `read_review_inbox` (offset 0, then `nextOffset`). Keep open items and follow-ups whose dates are still ahead.
4. **Read what may need something.** From the list, set aside newsletters, promotions and automated notices by sender and subject (count them). For the rest, `read_email` on messages whose sender or subject suggests a question, request, decision or date, unless step 3 already covers them. Up to about ten; say if there were more. `replied: true`, or the human being only in Cc, makes a reply less likely to be expected.
5. **Already answered?** For each matter that seems to need the human and isn't marked replied, `search_mail` in sent with the person's name or a subject keyword over the window; `continue_mail` until coverage says it is complete. Search inbox too only for people and topics the human names, matters older than the list reaches, or when `list_mail` was unavailable (then up to five live matters: senders and subjects from step 3, the saved brief, current projects).
6. **WhatsApp.** `list_whatsapp_chats`; if it works, `search_whatsapp` with `chat: null`, empty query, the window as start and end, `page: "0"`, then later pages while messages are still inside the window (maximum page 9).
7. **Already captured?** `read_calendar` from today for 60 days and `read_reminders`, so a date already there is not reported as missing.
8. **Group by matter**, not by source: one person, thread, organisation or event is one matter, and an email and a WhatsApp about the same thing merge.
9. **Sort each matter:**
   - **Needs you:** a question, request, decision or deadline aimed at the human that is still unanswered (no later reply in sent mail or the chat).
   - **Dates to add:** a dated commitment not yet in Calendar or Reminders.
   - **For information:** worth knowing, nothing to do.
   - Newsletters, promotions and automated notices with nothing to do: count them in one line, don't list them.

## Write

- **Opening line:** the window and exactly what was covered, for example "Since Friday: 46 emails in your Inbox (3PO last checked at 14:05), 9 read in full, sent mail checked for three threads; WhatsApp is off."
- **Needs you**, most urgent first: **who:** what they want, by when. One line each. If nothing does, say so plainly.
- **Dates to add:** date, what, and the natural destination (event or reminder).
- **For information:** one line each.
- **Coverage:** one line naming what wasn't read: mail after 3PO's last check, listed emails not opened, an account with a collection issue, WhatsApp being off.

## After

Offer the obvious next steps: "Add these dates?", "Draft a reply to Sam?", "Search for anyone else you're expecting to hear from?". On the human's yes, add items with the add method and draft replies with the reply method.
