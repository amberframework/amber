'use strict'

const assert = require('node:assert/strict')
const {facts, key, plan, identify, prepare} = require('./compiler_data')
const initial = facts.map(([name], i) => [name, name === 'flags' ? 'plain' : String(i).repeat(64)])
const saved = key(initial)
const hit = {success: 'success', hit: 'true', matched: saved}
const route = (inputs, restore = hit, event = 'push', ref = 'refs/heads/v2-dev', branch = 'v2-dev') =>
  plan(inputs, restore, event, ref, branch)
assert.ok(saved)
assert.deepEqual(route(initial), {reuse: true, publish: false})
for (const restore of [{}, {success: 'failure'}, {...hit, success: 'failure'}, {success: 'skipped'}]) {
  assert.deepEqual(route(initial, restore), {reuse: false, publish: false},
    'An unknown restore outcome builds fresh without publishing')
}
for (const change of [{hit: 'false'}, {matched: saved + '-partial'}]) {
  const restore = {...hit, ...change}
  assert.deepEqual(route(initial, restore), {reuse: false, publish: true},
    'Only a successful exact match can be reused')
}
for (const [event, ref, branch] of [
  ['pull_request', 'refs/heads/v2-dev'], ['workflow_dispatch', 'refs/heads/v2-dev'],
  ['push', 'refs/heads/v2-dev-other'], ['push', 'refs/heads/v2-dev/topic'],
  ['push', 'refs/heads/topic'], ['push', 'refs/tags/v2-dev'], ['push', 'refs/heads/', '']
]) {
  assert.deepEqual(route(initial, {success: 'success'}, event, ref, branch), {reuse: false, publish: false},
    'Only a default branch push publishes')
  assert.equal(route(initial, hit, event, ref, branch).reuse, true)
}

// A fresh key is computed from the current inputs at each node. Walk both
// sides of each change and undo it before exploring the next sibling.
let visits = 0
function check(inputs) {
  const fresh = key(inputs)
  const result = route(inputs)
  assert.equal(result.reuse, !!fresh && fresh === saved, 'Reused data must match a fresh identity')
  assert.equal(result.publish, !!fresh && fresh !== saved, 'Only known fresh inputs may publish')
  if (fresh) assert.deepEqual(inputs.map(pair => pair[0]), facts.map(pair => pair[0]))
  visits++
}

function walk(inputs, left) {
  check(inputs)
  for (let i = 0; i < inputs.length; ++i) {
    const original = inputs[i]
    for (const edit of [['unknown', original[1]], [original[0], 'f'.repeat(64)]]) {
      inputs[i] = edit
      check(inputs)
      for (let j = 0; j < inputs.length; ++j) {
        const moved = inputs.slice()
        moved.splice(j, 0, ...moved.splice(i, 1))
        check(moved)
      }
      inputs[i] = original
      check(inputs)
    }
    const removed = inputs.splice(i, 1)[0]
    check(inputs)
    inputs.splice(i, 0, removed)
    check(inputs)
  }
  subsets++
  for (const [i, fact] of left.entries()) {
    inputs.push(fact)
    walk(inputs, left.filter((_, j) => i !== j))
    inputs.pop()
    check(inputs)
  }
}
let subsets = 0
walk([], initial)
assert.equal(subsets, 65)
for (const [i, [name]] of initial.entries()) {
  for (const replacement of [null, [name, ''], [name, 'f'.repeat(63)], [name, 'f'.repeat(65)],
    [name, 'A'.repeat(64)], [name, 'F'.repeat(64)], [name, 'incremental'], [name, 'g'.repeat(64)], ['other', initial[i][1]], [name, 'f'.repeat(64)]]) {
    const changed = initial.slice()
    changed[i] = replacement
    check(changed)
    assert.equal(route(changed).reuse, false, 'Every changed fact invalidates the saved result')
    if (replacement?.[1] !== 'f'.repeat(64) || name === 'flags') assert.equal(key(changed), '',
      'Only lowercase SHA-256 and the tested plain flags are accepted')
    check(changed.slice().reverse())
    check(initial)
  }
}
check([...initial, initial[0]])
// Check the directory handed to Crystal before and after every restore route.
const fs = require('node:fs')
const path = require('node:path')
for (const scenario of ['empty', 'exact', 'partial', 'failed', 'missing']) {
  const root = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'compiler-data-'))
  try {
    assert.equal(key(identify(root, 'a'.repeat(64))), '')
    for (const file of ['crystal-alpha/libexec/agent-crystal-bin', 'amber/shard.lock']) {
      fs.mkdirSync(path.dirname(path.join(root, file)), {recursive: true})
      fs.writeFileSync(path.join(root, file), file)
    }
    const inputs = identify(root, 'a'.repeat(64))
    const hash = value => require('node:crypto').createHash('sha256').update(value).digest('hex')
    for (const [name, file] of [['compiler', 'crystal-alpha/libexec/agent-crystal-bin'], ['lock', 'amber/shard.lock']]) {
      const identity = () => identify(root, 'a'.repeat(64))
      const target = path.join(root, file)
      assert.equal(Object.fromEntries(inputs)[name], hash(file), 'The identity hashes the actual ' + name)
      fs.unlinkSync(target)
      assert.equal(key(identity()), '', 'Missing ' + name + ' disables reuse')
      fs.writeFileSync(target, 'replacement')
      assert.equal(Object.fromEntries(identity())[name], hash('replacement'), 'Changed ' + name + ' changes its digest')
      assert.notEqual(key(identity()), key(inputs), 'Changed ' + name + ' invalidates the key')
      fs.writeFileSync(target, file)
      assert.equal(key(identity()), key(inputs), 'Restoring ' + name + ' restores the identity')
    }
    const store = path.join(root, 'compiler-store')
    const work = path.join(root, 'compiler-work')
    assert.ok(!fs.existsSync(work))
    if (!['empty', 'missing'].includes(scenario)) {
      fs.mkdirSync(store)
      fs.writeFileSync(path.join(store, 'object'), 'compiled')
    }
    const restore = {success: scenario === 'failed' ? 'failure' : 'success',
      hit: scenario === 'empty' ? '' : 'true', matched: scenario === 'partial' ? 'prefix' : key(inputs)}
    const decision = prepare(root, inputs, restore, 'push', 'refs/heads/v2-dev', 'v2-dev')
    assert.deepEqual(fs.readdirSync(work), scenario === 'exact' ? ['object'] : [], 'Only an exact hit supplies compiler objects')
    assert.equal(decision.publish, scenario === 'empty', 'Only a successful miss may publish')
    assert.equal(fs.existsSync(store), ['partial', 'failed'].includes(scenario), 'Rejected data stays outside the work directory')
  } finally {
    fs.rmSync(root, {recursive: true})
  }
}
console.log('Compiler data rules passed at', visits, 'states')
