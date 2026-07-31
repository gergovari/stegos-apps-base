#!/bin/sh
# init-kuma.sh — Headless Uptime Kuma admin user provisioning.
#
# Seeds the SQLite database with an admin account if one doesn't exist,
# then exec's the normal Kuma entrypoint.
#
# Credentials are rendered by stegpkg at deploy time from the manifest's
# secrets field. They are also used by the AutoKuma sidecar.

set -e

DB_PATH="/app/data/kuma.db"
KUMA_USER="${KUMA_ADMIN_USER}"
KUMA_PASS="${KUMA_ADMIN_PASS}"

# Wait briefly for the data directory to be ready.
mkdir -p /app/data

# Pre-seed db-config.json for Uptime Kuma v2 so it skips DB setup wizard
if [ ! -f "/app/data/db-config.json" ]; then
    echo '{"type": "sqlite"}' > /app/data/db-config.json
fi

needs_seed() {
    if [ ! -f "$DB_PATH" ]; then
        return 0
    fi
    # Check if the user table has any rows.
    count=$(sqlite3 "$DB_PATH" "SELECT count(*) FROM user;" 2>/dev/null || echo "0")
    [ "$count" -eq 0 ]
}

seed_admin() {
    echo "[init-kuma] No admin user found. Seeding database..."

    # Generate bcrypt hash. Uptime Kuma expects $2b$ prefix.
    HASH=$(node -e "
        const bcrypt = require('bcryptjs');
        const hash = bcrypt.hashSync(process.argv[1], 10);
        console.log(hash);
    " "$KUMA_PASS")

    if [ -z "$HASH" ]; then
        echo "[init-kuma] WARNING: Failed to generate bcrypt hash. Skipping seed."
        echo "[init-kuma] You will need to set up the admin account manually via the web UI."
    else
        sqlite3 "$DB_PATH" "INSERT OR IGNORE INTO user (username, password, active)
            VALUES ('${KUMA_USER}', '${HASH}', 1);"
        echo "[init-kuma] Admin user '${KUMA_USER}' seeded successfully."
    fi
}

# Start Kuma in the background so it can create its own DB schema.
export UPTIME_KUMA_DB_TYPE=sqlite
cd /app && node server/server.js "$@" &
KUMA_PID=$!

if needs_seed; then
    echo "[init-kuma] Waiting for Kuma to initialize the database schema..."
    # Poll until the user table exists
    while [ ! -f "$DB_PATH" ] || ! sqlite3 "$DB_PATH" "SELECT 1 FROM user LIMIT 1;" >/dev/null 2>&1; do
        sleep 1
        # If kuma crashed, don't loop forever
        if ! kill -0 $KUMA_PID 2>/dev/null; then
            echo "[init-kuma] Kuma died before schema was created."
            exit 1
        fi
    done

    # Re-check count just in case
    count=$(sqlite3 "$DB_PATH" "SELECT count(*) FROM user;" 2>/dev/null || echo "0")
    if [ "$count" -eq 0 ]; then
        seed_admin
    else
        echo "[init-kuma] Admin user already exists. Skipping seed."
    fi
else
    echo "[init-kuma] Admin user already exists. Skipping seed."
fi

# Wait for the background Kuma process to exit.
wait $KUMA_PID
