# sql-backup-job

Install `age` and `zstd` on the backup host and set `BACKUP_AGE_RECIPIENT` in `.env` to the
public recipient. Store the corresponding private identity separately from the
backup host and bucket. Each uploaded `.sql.zst.age` object contains one encrypted,
zstd-compressed table dump.

Tables are dumped and uploaded one at a time, so the host needs temporary space for
the largest compressed table. If a table fails, the backup stops and deletes what it
uploaded.

To inspect a downloaded dump during a restore:

```sh
age --decrypt --identity /path/to/restore-identity table.sql.zst.age | zstd -dc
```
