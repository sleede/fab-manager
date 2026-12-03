# Account recovery

**Forgot password** and the request for a new confirmation email give the same answer whatever address is entered. Within the [authentication request limits](authentication_throttling.md), JSON requests receive `201` with `{}`. HTML requests are redirected to the sign-in page with a notice saying that instructions are sent if the address is eligible. The answer does not reveal whether an account uses the address (Devise `config.paranoid`).

An email is sent only in the following cases:

- **Forgot password**: an active local account receives a reset link, whether or not its address is confirmed. A holder still awaiting an invitation receives a fresh invitation instead (see [account invitations](account_invitations.md)). While an SSO provider is active, a linked account receives nothing, and an account awaiting SSO migration receives its existing provider link.
- **Confirmation email**: an active account that is not yet confirmed, or that has a pending address change, receives a link. The link goes to the pending address when there is one (see [email changes](email_changes.md)). A pending change of an address managed by the active SSO provider is not resent. The initial confirmation of an account linked to SSO is still sent, because linking does not confirm the address.

Deactivated accounts, confirmed accounts without a pending change, and unknown or malformed addresses receive nothing. A member who never receives the email should check the registered address with an administrator, because the form does not tell them.
