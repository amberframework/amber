'use strict'

// Only the compiler's working data travels between runs. Crystal always
// compiles the requested sources and runs the suite, including on an exact hit.
const digest = /^[0-9a-f]{64}$/
const facts = [
  ['compiler', digest],
  ['flags', /^plain$/],
  ['lock', digest],
  ['image', digest]
]

function key(inputs) {
  if (!Array.isArray(inputs) || inputs.length !== facts.length) return ''
  for (const [i, [name, format]] of facts.entries()) {
    const pair = inputs[i]
    if (!Array.isArray(pair) || pair.length !== 2 || pair[0] !== name ||
        typeof pair[1] !== 'string' || !format.test(pair[1])) return ''
  }
  return 'amber-spec-v1-' + inputs.map(pair => pair[1]).join('-')
}

// A partial restore stays outside the build. Only a default branch push
// can publish, and the save step runs after the specs have succeeded.
function plan(inputs, restore, event, ref, branch) {
  const wanted = key(inputs)
  const reuse = !!wanted && restore.success === 'success' &&
    restore.hit === 'true' && restore.matched === wanted
  const publish = !!wanted && restore.success === 'success' && !reuse && !restore.occupied && event === 'push' &&
    typeof branch === 'string' && branch.length > 0 && ref === 'refs/heads/' + branch
  return {reuse, publish}
}

function identify(root, image) {
  const fs = require('node:fs')
  const sha = file => {
    const path = require('node:path').join(root, file)
    if (!fs.existsSync(path)) return ''
    return require('node:crypto').createHash('sha256').update(fs.readFileSync(path)).digest('hex')
  }
  return [
    ['compiler', sha('crystal-alpha/libexec/agent-crystal-bin')],
    ['flags', 'plain'],
    ['lock', sha('amber/shard.lock')],
    ['image', image]
  ]
}

function prepare(root, inputs, restore, event, ref, branch) {
  const fs = require('node:fs')
  const store = require('node:path').join(root, 'compiler-store')
  const work = require('node:path').join(root, 'compiler-work')
  const present = fs.existsSync(store)
  const decision = plan(inputs, {...restore, occupied: present || restore.hit === 'true', hit: present ? restore.hit : ''}, event, ref, branch)
  if (decision.reuse) fs.renameSync(store, work)
  else fs.mkdirSync(work)
  return decision
}

module.exports = {facts, key, plan, identify, prepare}
