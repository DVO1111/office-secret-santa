# Office Secret Santa

Join with your name, email, PIN and gift ideas, draw a hidden name from the hat, and see your person's wishlist. Weekly reminder emails go out every Monday until the exchange.

- Site: `index.html` (static, served by GitHub Pages)
- Backend: Supabase project `office-secret-santa` (database functions for join/draw, edge function `send-reminders` for Gmail emails, weekly pg_cron job)
