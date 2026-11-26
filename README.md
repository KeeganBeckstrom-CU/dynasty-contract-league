# Dynasty Contract League

A dynasty fantasy football app with contracts, a $1,000 hard cap, a snake draft where every pick gets a contract, free-agent negotiation with agents who remember lowballs, lineups, live scoring from ESPN, playoffs and trades.

- Front end: static files served by GitHub Pages (`index.html`, `app.js`, `style.css`).
- Back end: Supabase. Every rule (asking prices, offers, cap, roster limits, lineup locks, trades) is enforced in database functions in `sql/`.
- Scoring: a pg_cron job (`ff-tick`, every minute) pulls ESPN's public scoreboard and box scores into `player_week_stats` and updates matchups.

Rebuild prices: `sql/asks.sql` holds each player's 1–5 year base price from the contract formula (10 weighted models).
