# Authentication request limits

Fab-manager counts credential submissions on the application server before password checks, email dispatch or token redemption. The default window is 60 seconds. Each service uses the same counters across Puma workers and web instances.

| Operation | Requests | Per client IP | Per IP and identifier | Per identifier across IPs |
| --- | --- | ---: | ---: | ---: |
| LOGIN | POST /users/sign_in with credentials | 180 | 6 | 24 |
| RECOVERY | POST /users/password and signed-in POST /api/auth_providers/send_code | 90 | 3 | 9 |
| CONFIRMATION | POST /users/confirmation | 90 | 3 | 9 |
| VERIFY | POST /password/verify, PUT/PATCH /users and personal PUT/PATCH /api/members/:id with a current password | 120 | 6 | 24 |
| LINK | PUT/PATCH /users/password, GET /users/confirmation and signed-in PUT /api/members/:id/merge | 180 | — | — |

Limits apply across request formats. A campus can share one public IP. The smaller pair budget absorbs repeated submissions from one client for one identifier while leaving room for other members. The higher identifier budget bounds attempts from multiple networks. Mail requests have lower budgets because one successful submission can send instructions. Redeeming links uses only the IP because the holder presents a token. The empty AngularDevise session refresh, sign-out, display of forms, SSO initiation and provider callbacks have separate purposes and do not spend these budgets.

## Configuration

Set `AUTH_RATE_WINDOW_SECONDS` and individual `AUTH_RATE_<OPERATION>_IP`, `_PAIR` or `_ID` variables in the web service environment. For example, `AUTH_RATE_LOGIN_IP=300` raises the network allowance while keeping the per-member limits. LINK has only an IP setting. Use positive decimal integers. Apply the same settings, application secret and Sidekiq Redis (`REDIS_HOST`) to all web instances serving one installation, then restart the web processes.

Fab-manager walks back from the socket peer through trusted proxies, using `X-Forwarded-For`, and counts the first untrusted address. When a trusted hop supplies a malformed value, the last trusted address is counted. IPv6 clients are counted per /64 network, because one subscriber usually receives a whole /64.

By default the trusted proxies are those Rails trusts for `remote_ip`: loopback and private networks (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `fc00::/7`). This covers the supplied Docker Compose setup, where nginx reaches Puma over a private network and appends the connecting peer to `X-Forwarded-For`. Without it, every client would share the proxy's allowance. Members who reach the server from a private network can however supply their own `X-Forwarded-For` values. If that is the case, or if another proxy sits in front, set `AUTH_RATE_TRUSTED_PROXIES` to a comma-separated list of the actual proxy addresses or CIDRs, e.g. `172.18.0.0/16,192.0.2.10/32,2001:db8::10/128` (examples). This list replaces the defaults. Each trusted hop must append the connecting peer to `X-Forwarded-For` or replace incoming values with verified client information.

## Counters and responses

A single Redis script checks the applicable limits and increments all admitted counters atomically. Each counter expires one window after its first admission. A refusal adds nothing and preserves every expiry. Submitted addresses are trimmed and lowercased like the Devise login key. Verification uses the signed-in member ID. Redis keys contain keyed SHA-256 digests derived from the Rails application secret. Neither identifiers, client addresses, passwords nor link tokens appear in clear in the counter keys. Recovery and confirmation use the same rules for existing and unknown addresses.

At the limit the response is HTTP 429. If the counter connection or its pool is unavailable, the protected action returns HTTP 503 with a five-second retry. JSON returns an `error` message, HTML returns plain text, and both supply `Retry-After` in whole seconds and `Cache-Control: no-store`. The user can retry after the indicated delay. The application stores no lock on the account. Repeated traffic from several networks can still temporarily exhaust an identifier's budget.

Restore connectivity and capacity to the configured Redis service if 503 responses persist. Session storage and background jobs also depend on Redis and have their own failure handling. Redis losing or evicting counters can start a new window early. No migration or queue cleanup is needed.
