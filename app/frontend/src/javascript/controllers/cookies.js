'use strict';

/**
 * Controller used for the cookies consent modal
 */
Application.Controllers.controller('CookiesController', ['$scope', 'Setting',
  function ($scope, Setting) {
    $scope.$watch(GTM.getConsent, choice => { $scope.cookiesState = Fablab.trackingId?.trim() ? choice : 'ignore'; });
    $scope.declineCookies = () => GTM.setConsent('decline');
    $scope.acceptCookies = () => GTM.setConsent('accept');

    $scope.learnMoreUrl = 'https://www.cookiesandyou.com/';
    Setting.get({ name: 'privacy_body' }, data => {
      if (data.setting.value) $scope.learnMoreUrl = '#!/privacy-policy';
    });
  }
]);
