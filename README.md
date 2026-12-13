# Reflect & Refract pre-work

A one-page pre-work workbook for a team reflection day. Teammates score the team's commitments and maturity, leave anonymous feedback, and submit; a team report builds itself for the facilitator.

- **Hosting:** GitHub Pages serves `index.html` as a static page.
- **Storage:** Supabase. The tables sit in a private `rr` schema that the API does not expose; the page only calls three functions (`rr_state`, `rr_submit`, `rr_save_settings`), see `supabase/schema.sql`.
- **Access:** each teammate opens a personal link (`#k=<token>`). Links are labelled Link 1 to Link n, not by name. The facilitator opens the report with a separate key (`#a=<key>`). Links and keys are never committed.
- **Anonymity:** a link records only that it was used, and when. Answers are kept in one shuffled bundle with no link and no time attached, and the report opens only once everyone has submitted or the due date has passed, so no answer can be matched to when someone sent it.
- **Finalising answers:** the original browser can update an answer until all expected submissions arrive or the due date ends in Johannesburg, whichever comes first. The database then opens the report and locks submitted answers, the deadline, and team size. Each unused link can still submit once, and its answers are final immediately.
