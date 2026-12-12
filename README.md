# Reflect & Refract pre-work

A one-page pre-work workbook for a team reflection day. Teammates score the team's commitments and maturity, leave anonymous feedback, and submit; a live team report builds itself for the facilitator.

- **Hosting:** GitHub Pages serves `index.html` as a static page.
- **Storage:** a Supabase project. The tables sit in a private `rr` schema that the API does not expose; the page only calls three functions (`rr_state`, `rr_submit`, `rr_save_settings`), see `supabase/schema.sql`.
- **Access:** each teammate opens a personal link (`#k=<token>`), which records that they took part. Their answers are stored separately, with no token and no timestamp. The facilitator opens the report with a separate key (`#a=<key>`). Links and keys are never committed.
- **Updating answers:** the browser that submitted keeps a private key for its answer, so the same phone or laptop can update it until the day.
