export interface GoogleTagManager {
  initialize: (onChange: () => void) => void,
  getConsent: () => 'accept' | 'decline' | undefined,
  setConsent: (choice?: 'accept' | 'decline') => void,
  trackPage: (url: string, title: string) => void,
  trackLogin: () => void,
  trackPurchase: (transactionId: number, value: number) => void,
}
