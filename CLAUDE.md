<!-- claude-starter-kit -->
<!-- Claude reads this whole file on every message. Keep it short: rules that must always hold. -->

## About me

<!-- TODO(you): rewrite this in 3–5 lines. What's your role? What can you judge yourself
     (e.g. "I can review a table design but not React code")? When must Claude stop and ask you? -->
I'm not a software engineer. Explain decisions in plain English, and define any technical term the first time you use it.
Before any change that is hard to undo (deleting data, changing a table, rewriting a module), stop and ask me.

## This project

<!-- TODO(you): one or two lines on what this tool does and who uses it.
     Claude: add the commands to run, test and deploy this project here once you learn them. -->

## How to change code here

- Before editing a function, read all of it and the places that call it. State the root cause before writing a fix.
- Fix the cause, not the symptom. Don't stack special-case `if` branches onto logic you haven't read.
- If the right fix means reshaping a function or module, say so and propose it. Don't quietly add another patch on top.
- Before writing a new function, helper, file or table, search for an existing one to reuse or extend.
- After a change, tell me the lines added and removed. If the code only grew, explain why.
- Don't leave behind debug logs, commented-out code or unused functions.

## Database

- Before creating or changing a table, explain it to me in plain English: what each table holds, how the tables link, and what happens to linked rows when a row is deleted. Wait for my OK.
- Every table has a primary key. Every link to another table is a foreign key, with an index on it. Required values are `NOT NULL`.
- Store each fact in one place. Don't copy the same data into two tables to avoid a join.
- Data we filter, sort or join on gets real columns, not a JSON blob.
- Schema changes go in migration files, never as one-off edits to the live database.
- If this project uses Supabase: after a migration, run the Supabase advisors and fix what they flag.

## Skills and project memory

- Planning something new, or changing how data is stored → suggest `/grill-with-docs` before writing code.
- Something is broken → use `/diagnosing-bugs`. No fix before the bug is reproduced.
- Before I commit → suggest `/simplify`, then `/code-review`.
- `GLOSSARY.md` holds this project's words and `docs/adr/` holds decisions we made and why. Read them first. Don't reopen a recorded decision without telling me.
