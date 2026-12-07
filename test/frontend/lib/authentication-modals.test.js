// Exercise the two AngularJS mail forms with their actual modal controllers.
function instantiate (definition, services) {
  return definition[definition.length - 1](...definition.slice(0, -1).map(name => services[name]));
}

describe.each([
  ['resetPassword', 'sendReset'],
  ['confirmationNew', 'submitConfirmationNewForm']
])('%s mail form', (reason, submit) => {
  test('keeps the form open on a throttle response and permits a successful retry', async () => {
    const controllers = {};
    global.Application = { Controllers: { controller: (name, definition) => { controllers[name] = definition; } } };
    global.Fablab = { activeProviderType: 'DatabaseProvider' };
    jest.isolateModules(() => require('controllers/application'));

    const alert = 'Try again in 5 seconds.';
    const growl = { info: jest.fn(), error: jest.fn() };
    const form = {};
    const scope = {};
    const http = { post: jest.fn().mockRejectedValueOnce({ status: 429, data: { error: alert } }).mockResolvedValueOnce({}) };
    let close;
    const result = new Promise(resolve => { close = jest.fn(resolve); });
    let formReady;
    const ready = new Promise(resolve => { formReady = resolve; });
    const opened = jest.fn().mockImplementationOnce(() => ({ result: Promise.reject(reason) }))
      .mockImplementationOnce(({ controller }) => {
        instantiate(controller, { $scope: form, $http: http, $uibModalInstance: { close } });
        formReady();
        return { result };
      });
    jest.spyOn(document, 'addEventListener').mockImplementation(() => {});
    jest.spyOn(window, 'addEventListener').mockImplementation(() => {});
    try {
      instantiate(controllers.ApplicationController, {
        $scope: scope,
        $rootScope: {},
        $locale: { NUMBER_FORMATS: {} },
        $transitions: { onStart: jest.fn() },
        Auth: { login: () => new Promise(() => {}) },
        AuthService: {},
        Setting: { query: jest.fn() },
        $uibModal: { open: opened },
        growl,
        _t: key => key,
        Help: jest.fn()
      });
      const dialog = scope.login();
      await ready;
      await form[submit]();
      expect(growl.error).toHaveBeenCalledWith(alert);
      expect(close).not.toHaveBeenCalled();
      expect(growl.info).not.toHaveBeenCalled();
      await form[submit]();
      await dialog;
      expect(close).toHaveBeenCalledTimes(1);
      expect(growl.info).toHaveBeenCalledTimes(1);
    } finally {
      jest.restoreAllMocks();
      delete global.Application;
      delete global.Fablab;
    }
  });
});
