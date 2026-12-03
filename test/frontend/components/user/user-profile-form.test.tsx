import { UserProfileForm } from '../../../../app/frontend/src/javascript/components/user/user-profile-form';
import { fireEvent, render, waitFor, screen } from '@testing-library/react';
import '@testing-library/jest-dom';
import { members, admins } from '../../__fixtures__/users';
import MemberAPI from '../../../../app/frontend/src/javascript/api/member';
import { loginAs } from '../../__lib__/auth';

describe('UserProfileForm', () => {
  const onError = jest.fn();
  const onSuccess = jest.fn();

  test('render UserProfileForm', async () => {
    loginAs(admins[0]);
    render(<UserProfileForm onError={onError}
                            action="create"
                            user={members[0]}
                            operator={admins[0]}
                            onSuccess={onSuccess} />);
    await waitFor(() => screen.getByLabelText(/app.shared.user_profile_form.external_id/));
    expect(screen.getByRole('button', { name: /app.shared.avatar_input.add_an_avatar/ })).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.gender_input.man/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.gender_input.woman/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.surname/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.first_name/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.date_of_birth/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.phone_number/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.address/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.pseudonym/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.external_id/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.email_address/)).toBeInTheDocument();
    expect(screen.getByText('app.shared.user_profile_form.password_invitation')).toBeInTheDocument();
    expect(screen.queryByLabelText(/app.shared.password_input.new_password/)).toBeNull();
    expect(screen.queryByLabelText(/app.shared.password_input.confirm_password/)).toBeNull();
    expect(screen.getByLabelText(/app.shared.user_profile_form.declare_organization/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.website/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.job/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.interests/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.CAD_softwares_mastered/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.allow_public_profile/)).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.allow_newsletter/)).toBeInTheDocument();
  });

  test('a personal change submits the current password and displays the pending address', async () => {
    const user = {
      ...members[0],
      username: 'fm20-test',
      profile_attributes: { ...members[0].profile_attributes, phone: '0102030405' }
    };
    const address = 'fm20-form@example.test';
    const update = jest.spyOn(MemberAPI, 'update').mockResolvedValue({ ...user, unconfirmed_email: address });
    try {
      loginAs(user);
      render(<UserProfileForm action="update" user={user} operator={user} onError={onError} onSuccess={onSuccess} />);
      await screen.findByLabelText(/user_profile_form.external_id/);
      expect(screen.queryByLabelText(/email_current_password/)).toBeNull();
      fireEvent.click(screen.getByLabelText(/gender_input.man/));
      fireEvent.change(screen.getByLabelText(/date_of_birth/), { target: { value: '1990-01-01' } });
      const email = screen.getByLabelText(/user_profile_form.email_address/);
      fireEvent.change(email, { target: { value: address } });
      fireEvent.change(screen.getByLabelText(/email_current_password/), { target: { value: 'synthetic-current' } });
      fireEvent.submit(email.closest('form'));
      await waitFor(() => expect(update).toHaveBeenCalledWith(expect.objectContaining({ email: address, current_password: 'synthetic-current' })));
      await screen.findByText(/user_profile_form.pending_email/);
      expect(email).toHaveValue(user.email);
      expect(screen.queryByLabelText(/email_current_password/)).toBeNull();
    } finally {
      update.mockRestore();
    }
  });

  test('staff can propose an address without entering the member password', async () => {
    loginAs(admins[0]);
    render(<UserProfileForm action="update" user={members[0]} operator={admins[0]} onError={onError} onSuccess={onSuccess} />);
    await screen.findByLabelText(/user_profile_form.external_id/);
    fireEvent.change(screen.getByLabelText(/user_profile_form.email_address/), { target: { value: 'fm20-staff@example.test' } });
    expect(screen.getByText(/confirm_new_email/)).toBeInTheDocument();
    expect(screen.queryByLabelText(/email_current_password/)).toBeNull();
  });

  test('the provider-managed address is read-only with an explanation', async () => {
    const user = { ...members[0], email_managed_by_sso: true };
    loginAs(user);
    render(<UserProfileForm action="update" user={user} operator={user} onError={onError} onSuccess={onSuccess} />);
    await screen.findByLabelText(/user_profile_form.external_id/);
    expect(screen.getByLabelText(/user_profile_form.email_address/)).toBeDisabled();
    expect(screen.getByText(/user_profile_form.sso_email/)).toBeInTheDocument();
  });

  test('admin should see the private note', async () => {
    loginAs(admins[0]);
    render(<UserProfileForm onError={onError}
                            action="create"
                            user={members[0]}
                            operator={admins[0]}
                            onSuccess={onSuccess} />);
    await waitFor(() => screen.getByLabelText(/app.shared.user_profile_form.external_id/));
    expect(screen.getByRole('button', { name: /app.shared.avatar_input.add_an_avatar/ })).toBeInTheDocument();
    expect(screen.getByLabelText(/app.shared.user_profile_form.note/)).toBeInTheDocument();
  });

  test('member should not see the private note', async () => {
    loginAs(members[0]);
    render(<UserProfileForm onError={onError}
                            action="update"
                            user={members[0]}
                            operator={members[0]}
                            onSuccess={onSuccess} />);
    await waitFor(() => screen.getByLabelText(/app.shared.user_profile_form.external_id/));
    expect(screen.getByRole('button', { name: /app.shared.avatar_input.add_an_avatar/ })).toBeInTheDocument();
    expect(screen.queryByLabelText(/app.shared.user_profile_form.note/)).toBeNull();
  });
});
