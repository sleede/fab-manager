import { Coupon } from '../models/coupon';

export const computePriceWithCoupon = (price: number, coupon?: Coupon): number => {
  if (!coupon) {
    return price;
  }
  if (coupon.type === 'percent_off') {
    const cents = Math.round(price * 100);
    // CouponService rounds the discount up to a whole cent before the wallet is applied.
    return (cents - Math.ceil(cents * coupon.percent_off / 100)) / 100;
  } else if (coupon.type === 'amount_off' && price > coupon.amount_off) {
    return (Math.round(price * 100) - Math.round(coupon.amount_off * 100)) / 100;
  }
  return price;
};
