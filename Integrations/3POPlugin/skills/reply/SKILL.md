---
name: reply
description: Draft two or three reply options for an email or WhatsApp message using 3PO's context - the thread, whether the human already replied, related messages, their real free times and what 3PO knows about the person - each in its own block ready to copy. Use for "help me reply to ...", "draft a response to ...", "what should I say to ...", "what needs a reply?". It never sends; 3PO's email and WhatsApp are read-only.
---

# Draft a reply

Follow the [3PO operating contract](../../references/3po-contract.md), including its mail-search rules.

Nothing is sent. Never say or imply a reply was sent.

## Find the message

- **Pasted:** use it and skip the search.
- **Named** (a person or subject): if it arrived in the last few days, `list_mail` over those days finds it fastest; otherwise `search_mail` with the sender's name or a subject keyword over a short window, inbox first, `continue_mail` until complete. Then `read_email` on the right one. If several match, take the latest and say which. For WhatsApp, `list_whatsapp_chats` to find the chat, then `search_whatsapp` in it.
- **Not named** ("whatever needs a reply"): start from `read_review_inbox` and `read_attention` items that ask the human for a reply, newest first. Then `list_mail` for the last three days (start three days ago, end null, offset 0): personal messages with `replied: false` and the human in To are candidates; skip newsletters and automated senders. Check sent mail for each one's subject to see whether it's already answered. If none is open, say so and offer the most recent personal email instead.

## Read the context

1. **The thread:** earlier messages with the same subject or person, and whether the human has already answered (sent folder, a few days at a time).
2. **Who it's for:** `list_mail` and `search_mail` give `to` and `cc`. If the human is only in Cc, or the email is addressed to a group, say so, because a reply may not be expected. If `to` is empty or null, say you couldn't tell.
3. **The person and the matter:** `read_memory` with a question about them; `read_context_page` when it belongs to a project.
4. **Times:** when the reply involves meeting, calling or a deadline, `read_calendar` for the days in question and offer only times that are actually free, within the hours the human usually keeps.
5. **Their voice:** the human's own sent emails to this person show greeting, sign-off and formality. WhatsApp replies are short and casual unless the chat says otherwise.

## Write

- Work out what the reply has to do: answer, accept, decline, propose times or ask something.
- Give two or three options that differ in substance (for example accept and propose Tuesday 2pm / politely decline / ask for details), not just in tone. If only one answer makes sense, give it plus a shorter version.
- For each option: a one-line label in bold, then the text in its own code block so it can be copied in one go. Add a subject line only for a new email.
- After the options, list any facts you relied on ("You look free Tuesday afternoon").

Don't add calendar events for proposed times unless the human asks; then use the add method.
