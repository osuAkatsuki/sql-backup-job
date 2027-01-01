#!/usr/bin/env bash
set -euo pipefail

echo "Validating environment requirements..."
if [[ -f ".env" ]]; then
    source .env
    # The aws CLI only reads exported variables; otherwise it falls back to ~/.aws
    export AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" \
           AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY" \
           AWS_DEFAULT_REGION="$AWS_DEFAULT_REGION"
else
    echo "No .env file found. Exiting."
    exit 1
fi

command -v mysql >/dev/null 2>&1 || { echo >&2 "mysql client is required but it's not installed. Aborting."; exit 1; }
command -v mysqldump >/dev/null 2>&1 || { echo >&2 "mysqldump is required but it's not installed. Aborting."; exit 1; }

command -v zstd >/dev/null 2>&1 || { echo >&2 "zstd is required to compress backups."; exit 1; }
command -v age >/dev/null 2>&1 || { echo >&2 "age is required to encrypt backups."; exit 1; }
: "${BACKUP_AGE_RECIPIENT:?Set BACKUP_AGE_RECIPIENT to the backup public key}"
# Check the recipient before touching the database.
age -r "$BACKUP_AGE_RECIPIENT" </dev/null >/dev/null

umask 077
EXPORT_DIR=$(mktemp -d)
backup_name=$(date -u +'%Y-%m-%dT%H:%MZ')
backup_url="s3://$S3_BUCKET_NAME/db-backups/$backup_name"
finished=false

clean_up() {
    rm -rf -- "$EXPORT_DIR"
    # Restores and the retention policy take every backup in S3 to be complete
    if [[ "$finished" = "false" ]]; then
        echo "The backup failed. Deleting the tables it uploaded..."
        aws s3 rm --recursive --endpoint-url="$S3_ENDPOINT_URL" "$backup_url/"
    fi
}
trap clean_up EXIT

echo "Backing up all tables in $DB_NAME database to $backup_url..."

dump_options=(--single-transaction --no-tablespaces)
if [[ "$INCLUDE_MASTER_REPLICATION_DATA" = "true" ]]; then
    dump_options+=(--source-data)
fi

tables=$(mysql -NBA -h "$DB_HOST" -u "$DB_USER" -p"$DB_PASS" -D "$DB_NAME" -e 'show tables')
total_bytes=0
while IFS= read -r table_name; do
    [[ -n "$table_name" ]] || continue
    echo "Backing up table: $DB_NAME.$table_name"
    dump_file="$EXPORT_DIR/$DB_NAME.$table_name.sql.zst.age"
    # Streaming the dump to S3 would store a truncated file as a whole one if the dump failed
    mysqldump "${dump_options[@]}" \
        -h "$DB_HOST" -u "$DB_USER" -p"$DB_PASS" "$DB_NAME" "$table_name" |
        zstd | age -r "$BACKUP_AGE_RECIPIENT" -o "$dump_file"
    aws s3 cp --endpoint-url="$S3_ENDPOINT_URL" --only-show-errors "$dump_file" "$backup_url/"
    total_bytes=$((total_bytes + $(stat -c %s "$dump_file")))
    rm -- "$dump_file"
done <<< "$tables"
finished=true

if [[ -n "${DISCORD_WEBHOOK_URL:-}" ]]; then
    echo "Sending notification to Discord..."
    curl \
        -H "Content-Type: application/json" \
        -d "{\"username\": \"Akatsuki\", \"content\": \"Successfully backed up MySQL production database - $(numfmt --to=iec "$total_bytes")\"}" \
        $DISCORD_WEBHOOK_URL
fi

echo "Done!"
