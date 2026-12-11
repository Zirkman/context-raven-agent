// Test the shipped card's message and button handlers without starting a browser.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const html = fs.readFileSync(path.join(__dirname, '../plugins/context-raven/codex-offer/card.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

function mount(id, labels, widgetState) {
  const buttons = [];
  const elements = {'.row': {hidden: true}, '#hide': {}, '#status': {hidden: true}};
  elements['.row'].insertBefore = (button, anchor) => {assert.equal(anchor, elements['#hide']); buttons.push(button);};
  const calls = [];
  const parent = {postMessage: message => calls.push(message)};
  const openai = {widgetState, setWidgetState(state) { this.widgetState = state; }};
  let receive;
  const context = {
    parent, window: {openai},
    document: {createElement: tag => {assert.equal(tag, 'button'); return {focus() {}};}, querySelector: selector => elements[selector], body: {}, documentElement: {style: {}}},
    addEventListener(event, callback) { if (event === 'message') receive = callback; },
    ResizeObserver: class { observe() {} },
  };
  vm.runInNewContext(script, context);
  const deliver = message => receive({source: parent, data: {jsonrpc: '2.0', ...message}});
  deliver({id: 1, result: {}});
  deliver({method: 'ui/notifications/tool-result', params: {_meta: {offerId: id, ...(labels ? {labels} : {label: id})}}});
  return {elements, buttons, deliver, openai, calls: () => calls.filter(m => m.method === 'tools/call')};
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
second.elements['#hide'].onclick();
assert.equal(second.elements['.row'].hidden, true);
assert.equal(second.calls()[0].params.name, 'dismiss_offer');
console.log('PASS successful selection disappears, failure can retry, last document closes the row');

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
