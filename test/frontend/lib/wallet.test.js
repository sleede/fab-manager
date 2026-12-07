import WalletLib from 'lib/wallet';
import { computePriceWithCoupon } from 'lib/coupon';

describe('wallet payment previews', () => {
  let helpers;
  beforeAll(() => {
    global.Application = { Services: { factory: (_name, definition) => { helpers = definition[1]({}); } } };
    jest.isolateModules(() => require('services/helpers'));
  });
  afterAll(() => { delete global.Application; });

  test.each([
    [19.99, 19.99, 0],
    [5, 4.35, 0.65],
    [8.19, 8.20, 0],
    [33.31, 33.30, 0.01],
    [19.99, 0, 19.99],
    [0, 0.01, 0]
  ])('a basket of %s with a balance of %s leaves %s to pay', (price, balance, expected) => {
    expect(new WalletLib({ amount: balance }).computeRemainingPrice(price)).toBe(expected);
    expect(helpers.getAmountToPay(price, balance)).toBe(expected);
  });

  test('a discounted order fully covered by the wallet goes to local payment', () => {
    const price = computePriceWithCoupon(19.96, { type: 'percent_off', percent_off: 20 });
    expect(price).toBe(15.96);
    expect(new WalletLib({ amount: 15.96 }).computeRemainingPrice(price)).toBe(0);
  });
});
