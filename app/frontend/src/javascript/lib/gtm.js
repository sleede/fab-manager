// Consent is stored at the application root and shared by all hash routes.
const consentCookie = 'fab-manager-cookies-consent';
let trackingId;
let granted;
let tagState = 'idle';
let pending = [];

function getConsent () {
  const choices = document.cookie.split(/;\s*/).filter(cookie => cookie.startsWith(consentCookie + '='));
  if (choices.length !== 1) return;
  const value = choices[0].slice(consentCookie.length + 1);
  if (value === 'accept' || value === 'decline') return value;
}

function gtag () {
  window.dataLayer = window.dataLayer || [];
  window.dataLayer.push(arguments);
}

function clearAnalyticsCookies () {
  const owned = new Set(['_ga', '_gid', '_gat']);
  if (trackingId) {
    owned.add('_ga_' + trackingId.replace(/^G-/i, '').toUpperCase());
    owned.add('_gat_gtag_' + trackingId.replace(/-/g, '_'));
  }
  const names = document.cookie.split(/;\s*/).map(cookie => cookie.split('=')[0]).filter(name => owned.has(name));
  if (!names.length) return;

  const domains = [''];
  const labels = window.location.hostname.split('.');
  // The browser rejects public suffixes, including multipart and private suffixes.
  while (labels.length) {
    domains.push('; domain=' + labels.join('.'));
    labels.shift();
  }
  // gtag defaults to /. Also cover visible cookies scoped to a parent directory.
  const paths = new Set(['/']);
  let path = '';
  for (const part of window.location.pathname.slice(1).split('/')) {
    path += '/' + part;
    if (path.includes(';')) break;
    paths.add(path);
    paths.add(path + '/');
  }
  for (const name of new Set(names)) {
    for (const path of paths) {
      for (const domain of domains) document.cookie = name + '=; max-age=0; path=' + path + domain;
    }
  }
}

function loadTag () {
  tagState = 'loading';
  gtag('consent', 'default', { analytics_storage: 'denied' });
  gtag('consent', 'update', { analytics_storage: 'granted' });
  const script = document.createElement('script');
  script.async = true;
  script.src = 'https://www.googletagmanager.com/gtag/js?id=' + encodeURIComponent(trackingId);
  script.onload = () => {
    tagState = 'loaded';
    updateConsent();
  };
  script.onerror = () => {
    pending = [];
    tagState = 'failed';
    script.remove();
  };
  document.head.appendChild(script);
}

function updateConsent () {
  const accepted = getConsent() === 'accept';
  if (accepted !== granted) {
    granted = accepted;
    if (tagState === 'failed') tagState = 'idle';
    if (tagState !== 'idle') gtag('consent', 'update', { analytics_storage: accepted ? 'granted' : 'denied' });
    if (!accepted) {
      pending = [];
      clearAnalyticsCookies();
    }
  }
  if (!trackingId || !accepted || tagState === 'failed') return false;

  if (tagState === 'idle') loadTag();
  if (tagState === 'loaded') {
    tagState = 'configured';
    gtag('js', new Date());
    gtag('config', trackingId, { send_page_view: false });
    for (const event of pending) gtag(...event);
    pending = [];
  }
  return true;
}

function initialize (onChange) {
  if (trackingId) return;
  trackingId = Fablab.trackingId?.trim();
  if (!trackingId) {
    if (getConsent() !== 'accept') clearAnalyticsCookies();
    return;
  }

  // gtag checks this flag before automatic collection and cookie writes as well.
  // A different tab may have changed the cookie before its storage event arrives.
  Object.defineProperty(window, 'ga-disable-' + trackingId, {
    configurable: true,
    get: () => !granted || getConsent() !== 'accept'
  });
  const refresh = () => { updateConsent(); onChange(); };
  window.addEventListener('storage', event => {
    if (event.key === consentCookie || event.key === null) refresh();
  });
  window.addEventListener('pageshow', refresh);
  window.addEventListener('focus', refresh);
  updateConsent();
}

function setConsent (choice) {
  const expires = choice ? moment().add(13, 'months').toDate() : new Date(0);
  document.cookie = consentCookie + '=' + (choice || '') + '; path=/; expires=' + expires.toUTCString();
  updateConsent();
  // Storage is a notification only. Always use the current cookie for consent.
  try {
    window.localStorage.setItem(consentCookie, choice || '');
  } catch {
    // Storage may be disabled. The cookie check still applies on every emission.
  }
}

function track (name, params) {
  if (!trackingId || !updateConsent()) return;
  const event = params ? ['event', name, params] : ['event', name];
  if (tagState === 'configured') gtag(...event);
  else pending.push(event);
}

module.exports = {
  initialize,
  getConsent,
  setConsent,
  trackPage: (url, title) => track('page_view', { page_location: url, page_title: title }),
  trackLogin: () => track('login'),
  trackPurchase: (transactionId, value) => track('purchase', { transaction_id: transactionId, value, currency: Fablab.intl_currency })
};
