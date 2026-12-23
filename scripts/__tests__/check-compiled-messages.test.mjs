import { test } from 'node:test';
import assert from 'node:assert/strict';
import { problemsIn } from '../check-compiled-messages.mjs';

const good = ['a.js', String.raw`JSON.parse('{"m":[["count",2,{"one":[0," row"]}]]}')`];

test('compiled messages pass, in JSON and in a string that holds JSON', () => {
  assert.deepEqual(problemsIn([good]), []);
  assert.deepEqual(problemsIn([['page.html', String.raw`push([1,"[\"count\",2,{\"one\":0}]"])`]]), []);
});
test('ICU source in any built file is named', () => {
  const [p] = problemsIn([good, ['b.js', 'x="{count, plural, one {# row} other {# rows}}"']]);
  assert.match(p, /^b\.js: .*count, plural/);
  assert.equal(problemsIn([good, ['c.js', '{kind, select, a {x} other {y}}']]).length, 1);
});
test('a build with no message at all does not pass in silence', () => {
  assert.equal(problemsIn([['a.js', 'let x={count,plural}']]).length, 1);
});
