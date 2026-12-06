import moment from 'moment';

const cookie = 'fab-manager-cookies-consent';
const id = 'G-TEST19';
const script = () => document.querySelector('script[src*="googletagmanager.com"]');
const commands = type => Array.from(window.dataLayer || [], args => Array.from(args)).filter(([command]) => command === type);

describe('Google Analytics consent', () => {
  let analytics, previousId, previousMoment;

  beforeEach(() => {
    previousId = global.Fablab.trackingId;
    previousMoment = global.moment;
    global.Fablab.trackingId = id;
    global.moment = moment;
    jest.spyOn(window, 'addEventListener').mockImplementation(() => {});
    jest.isolateModules(() => { analytics = require('lib/gtm'); });
  });

  afterEach(() => {
    jest.restoreAllMocks();
    document.cookie = cookie + '=; max-age=0; path=/';
    window.localStorage.removeItem(cookie);
    script()?.remove();
    delete window['ga-disable-' + id];
    delete window.dataLayer;
    global.Fablab.trackingId = previousId;
    global.moment = previousMoment;
  });

  test.each([undefined, 'decline', 'unexpected'])('requires an explicit grant for preference %s', choice => {
    if (choice) document.cookie = cookie + '=' + choice + '; path=/';
    analytics.initialize(jest.fn());
    // An unknown value is no decision: the banner must ask again.
    expect(analytics.getConsent()).toBe(choice === 'decline' ? choice : undefined);
    analytics.trackPage('/calendar', 'Calendar');
    analytics.trackLogin();
    analytics.trackPurchase(13, 1900);
    expect(script()).toBeNull();
    expect(commands('event')).toEqual([]);
    expect(window['ga-disable-' + id]).toBe(true);
  });

  test('the automatic opt-out reads the cookie even when storage notifications are unavailable', () => {
    jest.spyOn(window.Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('Storage disabled'); });
    analytics.initialize(jest.fn());
    analytics.setConsent('accept');
    script().dispatchEvent(new Event('load'));
    expect(window['ga-disable-' + id]).toBe(false);

    // Simulate expiry or a withdrawal in another tab without dispatching any event.
    document.cookie = cookie + '=; max-age=0; path=/';
    expect(window['ga-disable-' + id]).toBe(true);
    analytics.trackLogin();
    expect(commands('event')).toEqual([]);
    expect(commands('consent').pop()).toEqual(['consent', 'update', { analytics_storage: 'denied' }]);
  });

  test('a failed tag load discards pending purchases and a fresh grant retries once', () => {
    analytics.initialize(jest.fn());
    analytics.setConsent('accept');
    analytics.trackPurchase(1, 2000);
    script().dispatchEvent(new Event('error'));
    analytics.trackLogin();
    expect(script()).toBeNull();
    analytics.setConsent('decline');
    analytics.setConsent('accept');
    analytics.trackPurchase(2, 3000);
    script().dispatchEvent(new Event('load'));
    expect(commands('config')).toHaveLength(1);
    expect(commands('event')).toEqual([['event', 'purchase', { transaction_id: 2, value: 3000, currency: Fablab.intl_currency }]]);
  });
});
