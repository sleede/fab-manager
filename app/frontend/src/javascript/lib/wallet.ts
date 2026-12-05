import { Wallet } from '../models/wallet';

export const getAmountToPay = (price: number, walletAmount: number): number => {
  const remainingCents = Math.round(price * 100) - Math.round(walletAmount * 100);
  return Math.max(0, remainingCents) / 100;
};

export default class WalletLib {
  private wallet: Wallet;

  constructor (wallet: Wallet) {
    this.wallet = wallet;
  }

  /**
   * Return the price remaining to pay, after we have used the maximum possible amount in the wallet.
   */
  computeRemainingPrice = (price: number): number => {
    return getAmountToPay(price, this.wallet.amount);
  };
}
