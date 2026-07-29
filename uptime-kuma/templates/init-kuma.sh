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
        # If the DB doesn't exist yet, Kuma will create the schema on first boot.
        # We insert after the schema is created by letting Kuma start briefly,
        # but since we need the user before Kuma serves, we use a different approach:
        # Create a minimal schema if the DB doesn't exist.
        if [ ! -f "$DB_PATH" ]; then
            sqlite3 "$DB_PATH" "CREATE TABLE IF NOT EXISTS user (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                username VARCHAR(255) NOT NULL UNIQUE,
                password VARCHAR(255),
                active BOOLEAN DEFAULT 1,
                timezone VARCHAR(150) DEFAULT 'UTC',
                twofa_status BOOLEAN DEFAULT 0,
                twofa_secret VARCHAR(64)
            );"
        fi

        sqlite3 "$DB_PATH" "INSERT OR IGNORE INTO user (username, password, active)
            VALUES ('${KUMA_USER}', '${HASH}', 1);"

        echo "[init-kuma] Admin user '${KUMA_USER}' seeded successfully."
    fi
}

if needs_seed; then
    seed_admin
else
    echo "[init-kuma] Admin user already exists. Skipping seed."
fi

# Hand off to the original entrypoint.
exec node /app/server/server.js "$@"
