// Test the shipped card's message and button handlers without starting a browser.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../plugins/context-raven/codex-offer/card.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

function mount(id, labels, widgetState, texts = {}, {withShim = true} = {}) {
  const buttons = [];
  let focused;
  const heading = {textContent: html.match(/<strong>([^<]*)<\/strong>/)[1]};
  const hide = {textContent: html.match(/<button id="hide">([^<]*)<\/button>/)[1], disabled: false,
    focus() { focused = this; }};
  const elements = {'.row': {hidden: true}, '#hide': hide, '#status': {hidden: true}};
  elements['.row'].querySelector = selector => { assert.equal(selector, 'strong'); return heading; };
  elements['.row'].insertBefore = (button, anchor) => {assert.equal(anchor, elements['#hide']); buttons.push(button);};
  const calls = [];
  const parent = {postMessage: message => calls.push(message)};
  const openai = {widgetState, setWidgetState(state) { this.widgetState = state; }};
  const timers = new Map();
  let now = 0;
  let nextTimer = 1;
  let receive;
  const context = {
    parent, window: withShim ? {openai} : {},
    performance: {now: () => now},
    document: {createElement: tag => {
      assert.equal(tag, 'button');
      const button = {disabled: false, focus() { focused = this; }, remove() { buttons.splice(buttons.indexOf(button), 1); }};
      return button;
    }, querySelector: selector => elements[selector], body: {}, documentElement: {style: {}}},
    addEventListener(event, callback) { if (event === 'message') receive = callback; },
    ResizeObserver: class { observe() {} },
    setTimeout(callback, delay) {
      const timer = nextTimer++;
      timers.set(timer, {callback, at: now + delay});
      return timer;
    },
    clearTimeout(timer) { timers.delete(timer); },
  };
  vm.runInNewContext(script, context);
  const deliver = message => receive({source: parent, data: {jsonrpc: '2.0', ...message}});
  deliver({id: 1, result: {}});
  const deliverOffer = (offerId, labels, texts = {}) =>
    deliver({method: 'ui/notifications/tool-result', params: {_meta: {offerId, ...(labels ? {labels} : {label: offerId}), ...texts}}});
  if (id !== undefined) deliverOffer(id, labels, texts);
  function advance(ms) {
    const until = now + ms;
    while (timers.size) {
      const [timer, {callback, at}] = [...timers].sort((a, b) => a[1].at - b[1].at)[0];
      if (at > until) break;
      now = at;
      timers.delete(timer);
      callback();
    }
    now = until;
  }
  return {elements, heading, buttons, deliver, deliverOffer, advance, openai,
    get focused() { return focused; }, calls: () => calls.filter(m => m.method === 'tools/call')};
}

function visible(card) {
  return card.buttons.filter(button => !button.hidden).map(button => button.textContent);
}

function request(card, index) {
  const count = card.calls().length;
  card.buttons[index].onclick();
  card.buttons[index].onclick();
  assert.equal(card.calls().length, count + 1);
  const call = card.calls().at(-1);
  assert.equal(call.params.name, 'open_offer');
  return call;
}

const first = mount('first');
const second = mount('second');
assert.equal(first.heading.textContent, 'View:');
assert.equal(first.elements['#hide'].textContent, 'Hide');
const localized = mount('localized', ['Návrh'], undefined, {heading: 'Pozri:', hide: 'Skryť'});
assert.equal(localized.heading.textContent, 'Pozri:');
assert.equal(localized.elements['#hide'].textContent, 'Skryť');
localized.deliver({method: 'ui/notifications/tool-result', params: {_meta: {offerId: 'english', labels: ['Draft']}}});
assert.equal(localized.heading.textContent, 'View:');
assert.equal(localized.elements['#hide'].textContent, 'Hide');
assert.deepEqual(visible(localized), ['Draft']);
assert.equal(first.calls().length, 0);
const firstOpen = request(first, 0);
assert.deepEqual(visible(first), ['first']);
assert.equal(firstOpen.params.arguments.id, 'first');
first.deliver({id:firstOpen.id, result:{isError:true}});
assert.deepEqual(visible(first), ['first']);
assert.equal(first.elements['.row'].hidden, false);
assert.equal(first.buttons[0].disabled, false);
const retry = request(first, 0);
first.deliver({id:firstOpen.id, result:{isError:false}});
assert.deepEqual(visible(first), ['first']);
first.deliver({id:retry.id, result:{isError:false}});
assert.deepEqual(visible(first), []);
assert.equal(first.elements['.row'].hidden, true);
assert.equal(first.calls().at(-1).params.name, 'dismiss_offer');
assert.equal(first.calls().at(-1).params.arguments.id, 'first');
assert.equal(second.elements['.row'].hidden, false);
assert.equal(second.calls().length, 0);

const labels = ['Správa', 'Rozpočet', 'Harmonogram'];
const antigravity = mount(undefined, undefined, undefined, {}, {withShim: false});
const structuredOffer = {offerId: 'structured', labels, heading: 'Pozri:', hide: 'Skryť'};
antigravity.deliver({method: 'ui/notifications/tool-result', params: {structuredContent: structuredOffer}});
assert.deepEqual(visible(antigravity), labels, 'Render an offer from structuredContent alone');
assert.equal(antigravity.heading.textContent, 'Pozri:');
assert.equal(antigravity.elements['#hide'].textContent, 'Skryť');
const antigravityStatus = antigravity.calls().at(-1);
assert.equal(antigravityStatus.params.name, 'offer_status');
assert.equal(antigravityStatus.params.arguments.id, 'structured');
replyStatus(antigravity, antigravityStatus, {opened: []});
assert.equal(antigravity.elements['.row'].hidden, false);
const antigravityOpen = request(antigravity, 1);
assert.equal(antigravityOpen.params.arguments.id, 'structured');
assert.equal(antigravityOpen.params.arguments.index, 1);

const both = mount();
both.deliver({method: 'ui/notifications/tool-result', params: {
  _meta: {offerId: 'meta', labels: ['Metadata']}, structuredContent: structuredOffer,
}});
assert.deepEqual(visible(both), ['Metadata'], 'Prefer an offer in _meta when both fields are present');
assert.equal(request(both, 0).params.arguments.id, 'meta');

const group = mount('group', labels);
const middle = request(group, 1);
assert.equal(middle.params.arguments.index, 1);
group.deliver({id:middle.id, result:{isError:false}});
assert.deepEqual(visible(group), ['Správa','Harmonogram']);
assert.equal(group.elements['.row'].hidden, false);
const restored = mount('group', labels, group.openai.widgetState);
assert.deepEqual(visible(restored), ['Správa','Harmonogram']);
for (const index of [2, 0]) {
  const call = request(restored, index);
  assert.equal(call.params.arguments.index, index);
  assert.equal(call.params.arguments.id, 'group');
  restored.deliver({id:call.id, result:{isError:false}});
  assert.equal(restored.elements['.row'].hidden, index === 0);
}
assert.equal(restored.calls().at(-1).params.name, 'dismiss_offer');
const reopened = mount('group', labels, restored.openai.widgetState);
assert.equal(reopened.elements['.row'].hidden, true);
assert.deepEqual(reopened.calls(), []);
assert.equal(reopened.buttons.length, 0);
restored.deliverOffer('next-group', labels);
assert.equal(restored.elements['.row'].hidden, false);
assert.deepEqual(visible(restored), labels);
assert.equal(request(restored, 0).params.arguments.id, 'next-group');
second.elements['#hide'].onclick();
assert.equal(second.elements['.row'].hidden, true);
assert.equal(second.calls()[0].params.name, 'dismiss_offer');

const interrupted = mount('interrupted', labels);
request(interrupted, 1);
const freshView = mount('interrupted', labels, interrupted.openai.widgetState);
const restore = freshView.calls().at(-1);
assert.equal(restore.params.name, 'offer_status');
assert(freshView.elements['.row'].hidden);
freshView.deliver({id: restore.id, result:{structuredContent:{opened:[1]}}});
assert.deepEqual(visible(freshView), ['Správa','Harmonogram']);
assert.equal(freshView.elements['.row'].hidden, false);
const pendingLast = mount('last');
request(pendingLast, 0);
const completedLast = mount('last', undefined, pendingLast.openai.widgetState);
completedLast.deliver({id:completedLast.calls()[0].id, result:{structuredContent:{opened:[0]}}});
assert(completedLast.elements['.row'].hidden);
assert.equal(completedLast.openai.widgetState.dismissed, true);
assert.equal(completedLast.openai.widgetState.offerId, 'last');

const dismissed = mount('interrupted', labels, interrupted.openai.widgetState);
dismissed.deliver({id: dismissed.calls()[0].id, result: {structuredContent: {dismissed: true}}});
assert.equal(dismissed.elements['.row'].hidden, true);
assert.equal(dismissed.openai.widgetState.dismissed, true);
assert.equal(dismissed.openai.widgetState.offerId, 'interrupted');

const blocked = mount('failures', labels);
function replyError(card, call, retry, text, details = {}) {
  card.deliver({id: call.id, result: {isError: true, structuredContent: {retry, ...details}, content: [{type: 'text', text}]}});
  assert.equal(card.elements['#status'].textContent, text);
  assert.equal(card.elements['#status'].hidden, false);
}
replyError(blocked, request(blocked, 0), false, 'The file was moved or deleted. Ask for it again.');
assert.deepEqual(blocked.buttons.map(button => button.disabled), [true, false, false]);
assert.deepEqual(visible(blocked), labels);
assert.equal(blocked.elements['#hide'].disabled, false);
const blockedView = mount('failures', labels, blocked.openai.widgetState);
assert.deepEqual(blockedView.buttons.map(button => button.disabled), [true, false, false]);
assert.equal(blockedView.elements['#status'].textContent, 'The file was moved or deleted. Ask for it again.');
assert.equal(blockedView.elements['#status'].hidden, false);
blocked.buttons[0].onclick();
assert.equal(blocked.calls().length, 1);
replyError(blocked, request(blocked, 1), true,
  'Could not open the file in Context Raven. Check that the app is installed, then try again.');
assert.deepEqual(blocked.buttons.map(button => button.disabled), [true, false, false]);
for (const response of [{error: {code: -32603, message: 'Internal error'}}, {}]) {
  const call = request(blocked, 1);
  blocked.deliver({id: call.id, ...response});
  assert.equal(blocked.elements['#status'].textContent, 'Could not open the file. Try again.');
  assert.equal(blocked.elements['#status'].hidden, false);
  assert.deepEqual(blocked.buttons.map(button => button.disabled), [true, false, false]);
}
for (const index of [1, 2]) {
  const call = request(blocked, index);
  blocked.deliver({id: call.id, result: {isError: false}});
}
assert.deepEqual(visible(blocked), ['Správa']);
assert.equal(blocked.elements['.row'].hidden, false);
assert.equal(blocked.elements['#hide'].disabled, false);

const expiryText = 'This offer has expired. Ask for the files again.';
function assertExpired(card) {
  assert.equal(card.elements['.row'].hidden, false);
  assert.deepEqual(visible(card), ['Správa', 'Harmonogram']);
  assert.deepEqual(card.buttons.map(button => button.disabled), [true, false, true]);
  assert.equal(card.elements['#status'].textContent, expiryText);
  assert.equal(card.elements['#status'].hidden, false);
}
const expired = mount('expiry', labels, {offerId: 'expiry', opened: [1], opening: true});
const lookup = expired.calls()[0];
assert.equal(lookup.params.name, 'offer_status');
expired.deliver({id: lookup.id, result: {structuredContent: {expired: true}}});
assertExpired(expired);
assertExpired(mount('expiry', labels, expired.openai.widgetState));
expired.buttons[0].onclick();
expired.buttons[2].onclick();
assert.equal(expired.calls().length, 1);
expired.elements['#hide'].onclick();
assert.equal(expired.elements['.row'].hidden, true);

const expiredClick = mount('expiry-click', labels, {offerId: 'expiry-click', opened: [1]});
replyError(expiredClick, request(expiredClick, 0), false, expiryText, {expired: true});
assertExpired(expiredClick);
assertExpired(mount('expiry-click', labels, expiredClick.openai.widgetState));

const stalled = mount('stalled', labels);
const stalledOpen = request(stalled, 1);
assert.equal(stalled.openai.widgetState.opening, true);
stalled.advance(14_999);
assert(stalled.buttons.every(button => button.disabled));
assert.equal(stalled.elements['#hide'].disabled, true);
assert.equal(stalled.elements['#status'].hidden, true);
stalled.advance(1);
assert(stalled.buttons.every(button => !button.disabled));
assert.equal(stalled.elements['#hide'].disabled, false);
assert.equal(stalled.elements['#status'].textContent, 'No answer. Try again.');
assert.equal(stalled.elements['#status'].hidden, false);
assert.equal(stalled.openai.widgetState.opening, false);
stalled.deliver({id: stalledOpen.id, result: {isError: false}});
assert.deepEqual(visible(stalled), labels);
assert.equal(stalled.elements['#status'].textContent, 'No answer. Try again.');
const restarted = request(stalled, 1);
stalled.deliver({id: stalledOpen.id, result: {isError: false}});
assert.deepEqual(visible(stalled), labels);
assert(stalled.buttons.every(button => button.disabled));
stalled.advance(14_999);
stalled.deliver({id: restarted.id, result: {isError: false}});
stalled.advance(1);
assert.deepEqual(visible(stalled), ['Správa', 'Harmonogram']);
assert.equal(stalled.elements['#status'].hidden, true);

const lostView = mount('before-remount', labels);
request(lostView, 0);
const stalledRestore = mount('before-remount', labels, lostView.openai.widgetState);
const restoreRequest = stalledRestore.calls()[0];
assert.equal(restoreRequest.params.name, 'offer_status');
assert.equal(stalledRestore.elements['.row'].hidden, true);
stalledRestore.advance(15_000);
assert.equal(stalledRestore.elements['.row'].hidden, false);
assert(stalledRestore.buttons.every(button => !button.disabled));
assert.equal(stalledRestore.elements['#hide'].disabled, false);
assert.equal(stalledRestore.elements['#status'].textContent, 'No answer. Try again.');

function showWithoutShim() {
  const card = mount('no-shim', labels, undefined, {}, {withShim: false});
  assert.equal(card.calls()[0].params.name, 'offer_status');
  card.advance(14_999);
  assert.equal(card.elements['.row'].hidden, true);
  card.advance(1);
  assert.equal(card.elements['.row'].hidden, false);
  assert.equal(card.elements['#status'].hidden, true);
  assert.deepEqual(visible(card), labels);
  return card;
}
function replyStatus(card, call, state) {
  card.deliver({id: call.id, result: {structuredContent: state}});
}
for (const state of [{dismissed: true}, {opened: [0, 1, 2]}, {expired: true}]) {
  const card = showWithoutShim();
  replyStatus(card, card.calls()[0], state);
  assert.equal(card.elements['.row'].hidden, !state.expired, 'Apply a late restore reply after showing the row');
  if (state.expired) {
    assert(card.buttons.every(button => button.disabled));
    assert.equal(card.elements['#status'].textContent, expiryText);
  }
}
replyStatus(stalledRestore, restoreRequest, {opened: [0]});
assert.deepEqual(visible(stalledRestore), labels.slice(1));
assert.equal(stalledRestore.elements['#status'].hidden, true);

function startSlowOpen(card, index) {
  replyError(card, request(card, index), true, 'Context Raven is still opening the file. Wait a moment.', {opening: true});
}
function toolNames(card) {
  return card.calls().map(call => call.params.name);
}
const slow = mount('slow', labels);
startSlowOpen(slow, 1);
assert.equal(slow.openai.widgetState.opening, true);
slow.advance(1_999);
assert.deepEqual(toolNames(slow), ['open_offer']);
slow.advance(1);
assert.deepEqual(toolNames(slow), ['open_offer', 'offer_status'], 'A slow open must request status after 2 seconds');
const firstPoll = slow.calls().at(-1);
assert.equal(firstPoll.params.arguments.id, 'slow');
slow.advance(2_000);
assert.deepEqual(toolNames(slow), ['open_offer', 'offer_status', 'offer_status']);
replyStatus(slow, slow.calls().at(-1), {opened: []});
replyStatus(slow, firstPoll, {opened: [1]});
assert.deepEqual(visible(slow), ['Správa', 'Harmonogram']);
assert.equal(slow.elements['#status'].hidden, true);
assert.equal(slow.elements['#status'].textContent, '');
assert.equal(slow.focused, slow.buttons[2]);
assert.deepEqual(Array.from(slow.openai.widgetState.opened), [1]);
assert.equal(slow.openai.widgetState.opening, false);
slow.advance(30_000);
assert.deepEqual(toolNames(slow), ['open_offer', 'offer_status', 'offer_status']);

const slowLast = mount('slow-last');
startSlowOpen(slowLast, 0);
slowLast.advance(2_000);
replyStatus(slowLast, slowLast.calls().at(-1), {opened: [0]});
assert.equal(slowLast.elements['.row'].hidden, true);
assert.equal(slowLast.openai.widgetState.dismissed, true);
assert.deepEqual(toolNames(slowLast), ['open_offer', 'offer_status', 'dismiss_offer']);

const slowGroup = mount('slow-group', labels);
startSlowOpen(slowGroup, 0);
startSlowOpen(slowGroup, 1);
slowGroup.advance(2_000);
replyStatus(slowGroup, slowGroup.calls().at(-1), {opened: [0, 1]});
assert.deepEqual(visible(slowGroup), ['Harmonogram'], 'Apply all confirmed opens from the status snapshot');
assert.equal(slowGroup.focused, slowGroup.buttons[2]);
assert.deepEqual(Array.from(slowGroup.openai.widgetState.opened), [0, 1]);
assert.deepEqual(toolNames(slowGroup), ['open_offer', 'open_offer', 'offer_status']);

const finalPoll = mount('final-poll', labels);
startSlowOpen(finalPoll, 0);
finalPoll.advance(29_999);
assert.deepEqual(toolNames(finalPoll), ['open_offer', ...Array(14).fill('offer_status')]);
finalPoll.advance(1);
assert.deepEqual(toolNames(finalPoll), ['open_offer', ...Array(15).fill('offer_status')]);
finalPoll.advance(1_000);
replyStatus(finalPoll, finalPoll.calls().at(-1), {opened: [0]});
assert.deepEqual(visible(finalPoll), labels.slice(1));
assert.equal(finalPoll.focused, finalPoll.buttons[1]);

const pollTimeout = mount('poll-timeout', labels);
startSlowOpen(pollTimeout, 0);
pollTimeout.advance(30_000);
assert.equal(pollTimeout.openai.widgetState.opening, true);
pollTimeout.advance(15_000);
assert.equal(pollTimeout.openai.widgetState.opening, false);
replyStatus(pollTimeout, pollTimeout.calls().at(-1), {opened: [0]});
pollTimeout.advance(30_000);
assert.deepEqual(visible(pollTimeout), labels);
assert.deepEqual(toolNames(pollTimeout), ['open_offer', ...Array(15).fill('offer_status')]);

for (const state of [{dismissed: true}, {expired: true}]) {
  const card = mount('terminal-poll', labels);
  startSlowOpen(card, 0);
  card.advance(2_000);
  replyStatus(card, card.calls().at(-1), state);
  assert.equal(card.elements['.row'].hidden, !state.expired);
  if (state.expired) {
    assert(card.buttons.every(button => button.disabled));
    assert.equal(card.elements['#status'].textContent, expiryText);
  }
  const sent = card.calls().length;
  card.advance(30_000);
  assert.equal(card.calls().length, sent);
}

for (const usePoll of [false, true]) {
  for (const action of ['click', 'hide', 'new offer']) {
    const card = usePoll ? mount('cancel-poll', labels) : showWithoutShim();
    if (usePoll) {
      startSlowOpen(card, 0);
      card.advance(2_000);
    }
    const lookup = card.calls().at(-1);
    if (action === 'click') request(card, 1);
    if (action === 'hide') card.elements['#hide'].onclick();
    if (action === 'new offer') card.deliverOffer('replacement', labels);
    const sent = card.calls().length;
    replyStatus(card, lookup, {expired: true});
    assert.equal(card.elements['#status'].hidden, true, `Ignore old status after ${action}`);
    assert.equal(card.elements['.row'].hidden, action === 'hide' || (action === 'new offer' && !usePoll));
    card.advance(30_000);
    assert.equal(card.calls().length, sent, `Stop status requests after ${action}`);
  }
}
console.log('PASS Codex Markdown card: labels, retry, expiry, slow open and late restore');
