# Account invitations

When an administrator or manager creates a local account, the holder receives an email with a single-use password setup link. The link expires after the Devise reset period (six hours in the current configuration). **Forgot password** requests a replacement (see [account recovery](account_recovery.md)). The creator cannot choose the initial password: a password column in a member import CSV is ignored (see [member imports](member_imports.md)), and staff cannot set the password of an account until its holder has accepted the invitation. Local sign-in is refused while the invitation is pending. Email confirmation, administrative validation and role assignment retain their own rules. Accounts awaiting SSO migration receive the existing provider link and migration code.

## Upgrade installations with queued account emails

1. Stop web producers, scheduled producers and Sidekiq workers. Allow in-flight jobs to finish before switching versions. Keep them stopped until the inventory is zero. Use the upgraded application with its normal PostgreSQL and Redis connections.
2. Run the application migrations, then inventory outstanding old account emails with `bundle exec rails fablab:auth:sanitize_invitation_jobs`. The default invocation prints only the count and makes no changes.
3. Run `APPLY=1 bundle exec rails fablab:auth:sanitize_invitation_jobs` to replace the credential-bearing arguments in those entries. Repeat the inventory and verify a count of zero before restarting the upgraded processes. An interrupted run may be repeated.

The task recognizes the Sidekiq wrapper and the Rails mail delivery action for account creation. It preserves queue positions, scheduled times, retry scores, dead entries and job IDs. It clears legacy error messages and backtraces on matched entries. If the stored credential still matches the account, the task rotates it and marks the account for invitation. A password already changed by its holder is preserved. Missing accounts are scrubbed from the job arguments without recreating an account. Dead jobs remain dead. A pending local holder can request a fresh link through **Forgot password**.

Configure the application's trusted `DEFAULT_HOST` and `DEFAULT_PROTOCOL` before resuming mail delivery. Previously delivered messages and historical backups are outside the scope of this task.
