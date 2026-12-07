import moment from 'moment-timezone';

describe('accounting period controls', () => {
  const controllers = {};
  let previousControllers;
  let previousZone;
  let previousMoment;

  beforeAll(() => {
    previousMoment = global.moment;
    global.moment = moment;
    previousControllers = global.Application.Controllers;
    previousZone = global.Fablab.timezone;
    global.Application.Controllers = { controller: (name, definition) => { controllers[name] = definition; } };
    global.Fablab.timezone = 'America/Montreal';
    jest.isolateModules(() => require('controllers/admin/invoices'));
  });

  afterAll(() => {
    global.moment = previousMoment;
    global.Application.Controllers = previousControllers;
    global.Fablab.timezone = previousZone;
  });

  function open (name, dependencies) {
    const definition = controllers[name];
    const scope = {};
    const inject = { $scope: scope, _t: key => key, ...dependencies };
    definition[definition.length - 1](...definition.slice(0, -1).map(key => inject[key]));
    return scope;
  }

  test('refund eligibility follows the exact instants supplied by the period list', () => {
    const scope = open('AvoirModalController', {
      invoice: { id: 1 },
      Invoice: { get: jest.fn() },
      lastClosingEnd: { last_end_date: '2011-11-07' },
      closedPeriods: [{
        start_at: '2011-11-06',
        end_at: '2011-11-06',
        starts_at: '2011-11-06T04:00:00Z',
        ends_before: '2011-11-07T05:00:00Z'
      }]
    });
    expect(scope.isDateClosed('2011-11-06T03:59:59Z')).toBe(false);
    expect(scope.isDateClosed('2011-11-06T04:00:00Z')).toBe(true);
    expect(scope.isDateClosed('2011-11-07T04:30:00Z')).toBe(true);
    expect(scope.isDateClosed('2011-11-07T05:00:00Z')).toBe(false);
  });

  test('the picker submits civil dates through yesterday at the lab', () => {
    // It is still June 30 at the lab, while both UTC and Tokyo are on July 1.
    const clock = jest.spyOn(Date, 'now').mockReturnValue(Date.UTC(2011, 6, 1, 3, 30));
    const save = jest.fn();
    try {
      const scope = open('ClosePeriodModalController', {
        lastClosingEnd: { last_end_date: '2011-06-01' },
        AccountingPeriod: { save },
        dialogs: { confirm: (_options, accept) => accept() }
      });
      expect(moment(scope.period.start_at).format('YYYY-MM-DD')).toBe('2011-06-01');
      expect(moment(scope.period.end_at).format('YYYY-MM-DD')).toBe('2011-06-29');
      scope.ok();
      expect(save.mock.calls[0][0]).toEqual({ accounting_period: { start_at: '2011-06-01', end_at: '2011-06-29' } });
    } finally {
      clock.mockRestore();
    }
  });
});
