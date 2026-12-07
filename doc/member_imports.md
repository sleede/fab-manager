# Member CSV imports

Administrators upload UTF-8 CSV files with a semicolon separator. Include the selected matching column (`id`, `username` or `email`). Omit the password. Historical files with a `password` column are accepted. The importer discards this column and other unsupported columns before CarrierWave caches the file. New members follow the account invitation flow. An update can change profile data while preserving the existing account password. A new `email` for an existing member stays pending until it is confirmed from the new mailbox (see [email changes](email_changes.md)). See [the example](../public/example.csv).

## Processing and recovery

The upload is size-limited and parsed before storing a filtered private copy. Invalid uploads receive a validation error. The worker receives the import ID. Member changes and the report commit in one database transaction under a row lock. Each row has a savepoint, so a validation error or a database constraint violation (for example a duplicate `id`) fails only that row and is reported alongside successful rows. Other errors roll back the whole file for a retry. The report identifies the CSV record number (header is record 1), operation, member ID when successful, and the validator codes of the failing attributes (for example `blank` or `taken`) or an error code. Administrators can open the report from the completion notification after the source has been removed.

After the report commits, the worker unlinks the source and clears its attachment identifier. It then delivers the completion notification. A retry resumes from the committed report. Failed cleanup retains a pointer for retry, and failed notification retains a pending flag. An interruption before commit rolls back the member changes. New Sidekiq jobs retry unexpected errors up to five times. Their error message names only the exception class, because the original message can quote submitted values. Exhaustion records a terminal report and attempts cleanup. Correct filesystem or database errors if cleanup keeps failing. The notification uses one database record per import. Redis mail delivery is at least once: a process lost after enqueue and before database acknowledgement can repeat the email. The member changes and report remain committed.

New uploads expire 24 hours after creation. An hourly system job finishes overdue imports, retries pending cleanup and notifications, and removes old orphaned `members.csv` files in the uploader's dedicated cache and managed-ID directories. With workers running, the sweep normally takes place within one hour of expiry. This requires the scheduler and workers to see the same private import volume as the web process. The original multipart tempfile has request lifetime; host temporary-file retention still applies when the web process is killed during upload.

## Historical cleanup at deployment

Deploy the migration and restart the web, Sidekiq and scheduler processes with the new code. Existing queued imports can finish using the filtered reader. Schedule a separate cleanup for historical sources and reports. Run the inventory with the application connected to the intended database and private import storage:

```sh
bundle exec rails fablab:imports:cleanup_members
DAYS=30 bundle exec rails fablab:imports:cleanup_members
```

The default cutoff is seven days. Only pre-policy `members` import records created before the cutoff are candidates. A completed report retains row numbers and operation outcomes. Older free-form errors are reduced to safe codes. A pending historical import selected for cleanup receives a `source_expired` report. The simulation checks the storage boundary and reports counts without changing files or records.

After reviewing the inventory, use the same cutoff to apply and verify:

```sh
DAYS=30 APPLY=1 bundle exec rails fablab:imports:cleanup_members
DAYS=30 bundle exec rails fablab:imports:cleanup_members
```

Review any nonzero failure count before declaring cleanup complete. A linked source must be a CSV in the private directory for that import ID. Symlinks are refused, including a symlinked `imports` directory: mount the private volume directly, as the Docker setup does. The task accepts no file path. Shared legacy caches, unidentified historical files without a matching record, and existing backups are outside its scope. Review those through the installation's storage and backup retention procedures.
