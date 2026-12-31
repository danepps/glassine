# Glassine: notes for agents

The project's working notes are not in this repository. `HANDOFF.md` (state,
architecture, design decisions, signing and release procedure, gotchas) and
`reviews/` (dated code reviews) live in the private repository
`danepps/glassine-notes`, cloned next to this one at `../glassine-notes`.

- Read `../glassine-notes/HANDOFF.md` before starting work. Comments in this
  code that say 'see HANDOFF' mean that file.
- Update HANDOFF there, and commit and push it in that repository, not this one.
- If `../glassine-notes` is missing, clone it:
  `gh repo clone danepps/glassine-notes ../glassine-notes`. If you cannot
  (no access, as in some cloud sessions), say so before relying on memory of it.
- Never add internal notes, memos or reviews to this repository: it is public.

## Keep personal data out of this repository

Everything pushed here is public and stays public: a later commit that removes
something does not remove it from history, from tags, or from pull request
pages. Check before every commit and every push, including the commit message,
the pull request title and description, and review comments.

Never put any of these in a file, a commit message, a branch name, a pull
request or an issue:

- **Contact details** other than the support address already in the README:
  no personal email addresses, phone numbers or postal addresses.
- **Account and device identifiers:** Apple ID, App Store Connect key id,
  issuer id or app record id, certificate ids, provisioning profile ids, device
  hardware ids, serial numbers, notarization submission ids. The team id is the
  one exception, because it is embedded in every signed app.
- **Secrets of any kind:** keys, tokens, passwords, keychain profile contents.
  These belong in the keychain or in files outside the repository.
- **The owner's own files and machines:** real document titles or contents,
  real folder paths, host names, and comments such as 'measured on <name>'s
  iPad'. Say 'an iPad Pro 11-inch' instead. Test fixtures use invented names
  and paths.
- **Other people:** no names, messages or details of anyone who has not put
  them in public themselves. Credit in a commit trailer is fine.
- **Screenshots and sample documents** that show any of the above. Use public
  material (a published opinion, an invented memo), and look at the whole
  image, including window titles, tabs and the sidebar.

Commit as the address already used throughout this history; check
`git config user.email` on a new machine before the first commit.

Where things go instead: working notes, measurements tied to a particular
machine, account setup and anything else in the list above go in
`../glassine-notes`. If a task seems to need one of these here, stop and ask.

If something personal does get pushed, say so at once. Do not try to fix it
with a follow-up commit and do not force-push: the owner decides how it is
removed.

## Putting decisions to Dan

Put decisions to Dan one at a time (set 2026-12-31). When several wait for him, ask about one, wait for the answer, then ask the next: what the choice is in plain terms, the options, what you recommend and why, then the question on its own line, marked 'Decision N of M'. A report may say how many decisions are waiting; it does not list them for answering at once. Log each answer in `../glassine-notes/HANDOFF.md` with the date.
