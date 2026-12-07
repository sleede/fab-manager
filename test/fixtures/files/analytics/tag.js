// Model the documented tag behaviour, including cookieless pings on denial
// unless the measurement ID opt-out also blocks the transport.
(() => {
  const id = new URL(document.currentScript.src).searchParams.get('id');
  let configured = false;
  let storage;
  window.deliveries = window.deliveries || [];
  function collect (event, params) {
    if (!configured || window['ga-disable-' + id]) return;
    window.deliveries.push(fetch('/collect', {
      method: 'POST', body: JSON.stringify({ tab: window.name, event, params, storage })
    }));
  }
  function handle ([command, name, params]) {
    if (command === 'consent') {
      storage = params.analytics_storage;
      window.consentUpdates.push([name, storage]);
      if (storage === 'denied') collect('consent_ping');
    } else if (command === 'config') {
      configured = true;
      if (params?.send_page_view !== false) collect('page_view');
      window.addEventListener('scroll', () => collect('automatic'));
    } else if (command === 'event') collect(name, params);
  }
  window.consentUpdates = [];
  const layer = window.dataLayer || [];
  layer.forEach(handle);
  layer.push = function (...items) { items.forEach(handle); return Array.prototype.push.apply(this, items); };
  window.dataLayer = layer;
  window.tagLoaded = true;
})();
