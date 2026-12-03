# Email address changes

A local account holder changes their address from the profile form by entering their current password. Administrators can propose a new address for any other account, and managers can do so for accounts that are neither administrators nor managers, without the holder's password. In every case the new address stays pending. Sign-in, **Forgot password**, notifications, the billing profile and the payment gateway customer keep the current address until someone opens the link sent to the new address. The link expires after three days. A new request replaces the pending address and invalidates the previous link. Requesting the confirmation email again after expiry issues a fresh link. Confirmation fails if another account has taken the address in the meantime. The initial signup confirmation keeps its own rules, including when `confirmation_required` is disabled. The current address is not notified of a pending request, and a request cannot be cancelled, only replaced.

Confirming the new address invalidates outstanding password reset and invitation links. A holder still awaiting an invitation then uses **Forgot password** at the new address to receive a fresh invitation. Issued invoices keep their original contents. With Stripe, a worker sends the confirmed address to the existing customer after commit.

While an SSO provider is active, the address of a linked account, or one mapped from the provider, cannot be changed locally, either through the members API or through the Devise account route. When the provider maps the address, each sign-in applies it and discards any pending local request. After switching back to local authentication, the holder can request a change with their local password.

A member CSV import that changes the `email` of an existing member creates the same pending request (see [member imports](member_imports.md)).

## Upgrade

Earlier versions never stored pending addresses. Before deploying, check that `bundle exec rails runner 'puts User.where.not(unconfirmed_email: nil).count'` prints `0`. Investigate any other result before upgrading, because a confirmation request could revive such an address.
