/* global window, fetch */
(async function () {
  const tabs = [];
  const errors = [];
  function check (condition, message) {
    if (!condition) errors.push(message);
  }
  async function until (condition, message) {
    const deadline = Date.now() + 8000;
    while (!condition()) {
      if (Date.now() > deadline) throw new Error(message);
      await new Promise(resolve => setTimeout(resolve, 20));
    }
  }
  async function tab (name, id = 'G-TEST19') {
    const page = window.open('/workshop/members?id=' + id, name);
    tabs.push(page);
    await until(() => page.ready || page.testError, 'Application bootstrap failed in ' + name);
    if (page.testError) throw new Error(page.testError);
    return page;
  }
  async function checkpoint (name) {
    for (const page of tabs) await Promise.all(page.deliveries || []);
    return (await fetch('/checkpoint?name=' + name, { method: 'POST' })).json();
  }
  try {
    const first = await tab('first');
    first.measure(10);
    first.act('decline');
    first.measure(11);
    check(!(first.dataLayer || []).some(args => args[0] === 'event'), 'Measurement events queued without consent');
    check((await checkpoint('absent-declined')).scripts.length === 0, 'Tag requested before consent');

    first.act('accept');
    await until(() => first.tagLoaded, 'Accepted tag did not load');
    const second = await tab('second');
    await until(() => second.tagLoaded, 'Second tab did not measure after grant');
    await checkpoint('grant');
    first.measure(101);
    second.measure(202);
    const active = await checkpoint('accepted');
    for (const name of ['first', 'second']) {
      check(active.hits.filter(hit => hit.tab === name).map(hit => hit.event).sort().join() === 'automatic,login,page_view,purchase',
        'Missing or duplicated positive control in ' + name);
    }

    for (const cookie of ['_ga=host; path=/', '_ga=parent; domain=example.co.uk; path=/', '_gid=child; path=/workshop',
      '_ga_TEST19=stream; domain=example.co.uk; path=/workshop/', '_gat=throttle; path=/',
      '_fab_session=keep; path=/', '_ga_preferences=keep; path=/', '_ga_OTHER19=keep; domain=example.co.uk; path=/']) first.document.cookie = cookie;
    check(first.document.cookie.includes('_ga_TEST19=stream') && first.document.cookie.includes('_ga=parent'), 'Cookie fixtures unavailable');
    const eventCount = page => page.dataLayer.filter(args => args[0] === 'event').length;
    const beforeWithdrawal = [eventCount(first), eventCount(second)];
    first.act('reset');
    // Same task, before another tab can consume the storage notification.
    second.dispatchEvent(new Event('scroll'));
    first.measure(303);
    second.measure(304);
    const stopped = await checkpoint('withdrawn');
    check(stopped.hits.length === 0, 'Network collection after withdrawal: ' + stopped.hits.map(hit => hit.event).join());
    check(eventCount(first) === beforeWithdrawal[0] && eventCount(second) === beforeWithdrawal[1], 'Measurement events queued after withdrawal');
    check(first.reloads === 0, 'Withdrawal reloaded the Angular state');
    check(first.choice() === undefined, 'Reset did not reopen the choice in the same tab');
    check(!/(?:^|; )_(?:ga|gid|gat|ga_TEST19)=/.test(first.document.cookie), 'Analytics cookies survived: ' + first.document.cookie);
    check(first.document.cookie.includes('_fab_session=keep') && first.document.cookie.includes('_ga_preferences=keep') &&
      first.document.cookie.includes('_ga_OTHER19=keep'), 'Unrelated cookies removed');
    // Allow the storage event to update the inactive Angular view.
    await until(() => second.choice() === undefined, 'The other tab still displays the previous choice')
      .catch(error => errors.push(error.message));
    check([first, second].every(page => page.consentUpdates.some(([mode, value]) => mode === 'update' && value === 'denied')),
      'Missing consent withdrawal update');

    first.act('decline');
    first.measure(305);
    check((await checkpoint('refused-again')).hits.length === 0, 'Collection while declined');
    first.act('accept');
    first.act('accept');
    first.measure(401);
    second.measure(402);
    const resumed = await checkpoint('resumed');
    check(resumed.scripts.length === 0, 'A second script was requested');
    check(resumed.hits.length === 8 && resumed.hits.filter(hit => hit.event === 'purchase')
      .every(hit => [401, 402].includes(hit.params.transaction_id)), 'Denied events replayed or resumed traffic duplicated');

    const noId = await tab('noId', '');
    noId.measure(499);
    await new Promise(resolve => setTimeout(resolve, 100));
    const inactive = await checkpoint('no-id');
    check(inactive.scripts.length === 0 && inactive.hits.length === 0 && noId.choice() === 'ignore', 'Analytics active without an ID');

    first.act('reset');
    const delayed = await tab('delayed');
    delayed.act('accept');
    delayed.measure(501);
    delayed.act('reset');
    await fetch('/release', { method: 'POST' });
    await until(() => delayed.tagLoaded, 'Delayed tag did not finish loading');
    check((await checkpoint('withdrawn-during-load')).hits.length === 0, 'Delayed script sent revoked events');
    delayed.act('accept');
    delayed.measure(502);
    const late = await checkpoint('delayed-regrant');
    check(late.hits.length === 4 && late.hits.some(hit => hit.params?.transaction_id === 502), 'Pending events replayed after regrant');
  } catch (error) {
    errors.push(error.stack);
  } finally {
    tabs.forEach(page => page.close());
    await fetch('/result', { method: 'POST', body: JSON.stringify(errors) });
  }
})();
