---
name: clipboard
description: Clipboard history of the user (WhisperM8 replaces Maccy), including finished dictations and their raw transcripts. Use whenever the user refers to something they copied or dictated instead of pasting it again, in English or German, for example "what I copied", "the error I copied earlier", "from my clipboard", "the link from before", "the screenshot I copied", "what I dictated earlier", "was ich kopiert habe", "aus der Zwischenablage", "den Fehler von vorhin", "der Link von eben", "was ich vorhin diktiert habe". Also when the user invokes /whisperm8:clipboard directly. NOT for transcribing files (whisperm8-transcription) or chat management (whisperm8-chats).
argument-hint: "[last | search words]"
---

# Clipboard history (`whisperm8:clipboard`)

WhisperM8 keeps a searchable clipboard history (on by default, agent access
too; the user can switch either off in Settings > Clipboard). When the user
mentions something they copied, read it here instead of asking them to paste it.

Inside Claude Code chats started by the WhisperM8 app, the `clipboard` tool
(`mcp__whisperm8__clipboard`) lists, searches and reads entries and is the first
choice for that. Putting an entry back (`copy`) and `status` need the CLI below,
as does everything outside such chats (plain terminal, Codex, scripts).

```bash
whisperm8 clipboard status --json           # is it on, may agents read it?
whisperm8 clipboard list --limit 10 --json  # newest first, number 1 is the newest entry
whisperm8 clipboard search "stack trace"    # every word must match, case-insensitive; very long
                                            # texts: only the first and last 256 KB
whisperm8 clipboard get 2 --json            # full text in chunks of 50,000 characters
whisperm8 clipboard get 2 --from 50000      # next chunk (nextFrom in the JSON)
whisperm8 clipboard get 2 --max-chars 0     # everything at once
whisperm8 clipboard get 1 --original        # raw transcript of a rewritten dictation
whisperm8 clipboard copy 2                  # put entry 2 back on the clipboard (app must run)
```

- Numbers follow the newest-first order of `list` (pinned entries count where
  they belong in time). They shift as soon as the user copies or dictates
  something new, so for follow-up calls (`get`, `copy`) use the `id` from
  `list --json` / `search --json`. A number is only right when the user names one himself.
  A unique ID prefix of at least 4 characters works too.
- Finished dictations are in the history too (`dictationMode`, for example
  `Slack`). For "what I dictated earlier" search or list them. When
  `hasOriginal` is true the mode rewrote the text; `get --original` returns
  what the user actually said.
- Quick actions (for example ⇧⌘K "Correct" on selected text) are not
  dictations. Their entries carry `quickActionMode` instead of
  `dictationMode`; `get --original` returns the selected text before the
  rework, nothing the user said. Leave them out when the user asks for
  dictations.
- `get` on an image returns the absolute path of a PNG file: open it with Read.
  On files it returns their paths.
- Typical secrets (API keys, tokens, JWTs, private keys, passwords in
  assignments and `.env` lines) come back as `[REDACTED:…]` by default. Do not try to
  work around that and do not ask the user to switch masking off for you.
- Read the message on Exit 1: the call was wrong, the history is off, or the user
  blocked agent access. In the last two cases tell the user where to switch it on
  (Settings > Clipboard), do not retry. Exit 3 means no such entry. `copy` can also
  end with 4 (could not copy) or 5 (app not running).

## When the user invokes this skill directly

`/whisperm8:clipboard` with or without text after it. Work out what they want
and answer right away, without asking back:

- **Nothing after it:** show the 10 newest entries as a short numbered list
  (number, one-line preview, source app or dictation mode, age). Offer nothing
  else; the user picks a number next.
- **Words after it** ("stripe webhook", "der Link von Jonas"): search, then
  show the hits the same way. One clear hit: show its full text right away.
- **A number** ("3", "nimm 3"): `get` it and show the full text (or open the
  image with Read). The user means the number from the list you showed, so
  take that entry's `id`.
- **Dictations** ("diktate", "was hab ich diktiert"): list and keep only
  entries with `dictationMode`. "Original" or "was hab ich gesagt": use
  `get --original` on that entry.
- **"Kopier 3" / "leg 3 zurück"**: `copy` with the `id` of that entry, then
  say it is on the clipboard.
- **A task with it** ("fix the error I copied", "fass den Link zusammen"):
  fetch the entry and do the task; do not stop at showing it.

Keep previews on one line and do not dump long texts unasked. Masked secrets
stay masked.

## JSON fields

`list` and `search` return an array of objects:
`number`, `id`, `kind` (`text` | `image` | `files`), `pinned`, `copiedAt`
(ISO 8601), `preview` (masked), `sourceApp`, `sourceBundleID` (when known),
plus `chars` for text, `imagePath`, `width`, `height` for images and `files`
for file entries. Dictations add `dictationMode` and, when rewritten,
`hasOriginal`. Quick action results add `quickActionMode` and `hasOriginal`
(the text before the rework).

`get --json` adds for text: `text`, `totalChars`, `from`, `truncated`,
`nextFrom` (only when truncated), `secretsMasked` and `source`
(`result` or `original`).
