# FieldSync

An offline-first incident management application built with **Node.js + Express + PostgreSQL 16** and **Flutter + Riverpod + Drift (SQLite)**.

---

## Architecture Overview

- **Single Source of Truth:** The Flutter UI reads exclusively from Drift SQLite streams exposed through Riverpod `StreamProvider` / `NotifierProvider`. Network responses write directly into Drift and never feed widgets directly.
- **Transactional Outbox:** Every local mutation (create, edit, soft-delete, add comment) updates the entity table and inserts an `outbox_ops` row inside a single Drift `transaction()`.
- **Per-Field Versioning & Advisory Locking:** `POST /sync/push` wraps each batch in a PostgreSQL transaction guarded by `pg_advisory_xact_lock(hashtext(team_id))`, enforces idempotency via `processed_ops`, auto-merges non-overlapping field updates, and flags same-field conflicts without clobbering.
- **Cursor-Based Pull:** `GET /sync/pull?cursor=<seq>` returns incidents and append-only comments ordered by a shared monotonic `sync_seq`.
- **Safe Delta Merge:** Pulling deltas never overwrites fields with pending `outbox_ops` or unresolved `conflicts`. Local tombstone deletes cannot be resurrected by stale server snapshots.

---

## 1. Start PostgreSQL (Docker)

```bash
cd backend
cp .env.example .env
docker compose up -d
```

Migrations in `backend/migrations/001_init.sql` run automatically on first container startup. To re-run migrations manually or seed sample incidents:

```bash
npm run migrate
npm run seed
```

---

## 2. Start the Node.js Backend

```bash
cd backend
npm install
npm start
# Health check: http://localhost:3000/health
```

Run backend automated tests:

```bash
npm test
```

---

## 3. Run the Flutter Mobile App (Android Emulator)

> **Emulator networking note:** The app defaults `API_BASE_URL` to `http://10.0.2.2:3000`, which routes from the Android emulator to your host machine's `localhost:3000`. For a physical device on the same LAN, pass `--dart-define=API_BASE_URL=http://<YOUR_HOST_LAN_IP>:3000`.

```bash
cd mobile
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter analyze
flutter test
flutter run
```

---

## 4. 90-Second Two-Device Offline Conflict Demo

1. Launch the app on **Emulator A** (`Tech A` / `user_a`) and **Emulator B** (`Tech B` / `user_b`) — tap the user chip in the top-right app bar on Emulator B to switch to `Tech B`.
2. Ensure both devices sync the seeded incident **"HVAC compressor rattling on Roof Unit B"**.
3. Turn **Airplane Mode ON** on both emulators (the amber offline banner appears immediately).
4. **Non-overlapping auto-merge test:**
   - On **Tech A**: change **Priority** to `Critical` and save.
   - On **Tech B**: add a comment `"Replaced belt"` and change **Assignee** to `Tech B`.
5. **Same-field conflict test:**
   - On **Tech A**: change **Title** to `"HVAC Unit B - Compressor Failed"` and save.
   - On **Tech B**: change **Title** to `"HVAC Unit B - Fan Bearing"` and save.
6. Turn **Airplane Mode OFF** on **Tech A** first (or tap **Sync Centre -> Sync Now**). Tech A's edits succeed.
7. Turn **Airplane Mode OFF** on **Tech B** and sync.
   - Priority (`Critical`) and comment (`"Replaced belt"`) auto-merge cleanly.
   - The **Sync Centre** badge increments and displays a side-by-side **"Yours vs. Theirs"** conflict card for **Title**.
8. Tap **Keep Mine** or **Keep Theirs** to resolve the conflict and watch both devices converge.
9. *(Optional)* Try changing status directly from **Open** to **Closed** — the server rejects the invalid transition and surfaces it in **Failed / Rejected Operations** with **Retry** and **Discard** buttons.
