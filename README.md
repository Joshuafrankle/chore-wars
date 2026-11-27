# 🏠 Chore Wars

No more "whose turn is it to take the bins out" arguments. Chore Wars is a mobile-first web app for shared houses (HMOs, student houses, any flat with more than one roommate) that splits chores fairly. Automatically. Forever.

Instead of a fixed rota nobody actually follows, an owner sets up a house (rooms, bathrooms), tenants join with an invite code, and every chore gets handed to whoever's contributed the least effort so far. Go on holiday for two weeks? You don't get punished for it. Try to dodge your turn? 😈 The algorithm remembers.

## ⚡ Tech stack

- **Next.js 16** (App Router) + **TypeScript**
- **Supabase** 🐘 Postgres, Auth (magic link sign in), Row Level Security for multi tenant data isolation
- **TanStack Query** 🔄 client side data fetching and caching for the interactive chore completion flow
- **Framer Motion** ✨ the completion animation, leaderboard and insights bars, dialogs
- **Tailwind CSS v4** 🎨 custom design tokens, no UI framework
- **Vitest** ✅ unit tests for the streak logic (`lib/streaks.ts`); who gets the next turn is decided and tested in the database

## 🚀 Getting started

### 1. Install dependencies

```bash
pnpm install
```

### 2. Set up Supabase

You need a Supabase project ([supabase.com](https://supabase.com), free tier is fine).

Copy `.env.local.example` to `.env.local` and fill in your project's URL and publishable key. Find them at Supabase dashboard → **Project Settings → API**:

```bash
cp .env.local.example .env.local
```

### 3. Run the database migrations 🗄️

In the Supabase SQL editor, run every file in `supabase/migrations/` **in order**:

```
0001_init.sql                    → households, profiles, chores, bills schema + RLS
0002_household_member_count.sql  → helper function for the join flow
0003_backfill_profiles.sql       → one-time fix for any pre-existing accounts missing a profile row
0004_owner_tenant_model.sql      → owner/tenant roles, bathroom groups, RLS rework
0005_rooms_and_whatsapp.sql      → room numbers, WhatsApp group link
0006_ensuite_rooms.sql           → rooms as rows, en-suite bathroom/kitchen flags
0007_tenant_isolation_hardening.sql → RLS lockdown, join_household / complete_assignment RPCs
0008_default_chores_in_db.sql    → default chores + next-turn assignment move into the database
0009_approved_owners.sql         → only admin-approved emails can create houses (everyone else joins by invite code)
0010_remove_duplicate_foreign_keys.sql → fixes ambiguous table joins that emptied the chore list
0011_turns_open_near_due_date.sql → turns open 2 days before due; first turns are due immediately
0012_offboarding_and_ledger_integrity.sql → leave/remove members, locked-down chores, history-safe deletes, private emails, score view
0013_cooldown_allows_own_turn.sql   → the "did this recently" rule no longer blocks a turn assigned to you
0014_tie_break_fewest_open_turns.sql → tied on points, the next turn goes to whoever holds fewer open turns
```

#### Approving an owner (you're the app admin)
Nobody can create a house until you approve their email. In the Supabase SQL editor:

```sql
insert into public.approved_owners (email) values ('owner@gmail.com');
```

They then sign in with that address (magic link) and get the "Create a house" screen. Anyone else who signs in only sees an invite-code box.

### 4. Set up email sending 📧 (optional for local dev)

Supabase's built-in email sender has a very low rate limit and is only meant for light testing. For anything beyond a handful of sign-ins, configure custom SMTP at **Supabase Dashboard → Authentication → Emails → SMTP Settings**, using a provider like [Resend](https://resend.com). If you use a domain-verified sender, also add a DMARC DNS record (`_dmarc.yourdomain.com`). Without one, mail can land in spam even when correctly authenticated.

### 5. Run it 🏃

```bash
pnpm dev
```

Open [http://localhost:3000](http://localhost:3000) and get going.

## 🛠️ Other commands

```bash
pnpm build   # production build
pnpm test    # run the unit tests (streaks)
pnpm test:db # database tests: access rules, next-turn picking, concurrency (needs Docker)
pnpm lint    # eslint
```

## 📁 Project structure (high level)

- `app/(app)/` → the authenticated app shell (chores, tenants, insights, house management), sharing one layout with the header and bottom nav
- `app/household/`, `app/login/`, `app/auth/` → pre-authentication and household setup/onboarding flows, deliberately outside the `(app)` shell
- `app/api/chores/` → the two endpoints backing the interactive chore-completion flow (list + complete)
- `lib/streaks.ts` → pure, unit-tested streak logic with no database or network calls
- `lib/chores-data.ts` → the read-side query for chores, scores and streaks (all chore *writes* happen inside database functions, see migrations 0007–0008)
- Fairness (who gets the next turn) → the `open_next_assignment` database function, latest version in migration 0014: eligible people only; whoever did that chore in the last week goes last; then fewest points; then fewest open turns; then account ID
- `supabase/migrations/` → the full schema history, run in order on a fresh project
- `supabase/tests/` → adversarial RLS + concurrency tests. `pnpm test:db` spins up a throwaway Postgres in Docker, applies every migration, and tries cross-house reads, ledger forgery, self-joins and a 20-way completion race (needs Docker; never touches your Supabase project)
