# Bean Table — online Bohnanza-style prototype

A small browser-based multiplayer card table built with Next.js and Supabase. It is intentionally a friendly prototype, not a complete rules engine: it automates rooms, private hands, fields, planting, harvesting, card transfers, coins, and turn rotation. Players negotiate futures and conditional deals themselves.

## Current prototype scope

- Anonymous Supabase guest sessions (no account form).
- Create/join rooms with a short code; 2–7 players.
- Private hands; public fields, coins, player list, and activity log.
- Server-side RPCs for game creation, joining, starting, planting, harvesting, transfers, and drawing/turn rotation.
- Browser polls the safe game snapshot every ~1.8 seconds.
- Placeholder bean card visuals; replaceable CSS and bean labels.

The current first-pass rules intentionally simplify Bohnanza: the first card is planted, the optional second-card/market phase is not fully implemented yet, and harvest thresholds/deck composition are starter values. The next development pass should verify the exact edition's deck and beanometers, then implement the two-card market and end-of-turn details. Do not use this as an exact tournament rules implementation.

## 1. Create a free Supabase project

1. Go to https://supabase.com and create a project.
2. In **Project Settings → API**, copy the Project URL and anon/public key.
3. In the project SQL Editor, run the complete contents of `supabase/migrations/0001_init.sql`.
4. In **Authentication → Providers**, enable **Anonymous sign-ins**.
5. In the project Auth settings, make sure the site URL is configured after deployment. For local development, add `http://localhost:3000` to allowed redirect URLs if needed.

## 2. Run locally

```bash
cp .env.example .env.local
# Put your Supabase URL and anon/public key in .env.local
npm install
npm run dev
```

Open http://localhost:3000 in two separate browsers (or one normal and one private window) to test multiplayer.

## 3. Deploy

The easiest first deployment is Vercel:

1. Push this folder to a private GitHub repository.
2. Import the repository at https://vercel.com.
3. Add `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_ANON_KEY` as project environment variables.
4. Deploy and share the generated URL.

Cloudflare Pages is also possible, but Vercel is the smoother Next.js path. Supabase remains the backend either way.

## Security notes

- Never put a Supabase `service_role` key in a browser environment variable.
- The app calls security-definer RPCs; direct table access is revoked and RLS is enabled.
- For a private friends-only deployment, add room passwords/invite tokens and rate limits before sharing widely.
- This is an early prototype. Review the SQL and test with throwaway games before using it for a long session.

## Important files

- `app/page.tsx`: game interface and client actions.
- `app/globals.css`: visual styling.
- `lib/supabase.ts`: browser client.
- `supabase/migrations/0001_init.sql`: database schema and server-side game actions.
- `.env.example`: required environment variables.
