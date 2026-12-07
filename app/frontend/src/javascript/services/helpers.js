import { getAmountToPay } from '../lib/wallet';

Application.Services.factory('helpers', ['AuthService', function (AuthService) {
  return ({
    getAmountToPay,

    isUserValidationRequired (settings, type) {
      return settings.user_validation_required === 'true' &&
        settings.user_validation_required_list &&
        settings.user_validation_required_list.split(',').includes(type);
    },

    isUserValidated (user) {
      return !!(user?.validated_at);
    },

    isUserValidatedByType (user, settings, type) {
      return AuthService.isAuthorized(['admin', 'manager']) || (!this.isUserValidationRequired(settings, type) || (
        this.isUserValidationRequired(settings, type) && this.isUserValidated(user)));
    }
  });
}]);
